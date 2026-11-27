import XCTest
@testable import DriveAPI

final class SnapshotStoreTests: XCTestCase {
    private func makeStore() -> FileSnapshotStore {
        FileSnapshotStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    func testNilBeforeSet() throws {
        XCTAssertNil(try makeStore().children(of: "1"))
        XCTAssertEqual(try makeStore().folderIDs(), [])
    }

    func testSetThenGet() throws {
        let store = makeStore()
        try store.setChildren(["a": 1, "b": 2], of: "1")
        try store.setChildren([:], of: "2")
        XCTAssertEqual(try store.children(of: "1"), ["a": 1, "b": 2])
        XCTAssertEqual(try store.children(of: "2"), [:])
        XCTAssertEqual(Set(try store.folderIDs()), ["1", "2"])
    }

    func testRemove() throws {
        let store = makeStore()
        try store.setChildren(["a": 1], of: "1")
        try store.setChildren(["b": 1], of: "2")
        try store.remove(folderIDs: ["1", "never-stored"])
        XCTAssertNil(try store.children(of: "1"))
        XCTAssertEqual(try store.folderIDs(), ["2"])
    }

    func testRemoveAll() throws {
        let store = makeStore()
        try store.setChildren(["a": 1], of: "1")
        try store.removeAll()
        XCTAssertEqual(try store.folderIDs(), [])
        try store.setChildren(["a": 1], of: "1")
        XCTAssertEqual(try store.folderIDs(), ["1"])
    }

    func testFolderIDThatIsNotAFileName() throws {
        let store = makeStore()
        try store.setChildren(["a": 1], of: "../x/y")
        XCTAssertEqual(try store.children(of: "../x/y"), ["a": 1])
        XCTAssertEqual(try store.folderIDs(), ["../x/y"])
    }

    func testStagedUpdateAppliesWhenItsAnchorIsReached() throws {
        let store = makeStore()
        try store.setChildren(["a": 1], of: "1")
        try store.setChildren(["x": 1], of: "2")
        try store.stage(SnapshotUpdate(set: ["1": ["a": 2, "b": 3]], remove: ["2"]), reaching: Data("B".utf8))
        // Nothing changes until the anchor comes back.
        XCTAssertEqual(try store.children(of: "1"), ["a": 1])
        XCTAssertEqual(Set(try store.folderIDs()), ["1", "2"])
        try store.resolveStage(reached: Data("B".utf8))
        XCTAssertEqual(try store.children(of: "1"), ["a": 2, "b": 3])
        XCTAssertEqual(try store.folderIDs(), ["1"])
        // Applying is one-time.
        try store.setChildren(["a": 9], of: "1")
        try store.resolveStage(reached: Data("B".utf8))
        XCTAssertEqual(try store.children(of: "1"), ["a": 9])
    }

    func testStagedUpdateIsDroppedWhenAnotherAnchorArrives() throws {
        let store = makeStore()
        try store.setChildren(["a": 1], of: "1")
        try store.stage(SnapshotUpdate(set: ["1": ["a": 2]], remove: []), reaching: Data("B".utf8))
        try store.resolveStage(reached: Data("A".utf8))
        XCTAssertEqual(try store.children(of: "1"), ["a": 1])
        try store.resolveStage(reached: Data("B".utf8))
        XCTAssertEqual(try store.children(of: "1"), ["a": 1])
    }
}
