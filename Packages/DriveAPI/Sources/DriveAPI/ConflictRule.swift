import Foundation

public enum UploadDecision: Equatable, Sendable {
    case overwrite
    case conflictCopy(name: String)
}

/// Decides what to do with a local edit. `baseHash` is the content hash the edit started from,
/// `serverHash` the hash the server has now. If they differ, someone else changed the file, so the
/// local edit is uploaded under a new name and the server's version is left alone. `withTime` adds
/// the time of day, for when the dated name is already taken.
public func decideUpload(baseHash: String, serverHash: String, name: String, host: String, date: Date, calendar: Calendar, withTime: Bool = false) -> UploadDecision {
    guard baseHash != serverHash else { return .overwrite }
    let day = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    var stamp = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    if withTime { stamp += String(format: " %02d.%02d.%02d", day.hour ?? 0, day.minute ?? 0, day.second ?? 0) }
    let suffix = " (conflicted copy \(stamp) \(host))"
    // A leading dot is part of the name, not an extension separator.
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .conflictCopy(name: name + suffix) }
    return .conflictCopy(name: name[..<dot] + suffix + name[dot...])
}

extension DriveItem {
    /// True when this server file is what an upload of the given local file would have produced.
    /// The upload sends the local modification time, so a match means the upload already happened
    /// and only its reply was lost.
    public func matchesLocalFile(size: Int64, modified: Date) -> Bool {
        !isDirectory && self.size == size
            && Int(self.modified.timeIntervalSince1970) == Int(modified.timeIntervalSince1970)
    }
}
