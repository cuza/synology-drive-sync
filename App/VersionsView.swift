import DriveAPI
import SwiftUI

/// Lists the saved versions of one file and restores one on request.
struct VersionsView: View {
    let fileID: String
    let fileName: String
    @ObservedObject var account: AccountController
    @State private var versions: [DriveVersion] = []
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(fileName).font(.headline)
            Table(versions) {
                TableColumn("Saved") { version in
                    Text(version.modified.formatted(date: .abbreviated, time: .shortened))
                }
                TableColumn("Size") { version in
                    Text(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file))
                }
                TableColumn("By") { version in Text(version.editor) }
                TableColumn("") { version in
                    if version.id == versions.first?.id {
                        Text("Current").foregroundStyle(.secondary)
                    } else {
                        Button("Restore") { restore(version) }.disabled(busy)
                    }
                }
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(message ?? "Restoring keeps every version. The restored content becomes the newest one.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 320)
        .task { await load() }
    }

    private func load() async {
        do {
            versions = try await account.versions(of: fileID)
            if versions.isEmpty { message = "This file has no saved versions." }
        } catch {
            message = "The versions could not be loaded from the NAS."
        }
    }

    private func restore(_ version: DriveVersion) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await account.restoreVersion(version.id, of: fileID)
                message = "Restored the version from \(version.modified.formatted(date: .abbreviated, time: .shortened))."
                await load()
            } catch {
                message = "That version could not be restored."
            }
        }
    }
}
