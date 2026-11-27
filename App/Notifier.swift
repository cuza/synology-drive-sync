import DriveAPI
import Foundation
import UserNotifications

/// Posts the two notifications the app has. Permission is asked for the first time one is due.
@MainActor
final class Notifier {
    private let prefs: Preferences
    private let seenKey = "notifiedEventIDs"

    init(prefs: Preferences) {
        self.prefs = prefs
    }

    /// Notifies once for each conflicted copy in the log.
    func notifyConflicts(in events: [SyncEvent]) {
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        let fresh = events.filter { $0.kind == .conflictedCopy && !seen.contains($0.id.uuidString) }
        guard !fresh.isEmpty else { return }
        for event in fresh {
            post(title: "Conflicted copy saved", body: "Your edit was saved as \(event.name ?? "a new file"). The version on the NAS was kept.")
        }
        // Only ids still in the log are kept, so the list cannot grow without bound.
        seen = seen.intersection(events.map(\.id.uuidString)).union(fresh.map(\.id.uuidString))
        UserDefaults.standard.set(Array(seen), forKey: seenKey)
    }

    func notifySignInNeeded() {
        post(title: "Sign-in needed", body: "Sign in again to keep syncing with your NAS.")
    }

    private func post(title: String, body: String) {
        guard prefs.notificationsEnabled else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
