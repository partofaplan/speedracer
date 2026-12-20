import Foundation

/// Which sites an automation may talk to.
public struct WebPolicy: Sendable, Equatable {
    public let hosts: [String]

    public init(hosts: [String]) {
        self.hosts = Self.normalized(hosts)
    }

    /// Turns what a user typed ("https://API.GitHub.com/user", "*.example.org") into bare host names.
    /// Anything that is not a full host name, such as "com", is dropped: it would match half the internet.
    public static func normalized(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { entry -> String? in
            var text = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !text.isEmpty else { return nil }
            if let parsed = URL(string: text.contains("://") ? text : "https://" + text), let host = parsed.host { text = host }
            while text.hasPrefix("*.") || text.hasPrefix(".") { text = String(text.drop { $0 == "*" || $0 == "." }) }
            guard isLoopback(text) || (text.contains(".") && !text.hasSuffix(".")) else { return nil }
            guard text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
            return seen.insert(text).inserted ? text : nil
        }
    }

    public static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1"
    }

    /// A host matches itself and its subdomains: "github.com" covers "api.github.com", never "notgithub.com".
    public static func host(_ host: String, matches pattern: String) -> Bool {
        let host = host.lowercased()
        if host == pattern { return true }
        // Addresses made of numbers have no subdomains.
        guard pattern.contains(where: \.isLetter) else { return false }
        return host.hasSuffix("." + pattern)
    }

    /// True for an address on a listed site, over an encrypted connection. Plain `http` is accepted
    /// only for this Mac itself.
    public func allows(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else { return false }
        guard scheme == "https" || (scheme == "http" && Self.isLoopback(host)) else { return false }
        return hosts.contains { Self.host(host, matches: $0) }
    }

    public func covers(_ host: String) -> Bool {
        hosts.contains { Self.host(host, matches: $0) }
    }
}

/// Turns a web page into the text a person would read.
public enum HTMLText {
    private static func replace(_ text: String, _ pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }

    public static func plain(_ html: String) -> String {
        var text = replace(html, "<(script|style|noscript|svg|head)\\b.*?</\\1\\s*>", with: " ")
        text = replace(text, "<!--.*?-->", with: " ")
        text = replace(text, "<br\\s*/?>|</(p|div|li|tr|h[1-6]|section|article|title)\\s*>", with: "\n")
        text = replace(text, "<[^>]+>", with: " ")
        for (entity, character) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = replace(text, "[ \\t\\r\\f]+", with: " ")
        text = replace(text, " ?\\n ?", with: "\n")
        text = replace(text, "\\n{3,}", with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Makes web requests for an automation, to the sites it was given and no others.
///
/// A saved login is attached by this client, never by the model: the model names an address, and
/// if a login the automation may use belongs to that site, it is added to the request. A login is
/// sent only to its own sites, including across redirects, and anything that comes back is
/// searched for the secret before the model sees it.
public final class WebClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public struct Response: Sendable, Equatable {
        public var status: Int
        public var text: String
        public var truncated: Bool
        /// The label of the login that was attached, if any.
        public var login: String?
    }

    public static let textLimit = 6000
    static let downloadLimit = 3_000_000

    public let policy: WebPolicy
    public let canPost: Bool
    private let logins: [Credential]
    private let secretFor: @Sendable (Credential) throws -> CredentialSecret
    private let lock = NSLock()
    private var signedIn = Set<UUID>()
    private var usedSecrets: [String] = []
    /// No shared cookies or cache: each run starts signed out and leaves nothing behind.
    /// The session has no delegate of its own (it would keep this object alive for good); each
    /// request names this object as its delegate instead, so redirects are still checked.
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration)
    }()

    public init(hosts: [String], canPost: Bool, logins: [Credential], secretFor: @escaping @Sendable (Credential) throws -> CredentialSecret) {
        // A login's own sites are reachable, or it would be useless.
        policy = WebPolicy(hosts: hosts + logins.flatMap(\.hosts))
        self.canPost = canPost
        self.logins = logins
        self.secretFor = secretFor
    }

    deinit { session.invalidateAndCancel() }

    private func login(for url: URL) -> Credential? {
        guard let host = url.host else { return nil }
        return logins.first { WebPolicy(hosts: $0.hosts).covers(host) }
    }

    private func remember(_ secret: CredentialSecret) {
        lock.lock()
        for value in [secret.password, Data("\(secret.username):\(secret.password)".utf8).base64EncodedString()] where value.count >= 4 && !usedSecrets.contains(value) {
            usedSecrets.append(value)
        }
        lock.unlock()
    }

