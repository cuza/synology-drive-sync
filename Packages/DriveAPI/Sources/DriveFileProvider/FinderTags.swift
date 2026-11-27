import DriveAPI
import Foundation

/// Converts between Drive labels and Finder tags, in the format the system hands to a File Provider
/// extension. Colours are numbered 0 to 7.
public enum FinderTags {
    public struct Tag: Equatable, Sendable {
        public var name: String
        public var colorIndex: Int

        public init(name: String, colorIndex: Int) {
            self.name = name
            self.colorIndex = colorIndex
        }
    }

    /// Finder's tag colours in its own numbering. 0 is "no colour" and is drawn grey here.
    private static let palette: [(index: Int, hex: String)] = [
        (1, "#8e8e93"), (2, "#34c759"), (3, "#af52de"), (4, "#007aff"), (5, "#ffcc00"), (6, "#ff3b30"), (7, "#ff9500"),
    ]

    /// The system's format is a keyed archive of `{"v": 1, "t": [[name, colour], …]}`.
    public static func data(for labels: [DriveLabel]) -> Data? {
        guard !labels.isEmpty else { return nil }
        let tags = labels.map { [$0.name, colorIndex(forHex: $0.color)] as [Any] }
        return try? NSKeyedArchiver.archivedData(withRootObject: ["v": 1, "t": tags] as NSDictionary, requiringSecureCoding: true)
    }

    public static func tags(in data: Data?) -> [Tag] {
        let allowed = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self]
        guard let data, let root = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: allowed, from: data) as? [String: Any],
              let list = root["t"] as? [[Any]]
        else { return [] }
        return list.compactMap { entry in
            guard let name = entry.first as? String, !name.isEmpty else { return nil }
            return Tag(name: name, colorIndex: entry.count > 1 ? (entry[1] as? Int) ?? 0 : 0)
        }
    }

    /// The Finder colour nearest to a `#rrggbb` value, or 0 when the value cannot be read.
    public static func colorIndex(forHex hex: String) -> Int {
        guard let target = rgb(hex) else { return 0 }
        func distance(_ other: String) -> Int {
            let o = rgb(other)!
            return (o.0 - target.0) * (o.0 - target.0) + (o.1 - target.1) * (o.1 - target.1) + (o.2 - target.2) * (o.2 - target.2)
        }
        return palette.min { distance($0.hex) < distance($1.hex) }!.index
    }

    public static func hex(forColorIndex index: Int) -> String {
        palette.first { $0.index == index }?.hex ?? palette[0].hex
    }

    private static func rgb(_ hex: String) -> (Int, Int, Int)? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return (value >> 16, (value >> 8) & 0xff, value & 0xff)
    }

    /// What has to change on the server so the item's labels match its Finder tags. `current` are
    /// the labels on the item, `known` every label the user has. A tag with no label of that name
    /// needs a new label.
    public static func changes(tags: [Tag], current: [DriveLabel], known: [DriveLabel]) -> (add: [DriveLabel], remove: [DriveLabel], create: [Tag]) {
        func key(_ name: String) -> String { name.lowercased() }
        let wanted = Set(tags.map { key($0.name) })
        let have = Set(current.map { key($0.name) })
        let add = known.filter { wanted.contains(key($0.name)) && !have.contains(key($0.name)) }
        let remove = current.filter { !wanted.contains(key($0.name)) }
        let knownNames = Set(known.map { key($0.name) })
        let create = tags.filter { !knownNames.contains(key($0.name)) }
        return (add, remove, create)
    }
}
