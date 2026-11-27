import Foundation

public struct DriveCapabilities: Equatable, Sendable, Codable {
    public var canRead, canWrite, canRename, canDelete, canOrganize, canDownload: Bool

    public init(canRead: Bool, canWrite: Bool, canRename: Bool, canDelete: Bool, canOrganize: Bool, canDownload: Bool) {
        self.canRead = canRead
        self.canWrite = canWrite
        self.canRename = canRename
        self.canDelete = canDelete
        self.canOrganize = canOrganize
        self.canDownload = canDownload
    }

    enum CodingKeys: String, CodingKey {
        case canRead = "can_read", canWrite = "can_write", canRename = "can_rename"
        case canDelete = "can_delete", canOrganize = "can_organize", canDownload = "can_download"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: key) ?? false }
        try self.init(
            canRead: flag(.canRead), canWrite: flag(.canWrite), canRename: flag(.canRename),
            canDelete: flag(.canDelete), canOrganize: flag(.canOrganize), canDownload: flag(.canDownload))
    }
}

/// A Drive label, which the user puts on items to group them.
public struct DriveLabel: Equatable, Hashable, Sendable, Decodable {
    public var id: String
    public var name: String
    /// As `#rrggbb`.
    public var color: String

    public init(id: String, name: String, color: String) {
        self.id = id
        self.name = name
        self.color = color
    }

    enum CodingKeys: String, CodingKey { case id = "label_id", name, color }
}

/// One saved version of a file.
public struct DriveVersion: Equatable, Sendable, Decodable, Identifiable {
    public var id: String
    public var size: Int64
    public var modified: Date
    public var editor: String

    enum CodingKeys: String, CodingKey { case id = "version_id", size, modified = "modified_time", editor = "editor_display_name" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        modified = Date(timeIntervalSince1970: try c.decodeIfPresent(TimeInterval.self, forKey: .modified) ?? 0)
        editor = try c.decodeIfPresent(String.self, forKey: .editor) ?? ""
    }
}

/// One file or folder as the Drive web API reports it.
public struct DriveItem: Equatable, Sendable {
    public var fileID: String
    public var parentID: String
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    /// MD4 of the content as hex. Empty for folders.
    public var hash: String
    /// Change number of this item's own last change.
    public var syncID: Int64
    public var maxID: Int64
    /// Counter of the whole top-level folder. Rises on every change, deletes included.
    public var changeID: Int64
    public var modified: Date
    public var created: Date
    public var capabilities: DriveCapabilities
    /// True for an item in the Drive trash. The server still returns such an item by id.
    public var isRemoved = false
    public var isStarred = false
    /// True when this account shares the item with others, by link or with named users.
    public var isShared = false
    /// The id the server uses in web links to this item.
    public var permanentLink = ""
    public var labels: [DriveLabel] = []

    public init(
        fileID: String, parentID: String, name: String, isDirectory: Bool, size: Int64, hash: String,
        syncID: Int64, maxID: Int64, changeID: Int64, modified: Date, created: Date, capabilities: DriveCapabilities
    ) {
        self.fileID = fileID
        self.parentID = parentID
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.hash = hash
        self.syncID = syncID
        self.maxID = maxID
        self.changeID = changeID
        self.modified = modified
        self.created = created
        self.capabilities = capabilities
    }

    /// Where a Synology Office document opens for editing. Nil for anything else.
    public func browserURL(server: URL) -> URL? {
        guard isOfficeDocument, !permanentLink.isEmpty else { return nil }
        return server.appendingPathComponent("oo/r/\(permanentLink)")
    }

    public var isOfficeDocument: Bool {
        ["odoc", "osheet", "oslides"].contains((name as NSString).pathExtension.lowercased())
    }
}

extension DriveItem: Decodable {
    enum CodingKeys: String, CodingKey {
        case fileID = "file_id", parentID = "parent_id", name, type, size, hash
        case syncID = "sync_id", maxID = "max_id", changeID = "change_id"
        case modified = "modified_time", created = "created_time", capabilities, removed, starred, labels, shared, advShared = "adv_shared", permanentLink = "permanent_link"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            fileID: c.decode(String.self, forKey: .fileID),
            parentID: c.decode(String.self, forKey: .parentID),
            name: c.decode(String.self, forKey: .name),
            isDirectory: c.decode(String.self, forKey: .type) == "dir",
            size: c.decode(Int64.self, forKey: .size),
            hash: c.decodeIfPresent(String.self, forKey: .hash) ?? "",
            syncID: c.decode(Int64.self, forKey: .syncID),
            maxID: c.decode(Int64.self, forKey: .maxID),
            changeID: c.decode(Int64.self, forKey: .changeID),
            modified: Date(timeIntervalSince1970: c.decode(TimeInterval.self, forKey: .modified)),
            created: Date(timeIntervalSince1970: c.decode(TimeInterval.self, forKey: .created)),
            capabilities: c.decode(DriveCapabilities.self, forKey: .capabilities))
        isRemoved = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        let sharedWithUsers = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        let sharedByLink = try c.decodeIfPresent(Bool.self, forKey: .advShared) ?? false
        isShared = sharedWithUsers || sharedByLink
        permanentLink = try c.decodeIfPresent(String.self, forKey: .permanentLink) ?? ""
        labels = try c.decodeIfPresent([DriveLabel].self, forKey: .labels) ?? []
    }
}
