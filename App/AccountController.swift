import AppKit
import DriveAPI
import DriveFileProvider
import FileProvider
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import os

private let appLog = Logger(subsystem: "dev.cuza.SynologyDriveSync", category: "app")

@MainActor
final class AccountController: ObservableObject {
    enum State: Equatable {
        case signedOut
        case signingIn
        case needsOTP
        case confirmCertificate(sha256: Data)
        case signedIn(username: String)
        /// The server wants the user to sign in again, for example with a new one-time code.
        case needsSignIn(username: String)
        case failed(String)
    }

    @Published private(set) var state: State = .signedOut { didSet { updateStatus() } }
    @Published private(set) var status: SyncStatus = .notSignedIn
    @Published private(set) var lastChecked: Date?
    /// One line in the menu's list of problems.
    struct Problem: Identifiable {
        let id: UUID
        let text: String
        let date: Date
    }

    @Published private(set) var problems: [Problem] = []
    /// Everything from the last day, for the Activity tab in Settings.
    @Published private(set) var activity: [Problem] = []
    /// The Settings tab to show. The menu sets it before opening the window.
    @Published var settingsTab = "general"
    @Published private(set) var isPaused = false
    /// The files this account touched last, for the menu.
    @Published private(set) var recent: [DriveItem] = []
    private var recentLoaded = Date.distantPast
    /// True when the last one-time code was refused.
    @Published private(set) var otpRejected = false

    let prefs = Preferences(defaults: AppGroup.defaults)
    private let events = EventLog(file: AppGroup.eventLog)
    private let diagnostics = DiagnosticLog(file: AppGroup.diagnosticLog, source: "app")
    private lazy var notifier = Notifier(prefs: prefs)
    private var lastPollSucceeded: Bool?
    private var inFlight = 0
    private var pendingCount: Int?
    private var progressTimer: Timer?
    private var transfers: [Progress] = []

    private let store = KeychainStore()
    private let session: Session
    private var poller: Poller!
    private var pollFailing = false
    private var pollCount = 0
    private var versionsWindow: NSWindow?
    private var shareWindow: NSWindow?
    private var pending: (server: URL, username: String, password: String, otp: String?)?
    private var trusted: Data?

    private var domain: NSFileProviderDomain {
        NSFileProviderDomain(identifier: AppGroup.domainIdentifier, displayName: "Synology Drive")
    }

