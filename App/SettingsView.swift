import DriveAPI
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var account: AccountController

    var body: some View {
        TabView(selection: $account.settingsTab) {
            GeneralTab(account: account).tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            FoldersTab(account: account).tabItem { Label("Folders", systemImage: "folder") }.tag("folders")
            ActivityTab(account: account).tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }.tag("activity")
            AccountTab(account: account).tabItem { Label("Account", systemImage: "person.crop.circle") }.tag("account")
        }
        .frame(width: 480, height: 420)
    }
}

private struct GeneralTab: View {
    let account: AccountController
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var interval: TimeInterval = 30
    @State private var evict = true
    @State private var notifications = true
    @State private var confirmingRemoveDownloads = false
    @State private var downloadsMessage: String?
    @State private var confirmingRemoval = false

    var body: some View {
        Form {
            Toggle("Open at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
            Picker("Check the NAS for changes", selection: $interval) {
                Text("Every 15 seconds").tag(TimeInterval(15))
                Text("Every 30 seconds").tag(TimeInterval(30))
                Text("Every minute").tag(TimeInterval(60))
                Text("Every 5 minutes").tag(TimeInterval(300))
            }
            .onChange(of: interval) { _, value in account.prefs.checkInterval = value }
            Picker("When a downloaded file changes on the NAS", selection: $evict) {
                Text("Remove the local copy, download on next open").tag(true)
                Text("Keep the old copy until macOS downloads the new one").tag(false)
            }
            .pickerStyle(.radioGroup)
            .onChange(of: evict) { _, value in account.prefs.evictChangedFiles = value }
            Toggle("Show notifications", isOn: $notifications)
                .onChange(of: notifications) { _, value in account.prefs.notificationsEnabled = value }
            Section("Storage on this Mac") {
                LabeledContent {
                    Button("Remove Downloads") { confirmingRemoveDownloads = true }
                } label: {
                    Text("Remove all downloads")
                    Text(downloadsMessage ?? "Turns downloaded files back into cloud placeholders to free space. They download again when opened. Files with changes not yet on the NAS, and items marked Keep Downloaded, stay.")
                }
                .confirmationDialog("Remove all downloaded copies from this Mac?", isPresented: $confirmingRemoveDownloads) {
                    Button("Remove Downloads") {
                        Task {
                            guard let result = await account.removeDownloads() else {
                                downloadsMessage = "macOS did not return the list of downloaded files. Try again in a moment."
                                return
                            }
                            let kept = result.kept == 0 ? "" : " \(result.kept) stayed, because they are kept downloaded or have changes not yet on the NAS."
                            downloadsMessage = result.removed == 0 && result.kept == 0
                                ? "Nothing is downloaded right now."
                                : "Removed \(result.removed) downloaded \(result.removed == 1 ? "file" : "files").\(kept)"
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Nothing is deleted on the NAS.")
                }
            }
            Section("Troubleshooting") {
                LabeledContent {
                    Button("Rescan") { Task { await account.repair() } }
                } label: {
                    Text("Rescan local files")
                    Text("Use when files stop syncing. Compares this Mac's copy of the drive with the NAS again and retries what failed. Nothing is deleted.")
                }
                LabeledContent {
                    Button("Export…") { account.exportDiagnostics() }
                } label: {
                    Text("Export diagnostics")
                    Text("Saves a text file with the app's status and recent log, without file names, for a bug report.")
                }
                LabeledContent {
                    Button("Remove…", role: .destructive) { confirmingRemoval = true }
                } label: {
                    Text("Remove from this Mac")
                    Text("Use before deleting the app. Signs out and removes the drive from Finder with its downloaded copies, the login item, the saved password, and the app's settings and logs. Files on the NAS are not touched.")
                }
                .confirmationDialog("Remove Synology Drive from this Mac?", isPresented: $confirmingRemoval) {
                    Button("Remove", role: .destructive) { Task { await account.removeFromThisMac() } }
                } message: {
                    Text("Files on the NAS are not touched. Downloaded copies on this Mac are removed, except files with edits that have not reached the NAS. The app then quits.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            interval = account.prefs.checkInterval
            evict = account.prefs.evictChangedFiles
            notifications = account.prefs.notificationsEnabled
        }
    }
}

private struct FoldersTab: View {
    @ObservedObject var account: AccountController
    @State private var folders: [DriveItem] = []
    @State private var hidden: Set<String> = []
    @State private var message: String?

    var body: some View {
        Form {
            Section("Show in Finder") {
                ForEach(folders, id: \.fileID) { folder in
                    Toggle(folder.name.isEmpty ? "My Drive" : folder.name, isOn: Binding(
                        get: { !hidden.contains(folder.fileID) },
                        set: { shown in Task { await set(folder, shown: shown) } }))
                    // One folder always stays, because an empty drive looks broken.
                    .disabled(!hidden.contains(folder.fileID) && visibleCount <= 1)
                }
                if folders.isEmpty { Text(message ?? "Loading…").foregroundStyle(.secondary) }
            }
            if !folders.isEmpty, let message { Text(message).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .task {
            hidden = account.prefs.hiddenFolderIDs
            do { folders = try await account.allTopLevelFolders() } catch { message = "The folder list could not be loaded." }
        }
    }

    /// Counted from the listed folders, because a hidden id may belong to a folder that is gone.
    private var visibleCount: Int { folders.filter { !hidden.contains($0.fileID) }.count }

    private func set(_ folder: DriveItem, shown: Bool) async {
        message = nil
        // While paused the system does not apply the change, and an edit made in the folder before
        // resuming would meet its removal.
        if account.isPaused {
            message = "Resume syncing before changing which folders appear."
            return
        }
        if !shown, await account.hasUnsyncedChanges() {
            message = "Some changes have not synced yet. Try again when syncing has finished."
            return
        }
        // Checked again here, after the waits above, so that two quick clicks cannot hide every folder.
        if !shown, !folders.contains(where: { $0.fileID != folder.fileID && !hidden.contains($0.fileID) }) { return }
        if shown { hidden.remove(folder.fileID) } else { hidden.insert(folder.fileID) }
        account.prefs.hiddenFolderIDs = hidden
        await account.refreshFolders()
    }
}

private struct AccountTab: View {
    @ObservedObject var account: AccountController
    @State private var storage: DriveStorage?
    @State private var volume: VolumeSpace?

    var body: some View {
        Form {
            if case .signedIn(let username) = account.state {
                LabeledContent("Server", value: account.serverURL?.host() ?? "")
                LabeledContent("User", value: username)
                if let storage {
                    StorageBar(drive: storage, volume: volume)
                }
                Button("Sign Out") { Task { await account.signOut() } }
            } else {
                Text(account.status.title).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            storage = await account.storageUse()
            volume = await account.volumeSpace()
        }
    }
}

/// The NAS volume as one bar: what Drive uses, what else is in use, and what is free.
private struct StorageBar: View {
    let drive: DriveStorage
    let volume: VolumeSpace?

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let volume, volume.total > 0 {
                let parts = volume.parts(driveUses: drive.total)
                HStack {
                    Text("Storage")
                    Spacer()
                    Text("\(size(parts.free)) available of \(size(volume.total))").foregroundStyle(.secondary)
                }
                GeometryReader { geometry in
                    HStack(spacing: 1) {
                        // A slice too thin to see still gets two points, so Drive's share never vanishes.
                        Rectangle().fill(Color.accentColor)
                            .frame(width: max(2, geometry.size.width * CGFloat(parts.drive) / CGFloat(volume.total)))
                        Rectangle().fill(Color.secondary.opacity(0.55))
                            .frame(width: geometry.size.width * CGFloat(parts.other) / CGFloat(volume.total))
                        Rectangle().fill(Color.secondary.opacity(0.15))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .frame(height: 14)
                HStack(spacing: 14) {
                    legend(Color.accentColor, "Synology Drive", parts.drive)
                    legend(Color.secondary.opacity(0.55), "Other data", parts.other)
                    legend(Color.secondary.opacity(0.15), "Available", parts.free)
                }
                .font(.callout)
            } else {
                LabeledContent("Drive uses", value: size(drive.total))
            }
            Text("Drive's share is \(size(drive.files)) of files and versions and \(size(drive.database + drive.office)) of database and Office data.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func legend(_ color: Color, _ name: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text("\(name) \(size(bytes))")
        }
    }
}

/// What went wrong lately, one line per distinct problem, newest first.
private struct ActivityTab: View {
    @ObservedObject var account: AccountController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if account.activity.isEmpty {
                Spacer()
                Text("No problems in the last day.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(account.activity) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.text).fixedSize(horizontal: false, vertical: true)
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            HStack {
                Text("Problems from the last day. One that repeats is listed once.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { account.clearProblems() }.disabled(account.activity.isEmpty)
            }
        }
        .padding(16)
        .task { await account.refreshStatus() }
    }
}
