import Foundation

public enum ServerAddressError: Error, Equatable {
    case httpsRequired
    case invalid
}

/// Turns what the user typed into the server's base URL. Only HTTPS is accepted, because the
/// password travels in the request body.
public func parseServerAddress(_ text: String) throws -> URL {
    var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.lowercased().hasPrefix("http://") { throw ServerAddressError.httpsRequired }
    if !text.lowercased().hasPrefix("https://") { text = "https://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    guard !text.contains(" "), var components = URLComponents(string: text), let host = components.host, !host.isEmpty else {
        throw ServerAddressError.invalid
    }
    components.scheme = "https"
    guard let url = components.url else { throw ServerAddressError.invalid }
    return url
}
