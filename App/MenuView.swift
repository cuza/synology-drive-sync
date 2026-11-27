import DriveAPI
import SwiftUI

/// The contents of the menu bar menu.
struct MenuView: View {
    @ObservedObject var account: AccountController
    @Environment(\.openWindow) private var openWindow

    private var signedIn: Bool {
        switch account.state {
        case .signedIn, .needsSignIn: return true
        default: return false
        }
    }

    var body: some View {
        Text(account.status.title)
        if signedIn, let checked = account.lastChecked {
            Text("Last checked \(checked.formatted(.relative(presentation: .named)))")
        }
        if !account.problems.isEmpty {
            Divider()
            // The details are in Settings, where there is room to read them.
            Button(account.problems.count == 1 ? "1 recent problem…" : "\(account.problems.count) recent problems…") {
                account.settingsTab = "activity"
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        Divider()
        if signedIn {
            Button("Open in Finder") { account.openInFinder() }
            Menu("Recent") {
                if account.recent.isEmpty { Text("No recent files") }
                ForEach(account.recent, id: \.fileID) { item in
                    Button(item.name) { Task { await account.reveal(item) } }
                }
            }
            Button("Search Drive…") {
                openWindow(id: "search")
                NSApp.activate(ignoringOtherApps: true)
            }
            if let server = account.serverURL {
                Button("Open Drive in Browser") { NSWorkspace.shared.open(server) }
            }
            if account.isPaused {
                Button("Resume Syncing") { Task { await account.resume() } }
            } else {
                Button("Pause Syncing") { Task { await account.pause() } }
            }
            Divider()
        }
        switch account.state {
        case .signedIn(let username):
            Text("Signed in as \(username)")
            Button("Sign Out") { Task { await account.signOut() } }
        case .needsSignIn:
            Button("Sign In Again…") { showSignIn() }
            Button("Sign Out") { Task { await account.signOut() } }
        default:
            Button("Sign In…") { showSignIn() }
        }
        Divider()
        Button("Settings…") {
            openWindow(id: "settings")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit") { NSApp.terminate(nil) }
    }

    private func showSignIn() {
        openWindow(id: "sign-in")
        NSApp.activate(ignoringOtherApps: true)
    }
}
