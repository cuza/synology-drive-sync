import CryptoKit
import Foundation

public enum ChangeWalkerError: Error, Equatable {
    case anchorExpired
}

/// The `change_id` of each top-level folder at one moment, reduced to a digest. Each top-level folder
/// has its own counter. A walk only needs to know whether any counter moved, and the system rejects an
/// anchor over 500 bytes, so the digest stands in for the whole map.
public struct SyncAnchor: Equatable, Sendable {
    public let data: Data

    public init(changeIDs: [String: Int64]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        data = Data(SHA256.hash(data: try! encoder.encode(changeIDs)))
    }

    public init(data: Data) throws {
        guard data.count == SHA256.byteCount else { throw ChangeWalkerError.anchorExpired }
        self.data = data
    }
}

public struct ChangeSet: Equatable, Sendable {
    public var updated: [DriveItem]
    public var deletedIDs: Set<String>
    public var anchor: SyncAnchor

    public init(updated: [DriveItem], deletedIDs: Set<String>, anchor: SyncAnchor) {
        self.updated = updated
        self.deletedIDs = deletedIDs
        self.anchor = anchor
    }
}

extension ChangeSet {
    /// Tells items that went to the Drive trash apart from items that are gone. A walk sees both
    /// as missing from their folder. `lookup` returns the server's record of an id, trashed ones
    /// included. An item inside a trashed folder stays a deletion, since it goes with its folder.
    // ponytail: one request per missing id, so a walk with more than 50 skips the check and
    // reports plain deletions. The trash listing still shows the items.
    public func separatingTrashed(lookup: (String) async -> DriveItem?) async -> (trashed: [DriveItem], deletedIDs: Set<String>) {
        guard deletedIDs.count <= 50 else { return ([], deletedIDs) }
        var trashed: [DriveItem] = [], gone = deletedIDs
        for id in deletedIDs.sorted() {
            guard let item = await lookup(id), item.isRemoved, !deletedIDs.contains(item.parentID) else { continue }
            trashed.append(item)
            gone.remove(id)
        }
        return (trashed, gone)
    }
}

/// Finds what changed on the server since an anchor.
///
/// The web API has no "changes since" call, and a delete or a move out leaves no mark on the
/// parent folder. So when a top-level `change_id` moves, every folder the system has listed is
/// listed again and compared with its stored children.
public struct ChangeWalker: Sendable {
    /// Snapshot key for the domain root, whose children are the top-level folders.
    public static let rootKey = "root"

    /// Snapshot updates read a folder's children and write them back. Finder runs several
    /// operations in one folder at once, and without this lock they overwrite each other.
    private static let snapshotLock = NSLock()
    private static let listingsAtOnce = 6

    let service: DriveService
    let snapshots: SnapshotStore
    /// Picks the top-level folders the user wants shown. A folder left out counts as not there,
    /// so hiding one is reported as a deletion and showing it again as an addition.
    let visible: @Sendable ([DriveItem]) -> [DriveItem]

    public init(service: DriveService, snapshots: SnapshotStore, visible: @escaping @Sendable ([DriveItem]) -> [DriveItem] = { $0 }) {
        self.service = service
        self.snapshots = snapshots
        self.visible = visible
    }

    public func currentAnchor() async throws -> SyncAnchor {
        Self.anchor(of: visible(try await service.topLevelFolders()))
    }

    /// Call after listing a folder for the system, so later walks can tell what changed in it.
    public func record(children: [DriveItem], of folderID: String) throws {
        Self.snapshotLock.lock()
        defer { Self.snapshotLock.unlock() }
        try snapshots.setChildren(Dictionary(children.map { ($0.fileID, $0.syncID) }, uniquingKeysWith: { $1 }), of: folderID)
    }

    /// Call after creating a folder for the system. The system never asks to list a folder it
    /// made itself, so without this nothing would check that folder for server changes.
    public func watchNewFolder(_ folderID: String) throws {
        Self.snapshotLock.lock()
        defer { Self.snapshotLock.unlock() }
        if try snapshots.children(of: folderID) == nil { try snapshots.setChildren([:], of: folderID) }
    }

    /// Call after this Mac creates, uploads, renames or moves an item. The system does not list the
    /// parent again after its own change, so the snapshot has to learn about the item here. Without
    /// that, a later delete on the server would go unnoticed.
    public func noteLocalChange(_ item: DriveItem) throws {
        Self.snapshotLock.lock()
        defer { Self.snapshotLock.unlock() }
        guard var children = try snapshots.children(of: item.parentID) else { return }
        children[item.fileID] = item.syncID
        try snapshots.setChildren(children, of: item.parentID)
    }

