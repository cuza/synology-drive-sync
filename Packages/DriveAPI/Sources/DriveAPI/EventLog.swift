import Foundation

/// Something the user should hear about. The extension records it, the app shows it.
public struct SyncEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case operationFailed, conflictedCopy }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// "upload", "download", "rename", "move", "delete" or "create", for a failed operation.
    public var operation: String?
    /// The `DriveError` case name, or "other".
    public var errorKind: String?
    /// The file the event is about: the conflicted copy, or the item an operation failed on.
    /// Names stay on this Mac. The exported diagnostics leave them out.
    public var name: String?

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, operation: String? = nil, errorKind: String? = nil, name: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.operation = operation
        self.errorKind = errorKind
        self.name = name
    }

    /// One line a person can act on: what could not be done, to which file, and why.
    public var sentence: String {
        switch kind {
        case .conflictedCopy:
            return "A conflicted copy was saved as \(name ?? "a new file")."
        case .operationFailed:
            let reasons = [
                "unreachable": "the NAS could not be reached",
                "notFound": "it is no longer on the NAS",
                "quotaExceeded": "the NAS is out of space",
                "permissionDenied": "the NAS refused permission",
                "notAuthenticated": "sign-in is needed",
                "nameConflict": "the name is already taken",
                "payloadTooLarge": "the file is too large for the connection",
            ]
            let what = "Couldn't \(operation ?? "change") \(name ?? "a file")"
            guard let reason = reasons[errorKind ?? ""] else { return what + "." }
            return "\(what): \(reason)."
        }
    }

    /// The problems worth showing: from the last day, each distinct one once with how often it
    /// happened and when it last did, newest first.
    public static func problemsToShow(_ events: [SyncEvent], now: Date = Date(), limit: Int) -> [(event: SyncEvent, count: Int)] {
        var latest: [String: (event: SyncEvent, count: Int)] = [:]
        for event in events where event.date > now.addingTimeInterval(-86_400) {
            let key = event.sentence
            if let seen = latest[key] {
                latest[key] = (event.date > seen.event.date ? event : seen.event, seen.count + 1)
            } else {
                latest[key] = (event, 1)
            }
        }
        return Array(latest.values.sorted { $0.event.date > $1.event.date }.prefix(limit))
    }
}

/// The last few events, one JSON object per line. The app and the extension both use the file.
/// A writer holds a lock on a separate lock file and replaces the log with a rename, so a reader
/// needs no lock and a failed write leaves the old log in place.
public struct EventLog: Sendable {
    let file: URL
    let limit: Int

    public init(file: URL, limit: Int = 50) {
        self.file = file
        self.limit = limit
    }

    public func append(_ event: SyncEvent) throws {
        try locked {
            // A log that exists but cannot be read stops the append, so its events are not replaced.
            var lines = Self.lines(FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data())
            lines.append(try Self.encoder.encode(event))
            try replace(with: lines.suffix(limit).reduce(into: Data()) { $0.append($1); $0.append(0x0A) })
        }
    }

    /// Oldest first. A line that does not decode is skipped.
    public func read() -> [SyncEvent] {
        Self.lines((try? Data(contentsOf: file)) ?? Data()).compactMap { try? Self.decoder.decode(SyncEvent.self, from: $0) }
    }

    public func clear() throws {
        try locked { try replace(with: Data()) }
    }

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    /// Only lines that decode are carried over, so a damaged line is dropped at the next append.
    private static func lines(_ data: Data) -> [Data] {
        data.split(separator: 0x0A).map { Data($0) }.filter { (try? decoder.decode(SyncEvent.self, from: $0)) != nil }
    }

    /// Writes the new contents beside the log and renames them over it. Call with the lock held,
    /// which also keeps the temporary name free for one writer.
    private func replace(with data: Data) throws {
        let temporary = file.path + ".tmp"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temporary, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        let descriptor = open(file.path + ".lock", O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        return try work()
    }
}