    private var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    init() {
        let session = Session(store: store)
        self.session = session
        let walker = ChangeWalker(service: DriveClient(session: session), snapshots: FileSnapshotStore(directory: AppGroup.snapshots))
        let prefs = prefs
        poller = Poller(walker: walker, interval: { prefs.checkInterval }) { [weak self] result in
            await self?.handlePoll(result)
        }
        // The notification can arrive on any thread.
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.updateStatus() }
        }
        if let account = try? store.load() {
            state = account.needsSignIn ? .needsSignIn(username: account.username) : .signedIn(username: account.username)
            Task {
                // A pause outlives the app, because the system remembers the disconnect.
                let paused = (try? await NSFileProviderManager.domains())?.first { $0.identifier == AppGroup.domainIdentifier }?.isDisconnected ?? false
                isPaused = paused
                if !paused { poller.start() }
                await refreshStatus()
            }
            // The system stops retrying after repeated failures. A fresh launch, for example after
            // an update, is a reason to try again.
            Task {
                try? await manager?.signalErrorResolved(NSFileProviderError(.cannotSynchronize))
                try? await manager?.signalErrorResolved(NSFileProviderError(.serverUnreachable))
            }
        }
    }

    private func handlePoll(_ result: Result<Bool, Error>) async {
        lastChecked = Date()
        if case .success = result { lastPollSucceeded = true } else { lastPollSucceeded = false }
        defer { Task { await refreshStatus() } }
        switch result {
        case .success(let changed):
            if pollFailing {
                // The system holds failed operations back until it hears the server is reachable again.
                pollFailing = false
                try? await manager?.signalErrorResolved(NSFileProviderError(.serverUnreachable))
            }
            // Every fifth check also wakes the extension so it can look for stars and labels set
            // elsewhere, which the change counters do not show.
            pollCount += 1
            if changed || pollCount % 5 == 0 { try? await manager?.signalEnumerator(for: .workingSet) }
        case .failure(DriveError.notAuthenticated):
            if case .signedIn(let username) = state {
                state = .needsSignIn(username: username)
                notifier.notifySignInNeeded()
            }
        case .failure(let error):
            appLog.notice("poll failed: \(String(describing: error), privacy: .public)")
            diagnostics.write("poll failed: \(error)")
            pollFailing = true
        }
    }

    // MARK: Status

    var serverURL: URL? { (try? store.load())?.server }

    /// Re-reads everything the status line is built from.
    func refreshStatus() async {
        if let manager { pendingCount = await ItemCollector.collect(manager.enumeratorForPendingItems())?.filter { item in
                // A file left out of sync on purpose, such as a folder's custom icon, waits forever by
                // design and is not a problem.
                let excluded = ((item.uploadingError ?? nil) as NSError?)?.code == NSFileProviderError.Code.excludedFromSync.rawValue
                return !excluded && !staysOnThisMac(filename: item.filename)
            }.count } else { pendingCount = nil }
        let all = events.read()
        notifier.notifyConflicts(in: all)
        // A failed operation is news for an hour. A conflicted copy stays for a day.
        let hourAgo = Date().addingTimeInterval(-3600)
        problems = SyncEvent.problemsToShow(all.filter { $0.kind == .conflictedCopy || $0.date > hourAgo }, limit: 5).map { entry in
            Problem(id: entry.event.id, text: entry.event.sentence + (entry.count > 1 ? " (\(entry.count) times)" : ""), date: entry.event.date)
        }
        activity = SyncEvent.problemsToShow(all, limit: 50).map { entry in
            Problem(id: entry.event.id, text: entry.event.sentence + (entry.count > 1 ? " (\(entry.count) times)" : ""), date: entry.event.date)
        }
        readProgress()
        // The recent list changes slowly, so once a minute is enough.
        if Date().timeIntervalSince(recentLoaded) > 60, case .signedIn = state {
            recentLoaded = Date()
            if let items = try? await DriveClient(session: session).recentItems(limit: 10) { recent = items.filter { !$0.isDirectory } }
        }
    }

    func versions(of id: String) async throws -> [DriveVersion] {
        try await DriveClient(session: session).versions(of: id)
    }

    /// Restores an old version on the NAS, then has the extension pick the change up right away.
    func restoreVersion(_ versionID: String, of id: String) async throws {
        _ = try await DriveClient(session: session).restoreVersion(versionID, of: id)
        diagnostics.write("version restored")
        try? await manager?.signalEnumerator(for: .workingSet)
    }

    func search(_ keyword: String) async throws -> [DriveItem] {
        try await DriveClient(session: session).search(keyword)
    }

    func storageUse() async -> DriveStorage? {
        try? await DriveClient(session: session).storageUse()
    }

    func volumeSpace() async -> VolumeSpace? {
        try? await DriveClient(session: session).volumeSpace()
    }

    /// Shows an item in Finder. The system only has a place for an item once its folder has been
    /// opened there, so an item it does not know yet is shown through its nearest known folder.
    func reveal(_ item: DriveItem) async {
        for id in [item.fileID, item.parentID] {
            guard let url = try? await manager?.getUserVisibleURL(for: NSFileProviderItemIdentifier(id)) else { continue }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        openInFinder()
    }

    /// Uploads and downloads in flight, from the system's own counters.
    /// The extension leaves a file's id here when the user picks "Show Versions" in Finder.
    private func showRequestedVersions() {
        guard let data = try? Data(contentsOf: AppGroup.versionsRequest) else { return }
        try? FileManager.default.removeItem(at: AppGroup.versionsRequest)
        let id = String(decoding: data, as: UTF8.self)
        Task {
            do {
                let item = try await DriveClient(session: session).item(id: id)
                let view = VersionsView(fileID: id, fileName: item.name, account: self)
                let window = NSWindow(contentViewController: NSHostingController(rootView: view))
                window.title = "Versions"
                window.isReleasedWhenClosed = false
                versionsWindow = window
                window.center()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                diagnostics.write("versions failed: \(error)")
            }
        }
    }

    /// The extension leaves an item's id here when the user picks "Sharing Options…" in Finder.
    private func showRequestedSharing() {
        guard let data = try? Data(contentsOf: AppGroup.shareRequest) else { return }
        try? FileManager.default.removeItem(at: AppGroup.shareRequest)
        // The file holds "window <id>".
        guard let id = String(decoding: data, as: UTF8.self).split(separator: " ").last.map(String.init) else { return }
        Task {
            do {
                let item = try await DriveClient(session: session).item(id: id)
                let window = NSWindow(contentViewController: NSHostingController(rootView: ShareView(item: item, account: self)))
                window.title = "Share \(item.name)"
                window.isReleasedWhenClosed = false
                shareWindow = window
                window.center()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                appLog.notice("sharing window failed: \(String(describing: error), privacy: .public)")
                diagnostics.write("sharing window failed: \(error)")
            }
        }
    }

    // MARK: Sharing

    /// The item's address in Drive, for people who already have access to it.
    func directLink(for item: DriveItem) -> URL? {
        guard let server = serverURL, !item.permanentLink.isEmpty else { return nil }
        return server.appendingPathComponent("d/f/\(item.permanentLink)")
    }

    func publicLink(for id: String) async throws -> PublicLink? { try await DriveClient(session: session).publicLink(for: id) }
    func createPublicLink(for id: String) async throws -> PublicLink { try await DriveClient(session: session).createPublicLink(for: id) }
    func update(_ link: PublicLink, of id: String) async throws { try await DriveClient(session: session).update(link, of: id) }
    func removePublicLink(_ linkID: String, of id: String) async throws { try await DriveClient(session: session).removePublicLink(linkID, of: id) }

    /// Sharing changes do not move the server's change counters, so the extension is woken to look.
    func itemsChangedOnServer() async {
        try? await manager?.signalEnumerator(for: .workingSet)
    }

    private func readProgress() {
        showRequestedVersions()
        showRequestedSharing()
        // The system fills these objects in over time, so they are made once and kept.
        if transfers.isEmpty, let manager {
            transfers = [manager.globalProgress(for: .uploading), manager.globalProgress(for: .downloading)]
        }
        inFlight = transfers.reduce(0) { total, progress in
            return total + max(0, (progress.fileTotalCount ?? 0) - (progress.fileCompletedCount ?? 0))
        }
        updateStatus()
    }

    private func updateStatus() {
        var signedIn = false, needsSignIn = false
        switch state {
        case .signedIn: signedIn = true
        case .needsSignIn: signedIn = true; needsSignIn = true
        default: break
        }
        let new = SyncStatus(
            signedIn: signedIn, needsSignIn: needsSignIn, paused: isPaused, lastPollSucceeded: lastPollSucceeded,
            inFlight: inFlight, pending: pendingCount, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            failing: !problems.isEmpty)
        if new != status {
            status = new
            appLog.notice("status: \(new.title, privacy: .public)")
            diagnostics.write("status: \(new.title)")
        }
        // The transfer counters have no change notification worth the code. A slow timer while signed in is enough.
        if signedIn, progressTimer == nil {
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.readProgress() }
            }
            // Common modes, so the status also refreshes while the menu is open.
            RunLoop.main.add(timer, forMode: .common)
            progressTimer = timer
        } else if !signedIn {
            progressTimer?.invalidate()
            progressTimer = nil
        }
    }

    /// The system holds uploads and downloads itself and shows the reason in Finder. Downloaded
    /// files stay usable, and edits made meanwhile upload on resume.
    func pause() async {
        guard (try? await manager?.disconnect(reason: "Syncing is paused", options: [.temporary])) != nil else { return }
        poller.stop()
        isPaused = true
        updateStatus()
    }

    func resume() async {
        guard (try? await manager?.reconnect()) != nil else { return }
        isPaused = false
        lastPollSucceeded = nil
        poller.start()
        updateStatus()
    }

    // MARK: Folders

    /// Every top-level folder on the server, including the ones hidden from Finder.
    func allTopLevelFolders() async throws -> [DriveItem] {
        try await DriveClient(session: session).topLevelFolders()
    }

    /// True when the system holds changes that have not reached the server, or when that is unknown.
    // ponytail: counts pending items anywhere in the drive, not only under the folder being hidden.
    // Walk the parent chain if refusing in that case gets in the way.
    func hasUnsyncedChanges() async -> Bool {
        await refreshStatus()
        return pendingCount != 0 || inFlight > 0
    }

    /// Makes the system ask again which top-level folders exist.
    func refreshFolders() async {
        try? await manager?.signalEnumerator(for: .workingSet)
        try? await manager?.signalEnumerator(for: .rootContainer)
    }

    /// Everything worth sending with a bug report, as text. No file names: events are listed by
    /// kind only, and the log lines never carry names.
    func diagnosticReport() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        var lines = [
            "Synology Drive \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Status: \(status.title)",
            "Paused: \(isPaused)",
            "Items the system is holding back: \(pendingCount.map(String.init) ?? "unknown")",
            "Last check: \(lastChecked.map { ISO8601DateFormatter().string(from: $0) } ?? "never")",
            "Check interval: \(Int(prefs.checkInterval)) s, evict changed files: \(prefs.evictChangedFiles), hidden folders: \(prefs.hiddenFolderIDs.count), kept items: \(prefs.keptItemIDs.count)",
            "", "Events:",
        ]
        lines += events.read().map { "\(ISO8601DateFormatter().string(from: $0.date)) \($0.kind.rawValue) \($0.operation ?? "") \($0.errorKind ?? "")" }
        lines += ["", "Log:", (try? String(contentsOf: AppGroup.diagnosticLog, encoding: .utf8)) ?? "(empty)"]
        return lines.joined(separator: "\n")
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SynologyDriveSync-diagnostics.txt"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? diagnosticReport().write(to: url, atomically: true, encoding: .utf8)
    }

    /// For a drive that has stopped syncing. Tells the system to retry what it gave up on and to
    /// compare its local files with the server again. The extension joins each local item with
    /// the server's item of the same name, so nothing is uploaded twice.
    func repair() async {
        diagnostics.write("repair requested")
        for code in [NSFileProviderError.cannotSynchronize, .serverUnreachable, .notAuthenticated] {
            try? await manager?.signalErrorResolved(NSFileProviderError(code))
        }
        do { try await manager?.reimportItems(below: .rootContainer) }
        catch { diagnostics.write("repair failed: \(error)") }
        try? await manager?.signalEnumerator(for: .workingSet)
        await refreshStatus()
    }

    /// Frees disk space by turning every downloaded file back into a cloud placeholder. The
    /// system keeps a file that has changes not yet on the NAS, and one marked Keep Downloaded.
    /// Returns how many files were removed and how many the system kept, or nil when the list of
    /// downloaded files could not be read.
    func removeDownloads() async -> (removed: Int, kept: Int)? {
        guard let manager, let items = await ItemCollector.collect(manager.enumeratorForMaterializedItems()) else { return nil }
        diagnostics.write("remove downloads requested")
        var removed = 0, kept = 0
        // Files only. A folder holds no bytes of its own, and the system refuses to evict one here.
        for item in items where item.contentType?.conforms(to: .directory) != true {
            do {
                try await manager.evictItem(identifier: item.itemIdentifier)
                removed += 1
            } catch {
                kept += 1
            }
        }
        diagnostics.write("remove downloads: \(removed) removed, \(kept) kept")
        return (removed, kept)
    }

    func clearProblems() {
        try? events.clear()
        problems = []
        activity = []
    }

    /// Opens a Synology Office document from the drive in the browser, where its editor lives.
    func openOfficeDocument(at url: URL) {
        Task {
            do {
                let (identifier, _) = try await NSFileProviderManager.identifierForUserVisibleFile(at: url)
                let item = try await DriveClient(session: session).item(id: identifier.rawValue)
                guard let server = serverURL, let page = item.browserURL(server: server) else {
                    return diagnostics.write("office document has no web link")
                }
                diagnostics.write("office document opened in the browser")
                appLog.notice("office document opened in the browser")
                NSWorkspace.shared.open(page)
            } catch {
                diagnostics.write("opening an office document failed: \(error)")
                appLog.notice("opening an office document failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func openInFinder() {
        Task {
            guard let url = try? await manager?.getUserVisibleURL(for: .rootContainer) else { return }
            // The sandbox lets the app touch this folder only between these two calls.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            NSWorkspace.shared.open(url)
        }
    }

    func signIn(server: String, username: String, password: String, otp: String?) async {
        do {
            let address = try parseServerAddress(server)
            // Trust given for a certificate carries over to the retry with a one-time code.
            if address != pending?.server { trusted = nil }
            pending = (address, username, password, otp?.isEmpty == false ? otp : nil)
        } catch ServerAddressError.httpsRequired {
            state = .failed("HTTPS is required.")
            return
        } catch {
            state = .failed("That server address is not valid.")
            return
        }
        await attempt()
    }

    /// Second step of sign-in, with the values from the first step kept.
    func submitOTP(_ otp: String) async {
        guard var pending else { return }
        pending.otp = otp
        self.pending = pending
        await attempt()
    }

    /// Back to the first step.
    func cancelSignIn() {
        pending = nil
        trusted = nil
        // An account that needed a new sign-in is still there after backing out.
        if let account = try? store.load() {
            state = account.needsSignIn ? .needsSignIn(username: account.username) : .signedIn(username: account.username)
        } else {
            state = .signedOut
        }
    }

    func trustCertificateAndRetry() async {
        guard case .confirmCertificate(let sha256) = state else { return }
        trusted = sha256
        await attempt()
    }

    private func attempt() async {
        guard let pending else { return }
        state = .signingIn
        otpRejected = false
        do {
            try await session.signIn(
                server: pending.server, username: pending.username, password: pending.password, otp: pending.otp, trusting: trusted)
            try await NSFileProviderManager.add(domain)
            self.pending = nil
            trusted = nil
            state = .signedIn(username: pending.username)
            // After signing in again, let the system retry what failed while signed out.
            try? await manager?.signalErrorResolved(NSFileProviderError(.notAuthenticated))
            if !isPaused { poller.start() }
            // Polling has to survive a restart for remote changes to keep arriving.
            try? SMAppService.mainApp.register()
        } catch DriveError.otpRequired {
            state = .needsOTP
        } catch DriveError.otpRejected {
            // Stay on the code step. Codes expire, so a second try is normal.
            state = .needsOTP
            otpRejected = true
        } catch DriveError.badCredentials {
            state = .failed("Wrong username or password.")
        } catch DriveError.untrustedCertificate(let sha256) {
            state = .confirmCertificate(sha256: sha256)
        } catch DriveError.certificateMismatch {
            state = .failed("This server's certificate changed since you trusted it.")
        } catch DriveError.unreachable {
            state = .failed("The server could not be reached.")
        } catch {
            state = .failed("Sign-in failed: \(error.localizedDescription)")
        }
    }

    func signOut() async {
        poller.stop()
        // Keeps files with edits that have not reached the server, instead of deleting them.
        _ = try? await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData)
        await session.signOut()
        try? FileSnapshotStore(directory: AppGroup.snapshots).removeAll()
        isPaused = false
        lastPollSucceeded = nil
        // These counters belong to the domain that was just removed.
        transfers = []
        inFlight = 0
        state = .signedOut
    }

    /// Undoes what the app set up on this Mac, then quits. Nothing on the NAS changes.
    func removeFromThisMac() async {
        await signOut()
        try? await SMAppService.mainApp.unregister()
        prefs.reset()
        for file in [AppGroup.eventLog, AppGroup.diagnosticLog] { try? FileManager.default.removeItem(at: file) }
        NSApp.terminate(nil)
    }
}

/// Collects every item an enumerator of the system's lists returns, such as the items it is
/// holding back or the ones it has downloaded.
private final class ItemCollector: NSObject, NSFileProviderEnumerationObserver {
    private var items: [NSFileProviderItem] = []
    private let enumerator: NSFileProviderEnumerator
    private let done: ([NSFileProviderItem]?) -> Void

    static func collect(_ enumerator: NSFileProviderEnumerator) async -> [NSFileProviderItem]? {
        await withCheckedContinuation { continuation in
            let collector = ItemCollector(enumerator: enumerator) { continuation.resume(returning: $0) }
            enumerator.enumerateItems(for: collector, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        }
    }

    private init(enumerator: NSFileProviderEnumerator, done: @escaping ([NSFileProviderItem]?) -> Void) {
        self.enumerator = enumerator
        self.done = done
    }

    func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) { items += updatedItems }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        if let nextPage { enumerator.enumerateItems(for: self, startingAt: nextPage) } else { finish(items) }
    }

    func finishEnumeratingWithError(_ error: Error) { finish(nil) }

    private func finish(_ result: [NSFileProviderItem]?) {
        enumerator.invalidate()
        done(result)
    }
}
