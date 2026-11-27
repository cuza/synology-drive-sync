import XCTest
@testable import DriveAPI

final class MemoryStore: AccountStore, @unchecked Sendable {
    private let lock = NSLock()
    private var account: Account?
    init(_ account: Account? = nil) { self.account = account }
    func load() throws -> Account? { lock.withLock { account } }
    func save(_ account: Account) throws { lock.withLock { self.account = account } }
    func clear() throws { lock.withLock { account = nil } }
}

final class SessionTests: XCTestCase {
    private let server = URL(string: "https://nas.example:5001")!
    private let loginOK = StubURLProtocol.json(#"{"success":true,"data":{"sid":"NEW","did":"D1"}}"#)
    private let expired = StubURLProtocol.Reply(data: Fixture.reply("error_119"))
    private let otpRequired = StubURLProtocol.Reply(data: Fixture.reply("login_otp_required"))
    private let dataOK = StubURLProtocol.json(#"{"success":true,"data":{"x":1}}"#)

    private func stored(sid: String? = "OLD") -> Account {
        Account(server: server, username: "u", password: "p", deviceID: "D1", sessionID: sid, pinnedCertificateSHA256: nil)
    }

    private func session(_ store: MemoryStore, _ replies: [StubURLProtocol.Reply]) -> Session {
        StubURLProtocol.reset(replies)
        return Session(store: store, protocolClasses: [StubURLProtocol.self])
    }

    private func assertThrows(_ expected: DriveError, _ body: () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? DriveError, expected, line: line)
        }
    }

