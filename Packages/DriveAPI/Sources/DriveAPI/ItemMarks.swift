import Foundation

/// Which items are starred or labelled, as of one check. Stars and labels do not move the server's
/// change counters, so the only way to notice one set elsewhere is to compare two of these.
public struct ItemMarks: Codable, Equatable, Sendable {
    public struct Mark: Codable, Equatable, Sendable {
        public var starred: Bool
        public var labelIDs: Set<String>

        public init(starred: Bool, labelIDs: Set<String>) {
            self.starred = starred
            self.labelIDs = labelIDs
        }
    }

    public var byItem: [String: Mark]

    public init(byItem: [String: Mark]) {
        self.byItem = byItem
    }

    /// From the starred listing and one listing per label.
    public init(starred: [DriveItem], labelled: [String: [DriveItem]]) {
        var marks: [String: Mark] = [:]
        for item in starred { marks[item.fileID, default: Mark(starred: false, labelIDs: [])].starred = true }
        for (labelID, items) in labelled {
            for item in items { marks[item.fileID, default: Mark(starred: false, labelIDs: [])].labelIDs.insert(labelID) }
        }
        byItem = marks
    }

    /// Ids of the items whose star or labels differ between the two checks.
    public func changed(since old: ItemMarks) -> Set<String> {
        Set(byItem.keys).union(old.byItem.keys).filter { byItem[$0] != old.byItem[$0] }
    }

    public static func load(from file: URL) -> ItemMarks? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ItemMarks.self, from: $0) }
    }

    public func save(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
