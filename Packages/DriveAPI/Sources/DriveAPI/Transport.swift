import Foundation

enum Transport {
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// JSON-quotes a string, which is how form-encoded Drive calls want string parameters.
    static func quote(_ string: String) -> String { json(string) }

    static func quote(_ strings: [String]) -> String { json(strings) }

    private static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }

    /// Keys are sorted so the output is stable.
    static func formBody(api: String, method: String, version: Int, params: [String: String], sid: String?) -> Data {
        var all = params
        all["api"] = api
        all["method"] = method
        all["version"] = String(version)
        all["_sid"] = sid
        let pairs = all.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { var code: Int }
        var success: Bool
        var data: T?
        var error: Failure?
    }

    private struct Probe: Decodable { var success: Bool }

    struct Empty: Decodable {}

    /// Unwraps `{"success": …, "data": …}`. A body that is not such an object counts as `unreachable`,
    /// since it came from something other than the Drive API, such as a proxy error page.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data, api: String) throws -> T {
        guard (try? JSONDecoder().decode(Probe.self, from: data)) != nil else { throw DriveError.unreachable }
        let envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        guard envelope.success else {
            throw DriveError(dsmCode: envelope.error?.code ?? 100, api: api)
        }
        if let value = envelope.data { return value }
        if let empty = Empty() as? T { return empty }
        throw DriveError.unreachable
    }
}
