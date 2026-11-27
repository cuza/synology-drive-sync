import DriveAPI
import FileProvider
import XCTest
@testable import DriveFileProvider

final class ErrorMappingTests: XCTestCase {
    private func code(_ error: Error) -> NSFileProviderError.Code? {
        let mapped = fileProviderError(for: error)
        XCTAssertEqual(mapped.domain, NSFileProviderErrorDomain)
        return NSFileProviderError.Code(rawValue: mapped.code)
    }

    func testSignInProblemsAskForAuthentication() {
        let errors: [DriveError] = [
            .notAuthenticated, .otpRequired, .otpRejected, .badCredentials,
            .untrustedCertificate(sha256: Data()), .certificateMismatch,
        ]
        for error in errors { XCTAssertEqual(code(error), .notAuthenticated, "\(error)") }
    }

    func testNetworkProblemsAreServerUnreachable() {
        XCTAssertEqual(code(DriveError.unreachable), .serverUnreachable)
        XCTAssertEqual(code(URLError(.notConnectedToInternet)), .serverUnreachable)
    }

    func testCancellationIsNotAServerProblem() {
        let mapped = fileProviderError(for: CancellationError())
        XCTAssertEqual(mapped.domain, NSCocoaErrorDomain)
        XCTAssertEqual(mapped.code, NSUserCancelledError)
    }

    func testFilesTheNASCannotHoldStayOnTheMac() {
        // Finder keeps a folder's custom icon in a file named "Icon" plus a carriage return.
        XCTAssertTrue(staysOnThisMac(filename: "Icon\r"))
        XCTAssertTrue(staysOnThisMac(filename: "bad\u{01}name.txt"))
        XCTAssertTrue(staysOnThisMac(filename: "._report.pdf"))
        XCTAssertFalse(staysOnThisMac(filename: "Icon"))
        XCTAssertFalse(staysOnThisMac(filename: "report.pdf"))
        XCTAssertFalse(staysOnThisMac(filename: "résumé 2026.pdf"))
    }

    func testANameTheServerRejectsIsLeftOutOfSync() {
        let mapped = fileProviderError(for: DriveError.server(code: 1032))
        XCTAssertEqual(mapped.domain, NSFileProviderErrorDomain)
        XCTAssertEqual(mapped.code, NSFileProviderError.Code.excludedFromSync.rawValue)
    }

    func testNotFound() {
        XCTAssertEqual(code(DriveError.notFound), .noSuchItem)
    }

    func testQuota() {
        XCTAssertEqual(code(DriveError.quotaExceeded), .insufficientQuota)
    }

    func testNameConflict() {
        XCTAssertEqual(code(DriveError.nameConflict), .filenameCollision)
    }

    func testExpiredAnchor() {
        XCTAssertEqual(code(ChangeWalkerError.anchorExpired), .syncAnchorExpired)
    }

    func testEverythingElseCannotSynchronize() {
        XCTAssertEqual(code(DriveError.server(code: 1000)), .cannotSynchronize)
        XCTAssertEqual(code(DriveError.permissionDenied), .cannotSynchronize)
        XCTAssertEqual(code(CocoaError(.fileNoSuchFile)), .cannotSynchronize)
    }

    func testFileProviderErrorsPassThrough() {
        XCTAssertEqual(code(NSFileProviderError(.noSuchItem)), .noSuchItem)
    }
}
