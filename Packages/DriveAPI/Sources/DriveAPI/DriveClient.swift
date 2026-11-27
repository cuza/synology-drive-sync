import CryptoKit
import Foundation

public struct DriveClient: DriveService {
    static let files = "SYNO.SynologyDrive.Files"
    static let pageSize = 1000

    static let tasks = "SYNO.SynologyDrive.Tasks"

    let caller: APICaller
    let taskPollInterval: Duration
    /// Files larger than this go up in pieces of this size. A proxy in front of the server may cap
    /// the size of one request, and nothing reports that cap in advance, so a piece that is refused
    /// for its size is halved and sent again, down to `minSliceSize`.
    let sliceSize: Int64
    let minSliceSize: Int64

    init(caller: APICaller, taskPollInterval: Duration = .milliseconds(300), sliceSize: Int64 = 32 << 20, minSliceSize: Int64 = 1 << 20) {
        self.caller = caller
        self.taskPollInterval = taskPollInterval
        self.sliceSize = sliceSize
        self.minSliceSize = minSliceSize
    }

    public init(session: Session) {
        self.init(caller: session)
    }

    private struct Page: Decodable {
        var items: [DriveItem]
        var total: Int
    }

    private struct TeamFolderPage: Decodable {
        struct Folder: Decodable {
            var file_id: String
            var name: String
        }
        var items: [Folder]
    }

    func get(path: String) async throws -> DriveItem {
        let data = try await caller.call(api: Self.files, method: "get", version: 3, params: ["path": Transport.quote(path)])
        return try Transport.decode(DriveItem.self, from: data, api: Self.files)
    }

    public func item(id: String) async throws -> DriveItem {
        let item = try await get(path: "id:\(id)")
        if item.isRemoved { throw DriveError.notFound }
        return item
    }

    /// Like `item(id:)`, but an item in the Drive trash is returned too, with `isRemoved` set.
    public func item(id: String, includingTrashed: Bool) async throws -> DriveItem {
        let item = try await get(path: "id:\(id)")
        if item.isRemoved && !includingTrashed { throw DriveError.notFound }
        return item
    }

    /// What is in the Drive trash of one top-level folder, newest first. Each top-level folder
    /// has its own trash.
    // ponytail: the first 1000. Page if a trash ever holds more.
    public func trashedItems(inTopLevel id: String) async throws -> [DriveItem] {
        let api = "SYNO.SynologyDrive.Trash"
        let data = try await caller.call(api: api, method: "list", version: 1, params: [
            "path": Transport.quote("id:\(id)"), "offset": "0", "limit": "1000",
            "sort_by": Transport.quote("recycled_time"), "sort_direction": Transport.quote("desc"),
            "filter": #"{"include_transient":true}"#,
        ])
        return try Transport.decode(Page.self, from: data, api: api).items
    }

    /// Makes an old version the current content. The item keeps its id, and the restored
    /// content is added as the newest version, so nothing is lost.
    public func restoreVersion(_ versionID: String, of id: String) async throws -> DriveItem {
        let api = "SYNO.SynologyDrive.Revisions"
        // "version" restores in place. "autorename" makes a copy and "overwrite" replaces the id.
        let data = try await caller.call(api: api, method: "restore", version: 1, params: [
            "files": #"[{"path":\#(Transport.quote("id:\(id)")),"version_id":\#(Transport.quote(versionID))}]"#,
            "action": Transport.quote("restore"), "conflict_action": Transport.quote("version"),
        ])
        _ = try await waitForTask(startedBy: data)
        return try await item(id: id)
    }

