import FileProvider
import Foundation

enum AppGroup {
    /// On macOS an app group that starts with the team id needs no provisioning profile entry, and
    /// only the build knows the team id, so the Info.plist carries the full name.
    static let id = Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String ?? ""
    static let domainIdentifier = NSFileProviderDomainIdentifier("drive")

    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)!
    }

    /// Where the extension keeps what it last saw in each listed folder.
    static var snapshots: URL {
        container.appendingPathComponent("snapshots", isDirectory: true)
    }

    /// Settings both the app and the extension read.
    static var defaults: UserDefaults { UserDefaults(suiteName: id) ?? .standard }

    /// The rolling text log both processes write, for export.
    static var diagnosticLog: URL { container.appendingPathComponent("diagnostics.log") }

    /// What was starred or labelled at the last check.
    static var marks: URL { container.appendingPathComponent("marks.json") }

    /// Holds the id of a file whose versions the user asked to see, until the app picks it up.
    static var versionsRequest: URL { container.appendingPathComponent("versions-request") }

    /// Holds the id of an item whose share link the user asked for, until the app picks it up.
    static var shareRequest: URL { container.appendingPathComponent("share-request") }

    /// Events the extension records for the app to show.
    static var eventLog: URL { container.appendingPathComponent("events.jsonl") }
}
