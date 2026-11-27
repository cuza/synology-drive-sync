/// What the menu says the app is doing. Built from facts the app can observe, in order of what
/// the user most needs to know.
public enum SyncStatus: Equatable, Sendable {
    case notSignedIn, signInNeeded, paused, offline
    /// Work is waiting because Low Power Mode is on and the system holds transfers back.
    case waitingForPower
    /// Items the system has stopped retrying.
    case problems(Int)
    /// Uploads and downloads in flight.
    case syncing(Int)
    case upToDate
    /// Not enough is known yet to say "up to date".
    case unknown

    /// `lastPollSucceeded` is nil until the first check of the server ends. `pending` is nil when
    /// the system's list of waiting items could not be read. `lowPower` is whether Low Power Mode
    /// is on.
    public init(
        signedIn: Bool, needsSignIn: Bool, paused: Bool, lastPollSucceeded: Bool?, inFlight: Int, pending: Int?, lowPower: Bool = false, failing: Bool = false
    ) {
        if !signedIn { self = .notSignedIn }
        else if needsSignIn { self = .signInNeeded }
        else if paused { self = .paused }
        else if lastPollSucceeded == false { self = .offline }
        // Operations that keep failing are a problem to show, whatever the power state.
        else if lowPower, !failing, inFlight > 0 || (pending ?? 0) > 0 { self = .waitingForPower }
        else if inFlight > 0 { self = .syncing(inFlight) }
        else if let pending, pending > 0 { self = .problems(pending) }
        else if lastPollSucceeded == nil || pending == nil { self = .unknown }
        else { self = .upToDate }
    }

    public var title: String {
        switch self {
        case .notSignedIn: return "Not signed in"
        case .signInNeeded: return "Sign-in needed"
        case .paused: return "Paused"
        case .offline: return "Offline"
        case .waitingForPower: return "Waiting for power"
        case .problems(let count): return "\(count) \(count == 1 ? "item" : "items") could not sync"
        case .syncing(let count): return "Syncing \(count) \(count == 1 ? "item" : "items")"
        case .upToDate: return "Up to date"
        case .unknown: return "Checking…"
        }
    }

    /// SF Symbol for the menu bar.
    public var symbolName: String {
        switch self {
        case .notSignedIn: return "externaldrive"
        case .signInNeeded: return "externaldrive.badge.person.crop"
        case .paused: return "pause.circle"
        case .offline: return "externaldrive.badge.xmark"
        case .waitingForPower: return "bolt.slash"
        case .problems: return "externaldrive.badge.exclamationmark"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .upToDate: return "externaldrive.badge.checkmark"
        case .unknown: return "externaldrive.badge.icloud"
        }
    }
}
