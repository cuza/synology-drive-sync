import XCTest
@testable import DriveAPI

final class SyncStatusTests: XCTestCase {
    private func status(
        signedIn: Bool = true, needsSignIn: Bool = false, paused: Bool = false, poll: Bool? = true, inFlight: Int = 0, pending: Int? = 0,
        lowPower: Bool = false
    ) -> SyncStatus {
        SyncStatus(
            signedIn: signedIn, needsSignIn: needsSignIn, paused: paused, lastPollSucceeded: poll, inFlight: inFlight, pending: pending,
            lowPower: lowPower)
    }

    func testPrecedence() {
        XCTAssertEqual(status(signedIn: false, needsSignIn: true, paused: true, poll: false, inFlight: 2, pending: 2), .notSignedIn)
        XCTAssertEqual(status(needsSignIn: true, paused: true, poll: false, inFlight: 2, pending: 2), .signInNeeded)
        XCTAssertEqual(status(paused: true, poll: false, inFlight: 2, pending: 2), .paused)
        XCTAssertEqual(status(poll: false, inFlight: 2, pending: 2), .offline)
        XCTAssertEqual(status(inFlight: 2, pending: 3), .syncing(2))
        XCTAssertEqual(status(pending: 3), .problems(3))
    }

    func testWaitingForPowerNeedsLowPowerModeAndWork() {
        XCTAssertEqual(status(inFlight: 2, lowPower: true), .waitingForPower)
        XCTAssertEqual(status(pending: 3, lowPower: true), .waitingForPower)
        XCTAssertEqual(status(lowPower: true), .upToDate, "nothing is waiting")
        XCTAssertEqual(status(pending: nil, lowPower: true), .unknown)
        XCTAssertEqual(status(poll: false, inFlight: 2, lowPower: true), .offline)
        XCTAssertEqual(status(paused: true, inFlight: 2, lowPower: true), .paused)
        XCTAssertEqual(SyncStatus.waitingForPower.title, "Waiting for power")
    }

    func testUpToDateNeedsAllThree() {
        XCTAssertEqual(status(), .upToDate)
        XCTAssertEqual(status(poll: nil), .unknown, "no poll has finished yet")
        XCTAssertEqual(status(pending: nil), .unknown, "the pending count could not be read")
    }

    func testTitles() {
        XCTAssertEqual(SyncStatus.upToDate.title, "Up to date")
        XCTAssertEqual(SyncStatus.syncing(1).title, "Syncing 1 item")
        XCTAssertEqual(SyncStatus.syncing(3).title, "Syncing 3 items")
        XCTAssertEqual(SyncStatus.problems(1).title, "1 item could not sync")
        XCTAssertEqual(SyncStatus.problems(2).title, "2 items could not sync")
        XCTAssertEqual(SyncStatus.unknown.title, "Checking…")
        XCTAssertEqual(SyncStatus.offline.title, "Offline")
        XCTAssertEqual(SyncStatus.paused.title, "Paused")
        XCTAssertEqual(SyncStatus.signInNeeded.title, "Sign-in needed")
        XCTAssertEqual(SyncStatus.notSignedIn.title, "Not signed in")
    }

    func testStuckItemsAreProblemsEvenInLowPowerMode() {
        // Low Power Mode delays work. It does not explain operations that keep failing.
        let waiting = SyncStatus(signedIn: true, needsSignIn: false, paused: false, lastPollSucceeded: true, inFlight: 0, pending: 3, lowPower: true)
        let failing = SyncStatus(signedIn: true, needsSignIn: false, paused: false, lastPollSucceeded: true, inFlight: 0, pending: 3, lowPower: true, failing: true)
        XCTAssertEqual(waiting, .waitingForPower)
        XCTAssertEqual(failing, .problems(3))
    }

    func testEveryStatusHasASymbol() {
        let all: [SyncStatus] = [.notSignedIn, .signInNeeded, .paused, .offline, .waitingForPower, .problems(1), .syncing(1), .upToDate, .unknown]
        XCTAssertEqual(Set(all.map(\.symbolName)).count, all.count)
    }
}
