import Foundation

/// A small text log both the app and the extension write to, so a problem can be exported and
/// read later. The system log is not readable from inside the sandbox. Callers keep file names
/// and ids out of the messages.
public struct DiagnosticLog: Sendable {
    let file: URL
    let source: String
    let maxBytes: Int

    public init(file: URL, source: String, maxBytes: Int = 512 * 1024) {
        self.file = file
        self.source = source
        self.maxBytes = maxBytes
    }

    /// Never throws. A log that cannot be written must not break the operation it describes.
    public func write(_ message: String, at date: Date = Date()) {
        let stamp = ISO8601DateFormatter().string(from: date)
        let line = Data("\(stamp) \(source) \(message.replacingOccurrences(of: "\n", with: " "))\n".utf8)
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        flock(descriptor, LOCK_EX)
        defer { flock(descriptor, LOCK_UN) }
        try? handle.write(contentsOf: line)
        guard let size = try? handle.seekToEnd(), size > UInt64(maxBytes) else { return }
        // Keep the newer half, starting at a line boundary.
        try? handle.seek(toOffset: 0)
        guard let all = try? handle.readToEnd() else { return }
        var tail = all.suffix(maxBytes / 2)
        if let newline = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: newline)...] }
        try? handle.truncate(atOffset: 0)
        try? handle.write(contentsOf: tail)
    }
}
