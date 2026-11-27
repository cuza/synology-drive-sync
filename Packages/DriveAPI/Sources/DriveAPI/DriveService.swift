import Foundation

/// The Drive operations the File Provider extension and the change walker need.
public protocol DriveService: Sendable {
    /// My Drive first, then team folders, named as Drive shows them.
    func topLevelFolders() async throws -> [DriveItem]
    func item(id: String) async throws -> DriveItem
    func children(of id: String) async throws -> [DriveItem]
    /// Writes the content to `destination`. Leaves no file behind when it throws.
    func download(id: String, expectedSize: Int64, to destination: URL) async throws
    func createFolder(name: String, parentID: String) async throws -> DriveItem
    /// With `replacingID` nil, creates a file and fails with `nameConflict` if the name exists.
    /// With `replacingID` set, uploads a new version of that item.
    func upload(fileURL: URL, name: String, parentID: String, replacingID: String?) async throws -> DriveItem
    func rename(id: String, to name: String) async throws -> DriveItem
    /// The server gives a moved item a new id. The returned item carries it.
    func move(id: String, toParentID: String) async throws -> DriveItem
    /// Moves the item to the Drive trash.
    func delete(id: String) async throws
}

/// Sends one web API call with the session attached. `Session` is the real one.
protocol APICaller: Sendable {
    /// `params` values are already encoded the way the form body wants them.
    func call(api: String, method: String, version: Int, params: [String: String]) async throws -> Data
    /// Returns a temporary file the caller owns.
    func download(api: String, method: String, version: Int, params: [String: String]) async throws -> URL
    /// Multipart upload. `fields` values are sent as plain text. `range` picks the bytes of the file
    /// to send, nil for all of it. Throws `payloadTooLarge` when the request is refused for its size.
    func upload(api: String, method: String, version: Int, fields: [String: String], fileURL: URL, fileName: String,
                range: Range<Int64>?, headers: [String: String]) async throws -> Data
}
