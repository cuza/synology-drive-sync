import XCTest
@testable import DriveAPI

final class EventLogTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
    private var log: EventLog { EventLog(file: file) }

    override func tearDown() {
        for suffix in ["", ".lock", ".tmp"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
    }

    private func failed(_ operation: String = "upload", _ kind: String = "unreachable") -> SyncEvent {
        SyncEvent(kind: .operationFailed, operation: operation, errorKind: kind)
    }

    func testMissingFileReadsEmpty() {
        XCTAssertEqual(log.read(), [])
    }

    func testAppendAndRead() throws {
        let first = failed(), second = SyncEvent(kind: .conflictedCopy, name: "a (conflicted copy).txt")
        try log.append(first)
        try log.append(second)
        XCTAssertEqual(log.read(), [first, second])
    }

    func testKeepsLast50() throws {
        let events = (0..<60).map { _ in failed() }
        for event in events { try log.append(event) }
        XCTAssertEqual(log.read(), Array(events.suffix(50)))
    }

    func testSkipsDamagedLine() throws {
        let first = failed(), second = failed("download")
        try log.append(first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n".utf8))
        try handle.close()
        try log.append(second)
        XCTAssertEqual(log.read(), [first, second])
    }

    func testConcurrentAppendsStayWholeLines() async throws {
        let log = EventLog(file: file, limit: 500)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<25 { try? log.append(SyncEvent(kind: .operationFailed, operation: "upload", errorKind: "other")) }
                }
            }
        }
        XCTAssertEqual(log.read().count, 200)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 200, "no line was torn or lost")
    }

    /// An append that fails part way must leave the old log in place, so the new contents go to a
    /// new file that replaces the old one. A handle on the old file keeps reading the old contents.
    func testAppendReplacesTheFileInsteadOfRewritingIt() throws {
        let first = failed()
        try log.append(first)
        let old = try FileHandle(forReadingFrom: file)
        defer { try? old.close() }
        try log.append(failed("download"))
        let lines = (try old.readToEnd() ?? Data()).split(separator: 0x0A)
        XCTAssertEqual(try lines.map { try JSONDecoder().decode(SyncEvent.self, from: Data($0)) }, [first])
        XCTAssertEqual(log.read().count, 2)
    }

    func testClear() throws {
        try log.append(failed())
        try log.clear()
        XCTAssertEqual(log.read(), [])
    }

    func testSentencesNameTheFileAndTheReason() {
        func failed(_ operation: String, _ kind: String, _ name: String? = nil) -> SyncEvent {
            SyncEvent(kind: .operationFailed, operation: operation, errorKind: kind, name: name)
        }
        XCTAssertEqual(failed("upload", "unreachable", "report.pdf").sentence, "Couldn't upload report.pdf: the NAS could not be reached.")
        XCTAssertEqual(failed("download", "notFound", "a.txt").sentence, "Couldn't download a.txt: it is no longer on the NAS.")
        XCTAssertEqual(failed("delete", "permissionDenied", "b").sentence, "Couldn't delete b: the NAS refused permission.")
        XCTAssertEqual(failed("change", "other", "c.txt").sentence, "Couldn't change c.txt.")
        XCTAssertEqual(failed("download", "quotaExceeded").sentence, "Couldn't download a file: the NAS is out of space.")
        XCTAssertEqual(SyncEvent(kind: .conflictedCopy, name: "a.txt").sentence, "A conflicted copy was saved as a.txt.")
    }

    func testRepeatedProblemsAreShownOnce() {
        let now = Date()
        let events = [
            SyncEvent(date: now.addingTimeInterval(-300), kind: .operationFailed, operation: "download", errorKind: "notFound", name: "a.txt"),
            SyncEvent(date: now.addingTimeInterval(-200), kind: .operationFailed, operation: "upload", errorKind: "unreachable", name: "b.txt"),
            SyncEvent(date: now.addingTimeInterval(-100), kind: .operationFailed, operation: "download", errorKind: "notFound", name: "a.txt"),
            SyncEvent(date: now.addingTimeInterval(-2 * 86_400), kind: .operationFailed, operation: "upload", errorKind: "other", name: "old.txt"),
        ]
        let shown = SyncEvent.problemsToShow(events, now: now, limit: 5)
        XCTAssertEqual(shown.map(\.event.name), ["a.txt", "b.txt"], "newest first, the day-old one left out")
        XCTAssertEqual(shown.map(\.count), [2, 1])
        XCTAssertEqual(shown[0].event.date, now.addingTimeInterval(-100), "a repeated problem shows its latest time")
    }
}
