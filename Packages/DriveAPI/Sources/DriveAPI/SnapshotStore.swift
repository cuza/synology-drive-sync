import Foundation

/// Remembers, for each folder the system has listed, its child ids and their `sync_id`s.
/// The change walker compares a fresh listing with this to find updates and deletions.
public protocol SnapshotStore: Sendable {
    /// Nil when the folder was never listed.
    func children(of folderID: String) throws -> [String: Int64]?
    func setChildren(_ children: [String: Int64], of folderID: String) throws
    func folderIDs() throws -> [String]
    func remove(folderIDs: Set<String>) throws
    func removeAll() throws
    /// Holds a change walk's snapshot updates until the system shows it received that walk's
    /// result, by asking for changes from `anchor`.
    func stage(_ update: SnapshotUpdate, reaching anchor: Data) throws
    /// Applies the staged update if `anchor` is the one it was staged for. Drops it otherwise,
    /// because the system is asking again from an earlier point.
    func resolveStage(reached anchor: Data) throws
}

/// What a change walk found, as changes per folder rather than whole listings. It is applied over
/// the snapshots as they are when it resolves, so an item this Mac noted after the walk listed its
/// folder is kept.
public struct SnapshotUpdate: Codable, Equatable, Sendable {
    /// Children added or changed, per folder.
    public var set: [String: [String: Int64]]
    /// Children gone, per folder.
    public var unset: [String: Set<String>]
    /// Folders whose snapshots are dropped.
    public var remove: Set<String>

    public init(set: [String: [String: Int64]] = [:], unset: [String: Set<String>] = [:], remove: Set<String> = []) {
        self.set = set
        self.unset = unset
        self.remove = remove
    }
}

// ponytail: one JSON file per folder, move to SQLite if a drive passes about 100k listed folders
public struct FileSnapshotStore: SnapshotStore {
    private static let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ folderID: String) -> URL {
        directory.appendingPathComponent(folderID.addingPercentEncoding(withAllowedCharacters: Self.safe)! + ".json")
    }

    public func children(of folderID: String) throws -> [String: Int64]? {
        guard let data = try? Data(contentsOf: file(folderID)) else { return nil }
        return try? JSONDecoder().decode([String: Int64].self, from: data)
    }

    public func setChildren(_ children: [String: Int64], of folderID: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(children).write(to: file(folderID), options: .atomic)
    }

    public func folderIDs() throws -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { String($0.dropLast(5)).removingPercentEncoding }
    }

    public func remove(folderIDs: Set<String>) throws {
        for id in folderIDs { try? FileManager.default.removeItem(at: file(id)) }
    }

    private struct Staged: Codable {
        var anchor: Data
        var update: SnapshotUpdate
    }

    /// Folder files are percent-encoded and never contain an underscore, so this name cannot collide.
    private var stageFile: URL { directory.appendingPathComponent("_staged") }

    public func stage(_ update: SnapshotUpdate, reaching anchor: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(Staged(anchor: anchor, update: update)).write(to: stageFile, options: .atomic)
    }

    public func resolveStage(reached anchor: Data) throws {
        guard let data = try? Data(contentsOf: stageFile) else { return }
        try? FileManager.default.removeItem(at: stageFile)
        guard let staged = try? JSONDecoder().decode(Staged.self, from: data), staged.anchor == anchor else { return }
        for folderID in Set(staged.update.set.keys).union(staged.update.unset.keys) {
            var children = try self.children(of: folderID) ?? [:]
            // The higher sync id is the newer one. A staged id must not undo a later local change.
            children.merge(staged.update.set[folderID] ?? [:]) { max($0, $1) }
            for id in staged.update.unset[folderID] ?? [] { children[id] = nil }
            try setChildren(children, of: folderID)
        }
        try remove(folderIDs: staged.update.remove)
    }

    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
