import Foundation

/// Stars, labels and versions. These calls do not move the change counters, so the change walk
/// never sees their effects.
extension DriveClient {
    private static let labelsAPI = "SYNO.SynologyDrive.Labels"
    private static let revisionsAPI = "SYNO.SynologyDrive.Revisions"

    private struct List<Element: Decodable>: Decodable { var items: [Element] }

    private static func idList(_ ids: [String]) -> String {
        "[" + ids.map { Transport.quote("id:\($0)") }.joined(separator: ",") + "]"
    }

    public func setStarred(_ starred: Bool, ids: [String]) async throws {
        _ = try await caller.call(api: Self.files, method: "star", version: 2, params: [
            "files": Self.idList(ids), "starred": starred ? "true" : "false",
        ])
    }

    public func labels() async throws -> [DriveLabel] {
        let data = try await caller.call(api: Self.labelsAPI, method: "list", version: 1, params: [:])
        return try Transport.decode(List<DriveLabel>.self, from: data, api: Self.labelsAPI).items
    }

    public func createLabel(name: String, color: String) async throws -> DriveLabel {
        let data = try await caller.call(api: Self.labelsAPI, method: "create", version: 1, params: [
            "name": Transport.quote(name), "color": Transport.quote(color),
        ])
        return try Transport.decode(DriveLabel.self, from: data, api: Self.labelsAPI)
    }

    /// Puts a label on items or takes it off. The server calls taking it off "delete".
    public func setLabel(_ labelID: String, on ids: [String], present: Bool) async throws {
        let change = #"[{"action":"\#(present ? "add" : "delete")","label_id":\#(Transport.quote(labelID))}]"#
        _ = try await caller.call(api: Self.files, method: "label", version: 2, params: ["files": Self.idList(ids), "labels": change])
    }

    // ponytail: the first 1000 only. Page like `children(of:)` if someone stars or labels more.
    public func starredItems() async throws -> [DriveItem] {
        let data = try await caller.call(api: Self.files, method: "list_starred", version: 2, params: ["offset": "0", "limit": "1000"])
        return try Transport.decode(List<DriveItem>.self, from: data, api: Self.files).items
    }

    public func items(labelled labelID: String) async throws -> [DriveItem] {
        let data = try await caller.call(api: Self.files, method: "list_labelled", version: 2, params: [
            "label_id": Transport.quote(labelID), "offset": "0", "limit": "1000",
        ])
        return try Transport.decode(List<DriveItem>.self, from: data, api: Self.files).items
    }

    /// Newest first.
    public func versions(of id: String) async throws -> [DriveVersion] {
        let data = try await caller.call(api: Self.revisionsAPI, method: "list", version: 1, params: ["path": Transport.quote("id:\(id)")])
        return try Transport.decode(List<DriveVersion>.self, from: data, api: Self.revisionsAPI).items
    }

    private static let sharingAPI = "SYNO.SynologyDrive.AdvanceSharing"

    /// The item's public link with its options, or nil when it has none.
    public func publicLink(for id: String) async throws -> PublicLink? {
        do {
            let data = try await caller.call(api: Self.sharingAPI, method: "get", version: 1, params: ["path": Transport.quote("id:\(id)")])
            return try Transport.decode(PublicLink.self, from: data, api: Self.sharingAPI)
        } catch DriveError.server(code: 1036) {
            // 1036 means the item has no link yet.
            return nil
        }
    }

    /// Makes a public link. New links are view-only, have no password and do not expire.
    public func createPublicLink(for id: String) async throws -> PublicLink {
        let data = try await caller.call(api: Self.sharingAPI, method: "create", version: 1, params: ["path": Transport.quote("id:\(id)")])
        return try Transport.decode(PublicLink.self, from: data, api: Self.sharingAPI)
    }

    /// Saves a link's options. The server wants the whole set each time.
    public func update(_ link: PublicLink, of id: String) async throws {
        _ = try await caller.call(api: Self.sharingAPI, method: "update", version: 1, params: [
            "path": Transport.quote("id:\(id)"), "sharing_link": Transport.quote(link.linkID), "role": Transport.quote(link.role.rawValue),
            "due_date": String(Int(link.expires?.timeIntervalSince1970 ?? 0)), "protect_password": Transport.quote(link.password),
        ])
    }

    public func removePublicLink(_ linkID: String, of id: String) async throws {
        _ = try await caller.call(api: Self.sharingAPI, method: "delete", version: 1, params: [
            "path": Transport.quote("id:\(id)"), "sharing_link": Transport.quote(linkID),
        ])
    }

    /// The address of the item's public link, making one when it has none.
    public func shareLink(for id: String) async throws -> URL {
        if let link = try await publicLink(for: id) { return link.url }
        return try await createPublicLink(for: id).url
    }

