import DriveAPI
import SwiftUI

/// Receives the Synology Office documents the user double-clicks in Finder.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openDocument: ((URL) -> Void)?
    private var waiting: [URL] = []

    /// The app takes the "open documents" event itself. Left to the system, it would also bring
    /// up the app's first window, the sign-in form, for a moment on every document.
    func applicationWillFinishLaunching(_ notification: Notification) { takeOpenEvents() }
    func applicationDidFinishLaunching(_ notification: Notification) { takeOpenEvents() }

    private func takeOpenEvents() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openDocuments(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        // One document arrives alone, several as a list. Items of a list are numbered from 1.
        let entries = list.numberOfItems > 0 ? (1...list.numberOfItems).compactMap { list.atIndex($0) } : [list]
        let urls = entries.compactMap { $0.coerce(toDescriptorType: typeFileURL)?.fileURLValue }
        if let openDocument { urls.forEach(openDocument) } else { waiting += urls }
    }

    /// Documents that arrived before the app was ready are opened once it is.
    func ready(_ open: @escaping (URL) -> Void) {
        openDocument = open
        waiting.forEach(open)
        waiting = []
    }
}

@main
struct SynologyDriveSyncApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var account = AccountController()

    var body: some Scene {
        MenuBarExtra {
            MenuView(account: account)
                .task { await account.refreshStatus() }
        } label: {
            let _ = delegate.ready { [account] url in account.openOfficeDocument(at: url) }
            // Always the app's own NAS symbol, so the icon stays recognisable. A mark beside it
            // says when something needs the user: a problem, a needed sign-in, or no connection.
            Image("nas")
            switch account.status {
            case .problems, .signInNeeded, .offline: Text("!")
            default: EmptyView()
            }
        }
        // A file handed to the app, such as an Office document, must not open any of these windows.
        Window("Sign In to Synology Drive", id: "sign-in") {
            SignInView(account: account)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
        Window("Search Synology Drive", id: "search") {
            SearchView(account: account)
        }
        .handlesExternalEvents(matching: [])
        Window("Synology Drive Settings", id: "settings") {
            SettingsView(account: account)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
    }
}
