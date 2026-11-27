import XCTest
@testable import DriveAPI

final class DriveClientWriteTests: XCTestCase {
    private let files = "SYNO.SynologyDrive.Files"
    private let tasks = "SYNO.SynologyDrive.Tasks"

    func testCreateFolder() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Fixture.reply("create_folder") }
        let item = try await DriveClient(caller: stub).createFolder(name: "sds-scratch", parentID: "7")
        XCTAssertEqual(item.name, "sds-scratch")
        XCTAssertTrue(item.isDirectory)
        XCTAssertEqual(stub.calls, [.init(api: files, method: "create", version: 2, params: [
            "path": "\"id:7/sds-scratch\"", "type": "\"folder\"", "conflict_action": "\"stop\"",
        ])])
    }

    func testUploadNewFileSendsBytesAndStopsOnConflict() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Fixture.reply("upload") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("hello one\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        let item = try await DriveClient(caller: stub).upload(fileURL: file, name: "u.txt", parentID: "7", replacingID: nil)
        XCTAssertEqual(item.fileID, "100000000000000009")
        XCTAssertEqual(stub.uploads.count, 1)
        XCTAssertEqual(stub.uploads[0].bytes, Data("hello one\n".utf8))
        XCTAssertEqual(stub.uploads[0].fileName, "u.txt")
        XCTAssertEqual(stub.uploads[0].call, .init(api: files, method: "upload", version: 2, params: [
            "path": "id:7/u.txt", "type": "file", "conflict_action": "stop", "modified_time": "1700000000",
        ]))
    }

    func testUploadNewVersionTargetsTheItem() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Fixture.reply("upload") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to: file)
        _ = try await DriveClient(caller: stub).upload(fileURL: file, name: "u.txt", parentID: "7", replacingID: "55")
        XCTAssertEqual(stub.uploads[0].call.params["path"], "id:55")
        XCTAssertEqual(stub.uploads[0].call.params["conflict_action"], "version")
    }

    func testRename() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Fixture.reply("rename") }
        let item = try await DriveClient(caller: stub).rename(id: "5", to: "renamed.txt")
        XCTAssertEqual(item.name, "renamed.txt")
        XCTAssertEqual(stub.calls, [.init(api: files, method: "update", version: 2, params: [
            "path": "\"id:5\"", "name": "\"renamed.txt\"",
        ])])
    }

    func testMovePollsTaskAndReturnsItemUnderNewID() async throws {
        let stub = StubCaller()
        var polls = 0
        stub.reply = { call in
            switch (call.api, call.method) {
            case (self.files, "move"): return Fixture.reply("move_started")
            case (self.tasks, "get"):
                polls += 1
                return polls == 1
                    ? Data(#"{"success":true,"data":{"progress":10,"status":"running","task_id":"task-1"}}"#.utf8)
                    : Fixture.reply("move_task_finished")
            default: return Fixture.reply("item_file")
            }
        }
        let item = try await DriveClient(caller: stub, taskPollInterval: .zero).move(id: "5", toParentID: "8")
        XCTAssertEqual(item.name, "m.txt")
        XCTAssertEqual(stub.calls[0], .init(api: files, method: "move", version: 2, params: [
            "files": "[\"id:5\"]", "to_parent_folder": "\"id:8\"", "conflict_action": "\"stop\"",
        ]))
        XCTAssertEqual(stub.calls[1], .init(api: tasks, method: "get", version: 1, params: ["task_id": "\"task-1\""]))
        XCTAssertEqual(polls, 2)
        // The finished task names the new id, which is then fetched.
        XCTAssertEqual(stub.calls.last, .init(api: files, method: "get", version: 3, params: ["path": "\"id:100000000000000005\""]))
    }

    func testMoveReportsTaskErrors() async {
        let stub = StubCaller()
        stub.reply = { call in
            call.method == "move"
                ? Fixture.reply("move_started")
                : Data(#"{"success":true,"data":{"progress":100,"status":"finished","result":{"errors":[{"code":1022}],"targets":[]}}}"#.utf8)
        }
        do {
            _ = try await DriveClient(caller: stub, taskPollInterval: .zero).move(id: "5", toParentID: "8")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .nameConflict)
        }
    }

    func testDeleteIsNotPermanent() async throws {
        let stub = StubCaller()
        stub.reply = { call in Fixture.reply(call.method == "delete" ? "delete_started" : "delete_task_finished") }
        try await DriveClient(caller: stub, taskPollInterval: .zero).delete(id: "5")
        XCTAssertEqual(stub.calls[0], .init(api: files, method: "delete", version: 2, params: [
            "files": "[\"id:5\"]", "permanent": "false", "revisions": "\"\"",
        ]))
        XCTAssertEqual(stub.calls[1].api, tasks)
    }

    // MARK: Slice uploads

    /// Behaves like the server's slice upload: appends each piece to a temporary file and reports
    /// how much it holds. Rejects any piece larger than `limit`, like a proxy with a body size cap.
    private final class SliceServer {
        var received = Data()
        var limit = Int.max
        var accepted: [Int] = []
        var rejected = 0

        func reply(_ bytes: Data, _ headers: [String: String]) throws -> Data {
            guard bytes.count <= limit else {
                rejected += 1
                throw DriveError.payloadTooLarge
            }
            guard let end = headers["X-FILE-CHUNK-END"] else {
                received = bytes
                accepted.append(bytes.count)
                return Fixture.reply("upload")
            }
            received.append(bytes)
            accepted.append(bytes.count)
            if end == "true" { return Fixture.reply("upload") }
            return Data(#"{"success":true,"data":{"tmp_newly_created":false,"uploaded_size":\#(received.count)}}"#.utf8)
        }
    }

    private func makeFile(_ count: Int) throws -> (URL, Data) {
        let bytes = Data((0..<count).map { UInt8($0 % 251) })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        return (file, bytes)
    }

    func testSmallFileUploadsInOneRequestWithoutSliceHeaders() async throws {
        let stub = StubCaller(), server = SliceServer()
        stub.uploadReply = server.reply
        let (file, bytes) = try makeFile(10)
        _ = try await DriveClient(caller: stub, sliceSize: 10).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(server.received, bytes)
        XCTAssertEqual(stub.uploadHeaders, [[:]])
    }

    func testLargeFileUploadsInSlices() async throws {
        let stub = StubCaller(), server = SliceServer()
        stub.uploadReply = server.reply
        let (file, bytes) = try makeFile(25)
        let item = try await DriveClient(caller: stub, sliceSize: 10).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(item.fileID, "100000000000000009")
        XCTAssertEqual(server.received, bytes)
        // An empty piece first asks what the server already holds, then the file follows in order.
        XCTAssertEqual(server.accepted, [0, 10, 10, 5])
        XCTAssertEqual(stub.uploadHeaders.map { $0["X-FILE-CHUNK-END"] }, ["false", "false", "false", "true"])
        XCTAssertEqual(Set(stub.uploadHeaders.map { $0["X-TYPE-NAME"] }), ["SLICEUPLOAD"])
        let names = Set(stub.uploadHeaders.compactMap { $0["X-TMP-FILE"] })
        XCTAssertEqual(names.count, 1)
        XCTAssertNotNil(names.first?.range(of: "^[0-9a-f]{32}$", options: .regularExpression))
        // Every piece carries the same destination.
        XCTAssertEqual(Set(stub.uploads.map { $0.call.params["path"] }), ["id:7/a.bin"])
    }

    func testSliceUploadResumesFromWhatTheServerHolds() async throws {
        let stub = StubCaller(), server = SliceServer()
        stub.uploadReply = server.reply
        let (file, bytes) = try makeFile(25)
        // An earlier attempt got the first 10 bytes across before it was cut off.
        server.received = bytes.prefix(10)
        _ = try await DriveClient(caller: stub, sliceSize: 10).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(server.received, bytes)
        XCTAssertEqual(server.accepted, [0, 10, 5])
    }

    func testSameFileUsesTheSameTemporaryNameSoARetryCanResume() async throws {
        let (file, _) = try makeFile(25)
        var names: [String] = []
        for _ in 0..<2 {
            let stub = StubCaller(), server = SliceServer()
            stub.uploadReply = server.reply
            _ = try await DriveClient(caller: stub, sliceSize: 10).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
            names.append(stub.uploadHeaders[0]["X-TMP-FILE"]!)
        }
        XCTAssertEqual(names[0], names[1])
    }

    func testLeftoverLargerThanTheFileStartsOver() async throws {
        let stub = StubCaller(), server = SliceServer()
        stub.uploadReply = { bytes, headers in
            // Only the first temporary name has stale data.
            if server.accepted.isEmpty, bytes.isEmpty {
                server.accepted.append(0)
                return Data(#"{"success":true,"data":{"tmp_newly_created":false,"uploaded_size":999}}"#.utf8)
            }
            return try server.reply(bytes, headers)
        }
        let (file, bytes) = try makeFile(25)
        _ = try await DriveClient(caller: stub, sliceSize: 10).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(server.received, bytes)
        XCTAssertEqual(Set(stub.uploadHeaders.compactMap { $0["X-TMP-FILE"] }).count, 2)
    }

    func testPieceRejectedAsTooLargeIsHalvedAndRetried() async throws {
        let stub = StubCaller(), server = SliceServer()
        server.limit = 4
        stub.uploadReply = server.reply
        let (file, bytes) = try makeFile(25)
        _ = try await DriveClient(caller: stub, sliceSize: 10, minSliceSize: 1).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(server.received, bytes)
        XCTAssertEqual(server.rejected, 2)  // 10, then 5, then 2 fits
        XCTAssertTrue(server.accepted.allSatisfy { $0 <= 4 })
    }

    func testSmallFileRejectedAsTooLargeFallsBackToSlices() async throws {
        let stub = StubCaller(), server = SliceServer()
        server.limit = 4
        stub.uploadReply = server.reply
        let (file, bytes) = try makeFile(8)
        _ = try await DriveClient(caller: stub, sliceSize: 10, minSliceSize: 1).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
        XCTAssertEqual(server.received, bytes)
    }

    func testGivesUpWhenEvenTheSmallestPieceIsTooLarge() async throws {
        let stub = StubCaller(), server = SliceServer()
        server.limit = 0
        stub.uploadReply = server.reply
        let (file, _) = try makeFile(25)
        do {
            _ = try await DriveClient(caller: stub, sliceSize: 8, minSliceSize: 2).upload(fileURL: file, name: "a.bin", parentID: "7", replacingID: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .payloadTooLarge)
        }
    }
}
