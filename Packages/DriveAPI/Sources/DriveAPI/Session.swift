import CryptoKit
import Foundation

public struct Account: Codable, Equatable, Sendable {
    public var server: URL
    public var username: String
    public var password: String
    public var deviceID: String?
    public var sessionID: String?
    public var pinnedCertificateSHA256: Data?
    /// Set when signing in again with the stored password failed. Calls then fail at once
    /// instead of repeating a login that cannot succeed, which would get this Mac's address
    /// blocked by the server. Cleared by the next successful sign-in.
    public var needsSignIn = false

    public init(
        server: URL, username: String, password: String, deviceID: String?, sessionID: String?,
        pinnedCertificateSHA256: Data?, needsSignIn: Bool = false
    ) {
        self.server = server
        self.username = username
        self.password = password
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.pinnedCertificateSHA256 = pinnedCertificateSHA256
        self.needsSignIn = needsSignIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            server: c.decode(URL.self, forKey: .server),
            username: c.decode(String.self, forKey: .username),
            password: c.decode(String.self, forKey: .password),
            deviceID: c.decodeIfPresent(String.self, forKey: .deviceID),
            sessionID: c.decodeIfPresent(String.self, forKey: .sessionID),
            pinnedCertificateSHA256: c.decodeIfPresent(Data.self, forKey: .pinnedCertificateSHA256),
            needsSignIn: c.decodeIfPresent(Bool.self, forKey: .needsSignIn) ?? false)
    }
}

public protocol AccountStore: Sendable {
    func load() throws -> Account?
    func save(_ account: Account) throws
    func clear() throws
}

/// Accepts a server certificate when system trust passes or when its SHA-256 equals the pin.
final class PinningDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pin: Data?
    private var rejectedHash: Data?
    private var pinWasUsed = false

    func setPin(_ pin: Data?) {
        lock.withLock {
            self.pin = pin
            rejectedHash = nil
            pinWasUsed = false
        }
    }

    /// The hash of a certificate that failed both checks since the last `setPin`.
    var rejected: Data? { lock.withLock { rejectedHash } }
    var usedPin: Bool { lock.withLock { pinWasUsed } }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?)
    {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else { return (.performDefaultHandling, nil) }
        if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return (.cancelAuthenticationChallenge, nil)
        }
        let hash = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
        let accepted = lock.withLock {
            if hash == pin {
                pinWasUsed = true
                return true
            }
            rejectedHash = hash
            return false
        }
        return accepted ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }
}

