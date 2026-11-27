import DriveAPI
import DriveFileProvider
import FileProvider

final class Enumerator: NSObject, NSFileProviderEnumerator {
    private let container: NSFileProviderItemIdentifier
    private let provider: FileProviderExtension

    init(container: NSFileProviderItemIdentifier, provider: FileProviderExtension) {
        self.container = container
        self.provider = provider
    }

    func invalidate() {}

    private var kind: String {
        switch container {
        case .workingSet: return "working set"
        case .rootContainer: return "root"
        case .trashContainer: return "trash"
        default: return "folder"
        }
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        log.notice("enumerateItems \(self.kind, privacy: .public) started")
        Task {
            do {
                switch container {
                case .workingSet:
                    // Nothing is pinned to the working set. It exists to carry changes.
                    break
                case .trashContainer:
                    // Each top-level folder has its own trash on the server. They show as one here.
                    var trashed: [DriveItem] = []
                    for top in provider.prefs.visible(try await provider.service.topLevelFolders()) {
                        trashed += (try? await provider.client.trashedItems(inTopLevel: top.fileID)) ?? []
                    }
                    // Items the user emptied from the Mac's Trash stay on the NAS and are left out here.
                    observer.didEnumerate(provider.prefs.trashToShow(trashed).map { provider.make($0, isTopLevel: false) })
                case .rootContainer:
                    let tops = provider.prefs.visible(try await provider.service.topLevelFolders())
                    await provider.topLevel.set(tops)
                    try provider.walker.record(children: tops, of: ChangeWalker.rootKey)
                    observer.didEnumerate(tops.map { provider.make($0, isTopLevel: true) })
                default:
                    // The listing is remembered so the next change walk can tell what was added or removed here.
                    let children = try await provider.service.children(of: container.rawValue)
                    try provider.walker.record(children: children, of: container.rawValue)
                    observer.didEnumerate(children.map { provider.make($0, isTopLevel: false) })
                }
                observer.finishEnumerating(upTo: nil)
                log.notice("enumerateItems \(self.kind, privacy: .public) finished")
            } catch {
                log.error("enumerateItems \(self.kind, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                observer.finishEnumeratingWithError(fileProviderError(for: error))
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        // Items are global to the domain, so changes are reported once, through the working set.
        guard container == .workingSet else {
            observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
            return
        }
        Task {
            do {
                // ponytail: the walk updates the snapshots as it goes, so a walk whose result the system
                // never commits loses those changes until the folder is listed again. Keep the last
                // result per anchor if that shows up in practice.
                let changes = try await provider.walker.changes(since: try SyncAnchor(data: anchor.rawValue))
                // A team folder added since the root was listed must be known as top-level before mapping.
                if !changes.updated.isEmpty { try await provider.topLevel.refresh(from: provider.service) }
                var updated: [NSFileProviderItem] = []
                for item in changes.updated { updated.append(try await provider.providerItem(item)) }
                // Items whose kept state the user just changed are reported again with their new download policy.
                let marked = await provider.itemsWithChangedMarks()
                for id in provider.takeItemsToRereport().union(marked).subtracting(changes.updated.map(\.fileID)).subtracting(changes.deletedIDs) {
                    do { updated.append(try await provider.currentItem(id)) }
                    catch DriveError.notFound {}
                    // Any other failure, such as an unreachable server, is tried again at the next listing.
                    catch { provider.rereportLater([id]) }
                }
                // macOS keeps serving the old copy of a downloaded file until its background download runs,
                // which can take minutes. Dropping the copy first makes the next open fetch the new version.
                // The system refuses to evict a file with unsynced local edits.
                // ponytail: a rename also evicts, since the snapshot holds no content hash. Store the hash
                // per child if re-downloading renamed files costs too much.
                if let manager = NSFileProviderManager(for: provider.domain) {
                    for item in changes.updated where provider.prefs.shouldEvict(item, ancestorIDs: await provider.ancestorIDs(of: item)) {
                        do { try await manager.evictItem(identifier: NSFileProviderItemIdentifier(item.fileID)) }
                        catch { log.notice("evict skipped: \(String(describing: (error as NSError).code), privacy: .public)") }
                    }
                }
                // An item trashed on the NAS moves to the drive's trash here too, instead of vanishing.
                let split = await changes.separatingTrashed { try? await provider.client.item(id: $0, includingTrashed: true) }
                updated += split.trashed.map { provider.make($0, isTopLevel: false) }
                if !updated.isEmpty { observer.didUpdate(updated) }
                if !split.deletedIDs.isEmpty {
                    observer.didDeleteItems(withIdentifiers: split.deletedIDs.map { NSFileProviderItemIdentifier($0) })
                }
                observer.finishEnumeratingChanges(upTo: NSFileProviderSyncAnchor(changes.anchor.data), moreComing: false)
                log.notice("enumerateChanges reported \(updated.count) updates, \(changes.deletedIDs.count) deletions")
                if !updated.isEmpty || !changes.deletedIDs.isEmpty {
                    diagnostics.write("changes reported: \(updated.count) updates, \(changes.deletedIDs.count) deletions")
                }
            } catch ChangeWalkerError.anchorExpired {
                log.error("enumerateChanges: anchor expired")
                diagnostics.write("change listing: anchor expired")
                // The snapshots stay. The system does not list folders again after this error, and the
                // next walk compares the server with them as usual.
                observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            } catch {
                log.error("enumerateChanges failed: \(String(describing: error), privacy: .public)")
                diagnostics.write("change listing failed: \(error)")
                observer.finishEnumeratingWithError(fileProviderError(for: error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        Task {
            completionHandler((try? await provider.walker.currentAnchor()).map { NSFileProviderSyncAnchor($0.data) })
        }
    }
}
