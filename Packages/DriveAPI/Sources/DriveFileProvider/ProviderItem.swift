import DriveAPI
import FileProvider
import UniformTypeIdentifiers

/// A Drive item as the system sees it.
public final class ProviderItem: NSObject, NSFileProviderItem {
    public let driveItem: DriveItem
    let isTopLevel: Bool
    let isKept: Bool

    public init(_ item: DriveItem, isTopLevel: Bool, isKept: Bool = false) {
        driveItem = item
        self.isTopLevel = isTopLevel
        self.isKept = isKept
    }

    /// A kept item is downloaded by the system without being opened, stays downloaded, and gets
    /// new versions fetched for it.
    /// Read by the rules that decide which right-click actions Finder offers.
    public var userInfo: [AnyHashable: Any]? { ["kept": isKept, "starred": driveItem.isStarred] }

    /// Drive labels show as Finder tags.
    public var tagData: Data? { FinderTags.data(for: driveItem.labels) }


    public var contentPolicy: NSFileProviderContentPolicy {
        isKept ? .downloadEagerlyAndKeepDownloaded : .inherited
    }

    public var itemIdentifier: NSFileProviderItemIdentifier { .init(driveItem.fileID) }

    public var parentItemIdentifier: NSFileProviderItemIdentifier {
        // An item in the Drive trash keeps its old parent on the server. The system wants it in its trash.
        if driveItem.isRemoved { return .trashContainer }
        return isTopLevel ? .rootContainer : .init(driveItem.parentID)
    }

    /// Never empty, because the system aborts the extension on an item without a filename.
    /// The server's own record for the My Drive root has no name.
    public var filename: String { driveItem.name.isEmpty ? "My Drive" : driveItem.name }

    public var contentType: UTType {
        if driveItem.isDirectory { return .folder }
        return UTType(filenameExtension: (driveItem.name as NSString).pathExtension) ?? .data
    }

    public var documentSize: NSNumber? { driveItem.isDirectory ? nil : NSNumber(value: driveItem.size) }
    public var contentModificationDate: Date? { driveItem.modified }
    public var creationDate: Date? { driveItem.created }

    /// The content version is the content hash, so a rename does not look like an edit.
    public var itemVersion: NSFileProviderItemVersion {
        // Folders have no hash, and the system requires a version on every item.
        let content = driveItem.hash.isEmpty ? "none" : driveItem.hash
        // A star or a label does not move the server's counters, so both are part of the version.
        let labels = driveItem.labels.map { "\($0.id):\($0.name):\($0.color)" }.sorted().joined(separator: ",")
        let metadata = "\(driveItem.syncID)|\(driveItem.isStarred ? 1 : 0)|\(labels)" + (driveItem.isShared ? "|shared badge" : "")
        return .init(contentVersion: Data(content.utf8), metadataVersion: Data(metadata.utf8))
    }

    public var capabilities: NSFileProviderItemCapabilities {
        let allowed = driveItem.capabilities
        var result: NSFileProviderItemCapabilities = []
        if allowed.canRead { result.insert(.allowsReading) }
        if driveItem.isDirectory {
            if allowed.canRead { result.insert(.allowsContentEnumerating) }
            if allowed.canWrite { result.insert(.allowsAddingSubItems) }
        } else {
            // Synology Office documents have no downloadable bytes to edit.
            if allowed.canWrite && !driveItem.isOfficeDocument { result.insert(.allowsWriting) }
            result.insert(.allowsEvicting)
        }
        // My Drive and team folders are fixed points of the tree.
        if !isTopLevel {
            if allowed.canRename { result.insert(.allowsRenaming) }
            if allowed.canDelete { result.formUnion([.allowsDeleting, .allowsTrashing]) }
            if allowed.canOrganize { result.insert(.allowsReparenting) }
        }
        return result
    }
}

/// The domain root, which holds My Drive and the team folders.
public final class RootItem: NSObject, NSFileProviderItem {
    public var itemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    public var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    public var filename: String { "Synology Drive" }
    public var contentType: UTType { .folder }
    public var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsContentEnumerating] }
    /// The system aborts the extension when an item has no version. The root never changes.
    public var itemVersion: NSFileProviderItemVersion {
        .init(contentVersion: Data("root".utf8), metadataVersion: Data("root".utf8))
    }
}

extension ProviderItem: NSFileProviderItemDecorating {
    public static let starredDecoration = NSFileProviderItemDecorationIdentifier(rawValue: "dev.cuza.SynologyDriveSync.starred")
    public static let sharedDecoration = NSFileProviderItemDecorationIdentifier(rawValue: "dev.cuza.SynologyDriveSync.shared")

    /// A starred item and an item shared with others each carry a badge on their icon. The
    /// badges are declared in the extension's Info.plist.
    public var decorations: [NSFileProviderItemDecorationIdentifier]? {
        var result: [NSFileProviderItemDecorationIdentifier] = []
        if driveItem.isShared { result.append(Self.sharedDecoration) }
        if driveItem.isStarred { result.append(Self.starredDecoration) }
        return result.isEmpty ? nil : result
    }
}
