import Foundation
import Network

/// One request from a browser.
public struct WebRequest: Equatable, Sendable {
    public var method: String
    /// The path without its query, percent-decoded.
    public var path: String
    public var query: [String: String] = [:]
    /// Names in lower case.
    public var headers: [String: String] = [:]
    public var body = Data()

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    public func cookie(_ name: String) -> String? {
        for pair in (headers["cookie"] ?? "").split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == name { return parts[1] }
        }
        return nil
    }

    /// The body as the fields of a JSON object. Empty when it is anything else.
    public var fields: [String: Any] {
        ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
    }
}

/// Reads a request out of what a browser has sent so far.
public enum WebRequestParser {
    public enum Outcome: Equatable, Sendable {
        /// More is to come.
        case incomplete
        case request(WebRequest)
        /// Not a request this server takes. The number is the HTTP status to answer with.
        case refused(Int)
    }

    public static let headerLimit = 16 * 1024
    /// A body holds a message, a prompt, or a photo that the page has made small enough before sending it.
    public static let bodyLimit = 1 << 20

    public static func parse(_ received: Data) -> Outcome {
        let data = Data(received)
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > headerLimit ? .refused(431) : .incomplete
        }
        guard end.lowerBound <= headerLimit else { return .refused(431) }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .refused(400) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { return .refused(400) }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .refused(400) }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { return .refused(400) }
            if let earlier = headers[name] { headers[name] = earlier + (name == "cookie" ? "; " : ", ") + value } else { headers[name] = value }
        }
        // Browsers give a body's length. One sent in chunks is not taken.
        guard headers["transfer-encoding"] == nil else { return .refused(501) }
        var length = 0
        if let stated = headers["content-length"] {
            guard let number = Int(stated), number >= 0 else { return .refused(400) }
            guard number <= bodyLimit else { return .refused(413) }
            length = number
        }
        guard data.endIndex - end.upperBound >= length else { return .incomplete }

        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let path = String(target[0]).removingPercentEncoding else { return .refused(400) }
        var query: [String: String] = [:]
        if target.count == 2 {
            for pair in target[1].split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "+", with: " ") }
                guard let name = parts[0].removingPercentEncoding, let value = (parts.count == 2 ? parts[1] : "").removingPercentEncoding else { return .refused(400) }
                query[name] = value
            }
        }
        let body = Data(data[end.upperBound..<(end.upperBound + length)])
        return .request(WebRequest(method: String(first[0]), path: path, query: query, headers: headers, body: body))
    }
}

/// What the server sends back.
public struct WebResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int = 200, type: String, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
        self.headers["Content-Type"] = type
    }

    public static func json(_ value: Any, status: Int = 200) -> WebResponse {
        let body = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data("{}".utf8)
        return WebResponse(status: status, type: "application/json; charset=utf-8", body: body)
    }

    /// An answer that says what went wrong, for the page to show.
    public static func problem(_ status: Int, _ message: String) -> WebResponse {
        json(["error": message], status: status)
    }

    public static func page(_ html: String, status: Int = 200) -> WebResponse {
        WebResponse(status: status, type: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    public static func text(_ text: String, type: String) -> WebResponse {
        WebResponse(type: type + "; charset=utf-8", body: Data(text.utf8))
    }

    /// A file that never changes under its address, so the browser may keep it.
    public static func kept(_ data: Data, type: String) -> WebResponse {
        WebResponse(type: type, body: data, headers: ["Cache-Control": "private, max-age=31536000, immutable"])
    }

    /// The bytes a `Range` header asks for, of a file of `count` bytes. `nil` when it asks for none that exist, or for several ranges.
    static func range(_ header: String, of count: Int) -> Range<Int>? {
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("bytes="), count > 0 else { return nil }
        let parts = text.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) && $0.count < 16 }) else { return nil }
        switch (Int(parts[0]), Int(parts[1])) {
        case (let first?, let last?): return first <= last && first < count ? first..<min(last, count - 1) + 1 : nil
        case (let first?, nil): return first < count ? first..<count : nil
        // The last so many bytes.
        case (nil, let length?): return length > 0 ? max(0, count - length)..<count : nil
        case (nil, nil): return nil
        }
    }

    /// A file that never changes under its address, of which a browser may ask for a part. A phone plays a clip only from a server that gives parts.
    public static func keptFile(_ url: URL, type: String, range header: String?) -> WebResponse? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), let count = Int(exactly: end) else { return nil }
        var headers = ["Cache-Control": "private, max-age=31536000, immutable", "Accept-Ranges": "bytes"]
        guard let header else {
            guard (try? handle.seek(toOffset: 0)) != nil, let all = try? handle.readToEnd() ?? Data(), all.count == count else { return nil }
            return WebResponse(type: type, body: all, headers: headers)
        }
        guard let range = range(header, of: count) else {
            headers["Content-Range"] = "bytes */\(count)"
            return WebResponse(status: 416, type: type, body: Data(), headers: headers)
        }
        guard (try? handle.seek(toOffset: UInt64(range.lowerBound))) != nil,
              let part = try? handle.read(upToCount: range.count) ?? Data(), part.count == range.count else { return nil }
        headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(count)"
        return WebResponse(status: 206, type: type, body: part, headers: headers)
    }

    private static let reasons = [
        200: "OK", 206: "Partial Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
        413: "Content Too Large", 416: "Range Not Satisfiable", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 501: "Not Implemented", 503: "Service Unavailable",
    ]

    /// The response as it goes over the wire. Every answer ends its connection, and none is kept unless it says so.
    public func serialized() -> Data {
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        all["Cache-Control"] = all["Cache-Control"] ?? "no-store"
        all["X-Content-Type-Options"] = "nosniff"
        all["Referrer-Policy"] = "no-referrer"
        // The page loads only its own files, and may not be shown inside another page.
        all["Content-Security-Policy"] = "default-src 'self'; img-src 'self' data: blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        for name in all.keys.sorted() {
            // A value never brings a line of its own.
            head += "\(name): \(all[name]!.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " "))\r\n"
        }
        return Data((head + "\r\n").utf8) + body
    }
}