    /// Puts a trashed item back where it was. The server gives it a new id, and a new name if its
    /// old one has been taken meanwhile.
    public func restoreFromTrash(id: String) async throws -> DriveItem {
        let api = "SYNO.SynologyDrive.Revisions"
        let data = try await caller.call(api: api, method: "restore", version: 1, params: [
            "files": #"[{"path":\#(Transport.quote("id:\(id)"))}]"#, "action": Transport.quote("restore"),
            "conflict_action": Transport.quote("autorename"),
        ])
        guard let newID = try await waitForTask(startedBy: data)?.targets?.first?.file_id else { throw DriveError.server(code: 100) }
        return try await item(id: newID)
    }

    public func children(of id: String) async throws -> [DriveItem] {
        var all: [DriveItem] = []
        while true {
            let data = try await caller.call(api: Self.files, method: "list", version: 2, params: [
                "path": Transport.quote("id:\(id)"), "offset": String(all.count),
                "limit": String(Self.pageSize), "filter": "{}",
            ])
            let page = try Transport.decode(Page.self, from: data, api: Self.files)
            all += page.items
            if page.items.isEmpty || all.count >= page.total { return all }
        }
    }

    public func topLevelFolders() async throws -> [DriveItem] {
        var myDrive = try await get(path: "/mydrive")
        myDrive.name = "My Drive"
        let api = "SYNO.SynologyDrive.TeamFolders"
        // ponytail: one page of team folders, add paging if a server has more than 1000
        let data = try await caller.call(api: api, method: "list", version: 1, params: ["offset": "0", "limit": String(Self.pageSize)])
        var tops = [myDrive]
        for folder in try Transport.decode(TeamFolderPage.self, from: data, api: api).items {
            // The team folder list has no counters, so each one needs its own get.
            var item = try await item(id: folder.file_id)
            item.name = folder.name
            tops.append(item)
        }
        return tops
    }

