import Foundation

/// Settings shared by the app and the extension, stored in the app group's defaults.
public struct Preferences: @unchecked Sendable {
    public static let allowedIntervals: [TimeInterval] = [15, 30, 60, 300]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Top-level folders the user chose not to show in Finder.
    public var hiddenFolderIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "hiddenFolderIDs") ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: "hiddenFolderIDs") }
    }

    /// Items the user wants downloaded at all times.
    public var keptItemIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "keptItemIDs") ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: "keptItemIDs") }
    }

    /// Seconds between checks for server changes. A stored value outside the allowed list counts
    /// as the default, so a damaged value cannot make the app poll in a tight loop.
    public var checkInterval: TimeInterval {
        get {
            let stored = defaults.double(forKey: "checkInterval")
            return Self.allowedIntervals.contains(stored) ? stored : 30
        }
        nonmutating set { defaults.set(newValue, forKey: "checkInterval") }
    }

    /// Whether a downloaded file that changed on the server loses its local copy right away.
    public var evictChangedFiles: Bool {
        get { defaults.object(forKey: "evictChangedFiles") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "evictChangedFiles") }
    }

    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "notificationsEnabled") }
    }

    /// Trashed items the user emptied from the Mac's Trash. They stay in the NAS trash, where
    /// only the NAS deletes for good, and are no longer listed on this Mac.
    public var dismissedTrashIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "dismissedTrashIDs") ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: "dismissedTrashIDs") }
    }

    /// The trashed items to list on this Mac. Ids that left the NAS trash are forgotten.
    // ponytail: pruned against the trash listings passed in, so call it once with every
    // top-level folder's trash together.
    public func trashToShow(_ trashed: [DriveItem]) -> [DriveItem] {
        let dismissed = dismissedTrashIDs
        let still = dismissed.intersection(trashed.map(\.fileID))
        if still != dismissed { dismissedTrashIDs = still }
        return trashed.filter { !still.contains($0.fileID) }
    }

    /// Removes every stored value, so each setting reads as its default again.
    public func reset() {
        for key in ["hiddenFolderIDs", "keptItemIDs", "dismissedTrashIDs", "checkInterval", "evictChangedFiles", "notificationsEnabled"] {
            defaults.removeObject(forKey: key)
        }
    }

    /// The top-level folders to show. If every folder is hidden the first one stays, because an
    /// empty drive looks broken.
    public func visible(_ all: [DriveItem]) -> [DriveItem] {
        let hidden = hiddenFolderIDs
        let shown = all.filter { !hidden.contains($0.fileID) }
        return shown.isEmpty ? Array(all.prefix(1)) : shown
    }

    /// Whether to drop the local copy of an item that changed on the server. Never for a folder,
    /// which would evict everything in it, and never for an item the user keeps downloaded.
    /// `ancestorIDs` are the folders the item sits in. A file inside a kept folder is kept too.
    public func shouldEvict(_ item: DriveItem, ancestorIDs: [String] = []) -> Bool {
        evictChangedFiles && !item.isDirectory && keptItemIDs.isDisjoint(with: [item.fileID] + ancestorIDs)
    }
}
