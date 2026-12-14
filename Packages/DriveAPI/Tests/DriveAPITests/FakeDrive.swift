import Foundation
@testable import DriveAPI

/// An in-memory Drive that numbers changes the way the real server does: one counter per
/// top-level folder, raised on every change, deletes included.
final class FakeDrive: DriveService, @unchecked Sendable {
    private var items: [String: DriveItem] = [:]
    private var tops: [String] = []
    private var counters: [String: Int64] = [:]
    private var nextID = 1000
    private(set) var listed: [String] = []
    private let lock = NSLock()
    private var running = 0
    /// How long each listing takes, to make overlapping calls visible.
    var listDelay: TimeInterval = 0
    private(set) var maxConcurrentListings = 0
    /// Listing one of these folders throws the given error.
    var failing: [String: DriveError] = [:]
    /// Runs once, after the next listing is taken and before it is returned. Whatever it changes
    /// is missing from that listing.
    var afterNextListing: (() async throws -> Void)?

    @discardableResult
    func addTop(_ name: String, counter: Int64 = 1) -> String {
        let id = newID()
        items[id] = .stub(id: id, name: name, dir: true, sync: 1)
        tops.append(id)
        counters[id] = counter
        return id
    }

    func removeTop(_ id: String) {
        tops.removeAll { $0 == id }
        drop(id)
    }

    @discardableResult
    func add(_ name: String, in parent: String, dir: Bool = false) -> String {
        let id = newID()
        items[id] = .stub(id: id, parent: parent, name: name, dir: dir, sync: bump(parent))
        return id
    }

    func edit(_ id: String) {
        items[id]!.syncID = bump(id)
    }

    func remove(_ id: String) {
        _ = bump(id)
        drop(id)
    }

    /// The real server gives a moved item a new id.
    @discardableResult
    func move(_ id: String, to parent: String) -> String {
        let old = items[id]!
        drop(id)
        return add(old.name, in: parent, dir: old.isDirectory)
    }

    /// Old ids the server still answers for, each with the id the folder has now.
    private var aliases: [String: String] = [:]

    /// The real server gives a folder put back from the trash a new id, and keeps answering
    /// listings of the old one with the same children.
    @discardableResult
    func reidentify(_ id: String) -> String {
        var folder = items.removeValue(forKey: id)!
        folder.fileID = newID()
        folder.syncID = bump(folder.parentID)
        items[folder.fileID] = folder
        for child in items.values where child.parentID == id { items[child.fileID]!.parentID = folder.fileID }
        aliases[id] = folder.fileID
        return folder.fileID
    }

    private func newID() -> String {
        nextID += 1
        return String(nextID)
    }

    private func top(of id: String) -> String {
        var current = id
        while let parent = items[current]?.parentID, parent != "0" { current = parent }
        return current
    }

    private func bump(_ id: String) -> Int64 {
        let top = top(of: id)
        counters[top]! += 1
        return counters[top]!
    }

    private func drop(_ id: String) {
        for child in items.values where child.parentID == id { drop(child.fileID) }
        items[id] = nil
    }

    func topLevelFolders() async throws -> [DriveItem] {
        tops.map {
            var item = items[$0]!
            item.changeID = counters[$0]!
            return item
        }
    }

    func item(id: String) async throws -> DriveItem {
        guard let item = items[id] else { throw DriveError.notFound }
        return item
    }

    func children(of id: String) async throws -> [DriveItem] {
        lock.withLock {
            listed.append(id)
            running += 1
            maxConcurrentListings = max(maxConcurrentListings, running)
        }
        defer { lock.withLock { running -= 1 } }
        if listDelay > 0 { try await Task.sleep(for: .seconds(listDelay)) }
        let (listing, after) = try lock.withLock {
            if let error = failing[id] { throw error }
            let id = aliases[id] ?? id
            guard items[id] != nil else { throw DriveError.notFound }
            defer { afterNextListing = nil }
            return (items.values.filter { $0.parentID == id }.sorted { $0.fileID < $1.fileID }, afterNextListing)
        }
        try await after?()
        return listing
    }

    func download(id: String, expectedSize: Int64, to destination: URL) async throws { throw DriveError.server(code: -1) }
    func createFolder(name: String, parentID: String) async throws -> DriveItem { throw DriveError.server(code: -1) }
    func upload(fileURL: URL, name: String, parentID: String, replacingID: String?) async throws -> DriveItem { throw DriveError.server(code: -1) }
    func rename(id: String, to name: String) async throws -> DriveItem { throw DriveError.server(code: -1) }
    func move(id: String, toParentID: String) async throws -> DriveItem { throw DriveError.server(code: -1) }
    func delete(id: String) async throws { throw DriveError.server(code: -1) }
}
