import XCTest
@testable import DriveAPI

final class TrashTests: XCTestCase {
    private let files = "SYNO.SynologyDrive.Files"

    private func item(id: String, removed: Bool) -> String {
        #"{"file_id":"\#(id)","parent_id":"7","name":"a.txt","type":"file","size":1,"hash":"h","sync_id":5,"max_id":5,"change_id":6,"modified_time":1,"created_time":1,"capabilities":{},"removed":\#(removed)}"#
    }

    private func ok(_ data: String) -> Data { Data(#"{"success":true,"data":\#(data)}"#.utf8) }

    func testTrashedItemsOfATopLevelFolder() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"items":[\#(self.item(id: "9", removed: true))],"total":1}"#) }
        let items = try await DriveClient(caller: stub).trashedItems(inTopLevel: "100")
        XCTAssertEqual(items.map(\.fileID), ["9"])
        XCTAssertTrue(items[0].isRemoved)
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.SynologyDrive.Trash", method: "list", version: 1, params: [
            "path": "\"id:100\"", "offset": "0", "limit": "1000", "sort_by": "\"recycled_time\"", "sort_direction": "\"desc\"",
            "filter": #"{"include_transient":true}"#,
        ])])
    }

    func testItemInTheTrashIsReturnedWhenAskedFor() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(self.item(id: "9", removed: true)) }
        let client = DriveClient(caller: stub)
        let trashed = try await client.item(id: "9", includingTrashed: true)
        XCTAssertTrue(trashed.isRemoved)
        do {
            _ = try await client.item(id: "9")
            XCTFail("a trashed item is not found by the plain lookup")
        } catch { XCTAssertEqual(error as? DriveError, .notFound) }
    }

    func testRestoreVersionKeepsTheItemInPlace() async throws {
        // With "version" as the conflict action the server restores in place: same id, and the
        // old content becomes the newest version. Other actions make a copy or replace the id.
        let stub = StubCaller()
        stub.reply = { call in
            switch (call.api, call.method) {
            case ("SYNO.SynologyDrive.Revisions", "restore"): return self.ok(#"{"async_task_id":"task-40"}"#)
            case ("SYNO.SynologyDrive.Tasks", "get"):
                return self.ok(#"{"progress":100,"status":"finished","result":{"errors":[],"targets":[{"file_id":"9"}]}}"#)
            default: return self.ok(self.item(id: "9", removed: false))
            }
        }
        let item = try await DriveClient(caller: stub, taskPollInterval: .zero).restoreVersion("2039", of: "9")
        XCTAssertEqual(item.fileID, "9")
        XCTAssertEqual(stub.calls[0], .init(api: "SYNO.SynologyDrive.Revisions", method: "restore", version: 1, params: [
            "files": #"[{"path":"id:9","version_id":"2039"}]"#, "action": "\"restore\"", "conflict_action": "\"version\"",
        ]))
    }

    func testShareLinkIsMadeWhenTheItemHasNone() async throws {
        let stub = StubCaller()
        stub.reply = { call in
            if call.method == "get" { return Data(#"{"success":false,"error":{"code":1036}}"#.utf8) }
            return self.ok(#"{"due_date":0,"role":"viewer","sharing_link":"abc","url":"https://nas.example/d/s/abc/def"}"#)
        }
        let link = try await DriveClient(caller: stub).shareLink(for: "9")
        XCTAssertEqual(link.absoluteString, "https://nas.example/d/s/abc/def")
        XCTAssertEqual(stub.calls.map(\.method), ["get", "create"])
        XCTAssertEqual(stub.calls[1], .init(api: "SYNO.SynologyDrive.AdvanceSharing", method: "create", version: 1, params: ["path": "\"id:9\""]))
    }

    func testExistingShareLinkIsReused() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"role":"viewer","sharing_link":"abc","url":"https://nas.example/d/s/abc/def"}"#) }
        let link = try await DriveClient(caller: stub).shareLink(for: "9")
        XCTAssertEqual(link.absoluteString, "https://nas.example/d/s/abc/def")
        XCTAssertEqual(stub.calls.map(\.method), ["get"])
    }

    private let sharing = "SYNO.SynologyDrive.AdvanceSharing"

    func testPublicLinkIsReadWithItsOptions() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"due_date":1796407553,"protect_password":"secret","role":"previewer","sharing_link":"abc","url":"https://nas.example/d/s/abc/def"}"#) }
        let link = try await DriveClient(caller: stub).publicLink(for: "9")
        XCTAssertEqual(link, PublicLink(linkID: "abc", url: URL(string: "https://nas.example/d/s/abc/def")!, role: .previewer,
                                        expires: Date(timeIntervalSince1970: 1_796_407_553), password: "secret"))
    }

    func testItemWithoutAPublicLink() async throws {
        let stub = StubCaller()
        stub.reply = { _ in Data(#"{"success":false,"error":{"code":1036}}"#.utf8) }
        let link = try await DriveClient(caller: stub).publicLink(for: "9")
        XCTAssertNil(link)
    }

    func testUpdatingAPublicLinkSendsEveryOption() async throws {
        // The server takes the whole set each time, addressed by both the item and the link.
        let stub = StubCaller()
        stub.reply = { _ in self.ok("{}") }
        var link = PublicLink(linkID: "abc", url: URL(string: "https://nas.example/d/s/abc/def")!, role: .viewer, expires: nil, password: "")
        link.role = .editor
        link.expires = Date(timeIntervalSince1970: 1_796_407_553)
        link.password = "pw"
        try await DriveClient(caller: stub).update(link, of: "9")
        XCTAssertEqual(stub.calls, [.init(api: sharing, method: "update", version: 1, params: [
            "path": "\"id:9\"", "sharing_link": "\"abc\"", "role": "\"editor\"", "due_date": "1796407553", "protect_password": "\"pw\"",
        ])])
    }

    func testRemovingAPublicLink() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok("{}") }
        try await DriveClient(caller: stub).removePublicLink("abc", of: "9")
        XCTAssertEqual(stub.calls, [.init(api: sharing, method: "delete", version: 1, params: ["path": "\"id:9\"", "sharing_link": "\"abc\""])])
    }

    func testNoExpiryIsSentAsZero() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok("{}") }
        try await DriveClient(caller: stub).update(PublicLink(linkID: "abc", url: URL(string: "https://x/y")!, role: .viewer, expires: nil, password: ""), of: "9")
        XCTAssertEqual(stub.calls[0].params["due_date"], "0")
        XCTAssertEqual(stub.calls[0].params["protect_password"], "\"\"")
    }

    func testItemsSharedWithOthers() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"items":[\#(self.item(id: "9", removed: false))],"total":1}"#) }
        let shared = try await DriveClient(caller: stub).sharedWithOthers()
        XCTAssertEqual(shared.map(\.fileID), ["9"])
        XCTAssertEqual(stub.calls, [.init(api: files, method: "shared_with_others", version: 2, params: ["offset": "0", "limit": "1000"])])
    }

    func testSharedItemIsMarked() throws {
        let shared = try JSONDecoder().decode(DriveItem.self, from: Data(item(id: "9", removed: false).replacingOccurrences(of: #""removed":false"#, with: #""removed":false,"adv_shared":true,"shared":false"#).utf8))
        XCTAssertTrue(shared.isShared)
        XCTAssertFalse(try JSONDecoder().decode(DriveItem.self, from: Data(item(id: "9", removed: false).utf8)).isShared)
    }

    func testRestoreReturnsTheItemUnderItsNewID() async throws {
        // The server restores to the original place and gives the item a new id, reported by the task.
        let stub = StubCaller()
        stub.reply = { call in
            switch (call.api, call.method) {
            case ("SYNO.SynologyDrive.Revisions", "restore"): return self.ok(#"{"async_task_id":"task-32"}"#)
            case ("SYNO.SynologyDrive.Tasks", "get"):
                return self.ok(#"{"progress":100,"status":"finished","result":{"action":"restore","errors":[],"targets":[{"file_id":"77","name":"a.txt","parent_id":"7"}]}}"#)
            default: return self.ok(self.item(id: "77", removed: false))
            }
        }
        let restored = try await DriveClient(caller: stub, taskPollInterval: .zero).restoreFromTrash(id: "9")
        XCTAssertEqual(restored.fileID, "77")
        XCTAssertEqual(stub.calls[0], .init(api: "SYNO.SynologyDrive.Revisions", method: "restore", version: 1, params: [
            "files": #"[{"path":"id:9"}]"#, "action": "\"restore\"", "conflict_action": "\"autorename\"",
        ]))
    }
}
