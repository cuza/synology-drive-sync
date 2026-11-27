import DriveAPI
import FileProvider
import UniformTypeIdentifiers
import XCTest
@testable import DriveFileProvider

final class ProviderItemTests: XCTestCase {
    private func capabilities(_ on: Bool, write: Bool? = nil) -> DriveCapabilities {
        DriveCapabilities(canRead: on, canWrite: write ?? on, canRename: on, canDelete: on, canOrganize: on, canDownload: on)
    }

    private func item(name: String = "a.pdf", dir: Bool = false, capabilities: DriveCapabilities? = nil) -> DriveItem {
        DriveItem(
            fileID: "42", parentID: "7", name: name, isDirectory: dir, size: 11, hash: "abc123", syncID: 1936, maxID: 1936,
            changeID: 1940, modified: Date(timeIntervalSince1970: 1_700_000_000), created: Date(timeIntervalSince1970: 1_600_000_000),
            capabilities: capabilities ?? self.capabilities(true))
    }

    func testKeptItemPolicy() {
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false, isKept: true).contentPolicy, .downloadEagerlyAndKeepDownloaded)
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false).contentPolicy, .inherited)
    }

    func testUserInfoTellsFinderWhetherTheItemIsKept() {
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false, isKept: true).userInfo?["kept"] as? Bool, true)
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false).userInfo?["kept"] as? Bool, false)
    }

    func testLabelsShowAsFinderTags() {
        var labelled = item()
        labelled.labels = [DriveLabel(id: "1", name: "Work", color: "#ff0000")]
        XCTAssertEqual(FinderTags.tags(in: ProviderItem(labelled, isTopLevel: false).tagData).map(\.name), ["Work"])
        XCTAssertNil(ProviderItem(item(), isTopLevel: false).tagData)
    }

    func testStarShowsAsABadgeAndInUserInfo() {
        var starred = item()
        starred.isStarred = true
        XCTAssertEqual(ProviderItem(starred, isTopLevel: false).decorations?.map(\.rawValue), ["dev.cuza.SynologyDriveSync.starred"])
        XCTAssertEqual(ProviderItem(starred, isTopLevel: false).userInfo?["starred"] as? Bool, true)
        XCTAssertNil(ProviderItem(item(), isTopLevel: false).decorations)
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false).userInfo?["starred"] as? Bool, false)
    }

    func testStarAndLabelsChangeTheMetadataVersion() {
        // The server's own counters do not move for a star or a label.
        var starred = item(), labelled = item()
        starred.isStarred = true
        labelled.labels = [DriveLabel(id: "1", name: "Work", color: "#ff0000")]
        let plain = ProviderItem(item(), isTopLevel: false).itemVersion.metadataVersion
        XCTAssertNotEqual(ProviderItem(starred, isTopLevel: false).itemVersion.metadataVersion, plain)
        XCTAssertNotEqual(ProviderItem(labelled, isTopLevel: false).itemVersion.metadataVersion, plain)
        XCTAssertEqual(ProviderItem(starred, isTopLevel: false).itemVersion.contentVersion, ProviderItem(item(), isTopLevel: false).itemVersion.contentVersion)
    }

    func testOfficeDocumentKeepsTheServersSize() {
        // Its content lives in the server's database. The local file is a stand-in of the size the
        // server reports, because the system refuses a download whose size differs from the listing.
        let doc = ProviderItem(item(name: "Budget.osheet"), isTopLevel: false)
        XCTAssertEqual(doc.documentSize, 11)
        XCTAssertTrue(doc.capabilities.contains(.allowsReading))
        XCTAssertFalse(doc.capabilities.contains(.allowsWriting))
    }

    func testDeletableItemCanGoToTheTrash() {
        // Without this the system offers only "Delete Immediately" and refuses Move to Trash.
        XCTAssertTrue(ProviderItem(item(), isTopLevel: false).capabilities.contains(.allowsTrashing))
        XCTAssertFalse(ProviderItem(item(dir: true), isTopLevel: true).capabilities.contains(.allowsTrashing))
        XCTAssertFalse(ProviderItem(item(capabilities: capabilities(false)), isTopLevel: false).capabilities.contains(.allowsTrashing))
    }

    func testSharedItemCarriesABadgeInsteadOfACaption() {
        var shared = item()
        shared.isShared = true
        XCTAssertEqual(ProviderItem(shared, isTopLevel: false).decorations?.map(\.rawValue), ["dev.cuza.SynologyDriveSync.shared"])
        XCTAssertNotEqual(ProviderItem(shared, isTopLevel: false).itemVersion.metadataVersion, ProviderItem(item(), isTopLevel: false).itemVersion.metadataVersion)
        shared.isStarred = true
        XCTAssertEqual(Set(ProviderItem(shared, isTopLevel: false).decorations?.map(\.rawValue) ?? []),
                       ["dev.cuza.SynologyDriveSync.shared", "dev.cuza.SynologyDriveSync.starred"])
    }

    func testTrashedItemSitsInTheTrash() {
        var trashed = item()
        trashed.isRemoved = true
        XCTAssertEqual(ProviderItem(trashed, isTopLevel: false).parentItemIdentifier, .trashContainer)
    }

    func testIdentifiers() {
        let nested = ProviderItem(item(), isTopLevel: false)
        XCTAssertEqual(nested.itemIdentifier.rawValue, "42")
        XCTAssertEqual(nested.parentItemIdentifier.rawValue, "7")
        XCTAssertEqual(ProviderItem(item(dir: true), isTopLevel: true).parentItemIdentifier, .rootContainer)
    }

    func testMetadata() {
        let file = ProviderItem(item(), isTopLevel: false)
        XCTAssertEqual(file.filename, "a.pdf")
        XCTAssertEqual(file.documentSize, 11)
        XCTAssertEqual(file.contentModificationDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(file.creationDate, Date(timeIntervalSince1970: 1_600_000_000))
        XCTAssertEqual(file.itemVersion.contentVersion, Data("abc123".utf8))
        XCTAssertEqual(file.itemVersion.metadataVersion, Data("1936|0|".utf8), "change number, star, labels")
    }

    func testContentType() {
        XCTAssertEqual(ProviderItem(item(), isTopLevel: false).contentType, .pdf)
        XCTAssertEqual(ProviderItem(item(name: "x", dir: true), isTopLevel: false).contentType, .folder)
        XCTAssertEqual(ProviderItem(item(name: "noextension"), isTopLevel: false).contentType, .data)
        // A folder named like a file is still a folder.
        XCTAssertEqual(ProviderItem(item(name: "photos.jpg", dir: true), isTopLevel: false).contentType, .folder)
    }

    func testFileWithAllCapabilities() {
        XCTAssertEqual(
            ProviderItem(item(), isTopLevel: false).capabilities,
            [.allowsReading, .allowsWriting, .allowsRenaming, .allowsDeleting, .allowsTrashing, .allowsReparenting, .allowsEvicting])
    }

    func testFolderWithAllCapabilities() {
        XCTAssertEqual(
            ProviderItem(item(name: "d", dir: true), isTopLevel: false).capabilities,
            [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsRenaming, .allowsDeleting, .allowsTrashing, .allowsReparenting])
    }

    func testReadOnlyFolder() {
        let readOnly = DriveCapabilities(canRead: true, canWrite: false, canRename: false, canDelete: false, canOrganize: false, canDownload: true)
        XCTAssertEqual(
            ProviderItem(item(name: "d", dir: true, capabilities: readOnly), isTopLevel: false).capabilities,
            [.allowsReading, .allowsContentEnumerating])
    }

    func testReadOnlyFileCanStillBeEvicted() {
        let readOnly = DriveCapabilities(canRead: true, canWrite: false, canRename: false, canDelete: false, canOrganize: false, canDownload: true)
        XCTAssertEqual(ProviderItem(item(capabilities: readOnly), isTopLevel: false).capabilities, [.allowsReading, .allowsEvicting])
    }

    func testTopLevelFolderCannotBeRenamedDeletedOrMoved() {
        XCTAssertEqual(
            ProviderItem(item(name: "My Drive", dir: true), isTopLevel: true).capabilities,
            [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems])
    }

    func testOfficeDocumentIsNotWritable() {
        XCTAssertEqual(
            ProviderItem(item(name: "notes.odoc"), isTopLevel: false).capabilities,
            [.allowsReading, .allowsRenaming, .allowsDeleting, .allowsTrashing, .allowsReparenting, .allowsEvicting])
    }

    func testItemWithoutANameStillHasAFilename() {
        // The server's record for the My Drive root has an empty name, and the system aborts the
        // extension when an item has no filename.
        XCTAssertFalse(ProviderItem(item(name: "", dir: true), isTopLevel: true).filename.isEmpty)
    }

    func testRootItem() {
        let root = RootItem()
        XCTAssertEqual(root.itemIdentifier, .rootContainer)
        XCTAssertEqual(root.parentItemIdentifier, .rootContainer)
        XCTAssertEqual(root.contentType, .folder)
        XCTAssertEqual(root.capabilities, [.allowsReading, .allowsContentEnumerating])
    }

    func testEveryItemDeclaresANonEmptyVersion() {
        // The system aborts the extension when an item has no itemVersion.
        let root = RootItem() as NSFileProviderItem
        XCTAssertTrue(root.responds(to: #selector(getter: NSFileProviderItemProtocol.itemVersion)))
        XCTAssertFalse(RootItem().itemVersion.contentVersion.isEmpty)
        XCTAssertFalse(RootItem().itemVersion.metadataVersion.isEmpty)
        // A folder has no content hash, and must still carry a content version.
        let folder = ProviderItem(item(name: "d", dir: true).with(hash: ""), isTopLevel: false)
        XCTAssertFalse(folder.itemVersion.contentVersion.isEmpty)
        XCTAssertFalse(folder.itemVersion.metadataVersion.isEmpty)
    }
}

private extension DriveItem {
    func with(hash: String) -> DriveItem {
        var copy = self
        copy.hash = hash
        return copy
    }
}
