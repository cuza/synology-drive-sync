import XCTest
@testable import DriveAPI

final class DriveItemTests: XCTestCase {
    private let allCapabilities = DriveCapabilities(
        canRead: true, canWrite: true, canRename: true, canDelete: true, canOrganize: true, canDownload: true)

    func testDecodesFile() throws {
        let item = try JSONDecoder().decode(DriveItem.self, from: Fixture.data("item_file"))
        XCTAssertEqual(item.fileID, "100000000000000001")
        XCTAssertEqual(item.parentID, "100000000000000002")
        XCTAssertEqual(item.name, "m.txt")
        XCTAssertFalse(item.isDirectory)
        XCTAssertEqual(item.size, 11)
        XCTAssertEqual(item.hash, "4a0500cb9e53548df3d7c1a96401b9e2")
        XCTAssertEqual(item.syncID, 1936)
        XCTAssertEqual(item.maxID, 1936)
        XCTAssertEqual(item.changeID, 1936)
        XCTAssertEqual(item.modified, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(item.created, Date(timeIntervalSince1970: 1_795_745_031))
        XCTAssertEqual(item.capabilities, allCapabilities)
    }

    func testDecodesDirectory() throws {
        let item = try JSONDecoder().decode(DriveItem.self, from: Fixture.data("item_dir"))
        XCTAssertEqual(item.fileID, "100000000000000002")
        XCTAssertEqual(item.parentID, "100000000000000003")
        XCTAssertEqual(item.name, "sub")
        XCTAssertTrue(item.isDirectory)
        XCTAssertEqual(item.size, 0)
        XCTAssertEqual(item.hash, "")
        XCTAssertEqual(item.syncID, 1924)
        XCTAssertEqual(item.maxID, 1936)
    }

    func testMissingCapabilityIsFalse() throws {
        let json = #"{"file_id":"1","parent_id":"0","name":"a","type":"file","size":1,"hash":"","sync_id":1,"max_id":1,"change_id":1,"modified_time":1,"created_time":1,"capabilities":{"can_read":true}}"#
        let item = try JSONDecoder().decode(DriveItem.self, from: Data(json.utf8))
        XCTAssertTrue(item.capabilities.canRead)
        XCTAssertFalse(item.capabilities.canWrite)
    }

    func testOfficeDocument() {
        func item(_ name: String) -> DriveItem { .stub(id: "1", name: name) }
        XCTAssertTrue(item("a.odoc").isOfficeDocument)
        XCTAssertTrue(item("B.OSHEET").isOfficeDocument)
        XCTAssertTrue(item("c.oslides").isOfficeDocument)
        XCTAssertFalse(item("d.docx").isOfficeDocument)
    }

    func testDecodesAwkwardNames() throws {
        for name in ["say \"hi\".txt", "a:b", "🙂.md", ".hidden"] {
            let object: [String: Any] = [
                "file_id": "1", "parent_id": "0", "name": name, "type": "file", "size": 1, "hash": "",
                "sync_id": 1, "max_id": 1, "change_id": 1, "modified_time": 1, "created_time": 1, "capabilities": [:],
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertEqual(try JSONDecoder().decode(DriveItem.self, from: data).name, name)
        }
    }
}