    func testSignInSavesSessionAndDevice() async throws {
        let store = MemoryStore()
        let session = session(store, [loginOK])
        try await session.signIn(server: server, username: "u", password: "p w&d", otp: "123456", trusting: nil)
        XCTAssertEqual(try store.load(), Account(
            server: server, username: "u", password: "p w&d", deviceID: "D1", sessionID: "NEW", pinnedCertificateSHA256: nil))
        let seen = StubURLProtocol.seen
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen[0].url.absoluteString, "https://nas.example:5001/webapi/entry.cgi")
        XCTAssertEqual(formFields(seen[0].body), [
            "api": "SYNO.API.Auth", "method": "login", "version": "6", "account": "u", "passwd": "p w&d",
            "format": "sid", "otp_code": "123456", "enable_device_token": "yes", "device_name": Session.deviceName,
        ])
    }

    func testSignInStoresThePinTheCallerTrusted() async throws {
        // The TLS challenge only runs on a new connection, so the pin must be kept whether or
        // not this particular request needed it.
        let store = MemoryStore()
        let session = session(store, [loginOK])
        try await session.signIn(server: server, username: "u", password: "p", otp: nil, trusting: Data([1, 2, 3]))
        XCTAssertEqual(try store.load()?.pinnedCertificateSHA256, Data([1, 2, 3]))
    }

    func testFailedRenewalStopsFurtherLogins() async throws {
        // Repeating a login that cannot succeed gets the Mac's address blocked by the server.
        let store = MemoryStore(stored())
        let session = session(store, [expired, otpRequired, loginOK, dataOK])
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        XCTAssertEqual(try store.load()?.needsSignIn, true)
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        XCTAssertEqual(StubURLProtocol.seen.count, 2)
    }

    func testWrongStoredPasswordStopsFurtherLogins() async throws {
        let store = MemoryStore(stored())
        let session = session(store, [expired, StubURLProtocol.json(#"{"success":false,"error":{"code":400}}"#)])
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        XCTAssertEqual(try store.load()?.needsSignIn, true)
    }

    func testSignInClearsNeedsSignIn() async throws {
        var account = stored()
        account.needsSignIn = true
        let store = MemoryStore(account)
        let session = session(store, [loginOK, dataOK])
        try await session.signIn(server: server, username: "u", password: "p", otp: "123456", trusting: nil)
        XCTAssertEqual(try store.load()?.needsSignIn, false)
        _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
    }

    func testAccountSavedByAnOlderBuildStillLoads() throws {
        let json = #"{"server":"https://nas.example:5001","username":"u","password":"p"}"#
        let account = try JSONDecoder().decode(Account.self, from: Data(json.utf8))
        XCTAssertFalse(account.needsSignIn)
        XCTAssertNil(account.sessionID)
    }

    // With a dead session the Drive API answers 1002 or 1003, the codes it also uses for a missing
    // item, instead of 119.
    private func driveError(_ code: Int) -> StubURLProtocol.Reply {
        StubURLProtocol.json(#"{"success":false,"error":{"code":\#(code)}}"#)
    }

    func testDeadSessionAnsweringNotFoundIsRenewed() async throws {
        for code in [1002, 1003] {
            let store = MemoryStore(stored())
            // The call fails, the check of the session fails with 1002, then login and the retry.
            let session = session(store, [driveError(code), driveError(1002), loginOK, dataOK])
            _ = try await session.call(api: "SYNO.SynologyDrive.Files", method: "get", version: 3, params: [:])
            XCTAssertEqual(try store.load()?.sessionID, "NEW", "\(code)")
            XCTAssertEqual(StubURLProtocol.seen.count, 4, "\(code)")
        }
    }

    func testNotFoundWithALiveSessionIsNotRenewed() async throws {
        let store = MemoryStore(stored())
        let session = session(store, [driveError(1003), dataOK])
        await assertThrows(.notFound) {
            _ = try await session.call(api: "SYNO.SynologyDrive.Files", method: "get", version: 3, params: [:])
        }
        XCTAssertEqual(try store.load()?.sessionID, "OLD")
        XCTAssertEqual(StubURLProtocol.seen.count, 2, "the failed call and one check of the session")
    }

    func testCancelledCallIsNotReportedAsUnreachable() async throws {
        let session = session(MemoryStore(stored()), [dataOK])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testConcurrentCallsShareOneRenewal() async throws {
        let store = MemoryStore(stored())
        let session = session(store, [])
        let loginReply = loginOK, dataReply = dataOK, expiredReply = expired
        StubURLProtocol.responder = { seen in
            let fields = formFields(seen.body)
            if fields["method"] == "login" { return loginReply }
            if fields["_sid"] == "NEW" { return dataReply }
            // Hold the stale replies back so both calls are in flight before either renews.
            Thread.sleep(forTimeInterval: 0.1)
            return expiredReply
        }
        async let first = session.call(api: "A", method: "m", version: 1, params: [:])
        async let second = session.call(api: "A", method: "m", version: 1, params: [:])
        _ = try await (first, second)
        XCTAssertEqual(StubURLProtocol.seen.filter { formFields($0.body)["method"] == "login" }.count, 1)
    }

    func testSignInWithoutOTPThrowsOTPRequired() async throws {
        let store = MemoryStore()
        let session = session(store, [otpRequired])
        await assertThrows(.otpRequired) {
            try await session.signIn(server: self.server, username: "u", password: "p", otp: nil, trusting: nil)
        }
        XCTAssertNil(try store.load())
    }

    func testCallSendsSession() async throws {
        let session = session(MemoryStore(stored()), [dataOK])
        let data = try await session.call(api: "A", method: "m", version: 1, params: ["k": "v"])
        XCTAssertEqual(data, dataOK.data)
        XCTAssertEqual(formFields(StubURLProtocol.seen[0].body), ["api": "A", "method": "m", "version": "1", "k": "v", "_sid": "OLD"])
    }

    func testExpiredSessionRenewsAndRetries() async throws {
        let store = MemoryStore(stored())
        let session = session(store, [expired, loginOK, dataOK])
        let data = try await session.call(api: "A", method: "m", version: 1, params: [:])
        XCTAssertEqual(data, dataOK.data)
        let seen = StubURLProtocol.seen.map { formFields($0.body) }
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen[1]["method"], "login")
        XCTAssertEqual(seen[1]["device_id"], "D1")
        XCTAssertNil(seen[1]["otp_code"])
        XCTAssertEqual(seen[2]["_sid"], "NEW")
        XCTAssertEqual(try store.load()?.sessionID, "NEW")
    }

    func testRenewalNeedingOTPThrowsNotAuthenticated() async {
        let session = session(MemoryStore(stored()), [expired, otpRequired])
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
    }

    func testSecondExpiryIsNotRetried() async {
        let session = session(MemoryStore(stored()), [expired, loginOK, expired, dataOK])
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        XCTAssertEqual(StubURLProtocol.seen.count, 3)
    }

    func testMissingSessionLogsInFirst() async throws {
        let session = session(MemoryStore(stored(sid: nil)), [loginOK, dataOK])
        _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        XCTAssertEqual(StubURLProtocol.seen.map { formFields($0.body)["method"] }, ["login", "m"])
    }

    func testNoAccountThrowsNotAuthenticated() async {
        let session = session(MemoryStore(), [dataOK])
        await assertThrows(.notAuthenticated) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
        XCTAssertEqual(StubURLProtocol.seen.count, 0)
    }

    func testNetworkFailureIsUnreachable() async {
        let session = session(MemoryStore(stored()), [.init(error: URLError(.notConnectedToInternet))])
        await assertThrows(.unreachable) {
            _ = try await session.call(api: "A", method: "m", version: 1, params: [:])
        }
    }

    func testDownloadReturnsFile() async throws {
        let session = session(MemoryStore(stored()), [.init(data: Data("bytes".utf8), contentType: "application/octet-stream")])
        let url = try await session.download(api: "A", method: "download", version: 2, params: [:])
        XCTAssertEqual(try Data(contentsOf: url), Data("bytes".utf8))
    }

    func testDownloadOfJSONFileIsNotMistakenForAnError() async throws {
        let content = Data(#"{"hello":"world"}"#.utf8)
        let session = session(MemoryStore(stored()), [.init(data: content)])
        let url = try await session.download(api: "A", method: "download", version: 2, params: [:])
        XCTAssertEqual(try Data(contentsOf: url), content)
    }

    func testDownloadWithExpiredSessionRenews() async throws {
        let session = session(MemoryStore(stored()), [expired, loginOK, .init(data: Data("bytes".utf8), contentType: "application/octet-stream")])
        let url = try await session.download(api: "A", method: "download", version: 2, params: [:])
        XCTAssertEqual(try Data(contentsOf: url), Data("bytes".utf8))
        XCTAssertEqual(StubURLProtocol.seen.count, 3)
    }

    func testUploadSendsMultipart() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("file bytes".utf8).write(to: file)
        let session = session(MemoryStore(stored()), [dataOK])
        let data = try await session.upload(
            api: "A", method: "upload", version: 2, fields: ["path": "id:7/a \"b\".txt", "type": "file"],
            fileURL: file, fileName: "a \"b\".txt", range: nil, headers: [:])
        XCTAssertEqual(data, dataOK.data)
        let seen = StubURLProtocol.seen[0]
        XCTAssertEqual(seen.url.query, "_sid=OLD")
        let boundary = try XCTUnwrap(seen.contentType?.components(separatedBy: "boundary=").last)
        let body = String(decoding: seen.body, as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"api\"\r\n\r\nA\r\n"))
        XCTAssertTrue(body.contains("name=\"method\"\r\n\r\nupload\r\n"))
        XCTAssertTrue(body.contains("name=\"version\"\r\n\r\n2\r\n"))
        XCTAssertTrue(body.contains("name=\"path\"\r\n\r\nid:7/a \"b\".txt\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"a %22b%22.txt\""))
        // The server reads api, method and version before anything else, and the file last.
        let order = ["api", "method", "version", "path", "file"].map { body.range(of: "name=\"\($0)\"")!.lowerBound }
        XCTAssertEqual(order, order.sorted())
        XCTAssertTrue(body.contains("\r\n\r\nfile bytes\r\n--\(boundary)--\r\n"))
    }

    func testUploadSendsOnlyTheRequestedRangeAndTheExtraHeaders() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("0123456789".utf8).write(to: file)
        let session = session(MemoryStore(stored()), [dataOK])
        _ = try await session.upload(
            api: "A", method: "upload", version: 2, fields: ["path": "id:7/a.txt"], fileURL: file, fileName: "a.txt",
            range: 3..<7, headers: ["X-TYPE-NAME": "SLICEUPLOAD", "X-FILE-CHUNK-END": "false"])
        let seen = StubURLProtocol.seen[0]
        XCTAssertTrue(String(decoding: seen.body, as: UTF8.self).contains("\r\n\r\n3456\r\n--"))
        XCTAssertEqual(seen.headers["X-TYPE-NAME"], "SLICEUPLOAD")
        XCTAssertEqual(seen.headers["X-FILE-CHUNK-END"], "false")
    }

    func testUploadRejectedForItsSizeIsPayloadTooLarge() async throws {
        // A proxy in front of the server answers with its own page, not with JSON.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to: file)
        let session = session(MemoryStore(stored()), [.init(data: Data("<html>413</html>".utf8), contentType: "text/html", status: 413)])
        await assertThrows(.payloadTooLarge) {
            _ = try await session.upload(api: "A", method: "upload", version: 2, fields: [:], fileURL: file, fileName: "x", range: nil, headers: [:])
        }
    }

    func testSignOutClearsStore() async throws {
        let store = MemoryStore(stored())
        let session = session(store, [dataOK])
        await session.signOut()
        XCTAssertNil(try store.load())
        XCTAssertEqual(formFields(StubURLProtocol.seen[0].body)["method"], "logout")
    }
}
