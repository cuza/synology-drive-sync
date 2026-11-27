import Foundation

enum Fixture {
    /// The whole reply, envelope included.
    static func reply(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try! Data(contentsOf: url)
    }

    /// Only the `data` object of the reply.
    static func data(_ name: String) -> Data {
        let object = try! JSONSerialization.jsonObject(with: reply(name)) as! [String: Any]
        return try! JSONSerialization.data(withJSONObject: object["data"]!)
    }
}
