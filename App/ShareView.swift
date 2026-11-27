import DriveAPI
import SwiftUI

/// The sharing options of one item: its address for people who already have access, and a
/// public link with its permissions, password and expiry.
struct ShareView: View {
    let item: DriveItem
    @ObservedObject var account: AccountController

    @State private var loaded = false
    @State private var existing: PublicLink?
    @State private var enabled = false
    @State private var access = PublicLink.Role.viewer
    @State private var allowDownload = true
    @State private var usePassword = false
    @State private var password = ""
    @State private var useExpiry = false
    @State private var expires = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    @State private var message: String?
    @State private var busy = false

    /// What the link lets people do. "View" splits into two server roles by the download switch.
    private var role: PublicLink.Role {
        access == .viewer ? (allowDownload ? .viewer : .previewer) : access
    }

    var body: some View {
        Form {
            Section("Link for people with access") {
                if let direct = account.directLink(for: item) {
                    linkRow(direct.absoluteString)
                    Text("Opens the item in Drive for people who can already reach it. To invite people, use Drive in the browser.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Public link") {
                Toggle("Share with anyone who has the link", isOn: $enabled)
                if enabled {
                    Picker("Anyone with the link can", selection: $access) {
                        Text("View").tag(PublicLink.Role.viewer)
                        Text("Comment").tag(PublicLink.Role.commenter)
                        Text("Edit").tag(PublicLink.Role.editor)
                    }
                    if access == .viewer {
                        Toggle("Allow download and copy", isOn: $allowDownload)
                    }
                    Toggle("Require a password", isOn: $usePassword)
                    if usePassword {
                        SecureField("Password", text: $password)
                    }
                    Toggle("Expire", isOn: $useExpiry)
                    if useExpiry {
                        DatePicker("Expires on", selection: $expires, in: Date()..., displayedComponents: .date)
                    }
                    if let existing {
                        linkRow(existing.url.absoluteString)
                    } else {
                        Text("The link appears here after you save.").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!loaded || busy || (enabled && usePassword && password.isEmpty))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 420)
        .task { await load() }
    }

    private func linkRow(_ text: String) -> some View {
        HStack {
            Text(text).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                message = "Copied."
            }
        }
    }

    private func load() async {
        do {
            show(try await account.publicLink(for: item.fileID))
            loaded = true
        } catch {
            message = "The sharing settings could not be loaded from the NAS."
        }
    }

    private func show(_ link: PublicLink?) {
        existing = link
        enabled = link != nil
        guard let link else { return }
        access = link.role == .previewer ? .viewer : link.role
        allowDownload = link.role != .previewer
        usePassword = !link.password.isEmpty
        password = link.password
        useExpiry = link.expires != nil
        if let date = link.expires { expires = date }
    }

    private func save() {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if enabled {
                    var link: PublicLink
                    if let existing { link = existing } else { link = try await account.createPublicLink(for: item.fileID) }
                    link.role = role
                    link.password = usePassword ? password : ""
                    // The link stays valid through the chosen day.
                    link.expires = useExpiry ? Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: expires) : nil
                    try await account.update(link, of: item.fileID)
                    show(try await account.publicLink(for: item.fileID))
                    message = "Saved."
                } else if let link = existing {
                    try await account.removePublicLink(link.linkID, of: item.fileID)
                    show(nil)
                    message = "The public link was removed."
                }
                await account.itemsChangedOnServer()
            } catch {
                message = "The NAS did not accept the change."
            }
        }
    }
}
