import XCTest
@testable import DriveAPI

final class PreferencesTests: XCTestCase {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!
    private var prefs: Preferences { Preferences(defaults: defaults) }

    func testDefaults() {
        XCTAssertEqual(prefs.checkInterval, 30)
        XCTAssertTrue(prefs.evictChangedFiles)
        XCTAssertTrue(prefs.notificationsEnabled)
        XCTAssertEqual(prefs.hiddenFolderIDs, [])
        XCTAssertEqual(prefs.keptItemIDs, [])
    }

    func testValuesRoundTrip() {
        prefs.checkInterval = 300
        prefs.evictChangedFiles = false
        prefs.hiddenFolderIDs = ["2"]
        prefs.keptItemIDs = ["9"]
        XCTAssertEqual(prefs.checkInterval, 300)
        XCTAssertFalse(prefs.evictChangedFiles)
        XCTAssertEqual(prefs.hiddenFolderIDs, ["2"])
        XCTAssertEqual(prefs.keptItemIDs, ["9"])
    }

    func testResetRestoresDefaults() {
        prefs.checkInterval = 300
        prefs.evictChangedFiles = false
        prefs.notificationsEnabled = false
        prefs.hiddenFolderIDs = ["2"]
        prefs.keptItemIDs = ["9"]
        prefs.reset()
        testDefaults()
    }

    func testIntervalOutsideAllowedFallsBackTo30() {
        for stored in [0.0, 7.0, -1.0] {
            defaults.set(stored, forKey: "checkInterval")
            XCTAssertEqual(prefs.checkInterval, 30, "\(stored)")
        }
    }

    func testVisibleFiltersHidden() {
        prefs.hiddenFolderIDs = ["2"]
        let all = [DriveItem.stub(id: "1", dir: true), .stub(id: "2", dir: true)]
        XCTAssertEqual(prefs.visible(all).map(\.fileID), ["1"])
    }

    func testVisibleKeepsFirstWhenAllHidden() {
        prefs.hiddenFolderIDs = ["1", "2"]
        let all = [DriveItem.stub(id: "1", dir: true), .stub(id: "2", dir: true)]
        XCTAssertEqual(prefs.visible(all).map(\.fileID), ["1"])
        XCTAssertEqual(prefs.visible([]).map(\.fileID), [])
    }

    func testFileUnderAKeptFolderIsNotEvicted() {
        let file = DriveItem.stub(id: "1", parent: "10")
        prefs.keptItemIDs = ["20"]
        XCTAssertFalse(prefs.shouldEvict(file, ancestorIDs: ["10", "20", "30"]))
        XCTAssertTrue(prefs.shouldEvict(file, ancestorIDs: ["10", "30"]))
    }

    func testItemsEmptiedFromTheMacsTrashStayHidden() {
        // Emptying the Trash on the Mac must not delete anything on the NAS, and the items must not come back.
        var a = DriveItem.stub(id: "1"), b = DriveItem.stub(id: "2")
        a.isRemoved = true
        b.isRemoved = true
        prefs.dismissedTrashIDs = ["1", "99"]
        XCTAssertEqual(prefs.trashToShow([a, b]).map(\.fileID), ["2"])
        XCTAssertEqual(prefs.dismissedTrashIDs, ["1"], "an id the NAS trash no longer holds is forgotten")
    }

    func testShouldEvict() {
        let file = DriveItem.stub(id: "1"), folder = DriveItem.stub(id: "2", dir: true)
        XCTAssertTrue(prefs.shouldEvict(file))
        XCTAssertFalse(prefs.shouldEvict(folder))
        prefs.keptItemIDs = ["1"]
        XCTAssertFalse(prefs.shouldEvict(file), "a kept item is never evicted")
        prefs.keptItemIDs = []
        prefs.evictChangedFiles = false
        XCTAssertFalse(prefs.shouldEvict(file))
    }
}
