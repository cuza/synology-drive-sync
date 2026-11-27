import XCTest
@testable import DriveAPI

/// Runs only when SDS_SERVER names a real server, for example `SDS_SERVER=https://nas.example:5001`.
final class LiveTests: XCTestCase {
    func testSelfSignedCertificateIsReportedThenAcceptedWhenPinned() async throws {
        guard let text = ProcessInfo.processInfo.environment["SDS_SERVER"], let server = URL(string: text) else {
            throw XCTSkip("SDS_SERVER not set")
        }
        let session = Session(store: MemoryStore())
        var hash = Data()
        do {
            try await session.signIn(server: server, username: "nobody", password: "wrong", otp: nil, trusting: nil)
            XCTFail("expected an error")
        } catch DriveError.untrustedCertificate(let sha256) {
            hash = sha256
        } catch DriveError.badCredentials {
            throw XCTSkip("server certificate is trusted by the system")
        }
        XCTAssertEqual(hash.count, 32)
        // With the pin the TLS handshake passes and the server answers the bad login.
        do {
            try await session.signIn(server: server, username: "nobody", password: "wrong", otp: nil, trusting: hash)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .badCredentials)
        }
    }

    /// Every call the extension makes, against a real server, inside one scratch folder that ends
    /// in the Drive trash. Needs SDS_SERVER, SDS_USER and SDS_PASS, and SDS_OTP for an account
    /// with two-step sign-in.
    func testEveryCallAgainstARealServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let text = env["SDS_SERVER"], let server = URL(string: text), let user = env["SDS_USER"], let pass = env["SDS_PASS"] else {
            throw XCTSkip("SDS_SERVER, SDS_USER and SDS_PASS not set")
        }
        let session = Session(store: MemoryStore())
        try await session.signIn(server: server, username: user, password: pass, otp: env["SDS_OTP"], trusting: nil)
        // A small slice size makes a 3 MB file go up in pieces.
        let drive = DriveClient(caller: session, sliceSize: 1 << 20, minSliceSize: 1 << 18)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        func file(_ name: String, _ data: Data) throws -> URL {
            let url = temp.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }

        let tops = try await drive.topLevelFolders()
        let myDrive = try XCTUnwrap(tops.first)
        let scratch = try await drive.createFolder(name: "sds-e2e-\(UUID().uuidString.prefix(8))", parentID: myDrive.fileID)
        do {
            // Upload, read back, download.
            let small = Data("hello from the end-to-end test\n".utf8)
            let uploaded = try await drive.upload(fileURL: try file("a.txt", small), name: "a.txt", parentID: scratch.fileID, replacingID: nil)
            XCTAssertEqual(uploaded.size, Int64(small.count))
            let fetched = try await drive.item(id: uploaded.fileID)
            XCTAssertEqual(fetched.name, "a.txt")
            let listed = try await drive.children(of: scratch.fileID)
            XCTAssertEqual(listed.map(\.fileID), [uploaded.fileID])
            let down = temp.appendingPathComponent("down")
            try await drive.download(id: uploaded.fileID, expectedSize: uploaded.size, to: down)
            XCTAssertEqual(try Data(contentsOf: down), small)

            // A second upload of the same name is refused, a new version is accepted.
            do {
                _ = try await drive.upload(fileURL: try file("a.txt", small), name: "a.txt", parentID: scratch.fileID, replacingID: nil)
                XCTFail("expected a name conflict")
            } catch { XCTAssertEqual(error as? DriveError, .nameConflict) }
            let edited = Data("edited\n".utf8)
            let version = try await drive.upload(fileURL: try file("a2.txt", edited), name: "a.txt", parentID: scratch.fileID, replacingID: uploaded.fileID)
            XCTAssertEqual(version.fileID, uploaded.fileID)
            XCTAssertNotEqual(version.hash, uploaded.hash)

            // Rename, then move into a subfolder, which gives the file a new id.
            let renamed = try await drive.rename(id: uploaded.fileID, to: "b.txt")
            XCTAssertEqual(renamed.name, "b.txt")
            let sub = try await drive.createFolder(name: "sub", parentID: scratch.fileID)
            let moved = try await drive.move(id: uploaded.fileID, toParentID: sub.fileID)
            XCTAssertEqual(moved.parentID, sub.fileID)
            let movedDown = temp.appendingPathComponent("moved")
            try await drive.download(id: moved.fileID, expectedSize: Int64(edited.count), to: movedDown)
            XCTAssertEqual(try Data(contentsOf: movedDown), edited)

            // A file larger than one slice arrives whole.
            let big = Data((0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            let sliced = try await drive.upload(fileURL: try file("big.bin", big), name: "big.bin", parentID: scratch.fileID, replacingID: nil)
            XCTAssertEqual(sliced.size, Int64(big.count))
            let bigDown = temp.appendingPathComponent("bigdown")
            try await drive.download(id: sliced.fileID, expectedSize: sliced.size, to: bigDown)
            XCTAssertEqual(try Data(contentsOf: bigDown), big)

            // Delete goes to the trash, and the item stops resolving.
            try await drive.delete(id: sliced.fileID)
            do {
                _ = try await drive.item(id: sliced.fileID)
                XCTFail("expected not found")
            } catch { XCTAssertEqual(error as? DriveError, .notFound) }
        } catch {
            try? await drive.delete(id: scratch.fileID)
            throw error
        }
        try await drive.delete(id: scratch.fileID)
    }
}
