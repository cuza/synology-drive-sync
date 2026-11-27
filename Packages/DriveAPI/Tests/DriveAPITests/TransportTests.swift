import XCTest
@testable import DriveAPI

final class TransportTests: XCTestCase {
    func testFormBodyEncodesAndSorts() {
        let body = Transport.formBody(
            api: "A", method: "m", version: 2,
            params: ["path": Transport.quote("/a b"), "limit": "5", "filter": "{}"], sid: "S")
        XCTAssertEqual(
            String(decoding: body, as: UTF8.self),
            "_sid=S&api=A&filter=%7B%7D&limit=5&method=m&path=%22%2Fa%20b%22&version=2")
    }

    func testFormBodyOmitsMissingSession() {
        let body = Transport.formBody(api: "A", method: "m", version: 1, params: [:], sid: nil)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "api=A&method=m&version=1")
    }

    func testAwkwardNameSurvivesEncoding() throws {
        let name = "say \"hi\" 🙂 & a=b+c/d"
        let body = Transport.formBody(api: "A", method: "m", version: 1, params: ["path": Transport.quote(name)], sid: nil)
        let pairs = String(decoding: body, as: UTF8.self).split(separator: "&").map { $0.split(separator: "=", maxSplits: 1) }
        let encoded = try XCTUnwrap(pairs.first { $0[0] == "path" })[1]
        let json = try XCTUnwrap(String(encoded).removingPercentEncoding)
        XCTAssertEqual(try JSONDecoder().decode(String.self, from: Data(json.utf8)), name)
    }

    func testDecodesData() throws {
        let item = try Transport.decode(DriveItem.self, from: Fixture.reply("item_file"), api: "SYNO.SynologyDrive.Files")
        XCTAssertEqual(item.name, "m.txt")
    }

    func testErrorEnvelope() {
        XCTAssertThrowsError(try Transport.decode(DriveItem.self, from: Fixture.reply("error_119"), api: "SYNO.SynologyDrive.Files")) {
            XCTAssertEqual($0 as? DriveError, .notAuthenticated)
        }
    }

    func testHTMLBodyIsUnreachable() {
        XCTAssertThrowsError(try Transport.decode(DriveItem.self, from: Data("<html>502</html>".utf8), api: "x")) {
            XCTAssertEqual($0 as? DriveError, .unreachable)
        }
    }

    func testJSONWithoutSuccessKeyIsUnreachable() {
        XCTAssertThrowsError(try Transport.decode(DriveItem.self, from: Data(#"{"hello":1}"#.utf8), api: "x")) {
            XCTAssertEqual($0 as? DriveError, .unreachable)
        }
    }

    func testErrorCodeMapping() {
        let files = "SYNO.SynologyDrive.Files"
        XCTAssertEqual(DriveError(dsmCode: 105, api: files), .permissionDenied)
        XCTAssertEqual(DriveError(dsmCode: 106, api: files), .notAuthenticated)
        XCTAssertEqual(DriveError(dsmCode: 107, api: files), .notAuthenticated)
        XCTAssertEqual(DriveError(dsmCode: 119, api: files), .notAuthenticated)
        XCTAssertEqual(DriveError(dsmCode: 1003, api: files), .notFound)
        XCTAssertEqual(DriveError(dsmCode: 1022, api: files), .nameConflict)
        XCTAssertEqual(DriveError(dsmCode: 1000, api: files), .server(code: 1000))
        XCTAssertEqual(DriveError(dsmCode: 400, api: "SYNO.API.Auth"), .badCredentials)
        XCTAssertEqual(DriveError(dsmCode: 403, api: "SYNO.API.Auth"), .otpRequired)
        XCTAssertEqual(DriveError(dsmCode: 404, api: "SYNO.API.Auth"), .otpRejected)
        XCTAssertEqual(DriveError(dsmCode: 403, api: files), .server(code: 403))
    }
}
