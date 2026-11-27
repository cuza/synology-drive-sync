import DriveAPI
import DriveFileProvider
import FileProvider
import UniformTypeIdentifiers
import os

/// Item names and ids stay out of the log. Only operation names and error kinds are public.
let log = Logger(subsystem: "dev.cuza.SynologyDriveSync", category: "extension")
/// The same outcomes, kept in a file the app can export.
let diagnostics = DiagnosticLog(file: AppGroup.diagnosticLog, source: "extension")

final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderCustomAction {
    let domain: NSFileProviderDomain
    let service: DriveService
    /// The same client, for the calls only this extension makes (stars, labels).
    let client: DriveClient
    let snapshots: SnapshotStore
    let walker: ChangeWalker
    let prefs = Preferences(defaults: AppGroup.defaults)
    let events = EventLog(file: AppGroup.eventLog)
    let topLevel: TopLevel

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        client = DriveClient(session: Session(store: KeychainStore()))
        service = client
        snapshots = FileSnapshotStore(directory: AppGroup.snapshots)
        let prefs = prefs
        walker = ChangeWalker(service: service, snapshots: snapshots) { prefs.visible($0) }
        topLevel = TopLevel { prefs.visible($0) }
        super.init()
        log.notice("extension started")
    }

    func invalidate() {}

    /// Runs `work` and reports its result, with every error translated for the system.
    private func run<T>(_ operation: String = #function, about subject: String? = nil, _ work: @escaping () async throws -> T, then finish: @escaping (Result<T, Error>) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        log.notice("\(operation, privacy: .public) started")
        let task = Task {
            do {
                let value = try await work()
                progress.completedUnitCount = 1
                log.notice("\(operation, privacy: .public) finished")
                diagnostics.write("\(operation.prefix { $0 != "(" }) finished")
                finish(.success(value))
            } catch {
                log.error("\(operation, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                diagnostics.write("\(operation.prefix { $0 != "(" }) failed: \(error)")
                self.record(failure: error, of: operation, about: subject)
                finish(.failure(fileProviderError(for: error)))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    /// The current server state of an item, as the system should see it. A top-level folder's display
    /// name comes from the top-level listing, because its own record carries a different name or none.
    func currentItem(_ id: String) async throws -> ProviderItem {
        if try await topLevel.ids(from: service).contains(id) {
            let tops = try await topLevel.refresh(from: service)
            guard let top = tops.first(where: { $0.fileID == id }) else { throw DriveError.notFound }
            return self.make(top, isTopLevel: true)
        }
        // An item in the Drive trash is returned too. It reports the system's trash as its parent.
        return self.make(try await client.item(id: id, includingTrashed: true), isTopLevel: false)
    }

    func providerItem(_ item: DriveItem) async throws -> ProviderItem {
        self.make(item, isTopLevel: try await topLevel.ids(from: service).contains(item.fileID))
    }

    /// Every item goes through here so that a kept item reports its download policy.
    func make(_ item: DriveItem, isTopLevel: Bool) -> ProviderItem {
        namesLock.withLock { names[item.fileID] = item.name }
        return ProviderItem(item, isTopLevel: isTopLevel, isKept: prefs.keptItemIDs.contains(item.fileID))
    }

    /// Notes a failed user-visible operation for the app's menu. Lookups and cancellations are not news.
    private func record(failure error: Error, of function: String, about subject: String?) {
        let names = ["fetchContents": "download", "createItem": "upload", "modifyItem": "change", "deleteItem": "delete"]
        guard let operation = names[String(function.prefix { $0 != "(" })], !(error is CancellationError) else { return }
        // An item left out of sync on purpose is not a problem to report.
        guard fileProviderError(for: error).code != NSFileProviderError.Code.excludedFromSync.rawValue else { return }
        let kind = (error as? DriveError).map { String(String(describing: $0).prefix { $0 != "(" }) } ?? "other"
        // The file's name goes into the event so the menu can say which file. It stays on this Mac.
        try? events.append(SyncEvent(kind: .operationFailed, operation: operation, errorKind: kind, name: subject))
    }

    /// Names of items this extension has shown the system, so a failure on an item known only
    /// by its id can still be reported by name.
    // ponytail: grows with every item seen until the extension exits. Cap it if that ever matters.
    private let namesLock = NSLock()
    private var names: [String: String] = [:]

    private func knownName(_ id: NSFileProviderItemIdentifier) -> String? {
        namesLock.withLock { names[id.rawValue] }
    }

    private func unsupported() -> Error {
        NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
    }

    private func localFile(_ url: URL) -> (size: Int64, modified: Date)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate
        else { return nil }
        return (Int64(size), modified)
    }

    // MARK: Keep downloaded

    /// Items whose kept state changed and that the system has not been told about yet.
    // ponytail: held in memory, so a change is not re-reported if the extension exits before the
    // next change listing. The item then shows its new state after its next server change.
    private let rereportLock = NSLock()
    private var rereport: Set<String> = []

    /// The folders an item sits in, nearest first. Looked up only when something is kept, because
    /// each level costs a request. If a lookup fails the item's own parent is still returned.
    func ancestorIDs(of item: DriveItem) async -> [String] {
        guard !prefs.keptItemIDs.isEmpty else { return [] }
        var ids: [String] = [], next = item.parentID
        // ponytail: 50 levels is deeper than any real folder tree and stops a loop in bad data.
        while next != "0", !next.isEmpty, ids.count < 50 {
            ids.append(next)
            guard let parent = try? await service.item(id: next) else { break }
            next = parent.parentID
        }
        return ids
    }

    private var lastMarksCheck = Date.distantPast

    /// Ids of listed items whose star or labels changed on the server since the last check. Those
    /// changes do not move the change counters, so they are looked for separately and less often.
    func itemsWithChangedMarks() async -> Set<String> {
        let due = rereportLock.withLock { () -> Bool in
            guard Date().timeIntervalSince(lastMarksCheck) > 120 else { return false }
            lastMarksCheck = Date()
            return true
        }
        guard due else { return [] }
        do {
            var labelled: [String: [DriveItem]] = [:]
            for label in try await client.labels() { labelled[label.id] = try await client.items(labelled: label.id) }
            // Sharing does not move the change counters either. It rides along as one more group.
            labelled["shared"] = try await client.sharedWithOthers()
            let marks = ItemMarks(starred: try await client.starredItems(), labelled: labelled)
            // The first check compares with nothing marked, so every starred or labelled item the
            // system knows is reported once. A star set just before that check would otherwise be missed.
            let old = ItemMarks.load(from: AppGroup.marks) ?? ItemMarks(byItem: [:])
            try marks.save(to: AppGroup.marks)
            // Only items the system has been shown. It holds nothing for the others.
            var known: Set<String> = []
            for folder in try snapshots.folderIDs() { known.formUnion((try snapshots.children(of: folder) ?? [:]).keys) }
            return marks.changed(since: old).intersection(known)
        } catch {
            diagnostics.write("star and label check failed: \(error)")
            return []
        }
    }

    func takeItemsToRereport() -> Set<String> {
        rereportLock.withLock {
            defer { rereport = [] }
            return rereport
        }
    }

    func rereportLater(_ ids: Set<String>) {
        rereportLock.withLock { rereport.formUnion(ids) }
    }

    func performAction(identifier actionIdentifier: NSFileProviderExtensionActionIdentifier,
                       onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
                       completionHandler: @escaping (Error?) -> Void) -> Progress {
        let ids = Set(itemIdentifiers.map(\.rawValue))
        let action = actionIdentifier.rawValue.replacingOccurrences(of: "dev.cuza.SynologyDriveSync.", with: "")
        return run("action \(action)") {
            switch action {
            // The lock keeps two quick actions from each saving a set that lacks the other's change.
            case "keep": self.rereportLock.withLock { self.prefs.keptItemIDs.formUnion(ids) }
            case "unkeep": self.rereportLock.withLock { self.prefs.keptItemIDs.subtract(ids) }
            case "star", "unstar": try await self.client.setStarred(action == "star", ids: Array(ids))
            case "shareoptions":
                // The app shows the sharing window.
                guard let id = ids.first else { return }
                try Data("window \(id)".utf8).write(to: AppGroup.shareRequest, options: .atomic)
                return
            case "versions":
                // The app shows the window. It looks for this file every few seconds.
                guard let id = ids.first else { return }
                try Data(id.utf8).write(to: AppGroup.versionsRequest, options: .atomic)
                return
            default: throw self.unsupported()
            }
            // The system learns the items' new state from the next change listing.
            self.rereportLater(ids)
            self.signalWorkingSet()
            if action == "unkeep" { self.evictWhenNoLongerKept(ids) }
        } then: { result in
            if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
        }
    }

    /// Removes the downloads of items the user stopped keeping. The system refuses to evict an item
    /// it still holds as kept, so this waits until the system has taken in the change listing that
    /// reports the new state. It also refuses an item with unsynced edits. Evicting a folder evicts
    /// what is in it.
    // ponytail: nothing is evicted if the extension exits during the wait. The download then stays
    // until the system reclaims the space. Store the ids on disk if that shows up in practice.
    private func evictWhenNoLongerKept(_ ids: Set<String>) {
        guard let manager = NSFileProviderManager(for: domain) else { return }
        Task {
            try? await manager.waitForStabilization()
            for id in ids { try? await manager.evictItem(identifier: NSFileProviderItemIdentifier(id)) }
        }
    }

    private func signalWorkingSet() {
        NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet) { _ in }
    }

    // MARK: Reading

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        run {
            switch identifier {
            case .rootContainer:
                return RootItem() as NSFileProviderItem
            case .workingSet, .trashContainer:
                throw NSFileProviderError(.noSuchItem)
            default:
                return try await self.currentItem(identifier.rawValue)
            }
        } then: { result in
            switch result {
            case .success(let item): completionHandler(item, nil)
            case .failure(let error): completionHandler(nil, error)
            }
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        run(about: knownName(itemIdentifier)) {
            // A file in the Drive trash can still be read, for example by Quick Look in the Trash.
            let item = try await self.client.item(id: itemIdentifier.rawValue, includingTrashed: true)
            guard let manager = NSFileProviderManager(for: self.domain) else { throw NSFileProviderError(.providerNotFound) }
            let destination = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            // Synology Office documents live in the server's database and have no file content.
            // The local file is a stand-in of the size the server reports, filled with zeros. The
            // system refuses a download whose size differs from the listing. The app opens it in the browser.
            if item.isOfficeDocument {
                try Data(count: Int(item.size)).write(to: destination)
                return (destination, try await self.providerItem(item))
            }
            try await self.service.download(id: item.fileID, expectedSize: item.size, to: destination)
            return (destination, try await self.providerItem(item))
        } then: { result in
            switch result {
            case .success(let (url, item)): completionHandler(url, item, nil)
            case .failure(let error): completionHandler(nil, nil, error)
            }
        }
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        return Enumerator(container: containerItemIdentifier, provider: self)
    }

    // MARK: Writing

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        run(about: itemTemplate.filename) {
            // When the system re-scans its local files it offers each one as a new item and says it
            // may already exist. Answering with the server's item joins the two instead of making a copy.
            let mayExist = options.contains(.mayAlreadyExist)
            // My Drive and the team folders are the only things that live at the root.
            guard itemTemplate.parentItemIdentifier != .rootContainer else {
                let tops = try await self.topLevel.refresh(from: self.service)
                guard mayExist, let top = tops.first(where: { self.make($0, isTopLevel: true).filename == itemTemplate.filename }) else {
                    throw self.unsupported()
                }
                return self.make(top, isTopLevel: true) as ProviderItem?
            }
            // Files only this Mac understands, such as a folder's custom icon, are not sent to the NAS.
            if staysOnThisMac(filename: itemTemplate.filename) { throw NSFileProviderError(.excludedFromSync) }
            // A re-scan also offers what sits in the drive's trash. It is matched to the trashed item
            // on the NAS, or left alone when the NAS no longer has it. Nothing is created in the trash.
            if itemTemplate.parentItemIdentifier == .trashContainer {
                for top in self.prefs.visible(try await self.service.topLevelFolders()) {
                    let trashed = (try? await self.client.trashedItems(inTopLevel: top.fileID)) ?? []
                    if let match = trashed.first(where: { $0.name == itemTemplate.filename }) {
                        return self.make(match, isTopLevel: false) as ProviderItem?
                    }
                }
                throw NSFileProviderError(.excludedFromSync)
            }
            let parentID = itemTemplate.parentItemIdentifier.rawValue
            let type = itemTemplate.contentType ?? .data
            // Sizes and kinds only. Names stay out of the log.
            log.notice("createItem kind=\(type.conforms(to: .directory) ? "folder" : "file", privacy: .public) hasContents=\(url != nil) size=\(itemTemplate.documentSize??.int64Value ?? -1) nameLength=\(itemTemplate.filename.count)")
            if type.conforms(to: .symbolicLink) || type.conforms(to: .aliasFile) { throw self.unsupported() }
            let created: DriveItem
            if type.conforms(to: .directory) {
                do {
                    created = try await self.service.createFolder(name: itemTemplate.filename, parentID: parentID)
                } catch DriveError.nameConflict where mayExist {
                    guard let match = try await self.service.children(of: parentID).first(where: { $0.name == itemTemplate.filename && $0.isDirectory })
                    else { throw DriveError.nameConflict }
                    created = match
                }
                try self.walker.watchNewFolder(created.fileID)
            } else {
                func existing() async throws -> DriveItem? {
                    try await self.service.children(of: parentID).first { $0.name == itemTemplate.filename && !$0.isDirectory }
                }
                guard let url else {
                    // No bytes were handed over. That is a real empty file only when the template says
                    // size 0. Otherwise the system is asking whether this file is already on the server.
                    // A re-scan asks about a file the NAS may already have. That one is joined, not uploaded again.
                    if mayExist, let match = try await existing() { return self.make(match, isTopLevel: false) as ProviderItem? }
                    if itemTemplate.documentSize??.int64Value == 0 {
                        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try Data().write(to: empty)
                        defer { try? FileManager.default.removeItem(at: empty) }
                        let uploaded = try await self.service.upload(fileURL: empty, name: itemTemplate.filename, parentID: parentID, replacingID: nil)
                        try self.walker.noteLocalChange(uploaded)
                        return self.make(uploaded, isTopLevel: false) as ProviderItem?
                    }
                    return try await existing().map { self.make($0, isTopLevel: false) }
                }
                do {
                    created = try await self.service.upload(fileURL: url, name: itemTemplate.filename, parentID: parentID, replacingID: nil)
                } catch DriveError.nameConflict {
                    guard let match = try await existing() else { throw DriveError.nameConflict }
                    if mayExist {
                        // A re-scan found a local file the NAS already has. The two are joined. If the
                        // local content differs, the system sends it as an edit next, and that goes
                        // through the conflict rule, so neither version is lost.
                        created = match
                    } else {
                        // A retry after a lost reply finds its own earlier upload. Anything else is a real collision.
                        guard let local = self.localFile(url), match.matchesLocalFile(size: local.size, modified: local.modified)
                        else { throw DriveError.nameConflict }
                        created = match
                    }
                }
            }
            try self.walker.noteLocalChange(created)
            return self.make(created, isTopLevel: false) as ProviderItem?
        } then: { result in
            switch result {
            case .success(let item): completionHandler(item, [], false, nil)
            case .failure(let error): completionHandler(nil, [], false, error)
            }
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let id = item.itemIdentifier.rawValue
        return run(about: item.filename) { () -> (ProviderItem, Bool) in
            // Which fields changed, as the system's bit mask. No names.
            log.notice("modifyItem fields=\(changedFields.rawValue) tagBytes=\((item.tagData ?? nil)?.count ?? -1) tags=\(FinderTags.tags(in: item.tagData ?? nil).count)")
            var current: DriveItem?
            var refetch = false
            if changedFields.contains(.filename) {
                current = try await self.service.rename(id: id, to: item.filename)
            }
            if changedFields.contains(.contents), let newContents {
                let server = try await self.service.item(id: id)
                if let local = self.localFile(newContents), server.matchesLocalFile(size: local.size, modified: local.modified) {
                    // The upload already happened on an earlier try whose reply was lost, or whose
                    // later step failed. Uploading again would look like a conflict with ourselves.
                    current = server
                } else {
                let decision = decideUpload(
                    baseHash: String(decoding: version.contentVersion, as: UTF8.self), serverHash: server.hash,
                    name: server.name, host: Host.current().localizedName ?? "Mac", date: Date(), calendar: .current)
                switch decision {
                case .overwrite:
                    current = try await self.service.upload(fileURL: newContents, name: server.name, parentID: server.parentID, replacingID: id)
                case .conflictCopy(let name):
                    // Someone else changed the file. Keep theirs, add ours beside it, and have the
                    // system fetch their version over the local copy.
                    var copyName = name
                    do {
                        _ = try await self.service.upload(fileURL: newContents, name: name, parentID: server.parentID, replacingID: nil)
                    } catch DriveError.nameConflict {
                        // A conflicted copy from earlier today has that name. Add the time of day.
                        guard case .conflictCopy(let timed) = decideUpload(
                            baseHash: String(decoding: version.contentVersion, as: UTF8.self), serverHash: server.hash, name: server.name,
                            host: Host.current().localizedName ?? "Mac", date: Date(), calendar: .current, withTime: true)
                        else { throw DriveError.nameConflict }
                        _ = try await self.service.upload(fileURL: newContents, name: timed, parentID: server.parentID, replacingID: nil)
                        copyName = timed
                    }
                    try? self.events.append(SyncEvent(kind: .conflictedCopy, name: copyName))
                    current = server
                    refetch = true
                    self.signalWorkingSet()
                }
                }
            }
            if changedFields.contains(.tagData) {
                // Finder tags are Drive labels. A tag with no label of that name gets one made for it.
                let server = try await self.service.item(id: id)
                let changes = FinderTags.changes(tags: FinderTags.tags(in: item.tagData ?? nil), current: server.labels, known: try await self.client.labels())
                for label in changes.add { try await self.client.setLabel(label.id, on: [id], present: true) }
                for label in changes.remove { try await self.client.setLabel(label.id, on: [id], present: false) }
                for tag in changes.create {
                    let label = try await self.client.createLabel(name: tag.name, color: FinderTags.hex(forColorIndex: tag.colorIndex))
                    try await self.client.setLabel(label.id, on: [id], present: true)
                }
            }
            if changedFields.contains(.parentItemIdentifier) {
                guard item.parentItemIdentifier != .rootContainer else { throw self.unsupported() }
                let before = try await self.client.item(id: id, includingTrashed: true)
                if item.parentItemIdentifier == .trashContainer {
                    // Finder's Move to Trash. The item goes to the Drive trash and keeps its id.
                    if !before.isRemoved {
                        try await self.service.delete(id: id)
                        try self.walker.noteLocalRemoval(of: id, from: before.parentID)
                    }
                    return (try await self.currentItem(id), refetch)
                }
                let target = item.parentItemIdentifier.rawValue
                if before.isRemoved {
                    // Put Back. The server restores to where the item was and gives it a new id.
                    current = try await self.client.restoreFromTrash(id: id)
                    if let restored = current, restored.parentID != target {
                        current = try await self.service.move(id: restored.fileID, toParentID: target)
                    }
                } else {
                    // The server gives a moved item a new id. Returning the item under that id tells the
                    // system to carry the local item over to it.
                    current = try await self.service.move(id: id, toParentID: target)
                }
                // A moved folder has a new id, which nothing is watching yet.
                if let moved = current, moved.isDirectory { try self.walker.watchNewFolder(moved.fileID) }
                self.signalWorkingSet()
            }
            // Nothing this extension applies was asked for, for example only a date changed.
            guard let current else { return (try await self.currentItem(id), refetch) }
            try self.walker.noteLocalChange(current)
            return (try await self.providerItem(current), refetch)
        } then: { result in
            switch result {
            case .success(let (item, refetch)): completionHandler(item, [], refetch, nil)
            case .failure(let error): completionHandler(nil, [], false, error)
            }
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        run(about: knownName(identifier)) {
            do {
                // Emptying the Mac's Trash reaches here for every item in the Drive trash. Nothing is
                // deleted on the NAS: the item stays in its trash and just stops being listed here.
                // A refusal would make the system retry forever.
                if try await self.client.item(id: identifier.rawValue, includingTrashed: true).isRemoved {
                    self.rereportLock.withLock { self.prefs.dismissedTrashIDs.insert(identifier.rawValue) }
                    return
                }
                // Goes to the Drive trash, never a permanent delete.
                try await self.service.delete(id: identifier.rawValue)
            } catch DriveError.notFound {
                // Already gone on the server, which is what was asked for.
            }
        } then: { result in
            if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
        }
    }
}

/// The ids of My Drive and the team folders, which get fixed capabilities and display names.
actor TopLevel {
    private var known: Set<String>?
    private let visible: @Sendable ([DriveItem]) -> [DriveItem]

    init(visible: @escaping @Sendable ([DriveItem]) -> [DriveItem]) {
        self.visible = visible
    }

    func ids(from service: DriveService) async throws -> Set<String> {
        if let known { return known }
        return Set(try await refresh(from: service).map(\.fileID))
    }

    @discardableResult
    func refresh(from service: DriveService) async throws -> [DriveItem] {
        let tops = visible(try await service.topLevelFolders())
        known = Set(tops.map(\.fileID))
        return tops
    }

    func set(_ tops: [DriveItem]) {
        known = Set(tops.map(\.fileID))
    }
}
