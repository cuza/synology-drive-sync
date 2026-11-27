import Foundation
@testable import DriveAPI

/// Serves replies from a closure and records every call.
final class StubCaller: APICaller, @unchecked Sendable {
    struct Call: Equatable {
        var api: String
        var method: String
        var version: Int
        var params: [String: String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var reply: (Call) throws -> Data = { _ in Data() }
    var downloadBytes: Data?
    var uploads: [(call: Call, fileName: String, bytes: Data)] = []

    var calls: [Call] { lock.withLock { recorded } }

    func call(api: String, method: String, version: Int, params: [String: String]) async throws -> Data {
        let call = Call(api: api, method: method, version: version, params: params)
        lock.withLock { recorded.append(call) }
        return try reply(call)
    }

    func download(api: String, method: String, version: Int, params: [String: String]) async throws -> URL {
        lock.withLock { recorded.append(Call(api: api, method: method, version: version, params: params)) }
        guard let downloadBytes else { throw DriveError.unreachable }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try downloadBytes.write(to: url)
        return url
    }

    /// Answers uploads when set. Gets the bytes of the requested range and the extra headers.
    var uploadReply: ((Data, [String: String]) throws -> Data)?
    var uploadHeaders: [[String: String]] = []

    func upload(api: String, method: String, version: Int, fields: [String: String], fileURL: URL, fileName: String,
                range: Range<Int64>?, headers: [String: String]) async throws -> Data {
        let call = Call(api: api, method: method, version: version, params: fields)
        var bytes = try Data(contentsOf: fileURL)
        if let range { bytes = bytes.subdata(in: Int(range.lowerBound)..<Int(range.upperBound)) }
        lock.withLock {
            recorded.append(call)
            uploads.append((call, fileName, bytes))
            uploadHeaders.append(headers)
        }
        if let uploadReply { return try uploadReply(bytes, headers) }
        return try reply(call)
    }
}

func listReply(_ items: [[String: Any]], total: Int) -> Data {
    try! JSONSerialization.data(withJSONObject: ["success": true, "data": ["items": items, "total": total]])
}

func itemJSON(id: String, name: String = "f", dir: Bool = false) -> [String: Any] {
    ["file_id": id, "parent_id": "9", "name": name, "type": dir ? "dir" : "file", "size": 1, "hash": "",
     "sync_id": 1, "max_id": 1, "change_id": 1, "modified_time": 1, "created_time": 1, "capabilities": [:]]
}
