import DriveAPI
import Foundation

/// Asks the server for its change counters on a timer and reports each result. A success carries
/// whether the counters moved since the last poll. The first success always counts as moved, so
/// changes made while the app was not running get picked up.
@MainActor
final class Poller {
    private let walker: ChangeWalker
    /// Read before every wait, so a changed setting applies without a restart.
    private let interval: () -> TimeInterval
    private let onPoll: (Result<Bool, Error>) async -> Void
    private var task: Task<Void, Never>?

    init(walker: ChangeWalker, interval: @escaping () -> TimeInterval, onPoll: @escaping (Result<Bool, Error>) async -> Void) {
        self.walker = walker
        self.interval = interval
        self.onPoll = onPoll
    }

    func start() {
        guard task == nil else { return }
        task = Task { [walker, interval, onPoll] in
            var last: SyncAnchor?
            while !Task.isCancelled {
                do {
                    let anchor = try await walker.currentAnchor()
                    await onPoll(.success(anchor != last))
                    last = anchor
                } catch {
                    await onPoll(.failure(error))
                }
                try? await Task.sleep(for: .seconds(interval()))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
