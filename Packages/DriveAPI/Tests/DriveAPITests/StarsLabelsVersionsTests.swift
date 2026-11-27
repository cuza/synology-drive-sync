import XCTest
@testable import DriveAPI

final class StarsLabelsVersionsTests: XCTestCase {
    private let files = "SYNO.SynologyDrive.Files"

    private func item(_ extra: String) -> Data {
        Data(#"{"file_id":"9","parent_id":"7","name":"a.txt","type":"file","size":1,"hash":"h","sync_id":5,"max_id":5,"change_id":6,"modified_time":1,"created_time":1,"capabilities":{}\#(extra)}"#.utf8)
    }

    private func ok(_ data: String) -> Data { Data(#"{"success":true,"data":\#(data)}"#.utf8) }

    func testItemDecodesStarAndLabels() throws {
        let decoded = try JSONDecoder().decode(DriveItem.self, from: item(
            ##","starred":true,"labels":[{"label_id":"1","name":"Work","color":"#ff0000","type":"personal_label"}]"##))
        XCTAssertTrue(decoded.isStarred)
        XCTAssertEqual(decoded.labels, [DriveLabel(id: "1", name: "Work", color: "#ff0000")])
    }

    func testItemWithoutStarOrLabels() throws {
        let decoded = try JSONDecoder().decode(DriveItem.self, from: item(""))
        XCTAssertFalse(decoded.isStarred)
        XCTAssertEqual(decoded.labels, [])
    }

    func testOfficeDocumentOpensInTheBrowser() throws {
        var doc = try JSONDecoder().decode(DriveItem.self, from: item(#","permanent_link":"AbC123""#))
        doc.name = "Budget.osheet"
        XCTAssertEqual(doc.permanentLink, "AbC123")
        XCTAssertEqual(doc.browserURL(server: URL(string: "https://nas.example:5001")!)?.absoluteString, "https://nas.example:5001/oo/r/AbC123")
        doc.name = "notes.txt"
        XCTAssertNil(doc.browserURL(server: URL(string: "https://nas.example:5001")!), "only Office documents have an editor page")
        doc.name = "Budget.osheet"
        doc.permanentLink = ""
        XCTAssertNil(doc.browserURL(server: URL(string: "https://nas.example:5001")!))
    }

    func testRecentAndSearch() async throws {
        let stub = StubCaller()
        let one = String(decoding: item(""), as: UTF8.self)
        stub.reply = { _ in self.ok(#"{"items":[\#(one)],"total":1}"#) }
        let client = DriveClient(caller: stub)
        let recent = try await client.recentItems(limit: 10)
        let found = try await client.search("tax 2026")
        XCTAssertEqual(recent.map(\.fileID), ["9"])
        XCTAssertEqual(found.map(\.fileID), ["9"])
        XCTAssertEqual(stub.calls[0], .init(api: files, method: "recent", version: 2, params: ["offset": "0", "limit": "10"]))
        XCTAssertEqual(stub.calls[1], .init(api: files, method: "search", version: 2, params: [
            "keyword": "\"tax 2026\"", "location": "\"mydrive\"", "offset": "0", "limit": "50",
        ]))
    }

    func testStorageUse() async throws {
        let stub = StubCaller()
        // Sizes have been seen as numbers. A string is accepted too.
        stub.reply = { _ in self.ok(#"{"database_size":1048576,"office_size":"2048","repo_size":5368709120,"update_time":1}"#) }
        let use = try await DriveClient(caller: stub).storageUse()
        XCTAssertEqual(use.files, 5_368_709_120)
        XCTAssertEqual(use.database, 1_048_576)
        XCTAssertEqual(use.office, 2048)
        XCTAssertEqual(use.total, 5_368_709_120 + 1_048_576 + 2048)
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.SynologyDrive.DBUsage", method: "get", version: 1, params: [:])])
    }

    func testVolumeSpaceComesFromTheHomeShare() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"shares":[{"name":"media","additional":{"volume_status":{"freespace":1,"totalspace":2,"readonly":false}}},{"name":"homes","additional":{"volume_status":{"freespace":5010000000000,"totalspace":5729000000000,"readonly":false}}}]}"#) }
        let space = try await DriveClient(caller: stub).volumeSpace()
        XCTAssertEqual(space, VolumeSpace(free: 5_010_000_000_000, total: 5_729_000_000_000))
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.FileStation.List", method: "list_share", version: 2, params: ["additional": #"["volume_status"]"#])])
    }

    func testVolumeSpaceFallsBackToTheFirstShare() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"shares":[{"name":"media","additional":{"volume_status":{"freespace":10,"totalspace":20}}}]}"#) }
        let space = try await DriveClient(caller: stub).volumeSpace()
        XCTAssertEqual(space, VolumeSpace(free: 10, total: 20))
    }

    func testStorageSplitsTheVolume() {
        let parts = VolumeSpace(free: 60, total: 100).parts(driveUses: 10)
        XCTAssertEqual(parts.drive, 10)
        XCTAssertEqual(parts.other, 30)
        XCTAssertEqual(parts.free, 60)
        // Numbers that do not add up must not produce a negative slice.
        XCTAssertEqual(VolumeSpace(free: 60, total: 100).parts(driveUses: 500).other, 0)
    }

    func testSetStarred() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok("{}") }
        try await DriveClient(caller: stub).setStarred(false, ids: ["9", "10"])
        XCTAssertEqual(stub.calls, [.init(api: files, method: "star", version: 2, params: [
            "files": #"["id:9","id:10"]"#, "starred": "false",
        ])])
    }

    func testAddAndRemoveLabel() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok("{}") }
        let client = DriveClient(caller: stub)
        try await client.setLabel("3", on: ["9"], present: true)
        try await client.setLabel("3", on: ["9"], present: false)
        XCTAssertEqual(stub.calls.map { $0.params["labels"] }, [
            #"[{"action":"add","label_id":"3"}]"#, #"[{"action":"delete","label_id":"3"}]"#,
        ])
        XCTAssertEqual(stub.calls[0].method, "label")
        XCTAssertEqual(stub.calls[0].params["files"], #"["id:9"]"#)
    }

    func testLabels() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(##"{"items":[{"label_id":"1","name":"Work","color":"#ff0000","position":0,"type":"personal_label","update_time":0}],"total":1}"##) }
        let labels = try await DriveClient(caller: stub).labels()
        XCTAssertEqual(labels, [DriveLabel(id: "1", name: "Work", color: "#ff0000")])
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.SynologyDrive.Labels", method: "list", version: 1, params: [:])])
    }

    func testStarredAndLabelledListings() async throws {
        let stub = StubCaller()
        let one = String(decoding: item(#","starred":true"#), as: UTF8.self)
        stub.reply = { _ in self.ok(#"{"items":[\#(one)],"total":1}"#) }
        let client = DriveClient(caller: stub)
        let starred = try await client.starredItems()
        let labelled = try await client.items(labelled: "3")
        XCTAssertEqual(starred.map(\.fileID), ["9"])
        XCTAssertEqual(labelled.map(\.fileID), ["9"])
        XCTAssertEqual(stub.calls.map(\.method), ["list_starred", "list_labelled"])
        XCTAssertEqual(stub.calls[1].params["label_id"], "\"3\"")
    }

    func testCreateLabel() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(##"{"color":"#34c759","label_id":"4","name":"New","position":0,"type":"personal_label"}"##) }
        let label = try await DriveClient(caller: stub).createLabel(name: "New", color: "#34c759")
        XCTAssertEqual(label, DriveLabel(id: "4", name: "New", color: "#34c759"))
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.SynologyDrive.Labels", method: "create", version: 1, params: [
            "name": "\"New\"", "color": "\"#34c759\"",
        ])])
    }

    func testMarksFromListings() {
        var a = DriveItem.stub(id: "1"), b = DriveItem.stub(id: "2")
        a.isStarred = true
        b.labels = [DriveLabel(id: "7", name: "Work", color: "#ff0000")]
        let marks = ItemMarks(starred: [a], labelled: ["7": [a, b]])
        XCTAssertEqual(marks.byItem["1"], .init(starred: true, labelIDs: ["7"]))
        XCTAssertEqual(marks.byItem["2"], .init(starred: false, labelIDs: ["7"]))
    }

    func testChangedMarks() {
        let old = ItemMarks(byItem: ["1": .init(starred: true, labelIDs: []), "2": .init(starred: false, labelIDs: ["7"]), "3": .init(starred: true, labelIDs: [])])
        let new = ItemMarks(byItem: ["1": .init(starred: true, labelIDs: []), "2": .init(starred: false, labelIDs: ["8"]), "4": .init(starred: true, labelIDs: [])])
        XCTAssertEqual(new.changed(since: old), ["2", "3", "4"], "a changed label, a star taken off, a new star")
        XCTAssertEqual(new.changed(since: new), [])
    }

    func testMarksRoundTripThroughAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(ItemMarks.load(from: file))
        let marks = ItemMarks(byItem: ["1": .init(starred: true, labelIDs: ["7"])])
        try marks.save(to: file)
        XCTAssertEqual(ItemMarks.load(from: file), marks)
    }

    func testVersions() async throws {
        let stub = StubCaller()
        stub.reply = { _ in self.ok(#"{"items":[{"version_id":"2040","size":8,"hash":"c7","modified_time":1795784748,"created_time":1795784748,"editor_display_name":"me"},{"version_id":"2039","size":4,"modified_time":1795784700}],"total":2}"#) }
        let versions = try await DriveClient(caller: stub).versions(of: "9")
        XCTAssertEqual(versions.map(\.id), ["2040", "2039"])
        XCTAssertEqual(versions[0].size, 8)
        XCTAssertEqual(versions[0].editor, "me")
        XCTAssertEqual(versions[1].editor, "")
        XCTAssertEqual(versions[0].modified, Date(timeIntervalSince1970: 1_795_784_748))
        XCTAssertEqual(stub.calls, [.init(api: "SYNO.SynologyDrive.Revisions", method: "list", version: 1, params: ["path": "\"id:9\""])])
    }
}