    public func download(id: String, expectedSize: Int64, to destination: URL) async throws {
        let temporary: URL
        do {
            temporary = try await caller.download(api: Self.files, method: "download", version: 2, params: [
                "files": Transport.quote(["id:\(id)"]), "force_download": "true",
            ])
        } catch let error as DriveError {
            throw error
        } catch {
            throw DriveError.unreachable
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int64) ?? -1
        guard size == expectedSize else {
            // A short file means the transfer was cut off.
            try? FileManager.default.removeItem(at: temporary)
            throw DriveError.unreachable
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    public func createFolder(name: String, parentID: String) async throws -> DriveItem {
        let data = try await caller.call(api: Self.files, method: "create", version: 2, params: [
            "path": Transport.quote("id:\(parentID)/\(name)"), "type": Transport.quote("folder"),
            "conflict_action": Transport.quote("stop"),
        ])
        return try Transport.decode(DriveItem.self, from: data, api: Self.files)
    }

    public func upload(fileURL: URL, name: String, parentID: String, replacingID: String?) async throws -> DriveItem {
        // Multipart fields are plain text. The server rejects a JSON-quoted path here.
        var fields = [
            "path": replacingID.map { "id:\($0)" } ?? "id:\(parentID)/\(name)",
            "type": "file",
            "conflict_action": replacingID == nil ? "stop" : "version",
        ]
        if let modified = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            fields["modified_time"] = String(Int(modified.timeIntervalSince1970))
        }
        let size = Int64((try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        func send(_ range: Range<Int64>?, _ headers: [String: String]) async throws -> Data {
            try await caller.upload(api: Self.files, method: "upload", version: 2, fields: fields, fileURL: fileURL, fileName: name,
                                    range: range, headers: headers)
        }
        func halved(_ slice: Int64) throws -> Int64 {
            guard slice / 2 >= minSliceSize else { throw DriveError.payloadTooLarge }
            return slice / 2
        }

        var slice = sliceSize
        if size <= slice {
            do {
                return try Transport.decode(DriveItem.self, from: try await send(nil, [:]), api: Self.files)
            } catch DriveError.payloadTooLarge {
                slice = try halved(slice)
            }
        }

        // Slice upload, as the Drive web UI does it. The server appends each piece to a temporary
        // file named by X-TMP-FILE and answers with how much it holds. The piece marked as the end
        // turns the temporary file into the real one.
        struct Held: Decodable { var uploaded_size: Int64 }
        // The same file gets the same temporary name, so a retry continues where the last try stopped.
        let identity = "\(fields["path"] ?? "")|\(size)|\(fields["modified_time"] ?? "")"
        var temporaryName = String(SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32))
        func headers(end: Bool) -> [String: String] {
            ["X-TYPE-NAME": "SLICEUPLOAD", "X-TMP-FILE": temporaryName, "X-FILE-CHUNK-END": end ? "true" : "false"]
        }
        // An empty piece asks what the server already holds under this name.
        var offset = try Transport.decode(Held.self, from: try await send(0..<0, headers(end: false)), api: Self.files).uploaded_size
        if offset > size {
            // Leftovers from something else. Start over under a name nothing has used.
            temporaryName = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            offset = 0
        }
        while true {
            let end = min(offset + slice, size)
            do {
                let data = try await send(offset..<end, headers(end: end == size))
                if end == size { return try Transport.decode(DriveItem.self, from: data, api: Self.files) }
                let held = try Transport.decode(Held.self, from: data, api: Self.files).uploaded_size
                // A server that does not advance would loop forever.
                guard held > offset else { throw DriveError.server(code: 100) }
                offset = min(held, size)
            } catch DriveError.payloadTooLarge {
                slice = try halved(slice)
            }
        }
    }

    public func rename(id: String, to name: String) async throws -> DriveItem {
        let data = try await caller.call(api: Self.files, method: "update", version: 2, params: [
            "path": Transport.quote("id:\(id)"), "name": Transport.quote(name),
        ])
        return try Transport.decode(DriveItem.self, from: data, api: Self.files)
    }

    public func move(id: String, toParentID: String) async throws -> DriveItem {
        let data = try await caller.call(api: Self.files, method: "move", version: 2, params: [
            "files": Transport.quote(["id:\(id)"]), "to_parent_folder": Transport.quote("id:\(toParentID)"),
            "conflict_action": Transport.quote("stop"),
        ])
        let result = try await waitForTask(startedBy: data)
        // A move gives the item a new id, reported in the finished task.
        guard let newID = result?.targets?.first?.file_id else { throw DriveError.server(code: 100) }
        return try await item(id: newID)
    }

    public func delete(id: String) async throws {
        let data = try await caller.call(api: Self.files, method: "delete", version: 2, params: [
            "files": Transport.quote(["id:\(id)"]), "permanent": "false", "revisions": Transport.quote(""),
        ])
        _ = try await waitForTask(startedBy: data)
    }

    private struct TaskStart: Decodable { var async_task_id: String }

    private struct TaskState: Decodable {
        struct Result: Decodable {
            struct Failure: Decodable { var code: Int? }
            struct Target: Decodable { var file_id: String }
            var errors: [Failure]?
            var targets: [Target]?
        }
        var status: String?
        var result: Result?
    }

    /// Move and delete run as server tasks. Polls until the task finishes and throws its first error.
    private func waitForTask(startedBy data: Data) async throws -> TaskState.Result? {
        let taskID = try Transport.decode(TaskStart.self, from: data, api: Self.files).async_task_id
        // ponytail: gives up after 2000 polls (10 minutes at the default interval), raise it if large moves time out
        for _ in 0..<2000 {
            let reply = try await caller.call(api: Self.tasks, method: "get", version: 1, params: ["task_id": Transport.quote(taskID)])
            let state = try Transport.decode(TaskState.self, from: reply, api: Self.tasks)
            if state.status == "finished" {
                if let failure = state.result?.errors?.first {
                    throw DriveError(dsmCode: failure.code ?? 100, api: Self.files)
                }
                return state.result
            }
            try await Task.sleep(for: taskPollInterval)
        }
        throw DriveError.unreachable
    }
}
