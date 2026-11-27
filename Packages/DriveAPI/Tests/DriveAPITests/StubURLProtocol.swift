import Foundation

/// Serves queued replies in order and records each request with its body.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var data: Data = Data()
        var contentType = "application/json"
        var error: URLError?
        var status = 200
    }

    struct Seen {
        var url: URL
        var body: Data
        var contentType: String?
        var headers: [String: String] = [:]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queue: [Reply] = []
    nonisolated(unsafe) private static var recorded: [Seen] = []
    /// When set, answers every request instead of the queue. Runs on the loading thread.
    nonisolated(unsafe) static var responder: ((Seen) -> Reply)?

    static func reset(_ replies: [Reply]) {
        lock.withLock {
            queue = replies
            recorded = []
            responder = nil
        }
    }

    static var seen: [Seen] { lock.withLock { recorded } }

    static func json(_ text: String) -> Reply { Reply(data: Data(text.utf8)) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let seen = Seen(url: request.url!, body: body, contentType: request.value(forHTTPHeaderField: "Content-Type"), headers: request.allHTTPHeaderFields ?? [:])
        let (queued, responder): (Reply?, ((Seen) -> Reply)?) = Self.lock.withLock {
            Self.recorded.append(seen)
            if Self.responder != nil { return (nil, Self.responder) }
            return (Self.queue.isEmpty ? nil : Self.queue.removeFirst(), nil)
        }
        let reply = responder.map { $0(seen) } ?? queued
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": reply.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

func formFields(_ body: Data) -> [String: String] {
    var fields: [String: String] = [:]
    for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        fields[String(parts[0])] = parts.count > 1 ? String(parts[1]).removingPercentEncoding : ""
    }
    return fields
}
