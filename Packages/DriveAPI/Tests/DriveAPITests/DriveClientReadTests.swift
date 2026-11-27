import XCTest
@testable import DriveAPI

final class DriveClientReadTests: XCTestCase {
    private let files = "SYNO.SynologyDrive.Files"

    func testItemRequestsByID() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Fixture.reply("item_file") }
        let item = try await DriveClient(caller: stub).item(id: "42")
        XCTAssertEqual(item.name, "m.txt")
        XCTAssertEqual(stub.calls, [.init(api: files, method: "get", version: 3, params: ["path": "\"id:42\""])])
    }

    func testItemInTrashIsNotFound() async {
        // The server still answers a get by id for a trashed item, marked removed.
        let stub = StubCaller()
        var trashed = itemJSON(id: "42")
        trashed["removed"] = true
        stub.reply = { _ in try! JSONSerialization.data(withJSONObject: ["success": true, "data": trashed]) }
        do {
            _ = try await DriveClient(caller: stub).item(id: "42")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .notFound)
        }
    }

    func testChildrenPagesUntilTotal() async throws {
        let stub = StubCaller()
        stub.reply = { call in
            let offset = Int(call.params["offset"]!)!
            let count = min(1000, 2500 - offset)
            return listReply((0..<count).map { itemJSON(id: "\(offset + $0)") }, total: 2500)
        }
        let children = try await DriveClient(caller: stub).children(of: "7")
        XCTAssertEqual(children.count, 2500)
        XCTAssertEqual(Set(children.map(\.fileID)).count, 2500)
        XCTAssertEqual(stub.calls.map { $0.params["offset"] }, ["0", "1000", "2000"])
        XCTAssertEqual(stub.calls[0].params, ["path": "\"id:7\"", "offset": "0", "limit": "1000", "filter": "{}"])
        XCTAssertEqual(stub.calls[0].method, "list")
        XCTAssertEqual(stub.calls[0].version, 2)
    }

    func testChildrenStopsOnEmptyPage() async throws {
        let stub = StubCaller()
        stub.reply = { _ in listReply([], total: 10) }
        let children = try await DriveClient(caller: stub).children(of: "7")
        XCTAssertEqual(children, [])
        XCTAssertEqual(stub.calls.count, 1)
    }

    func testTopLevelFoldersPutsMyDriveFirst() async throws {
        let stub = StubCaller()
        stub.reply = { call in
            if call.api == "SYNO.SynologyDrive.TeamFolders" { return Fixture.reply("team_folders") }
            return Fixture.reply(call.params["path"] == "\"/mydrive\"" ? "item_dir" : "create_folder")
        }
        let tops = try await DriveClient(caller: stub).topLevelFolders()
        XCTAssertEqual(tops.map(\.name), ["My Drive", "Team Folder"])
        XCTAssertEqual(tops[0].fileID, "100000000000000002")
        // The team folder's counters come from a get by its id, its name from the team folder list.
        XCTAssertEqual(tops[1].syncID, 1922)
        XCTAssertTrue(stub.calls.contains { $0.method == "get" && $0.params["path"] == "\"id:100000000000000006\"" })
    }

    func testDownloadMovesFile() async throws {
        let stub = StubCaller()
        stub.downloadBytes = Data("hello".utf8)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try await DriveClient(caller: stub).download(id: "5", expectedSize: 5, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("hello".utf8))
        XCTAssertEqual(stub.calls, [.init(api: files, method: "download", version: 2,
                                          params: ["files": "[\"id:5\"]", "force_download": "true"])])
    }

    func testDownloadRejectsShortFile() async {
        let stub = StubCaller()
        stub.downloadBytes = Data(count: 10)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await DriveClient(caller: stub).download(id: "5", expectedSize: 43, to: destination)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .unreachable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDownloadFailureLeavesNoFile() async {
        let stub = StubCaller()
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await DriveClient(caller: stub).download(id: "5", expectedSize: 43, to: destination)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .unreachable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