    /// Replaces any secret this client has used with a placeholder.
    func scrub(_ text: String) -> String {
        lock.lock()
        let secrets = usedSecrets
        lock.unlock()
        return secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "[hidden]") }
    }

    /// Adds a login to a request bound for one of its sites. Form logins are carried by cookies instead.
    private func attach(_ credential: Credential, to request: inout URLRequest) throws {
        let secret = try secretFor(credential)
        remember(secret)
        switch credential.kind {
        case .basic:
            let pair = Data("\(secret.username):\(secret.password)".utf8).base64EncodedString()
            request.setValue("Basic \(pair)", forHTTPHeaderField: "Authorization")
        case .bearer:
            request.setValue("Bearer \(secret.password)", forHTTPHeaderField: "Authorization")
        case .header:
            request.setValue(secret.password, forHTTPHeaderField: credential.headerName ?? "X-API-Key")
        case .form:
            break
        }
    }

    private func signIn(_ credential: Credential) async throws {
        guard !lock.withLock({ signedIn.contains(credential.id) }) else { return }
        guard let address = credential.loginURL, let url = URL(string: address), WebPolicy(hosts: credential.hosts).allows(url) else {
            throw WorkspaceError("The login “\(credential.label)” has no usable sign-in address.")
        }
        let secret = try secretFor(credential)
        remember(secret)
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: credential.usernameField ?? "username", value: secret.username),
            URLQueryItem(name: credential.passwordField ?? "password", value: secret.password),
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // URLComponents leaves "+" alone, which a form would read as a space.
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (_, response) = try await session.data(for: request, delegate: self)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<400).contains(status) else {
            throw WorkspaceError("Signing in with “\(credential.label)” failed (HTTP \(status)). Check the saved user name and password.")
        }
        _ = lock.withLock { signedIn.insert(credential.id) }
    }

    public func fetch(url address: String, method: String = "GET", body: String? = nil) async throws -> Response {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { throw WorkspaceError("“\(address)” is not a web address.") }
        guard ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else {
            throw WorkspaceError.refused("Only https web addresses can be fetched.")
        }
        guard policy.allows(url) else {
            let why = url.scheme?.lowercased() == "http" && policy.covers(host) ? "Only https addresses are allowed." : "\(host) is not one of the sites this automation may use."
            throw WorkspaceError.refused(why)
        }
        let verb = method.uppercased().isEmpty ? "GET" : method.uppercased()
        guard ["GET", "POST"].contains(verb) else { throw WorkspaceError.refused("Only GET and POST requests are available.") }
        guard verb == "GET" || canPost else { throw WorkspaceError.refused("This automation may read from websites but not send to them.") }

        var request = URLRequest(url: url)
        request.httpMethod = verb
        request.setValue("SpeedRacer-Automation", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, text/html;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        if verb == "POST", let body {
            request.httpBody = Data(body.utf8)
            let looksLikeJSON = body.trimmingCharacters(in: .whitespaces).first.map { "{[".contains($0) } ?? false
            request.setValue(looksLikeJSON ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let credential = login(for: url)
        if let credential {
            if credential.kind == .form { try await signIn(credential) } else { try attach(credential, to: &request) }
        }

        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw WorkspaceError("The site gave no usable response.") }
        let limited = data.prefix(Self.downloadLimit)
        var text = String(decoding: limited, as: UTF8.self)
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("html") || text.range(of: "<html", options: .caseInsensitive) != nil { text = HTMLText.plain(text) }
        if !type.isEmpty, !type.contains("text"), !type.contains("json"), !type.contains("xml"), !type.contains("javascript"), limited.contains(0) {
            text = "(The response is not text: \(type), \(ByteFormat.fileSize(Int64(data.count))).)"
        }
        text = scrub(text)
        let truncated = text.count > Self.textLimit || data.count > Self.downloadLimit
        return Response(status: http.statusCode, text: String(text.prefix(Self.textLimit)), truncated: truncated, login: credential?.label)
    }

    /// Follows a redirect only to an allowed site, and never carries a login to a site it does not belong to.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, policy.allows(url) else {
            completionHandler(nil)
            return
        }
        var next = request
        next.setValue(nil, forHTTPHeaderField: "Authorization")
        for credential in logins where credential.kind == .header {
            next.setValue(nil, forHTTPHeaderField: credential.headerName ?? "X-API-Key")
        }
        if let credential = login(for: url), credential.kind != .form {
            try? attach(credential, to: &next)
        }
        completionHandler(next)
    }
}
