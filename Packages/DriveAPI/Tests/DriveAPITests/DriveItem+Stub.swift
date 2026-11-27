import Foundation
import DriveAPI

extension DriveItem {
    static func stub(
        id: String, parent: String = "0", name: String = "item", dir: Bool = false, size: Int64 = 0,
        hash: String = "", sync: Int64 = 1, max: Int64? = nil, change: Int64 = 1
    ) -> DriveItem {
        DriveItem(
            fileID: id, parentID: parent, name: name, isDirectory: dir, size: size, hash: hash,
            syncID: sync, maxID: max ?? sync, changeID: change,
            modified: Date(timeIntervalSince1970: 0), created: Date(timeIntervalSince1970: 0),
            capabilities: DriveCapabilities(
                canRead: true, canWrite: true, canRename: true, canDelete: true, canOrganize: true, canDownload: true))
    }
}
