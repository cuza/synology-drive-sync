import XCTest
@testable import DriveAPI

final class ChangeWalkerTests: XCTestCase {
    private var drive: FakeDrive!
    private var store: FileSnapshotStore!
    private var walker: ChangeWalker!
    private var myDrive: String!

    override func setUp() {
        drive = FakeDrive()
        store = FileSnapshotStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        walker = ChangeWalker(service: drive, snapshots: store)
        myDrive = drive.addTop("My Drive", counter: 1920)
    }

    /// What the extension does when the system lists a folder.
    private func systemLists(_ folder: String) async throws {
        try walker.record(children: try await drive.children(of: folder), of: folder)
    }

    private func systemListsRoot() async throws -> SyncAnchor {
        try walker.record(children: try await drive.topLevelFolders(), of: ChangeWalker.rootKey)
        return try await walker.currentAnchor()
    }

    func testNoChangeMakesNoListCalls() async throws {
        let docs = drive.add("docs", in: myDrive, dir: true)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        try await systemLists(docs)
        let before = drive.listed.count
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes, ChangeSet(updated: [], deletedIDs: [], anchor: anchor))
        XCTAssertEqual(drive.listed.count, before)
    }

    func testEditAndAddInListedFolderAreUpdated() async throws {
        let file = drive.add("a.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.edit(file)
        let added = drive.add("b.txt", in: myDrive)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(Set(changes.updated.map(\.fileID)), [file, added])
        XCTAssertEqual(changes.deletedIDs, [])
        XCTAssertEqual(changes.anchor, SyncAnchor(changeIDs: [myDrive: 1923]))  // 1920, then one add before the anchor and two changes after
    }

    func testSecondWalkReportsNothingNew() async throws {
        let file = drive.add("a.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.edit(file)
        let first = try await walker.changes(since: anchor)
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.updated, [])
    }

    func testChangeInFolderTheSystemNeverListedIsNotReported() async throws {
        let hidden = drive.add("hidden", in: myDrive, dir: true)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        let before = drive.listed.count
        drive.add("deep.txt", in: hidden)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.updated, [])
        XCTAssertEqual(changes.deletedIDs, [])
        XCTAssertEqual(Array(drive.listed[before...]), [myDrive])
    }

    func testDeleteIsReported() async throws {
        let file = drive.add("a.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.remove(file)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.deletedIDs, [file])
        XCTAssertEqual(changes.updated, [])
    }

    func testMoveReportsOldIDDeletedAndNewIDUpdated() async throws {
        let a = drive.add("a", in: myDrive, dir: true)
        let b = drive.add("b", in: myDrive, dir: true)
        let file = drive.add("f.txt", in: a)
        let anchor = try await systemListsRoot()
        for folder in [myDrive!, a, b] { try await systemLists(folder) }
        let moved = drive.move(file, to: b)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.deletedIDs, [file])
        XCTAssertEqual(changes.updated.map(\.fileID), [moved])
        XCTAssertEqual(changes.updated.first?.parentID, b)
    }

    func testDeletedFolderDropsItsSnapshotAndItsDescendants() async throws {
        let a = drive.add("a", in: myDrive, dir: true)
        let inner = drive.add("inner", in: a, dir: true)
        let anchor = try await systemListsRoot()
        for folder in [myDrive!, a, inner] { try await systemLists(folder) }
        drive.remove(a)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.deletedIDs, [a])
        // The snapshots change once the system comes back with the anchor it was given.
        _ = try await walker.changes(since: changes.anchor)
        XCTAssertEqual(Set(try store.folderIDs()), [ChangeWalker.rootKey, myDrive])
    }

    func testRetryFromTheSameAnchorReportsTheSameChanges() async throws {
        // The system may ask again from an anchor if it never received the first answer.
        let file = drive.add("a.txt", in: myDrive)
        let gone = drive.add("b.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.edit(file)
        drive.remove(gone)
        let first = try await walker.changes(since: anchor)
        let second = try await walker.changes(since: anchor)
        XCTAssertEqual(first.updated.map(\.fileID), [file])
        XCTAssertEqual(first.deletedIDs, [gone])
        XCTAssertEqual(second, first)
    }

    func testFailedListingLosesNothing() async throws {
        let a = drive.add("a", in: myDrive, dir: true)
        let b = drive.add("b", in: myDrive, dir: true)
        let inA = drive.add("1.txt", in: a)
        let inB = drive.add("2.txt", in: b)
        let anchor = try await systemListsRoot()
        for folder in [myDrive!, a, b] { try await systemLists(folder) }
        drive.edit(inA)
        drive.edit(inB)
        drive.failing = [b: .unreachable]
        do {
            _ = try await walker.changes(since: anchor)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? DriveError, .unreachable)
        }
        drive.failing = [:]
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(Set(changes.updated.map(\.fileID)), [inA, inB])
    }

    func testFolderThatCannotBeReadIsSkipped() async throws {
        let a = drive.add("a", in: myDrive, dir: true)
        let b = drive.add("b", in: myDrive, dir: true)
        let inA = drive.add("1.txt", in: a)
        let anchor = try await systemListsRoot()
        for folder in [myDrive!, a, b] { try await systemLists(folder) }
        drive.edit(inA)
        drive.failing = [b: .permissionDenied]
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.updated.map(\.fileID), [inA])
        _ = try await walker.changes(since: changes.anchor)
        XCTAssertTrue(try store.folderIDs().contains(b))
    }

    func testFolderCreatedLocallyIsWatched() async throws {
        // The system never asks to list a folder it created itself, so nothing else would
        // start watching it.
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        let folder = drive.add("made in Finder", in: myDrive, dir: true)
        try walker.watchNewFolder(folder)
        let first = try await walker.changes(since: anchor)
        let remote = drive.add("added on the server.txt", in: folder)
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.updated.map(\.fileID), [remote])
    }

    func testWatchingAFolderKeepsWhatIsAlreadyKnownAboutIt() async throws {
        let folder = drive.add("f", in: myDrive, dir: true)
        let file = drive.add("a.txt", in: folder)
        try await systemLists(folder)
        try walker.watchNewFolder(folder)
        XCTAssertEqual(try store.children(of: folder), [file: 1922])
    }

    func testFileCreatedLocallyThenDeletedOnServerIsReported() async throws {
        // The system does not list a folder again after creating a file in it, so the extension
        // has to remember the file itself to notice when the server loses it.
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        let folder = drive.add("made in Finder", in: myDrive, dir: true)
        try walker.watchNewFolder(folder)
        try walker.noteLocalChange(try await drive.item(id: folder))
        let file = drive.add("uploaded from Finder.txt", in: folder)
        try walker.noteLocalChange(try await drive.item(id: file))
        let first = try await walker.changes(since: anchor)
        XCTAssertEqual(first.updated, [], "what this Mac just did is not news")
        drive.remove(file)
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.deletedIDs, [file])
    }

    func testFileUploadedBetweenWalksIsNotReportedAsAServerChange() async throws {
        // The first walk's listing of the folder predates the upload. Applying it later must not
        // drop the uploaded file from the snapshot, or the next walk reports it as new and evicts it.
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.add("from another device.txt", in: myDrive)
        let first = try await walker.changes(since: anchor)
        let file = drive.add("uploaded from this Mac.txt", in: myDrive)
        try walker.noteLocalChange(try await drive.item(id: file))
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.updated, [])
    }

    /// What the extension does when this Mac saves over a file the server already has.
    private func savesFromThisMac(_ file: String) async throws {
        drive.edit(file)
        try walker.noteLocalChange(try await drive.item(id: file))
    }

    func testFileSavedSeveralTimesBetweenWalksIsNotReported() async throws {
        // Each save moves the counter, so a walk runs between saves. No walk may bring back a
        // sync id from before a later save, or the walk after it evicts the file.
        let file = drive.add("notes.md", in: myDrive)
        var anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        for _ in 0..<3 {
            try await savesFromThisMac(file)
            try await savesFromThisMac(file)
            let changes = try await walker.changes(since: anchor)
            XCTAssertEqual(changes.updated, [])
            anchor = changes.anchor
        }
    }

    func testFileSavedAfterAWalkReportedItIsNotReportedAgain() async throws {
        // The first walk stages the sync id it saw. This Mac then saves a newer version. The staged
        // id is the older one and must not replace what the save noted.
        let file = drive.add("notes.md", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.edit(file)
        let first = try await walker.changes(since: anchor)
        XCTAssertEqual(first.updated.map(\.fileID), [file])
        try await savesFromThisMac(file)
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.updated, [])
    }

    func testFileSavedWhileAWalkListsItsFolderIsNotReported() async throws {
        // The walk's listing was taken before the save reached the server, and the save was noted
        // before the walk compared. The listing is the older of the two and is not a server change.
        let file = drive.add("notes.md", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        try await savesFromThisMac(file)
        drive.afterNextListing = { try await self.savesFromThisMac(file) }
        let first = try await walker.changes(since: anchor)
        XCTAssertEqual(first.updated, [])
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.updated, [])
    }

    func testItemTrashedOnThisMacBetweenWalksIsNotReportedDeleted() async throws {
        let file = drive.add("a.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.add("from another device.txt", in: myDrive)
        let first = try await walker.changes(since: anchor)
        drive.remove(file)
        try walker.noteLocalRemoval(of: file, from: myDrive)
        let second = try await walker.changes(since: first.anchor)
        XCTAssertEqual(second.deletedIDs, [])
    }

    func testUploadIntoAFolderWhoseOldIDIsStillWatchedIsNotReported() async throws {
        // A folder trashed and put back on this Mac has a new id. The server still lists the old
        // id, with the same children. The old id's snapshot must not turn every later upload
        // into a server change.
        let old = drive.add("f", in: myDrive, dir: true)
        drive.add("a.txt", in: old)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        try await systemLists(old)
        try walker.noteLocalRemoval(of: old, from: myDrive)
        let folder = drive.reidentify(old)
        try walker.watchNewFolder(folder)
        try walker.noteLocalChange(try await drive.item(id: folder))
        try await systemLists(folder)
        let file = drive.add("uploaded from this Mac.txt", in: folder)
        try walker.noteLocalChange(try await drive.item(id: file))
        let first = try await walker.changes(since: anchor)
        XCTAssertEqual(first.updated, [])
        XCTAssertEqual(first.deletedIDs, [])
        _ = try await walker.changes(since: first.anchor)
        XCTAssertFalse(try store.folderIDs().contains(old))
        XCTAssertEqual(try store.children(of: folder)?.count, 2)
    }

    func testLocalChangeInAFolderNobodyWatchesIsIgnored() async throws {
        let folder = drive.add("f", in: myDrive, dir: true)
        let file = drive.add("a.txt", in: folder)
        try walker.noteLocalChange(try await drive.item(id: file))
        XCTAssertNil(try store.children(of: folder))
    }

    func testLocalChangesNotedAtTheSameTimeAreAllKept() async throws {
        // Finder creates several files in one folder at once.
        let folder = drive.add("f", in: myDrive, dir: true)
        try walker.watchNewFolder(folder)
        var items: [DriveItem] = []
        for index in 0..<40 { items.append(try await drive.item(id: drive.add("\(index).txt", in: folder))) }
        let walker = self.walker!
        await withTaskGroup(of: Void.self) { group in
            for item in items { group.addTask { try? walker.noteLocalChange(item) } }
        }
        XCTAssertEqual(try store.children(of: folder)?.count, 40)
    }

    func testHiddenTopLevelIsReportedDeletedAndShownAgainUpdated() async throws {
        let team = drive.addTop("Team", counter: 6)
        let inner = drive.add("inner", in: team, dir: true)
        let anchor = try await systemListsRoot()
        try await systemLists(team)
        try await systemLists(inner)

        let hiding = ChangeWalker(service: drive, snapshots: store) { $0.filter { $0.fileID != team } }
        // No server counter moved. Hiding alone has to change the anchor, or the walk would not run.
        let hiddenAnchor = try await hiding.currentAnchor()
        XCTAssertNotEqual(hiddenAnchor, anchor)
        let hidden = try await hiding.changes(since: anchor)
        XCTAssertEqual(hidden.deletedIDs, [team])
        XCTAssertEqual(hidden.updated, [])

        let shown = try await walker.changes(since: hiddenAnchor)
        XCTAssertEqual(shown.updated.map(\.fileID), [team])
        XCTAssertEqual(shown.deletedIDs, [])
    }

    func testFoldersAreListedSeveralAtATimeButNotAllAtOnce() async throws {
        var folders: [String] = [], files: [String] = []
        for index in 0..<20 {
            let folder = drive.add("f\(index)", in: myDrive, dir: true)
            folders.append(folder)
            files.append(drive.add("a.txt", in: folder))
        }
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        for folder in folders { try await systemLists(folder) }
        for file in files { drive.edit(file) }
        drive.listDelay = 0.02
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(Set(changes.updated.map(\.fileID)).intersection(files).count, 20)
        XCTAssertGreaterThan(drive.maxConcurrentListings, 1)
        XCTAssertLessThanOrEqual(drive.maxConcurrentListings, 6, "a NAS should not get every request at once")
    }

    func testItemTrashedOnThisMacIsNotReportedDeleted() async throws {
        // The system moved it to its trash itself. A deletion report would take it out of there.
        let file = drive.add("a.txt", in: myDrive)
        let anchor = try await systemListsRoot()
        try await systemLists(myDrive)
        drive.remove(file)
        try walker.noteLocalRemoval(of: file, from: myDrive)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.deletedIDs, [])
    }

    func testItemsTrashedOnTheServerAreToldApartFromDeletedOnes() async {
        var folder = DriveItem.stub(id: "A", parent: "P", dir: true), inside = DriveItem.stub(id: "B", parent: "A"), file = DriveItem.stub(id: "D", parent: "P")
        folder.isRemoved = true
        inside.isRemoved = true
        file.isRemoved = true
        let known = ["A": folder, "B": inside, "D": file]
        let changes = ChangeSet(updated: [], deletedIDs: ["A", "B", "C", "D"], anchor: SyncAnchor(changeIDs: [:]))
        let split = await changes.separatingTrashed { known[$0] }
        XCTAssertEqual(Set(split.trashed.map(\.fileID)), ["A", "D"], "a trashed folder and a trashed file")
        XCTAssertEqual(split.deletedIDs, ["B", "C"], "what sits inside a trashed folder goes with it, and C is gone for good")
    }

    func testManyDeletionsAreNotLookedUp() async {
        let ids = Set((0..<60).map(String.init))
        let changes = ChangeSet(updated: [], deletedIDs: ids, anchor: SyncAnchor(changeIDs: [:]))
        var lookups = 0
        let split = await changes.separatingTrashed { _ in lookups += 1; return nil }
        XCTAssertEqual(lookups, 0)
        XCTAssertEqual(split.deletedIDs, ids)
    }

    func testNewTeamFolderIsUpdated() async throws {
        let anchor = try await systemListsRoot()
        let team = drive.addTop("Team", counter: 6)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.updated.map(\.fileID), [team])
        XCTAssertEqual(changes.anchor, SyncAnchor(changeIDs: [myDrive: 1920, team: 6]))
    }

    func testRemovedTeamFolderIsDeleted() async throws {
        let team = drive.addTop("Team", counter: 6)
        let anchor = try await systemListsRoot()
        drive.removeTop(team)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.deletedIDs, [team])
    }

    func testCountersArePerTopLevel() async throws {
        let team = drive.addTop("Team", counter: 6)
        let file = drive.add("t.txt", in: team)
        let anchor = try await systemListsRoot()
        try await systemLists(team)
        drive.edit(file)
        let changes = try await walker.changes(since: anchor)
        XCTAssertEqual(changes.updated.map(\.fileID), [file])
        XCTAssertEqual(changes.anchor, SyncAnchor(changeIDs: [myDrive: 1920, team: 8]))
    }

    func testWalkWithoutRootSnapshotReportsTopLevelFolders() async throws {
        let changes = try await walker.changes(since: SyncAnchor(changeIDs: [:]))
        XCTAssertEqual(changes.updated.map(\.fileID), [myDrive])
    }

    func testAnchorRoundTrips() throws {
        let anchor = SyncAnchor(changeIDs: ["1": 1920, "2": 6])
        XCTAssertEqual(try SyncAnchor(data: anchor.data), anchor)
        XCTAssertNotEqual(anchor, SyncAnchor(changeIDs: ["1": 1921, "2": 6]))
    }

    func testAnchorStaysSmallWithManyTopLevelFolders() {
        // The system rejects a sync anchor over 500 bytes.
        let many = Dictionary(uniqueKeysWithValues: (0..<200).map { ("9000000000000000\($0)", Int64($0)) })
        XCTAssertLessThanOrEqual(SyncAnchor(changeIDs: many).data.count, 500)
    }

    func testGarbageAnchorExpires() {
        for data in [Data(), Data("x".utf8), Data(#"{"1":1920}"#.utf8)] {
            XCTAssertThrowsError(try SyncAnchor(data: data)) {
                XCTAssertEqual($0 as? ChangeWalkerError, .anchorExpired)
            }
        }
    }
}