/// A small web server for the page a phone opens. It answers one request per connection.
public final class WebServer: @unchecked Sendable {
    public typealias Handler = @Sendable (WebRequest) async -> WebResponse

    /// Connections open at once. A phone's browser opens a handful.
    public static let connectionLimit = 48
    /// How long a browser has to send its request.
    static let patience: TimeInterval = 20

    private final class Exchange: @unchecked Sendable {
        let connection: NWConnection
        var received = Data()
        var isAnswering = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    /// Whether the wait for the port has been answered.
    private final class Settled: @unchecked Sendable {
        var isSo = false
    }

    private let queue = DispatchQueue(label: "speedracer.web-server")
    private let handler: Handler
    private var listener: NWListener?
    private var exchanges: [ObjectIdentifier: Exchange] = [:]

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Opens the port and returns it. Port 0 takes any that is free. Throws when the port cannot be had.
    @discardableResult
    public func start(port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            // Read and written on the server's queue only.
            let settled = Settled()
            listener.stateUpdateHandler = { [weak self] state in
                var failure: Error?
                switch state {
                case .ready:
                    guard !settled.isSo else { return }
                    settled.isSo = true
                    self?.listener = listener
                    continuation.resume(returning: listener.port?.rawValue ?? port)
                    return
                case .failed(let error), .waiting(let error): failure = error
                case .cancelled: failure = CancellationError()
                default: return
                }
                listener.cancel()
                guard !settled.isSo, let failure else { return }
                settled.isSo = true
                continuation.resume(throwing: failure)
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for exchange in self.exchanges.values { exchange.connection.cancel() }
            self.exchanges = [:]
        }
    }

    private func accept(_ connection: NWConnection) {
        guard exchanges.count < Self.connectionLimit else { return connection.cancel() }
        let exchange = Exchange(connection)
        exchanges[ObjectIdentifier(exchange)] = exchange
        connection.stateUpdateHandler = { [weak self, weak exchange] state in
            guard let self, let exchange else { return }
            switch state {
            case .failed, .cancelled: self.exchanges[ObjectIdentifier(exchange)] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        // One that sends nothing, or never finishes, does not keep its place.
        queue.asyncAfter(deadline: .now() + Self.patience) { [weak exchange] in
            if let exchange, !exchange.isAnswering { exchange.connection.cancel() }
        }
        read(exchange)
    }

    private func read(_ exchange: Exchange) {
        exchange.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { exchange.received.append(data) }
            switch WebRequestParser.parse(exchange.received) {
            case .request(let request):
                exchange.isAnswering = true
                Task {
                    let response = await self.handler(request)
                    self.queue.async { self.send(response, to: exchange) }
                }
            case .refused(let status):
                exchange.isAnswering = true
                self.send(.problem(status, "SpeedRacer could not read that request."), to: exchange)
            case .incomplete:
                if isComplete || error != nil { exchange.connection.cancel() } else { self.read(exchange) }
            }
        }
    }

    private func send(_ response: WebResponse, to exchange: Exchange) {
        exchange.connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            exchange.connection.cancel()
        })
    }
}

/// The key a phone shows to be let in.
public enum WebKey {
    /// A new key: 32 bytes of chance, written so that it can go in a link.
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Whether what was offered is the key. Takes as long for a wrong key as for the right one, and no key lets nobody in.
    public static func matches(_ offered: String?, _ key: String) -> Bool {
        guard let offered, !key.isEmpty else { return false }
        let a = Array(offered.utf8), b = Array(key.utf8)
        var difference = UInt8(a.count == b.count ? 0 : 1)
        for index in b.indices { difference |= b[index] ^ (index < a.count ? a[index] : 0) }
        return difference == 0
    }
}
