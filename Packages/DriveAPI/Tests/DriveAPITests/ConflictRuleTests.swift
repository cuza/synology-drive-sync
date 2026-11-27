import XCTest
@testable import DriveAPI

final class ConflictRuleTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_795_694_400)  // 2026-11-26 12:00 UTC
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func decide(_ name: String, base: String = "a", server: String = "b") -> UploadDecision {
        decideUpload(baseHash: base, serverHash: server, name: name, host: "Mac", date: date, calendar: utc)
    }

    func testSameHashOverwrites() {
        XCTAssertEqual(decide("report.pdf", base: "abc", server: "abc"), .overwrite)
    }

    func testBothEmptyHashesOverwrite() {
        XCTAssertEqual(decide("empty.txt", base: "", server: ""), .overwrite)
    }

    func testDifferentHashMakesCopy() {
        XCTAssertEqual(decide("report.pdf"), .conflictCopy(name: "report (conflicted copy 2026-11-26 Mac).pdf"))
    }

    func testNoExtension() {
        XCTAssertEqual(decide("notes"), .conflictCopy(name: "notes (conflicted copy 2026-11-26 Mac)"))
    }

    func testDotfile() {
        XCTAssertEqual(decide(".env"), .conflictCopy(name: ".env (conflicted copy 2026-11-26 Mac)"))
    }

    func testDoubleExtension() {
        XCTAssertEqual(decide("a.tar.gz"), .conflictCopy(name: "a.tar (conflicted copy 2026-11-26 Mac).gz"))
    }

    func testNameWithTimeForASecondCopyOnTheSameDay() {
        XCTAssertEqual(
            decideUpload(baseHash: "a", serverHash: "b", name: "report.pdf", host: "Mac", date: date, calendar: utc, withTime: true),
            .conflictCopy(name: "report (conflicted copy 2026-11-26 12.00.00 Mac).pdf"))
    }

    func testDateUsesTheGivenCalendar() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let lateUTC = Date(timeIntervalSince1970: 1_795_694_400 + 6 * 3600)  // 18:00 UTC is the 27th in Tokyo
        XCTAssertEqual(
            decideUpload(baseHash: "a", serverHash: "b", name: "x.txt", host: "Mac", date: lateUTC, calendar: tokyo),
            .conflictCopy(name: "x (conflicted copy 2026-11-27 Mac).txt"))
    }

    func testMatchesLocalFile() {
        var item = DriveItem.stub(id: "1", size: 18)
        item.modified = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(item.matchesLocalFile(size: 18, modified: Date(timeIntervalSince1970: 1_700_000_000)))
        // The server keeps whole seconds.
        XCTAssertTrue(item.matchesLocalFile(size: 18, modified: Date(timeIntervalSince1970: 1_700_000_000.7)))
        XCTAssertFalse(item.matchesLocalFile(size: 19, modified: Date(timeIntervalSince1970: 1_700_000_000)))
        XCTAssertFalse(item.matchesLocalFile(size: 18, modified: Date(timeIntervalSince1970: 1_700_000_001)))
        var folder = DriveItem.stub(id: "2", dir: true, size: 18)
        folder.modified = item.modified
        XCTAssertFalse(folder.matchesLocalFile(size: 18, modified: item.modified))
    }
}
