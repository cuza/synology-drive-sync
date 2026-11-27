import XCTest
@testable import DriveAPI

final class DiagnosticLogTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testLinesCarryTimeAndSource() throws {
        let log = DiagnosticLog(file: file, source: "app")
        log.write("status: Up to date", at: Date(timeIntervalSince1970: 1_795_694_400))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "2026-11-26T12:00:00Z app status: Up to date\n")
    }

    func testNewlinesInAMessageStayOnOneLine() throws {
        let log = DiagnosticLog(file: file, source: "app")
        log.write("a\nb")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count, 1)
    }

    func testOldLinesAreDroppedPastTheLimit() throws {
        let log = DiagnosticLog(file: file, source: "ext", maxBytes: 2_000)
        for index in 0..<200 { log.write("line \(index)") }
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertLessThanOrEqual(text.utf8.count, 2_000)
        XCTAssertTrue(text.hasSuffix("line 199\n"))
        XCTAssertFalse(text.contains("line 0\n"))
        XCTAssertTrue(text.split(separator: "\n").allSatisfy { $0.contains(" ext line ") }, "no line was cut in the middle")
    }
}
