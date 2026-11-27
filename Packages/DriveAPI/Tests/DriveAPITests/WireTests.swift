import XCTest
@testable import DriveAPI

/// Sends a real upload to a local server named by SDS_ECHO so the bytes on the wire can be inspected.
final class WireTests: XCTestCase {
    func testUploadOnTheWire() async throws {
        guard let text = ProcessInfo.processInfo.environment["SDS_ECHO"], let server = URL(string: text) else {
            throw XCTSkip("SDS_ECHO not set")
        }
        let store = MemoryStore(Account(server: server, username: "u", password: "p", deviceID: nil, sessionID: "SID", pinnedCertificateSHA256: nil))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("hello".utf8).write(to: file)
        _ = try await Session(store: store).upload(
            api: "SYNO.SynologyDrive.Files", method: "upload", version: 2,
            fields: ["path": "id:7/a.txt", "type": "file", "conflict_action": "stop"], fileURL: file, fileName: "a.txt", range: nil, headers: [:])
    }
}