    /// Everything this account shares with others, by link or with named users.
    public func sharedWithOthers() async throws -> [DriveItem] {
        let data = try await caller.call(api: Self.files, method: "shared_with_others", version: 2, params: ["offset": "0", "limit": "1000"])
        return try Transport.decode(List<DriveItem>.self, from: data, api: Self.files).items
    }

    /// The files this account touched last, newest first.
    public func recentItems(limit: Int) async throws -> [DriveItem] {
        let data = try await caller.call(api: Self.files, method: "recent", version: 2, params: ["offset": "0", "limit": String(limit)])
        return try Transport.decode(List<DriveItem>.self, from: data, api: Self.files).items
    }

    /// Searches My Drive on the server, including files that are not downloaded.
    // ponytail: My Drive only, first 50 hits. Add team folders and paging if the search window needs them.
    public func search(_ keyword: String) async throws -> [DriveItem] {
        let data = try await caller.call(api: Self.files, method: "search", version: 2, params: [
            "keyword": Transport.quote(keyword), "location": Transport.quote("mydrive"), "offset": "0", "limit": "50",
        ])
        return try Transport.decode(List<DriveItem>.self, from: data, api: Self.files).items
    }

    public func storageUse() async throws -> DriveStorage {
        let api = "SYNO.SynologyDrive.DBUsage"
        return try Transport.decode(DriveStorage.self, from: try await caller.call(api: api, method: "get", version: 1, params: [:]), api: api)
    }
}

/// Free and total space of the volume the user's Drive lives on, in bytes.
public struct VolumeSpace: Equatable, Sendable {
    public var free: Int64
    public var total: Int64

    public init(free: Int64, total: Int64) {
        self.free = free
        self.total = total
    }

    /// The volume as three slices for a bar: Drive's own data, everything else in use, and free space.
    public func parts(driveUses: Int64) -> (drive: Int64, other: Int64, free: Int64) {
        let drive = min(max(driveUses, 0), total)
        return (drive, max(total - free - drive, 0), free)
    }
}

extension DriveClient {
    /// Read from File Station, which reports the volume behind each shared folder. My Drive lives
    /// in the user's home folder, so the home share's volume is the one that counts.
    public func volumeSpace() async throws -> VolumeSpace {
        struct Shares: Decodable {
            struct Share: Decodable {
                struct Additional: Decodable {
                    struct Volume: Decodable { var freespace: Int64; var totalspace: Int64 }
                    var volume_status: Volume?
                }
                var name: String
                var additional: Additional?
            }
            var shares: [Share]
        }
        let api = "SYNO.FileStation.List"
        let data = try await caller.call(api: api, method: "list_share", version: 2, params: ["additional": #"["volume_status"]"#])
        let shares = try Transport.decode(Shares.self, from: data, api: api).shares.filter { $0.additional?.volume_status != nil }
        guard let volume = (shares.first { $0.name.hasPrefix("home") } ?? shares.first)?.additional?.volume_status else {
            throw DriveError.notFound
        }
        return VolumeSpace(free: volume.freespace, total: volume.totalspace)
    }
}

/// How much space Drive uses on the NAS, in bytes.
public struct DriveStorage: Equatable, Sendable, Decodable {
    public var files: Int64
    public var database: Int64
    public var office: Int64
    public var total: Int64 { files + database + office }

    enum CodingKeys: String, CodingKey { case files = "repo_size", database = "database_size", office = "office_size" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func size(_ key: CodingKeys) -> Int64 {
            if let number = try? c.decode(Int64.self, forKey: key) { return number }
            if let number = try? c.decode(Double.self, forKey: key) { return Int64(number) }
            return (try? c.decode(String.self, forKey: key)).flatMap(Int64.init) ?? 0
        }
        files = size(.files)
        database = size(.database)
        office = size(.office)
    }
}

/// A link that lets anyone who holds it reach an item, with what they may do.
public struct PublicLink: Equatable, Sendable, Decodable {
    public enum Role: String, Sendable, CaseIterable, Decodable {
        /// View and download.
        case viewer
        /// View only, with no download or copy.
        case previewer
        case commenter
        case editor
    }

    public var linkID: String
    public var url: URL
    public var role: Role
    /// Nil when the link never expires.
    public var expires: Date?
    /// Empty when the link has no password.
    public var password: String

    public init(linkID: String, url: URL, role: Role, expires: Date?, password: String) {
        self.linkID = linkID
        self.url = url
        self.role = role
        self.expires = expires
        self.password = password
    }

    enum CodingKeys: String, CodingKey { case linkID = "sharing_link", url, role, due = "due_date", password = "protect_password" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        linkID = try c.decode(String.self, forKey: .linkID)
        guard let address = URL(string: try c.decode(String.self, forKey: .url)) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "not a URL")
        }
        url = address
        role = (try? c.decode(Role.self, forKey: .role)) ?? .viewer
        let due = try c.decodeIfPresent(TimeInterval.self, forKey: .due) ?? 0
        expires = due > 0 ? Date(timeIntervalSince1970: due) : nil
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
    }
}
