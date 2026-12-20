import CryptoKit
import Foundation
import Security

/// A saved login: what it is for and how it is presented to a site. The secret itself is not here.
public struct Credential: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// User name and password sent with each request (HTTP Basic).
        case basic
        /// A token sent as `Authorization: Bearer …`. Most APIs.
        case bearer
        /// A key sent in a header the site names, such as `X-API-Key`.
        case header
        /// User name and password posted to a sign-in form once, after which the site's cookie is used.
        case form

        public var title: String {
            switch self {
            case .basic: return "User name and password (HTTP Basic)"
            case .bearer: return "API token (Bearer)"
            case .header: return "API key in a header"
            case .form: return "Sign-in form"
            }
        }

        public var needsUsername: Bool { self == .basic || self == .form }
    }

    public var id = UUID()
    /// The user's name for it, such as "GitHub".
    public var label: String
    /// The only sites this login is ever sent to, as host names. A host covers its subdomains.
    public var hosts: [String]
    public var kind: Kind
    /// For `.header`: the header's name.
    public var headerName: String?
    /// For `.form`: where the form posts to, and what it calls its fields.
    public var loginURL: String?
    public var usernameField: String?
    public var passwordField: String?

    public init(label: String, hosts: [String], kind: Kind) {
        self.label = label
        self.hosts = hosts
        self.kind = kind
    }

    /// What must be fixed before this login can be saved, or `nil`.
    public var problem: String? {
        if label.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the login a name." }
        if WebPolicy.normalized(hosts).isEmpty { return "Say which site it is for, such as api.github.com." }
        switch kind {
        case .header:
            let name = headerName?.trimmingCharacters(in: .whitespaces) ?? ""
            if name.isEmpty || name.contains(where: { !$0.isASCII || $0 == ":" || $0.isWhitespace }) { return "Give the header's name, such as X-API-Key." }
        case .form:
            guard let address = loginURL, let url = URL(string: address), let host = url.host else { return "Give the address the sign-in form posts to." }
            if !WebPolicy(hosts: hosts).allows(url) { return "The sign-in address (\(host)) is not one of this login's sites." }
        case .basic, .bearer:
            break
        }
        return nil
    }
}

/// The secret part of a login. Stored only in the keychain, as one encrypted item.
public struct CredentialSecret: Codable, Equatable, Sendable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// Somewhere secrets can be kept.
public protocol SecretStore: Sendable {
    func save(_ data: Data, for id: String) throws
    func load(_ id: String) throws -> Data?
    func delete(_ id: String) throws
}

/// The macOS keychain. Items are encrypted by the system and tied to this app: another program
/// asking for one makes macOS ask the user first.
public struct KeychainStore: SecretStore {
    public let service: String

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
    }

    /// The app's own service name. A data folder chosen with `SPEEDRACER_HOME` gets its own, so
    /// scratch setups never see or disturb the real logins.
    public static var defaultService: String {
        let base = "dev.speedracer.app.logins"
        guard let override = ProcessInfo.processInfo.environment["SPEEDRACER_HOME"], !override.isEmpty else { return base }
        let digest = SHA256.hash(data: Data(override.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(base).scratch-\(digest)"
    }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    private func failure(_ status: OSStatus, _ doing: String) -> EngineError {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return EngineError("The keychain could not \(doing): \(reason)")
    }

    public func save(_ data: Data, for id: String) throws {
        let update = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw failure(update, "save the login") }
        var item = query(id)
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "SpeedRacer login"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status, "save the login") }
    }

    public func load(_ id: String) throws -> Data? {
        var item = query(id)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status, "read the login") }
        return result as? Data
    }

    public func delete(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status, "remove the login") }
    }
}

/// Keeps secrets in memory only. For tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func save(_ data: Data, for id: String) throws {
        lock.lock()
        items[id] = data
        lock.unlock()
    }

    public func load(_ id: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items[id]
    }

    public func delete(_ id: String) throws {
        lock.lock()
        items[id] = nil
        lock.unlock()
    }
}

/// The user's saved logins.
///
/// What each login is for is kept in a small file. The user name and password are kept together
/// in the keychain and are read only at the moment a request needs them.
public struct CredentialVault: Sendable {
    public let file: URL
    public let store: any SecretStore

    public init(file: URL = AppPaths.root.appendingPathComponent("logins.json"), store: any SecretStore = KeychainStore()) {
        self.file = file
        self.store = store
    }

    public func list() -> [Credential] {
        (JSONFile.load([Credential].self, from: file) ?? [])
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    /// Adds or updates a login. Pass `secret` as `nil` to keep the one already stored.
    public func save(_ credential: Credential, secret: CredentialSecret?) throws {
        var credential = credential
        credential.hosts = WebPolicy.normalized(credential.hosts)
        if let problem = credential.problem { throw EngineError(problem) }
        if let secret {
            try store.save(try JSONEncoder().encode(secret), for: credential.id.uuidString)
        } else if try store.load(credential.id.uuidString) == nil {
            throw EngineError("Enter the password or token for this login.")
        }
        var all = list().filter { $0.id != credential.id }
        all.append(credential)
        guard JSONFile.save(all, to: file, ownerOnly: true) else { throw EngineError("The login could not be saved.") }
    }

    public func delete(_ id: UUID) throws {
        try store.delete(id.uuidString)
        JSONFile.save(list().filter { $0.id != id }, to: file, ownerOnly: true)
    }

    public func secret(for credential: Credential) throws -> CredentialSecret {
        guard let data = try store.load(credential.id.uuidString), let secret = try? JSONDecoder().decode(CredentialSecret.self, from: data) else {
            throw EngineError("The saved login “\(credential.label)” has no password in the keychain. Enter it again in Settings → Logins.")
        }
        return secret
    }
}