/// Holds the signed-in state and attaches it to every call. Signs in again once when the server
/// says the session is no longer valid.
public actor Session: APICaller {
    static let auth = "SYNO.API.Auth"
    static let deviceName = "Synology Drive Sync (Mac)"

    private let store: AccountStore
    private let delegate = PinningDelegate()
    private let urlSession: URLSession

    public init(store: AccountStore, protocolClasses: [AnyClass]? = nil) {
        self.store = store
        let configuration = URLSessionConfiguration.ephemeral
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        urlSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    // MARK: Sign-in

    /// Throws `untrustedCertificate(sha256:)` when system trust fails and `sha256` does not match
    /// the server's certificate. The caller shows that hash to the user and retries with it.
    /// A hash the caller passes is stored as the pin. Whether this request needed it says
    /// nothing, because the TLS check only runs when a new connection opens.
    public func signIn(server: URL, username: String, password: String, otp: String?, trusting sha256: Data?) async throws {
        delegate.setPin(sha256)
        do {
            let login = try await login(server: server, username: username, password: password, otp: otp, deviceID: nil)
            try store.save(Account(
                server: server, username: username, password: password, deviceID: login.did, sessionID: login.sid,
                pinnedCertificateSHA256: sha256))
        } catch DriveError.certificateMismatch {
            throw DriveError.untrustedCertificate(sha256: delegate.rejected ?? Data())
        }
    }

    public func signOut() async {
        if let account = try? store.load(), let sid = account.sessionID {
            delegate.setPin(account.pinnedCertificateSHA256)
            _ = try? await post(server: account.server, body: Transport.formBody(api: Self.auth, method: "logout", version: 6, params: [:], sid: sid))
        }
        try? store.clear()
    }

    private struct Login: Decodable {
        var sid: String
        var did: String?
    }

    private func login(server: URL, username: String, password: String, otp: String?, deviceID: String?) async throws -> Login {
        // SYNO.API.Auth takes plain values, not JSON-quoted ones.
        var params = [
            "account": username, "passwd": password, "format": "sid",
            "enable_device_token": "yes", "device_name": Self.deviceName,
        ]
        params["otp_code"] = otp
        params["device_id"] = deviceID
        let body = Transport.formBody(api: Self.auth, method: "login", version: 6, params: params, sid: nil)
        return try Transport.decode(Login.self, from: try await post(server: server, body: body), api: Self.auth)
    }

    private var renewal: Task<Account, Error>?

    /// Signs in with the stored password and device token and saves the new session id.
    /// Calls that find the session expired at the same time share one login.
    private func renew(_ account: Account) async throws -> Account {
        if let renewal { return try await renewal.value }
        let task = Task { try await self.login(again: account) }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private func login(again account: Account) async throws -> Account {
        var account = account
        do {
            let login = try await login(
                server: account.server, username: account.username, password: account.password, otp: nil, deviceID: account.deviceID)
            account.sessionID = login.sid
            account.deviceID = login.did ?? account.deviceID
        } catch let error as DriveError where error == .otpRequired || error == .badCredentials {
            // Only the user can fix this, so stop trying until they sign in again.
            account.sessionID = nil
            account.needsSignIn = true
            try store.save(account)
            throw DriveError.notAuthenticated
        }
        try store.save(account)
        return account
    }

    /// Runs `attempt` with the stored session, and once more with a fresh one if the first try
    /// fails with `notAuthenticated`.
    private func withSession<T: Sendable>(_ attempt: (Account, String) async throws -> T) async throws -> T {
        guard var account = try store.load(), !account.needsSignIn else { throw DriveError.notAuthenticated }
        delegate.setPin(account.pinnedCertificateSHA256)
        if let sid = account.sessionID {
            do {
                return try await attempt(account, sid)
            } catch DriveError.notAuthenticated {
            } catch let error as DriveError where error == .notFound || error == .server(code: 1002) {
                // The Drive API answers a dead session with the codes it uses for a missing item.
                // Reporting those as "not found" would make the system drop its copy of the item.
                guard await sessionIsDead(account, sid) else { throw error }
            }
        }
        account = try await renew(account)
        return try await attempt(account, account.sessionID ?? "")
    }

    /// Asks for the My Drive root, which always exists for a signed-in user.
    private func sessionIsDead(_ account: Account, _ sid: String) async -> Bool {
        let api = "SYNO.SynologyDrive.Files"
        let body = Transport.formBody(api: api, method: "get", version: 3, params: ["path": Transport.quote("/mydrive")], sid: sid)
        do {
            _ = try Transport.decode(Transport.Empty.self, from: try await post(server: account.server, body: body), api: api)
            return false
        } catch let error as DriveError {
            return error == .server(code: 1002) || error == .notAuthenticated
        } catch {
            return false
        }
    }

    // MARK: APICaller

    func call(api: String, method: String, version: Int, params: [String: String]) async throws -> Data {
        try await withSession { account, sid in
            let body = Transport.formBody(api: api, method: method, version: version, params: params, sid: sid)
            let data = try await self.post(server: account.server, body: body)
            _ = try Transport.decode(Transport.Empty.self, from: data, api: api)
            return data
        }
    }

    func download(api: String, method: String, version: Int, params: [String: String]) async throws -> URL {
        try await withSession { account, sid in
            var request = URLRequest(url: Self.endpoint(account.server))
            request.httpMethod = "POST"
            request.httpBody = Transport.formBody(api: api, method: method, version: version, params: params, sid: sid)
            let (temporary, response) = try await self.mapErrors { try await self.urlSession.download(for: request) }
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: temporary, to: kept)
            do {
                try Self.throwIfErrorReply(file: kept, response: response, api: api)
            } catch {
                try? FileManager.default.removeItem(at: kept)
                throw error
            }
            return kept
        }
    }

    func upload(api: String, method: String, version: Int, fields: [String: String], fileURL: URL, fileName: String,
                range: Range<Int64>?, headers: [String: String]) async throws -> Data {
        // The server reads api, method and version before any other part.
        let all = [("api", api), ("method", method), ("version", String(version))] + fields.sorted { $0.key < $1.key }
        let boundary = "sds-\(UUID().uuidString)"
        let bodyFile = try Self.writeMultipart(fields: all, fileURL: fileURL, fileName: fileName, range: range, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: bodyFile) }
        return try await withSession { account, sid in
            var components = URLComponents(url: Self.endpoint(account.server), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "_sid", value: sid)]
            var request = URLRequest(url: components.url!)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await self.mapErrors { try await self.urlSession.upload(for: request, fromFile: bodyFile) }
            if (response as? HTTPURLResponse)?.statusCode == 413 { throw DriveError.payloadTooLarge }
            _ = try Transport.decode(Transport.Empty.self, from: data, api: api)
            return data
        }
    }

    // MARK: Plumbing

    private static func endpoint(_ server: URL) -> URL {
        server.appendingPathComponent("webapi/entry.cgi")
    }

    private func post(server: URL, body: Data) async throws -> Data {
        var request = URLRequest(url: Self.endpoint(server))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return try await mapErrors { try await self.urlSession.data(for: request) }.0
    }

    private func mapErrors<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as DriveError {
            throw error
        } catch where error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        } catch {
            throw delegate.rejected == nil ? DriveError.unreachable : DriveError.certificateMismatch
        }
    }

    /// A failed download arrives as a small JSON error reply instead of the file.
    private static func throwIfErrorReply(file: URL, response: URLResponse, api: String) throws {
        guard response.mimeType == "application/json",
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 4096,
              let data = try? Data(contentsOf: file)
        else { return }
        struct Probe: Decodable { var success: Bool }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data), !probe.success else { return }
        _ = try Transport.decode(Transport.Empty.self, from: data, api: api)
    }

    /// Writes the multipart body to a file so a large upload is streamed from disk.
    private static func writeMultipart(fields: [(String, String)], fileURL: URL, fileName: String, range: Range<Int64>?, boundary: String) throws -> URL {
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: bodyURL)
        defer { try? output.close() }
        for (name, value) in fields {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        // Quotes and line breaks would end the header early.
        let safeName = fileName
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
        try output.write(contentsOf: Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        var remaining = range.map { $0.upperBound - $0.lowerBound } ?? Int64.max
        if let range { try input.seek(toOffset: UInt64(range.lowerBound)) }
        while remaining > 0, let chunk = try input.read(upToCount: Int(min(remaining, 1 << 20))), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return bodyURL
    }
}
