import DriveAPI
import XCTest
@testable import DriveFileProvider

final class FinderTagsTests: XCTestCase {
    private let work = DriveLabel(id: "1", name: "Work", color: "#ff0000")
    private let home = DriveLabel(id: "2", name: "Home", color: "#0000ff")

    /// What the system hands the extension for one green tag, captured from a real modification:
    /// a keyed archive of `{"v": 1, "t": [[name, colour]]}`.
    private func systemArchive(_ tags: [[Any]]) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: ["v": 1, "t": tags] as NSDictionary, requiringSecureCoding: true)
    }

    func testReadsTheSystemsFormat() throws {
        let tags = FinderTags.tags(in: try systemArchive([["sds-tag", 2], ["Plain"]]))
        XCTAssertEqual(tags, [FinderTags.Tag(name: "sds-tag", colorIndex: 2), FinderTags.Tag(name: "Plain", colorIndex: 0)])
    }

    func testLabelsBecomeTagsAndBack() throws {
        let data = try XCTUnwrap(FinderTags.data(for: [work, home]))
        let tags = FinderTags.tags(in: data)
        XCTAssertEqual(tags.map(\.name), ["Work", "Home"])
        XCTAssertEqual(tags.map(\.colorIndex), [6, 4], "red and blue in Finder's numbering")
        XCTAssertEqual(data, try systemArchive([["Work", 6], ["Home", 4]]), "written the way the system writes it")
    }

    func testNoLabelsMeansNoTagData() {
        XCTAssertNil(FinderTags.data(for: []))
        XCTAssertTrue(FinderTags.tags(in: nil).isEmpty)
        XCTAssertTrue(FinderTags.tags(in: Data("junk".utf8)).isEmpty)
    }

    func testNearestColour() {
        XCTAssertEqual(FinderTags.colorIndex(forHex: "#fe1010"), 6)
        XCTAssertEqual(FinderTags.colorIndex(forHex: "#22cc55"), 2)
        XCTAssertEqual(FinderTags.colorIndex(forHex: "not a colour"), 0)
        XCTAssertEqual(FinderTags.hex(forColorIndex: 6), "#ff3b30")
        XCTAssertEqual(FinderTags.hex(forColorIndex: 0), "#8e8e93")
        XCTAssertEqual(FinderTags.hex(forColorIndex: 99), "#8e8e93")
    }

    func testChangesBetweenTagsAndLabels() {
        // The item has Work. Finder now says Home and New.
        let tags = [FinderTags.Tag(name: "home", colorIndex: 4), FinderTags.Tag(name: "New", colorIndex: 2)]
        let changes = FinderTags.changes(tags: tags, current: [work], known: [work, home])
        XCTAssertEqual(changes.add, [home], "an existing label matches whatever its letter case")
        XCTAssertEqual(changes.remove, [work])
        XCTAssertEqual(changes.create.map(\.name), ["New"])
        XCTAssertEqual(changes.create.map(\.colorIndex), [2])
    }

    func testNoChangesWhenTagsMatch() {
        let changes = FinderTags.changes(tags: [FinderTags.Tag(name: "Work", colorIndex: 6)], current: [work], known: [work, home])
        XCTAssertTrue(changes.add.isEmpty && changes.remove.isEmpty && changes.create.isEmpty)
    }
}
