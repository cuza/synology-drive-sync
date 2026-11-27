import XCTest
@testable import DriveAPI

final class ServerAddressTests: XCTestCase {
    func testAddsHTTPS() throws {
        XCTAssertEqual(try parseServerAddress("nas.example:5001").absoluteString, "https://nas.example:5001")
        XCTAssertEqual(try parseServerAddress("192.0.2.7:5001").absoluteString, "https://192.0.2.7:5001")
    }

    func testKeepsHTTPSAndDropsTrailingSlashAndSpaces() throws {
        XCTAssertEqual(try parseServerAddress("  https://nas.example:5001/ \n").absoluteString, "https://nas.example:5001")
        XCTAssertEqual(try parseServerAddress("HTTPS://nas.example").absoluteString, "https://nas.example")
    }

    func testRejectsHTTP() {
        XCTAssertThrowsError(try parseServerAddress("http://nas.example:5000")) {
            XCTAssertEqual($0 as? ServerAddressError, .httpsRequired)
        }
    }

    func testRejectsEmptyAndMalformed() {
        for text in ["", "   ", "https://", "nas example"] {
            XCTAssertThrowsError(try parseServerAddress(text), text) {
                XCTAssertEqual($0 as? ServerAddressError, .invalid)
            }
        }
    }
}