    /// Call after this Mac moves an item to the trash. The system already knows where the item
    /// went, and a deletion report from the next walk would remove it from the trash as well.
    public func noteLocalRemoval(of id: String, from parentID: String) throws {
        Self.snapshotLock.lock()
        defer { Self.snapshotLock.unlock() }
        guard var children = try snapshots.children(of: parentID) else { return }
        children[id] = nil
        try snapshots.setChildren(children, of: parentID)
    }

    // ponytail: one list call per listed folder whenever anything changes, six at a time. A delete
    // leaves no mark on its parent, so the walk cannot skip folders. The native protocol's cursor
    // is the way out if this gets slow on large drives.
    public func changes(since anchor: SyncAnchor) async throws -> ChangeSet {
        // The previous walk's snapshot updates count only once the system asks from where that walk
        // ended. If it asks again from an earlier anchor, the walk is redone against the old snapshots.
        try Self.snapshotLock.withLock { try snapshots.resolveStage(reached: anchor.data) }
        let tops = visible(try await service.topLevelFolders())
        let current = Self.anchor(of: tops)
        var changes = ChangeSet(updated: [], deletedIDs: [], anchor: current)
        guard current != anchor else { return changes }

        var update = SnapshotUpdate()
        try diff(tops, against: Self.rootKey, into: &changes, &update)
        var gone: Set<String> = [], stale: Set<String> = []
        let folderIDs = try snapshots.folderIDs().filter { $0 != Self.rootKey }
        // Listed a few at a time. One after another is slow on a drive with many opened folders,
        // and all at once would flood the NAS.
        for start in stride(from: 0, to: folderIDs.count, by: Self.listingsAtOnce) {
            let batch = Array(folderIDs[start..<min(start + Self.listingsAtOnce, folderIDs.count)])
            // One task per folder, awaited in batch order. A task group lost results here in
            // optimised builds, which crashed the extension, so the tasks are plain ones.
            let tasks = batch.map { folderID in Task { [service] in try await service.children(of: folderID) } }
            for (folderID, task) in zip(batch, tasks) {
                do {
                    let items = try await task.value
                    // The server gives a folder a new id when it is moved or put back from the
                    // trash, and keeps listing the old id with the same children. Once the new id
                    // is watched, the old one would report every later local change as a server
                    // change, so its snapshot is dropped.
                    if let owner = items.first?.parentID, owner != folderID, try snapshots.children(of: owner) != nil {
                        stale.insert(folderID)
                        continue
                    }
                    try diff(items, against: folderID, into: &changes, &update)
                } catch DriveError.notFound {
                    gone.insert(folderID)
                } catch DriveError.permissionDenied {
                    // Access was taken away. Leave the folder as it is and keep checking the others.
                    continue
                }
            }
        }
        // A deleted folder takes the snapshots of everything beneath it with it.
        var doomed = Array(gone.union(changes.deletedIDs))
        while let id = doomed.popLast() {
            doomed += (try snapshots.children(of: id) ?? [:]).keys
            gone.insert(id)
        }
        // A stale id shares its children with the folder's current id, so only its own snapshot goes.
        update.remove = gone.union(stale)
        for id in gone { update.set[id] = nil; update.unset[id] = nil }
        try snapshots.stage(update, reaching: current.data)
        changes.deletedIDs.subtract(changes.updated.map(\.fileID))
        return changes
    }

    private func diff(_ items: [DriveItem], against folderID: String, into changes: inout ChangeSet, _ update: inout SnapshotUpdate) throws {
        let before = try snapshots.children(of: folderID) ?? [:]
        // The server raises an item's sync id on every change. A listed id below the stored one is
        // a listing taken before a change this Mac has since noted, so it is not a server change.
        let changed = items.filter { (before[$0.fileID] ?? .min) < $0.syncID }
        let gone = Set(before.keys).subtracting(items.map(\.fileID))
        changes.updated += changed
        changes.deletedIDs.formUnion(gone)
        // Only what changed is staged. A whole listing would undo items this Mac notes before it applies.
        if !changed.isEmpty { update.set[folderID] = Dictionary(changed.map { ($0.fileID, $0.syncID) }, uniquingKeysWith: { $1 }) }
        if !gone.isEmpty { update.unset[folderID] = gone }
    }

    private static func anchor(of tops: [DriveItem]) -> SyncAnchor {
        SyncAnchor(changeIDs: Dictionary(tops.map { ($0.fileID, $0.changeID) }, uniquingKeysWith: { $1 }))
    }
}
