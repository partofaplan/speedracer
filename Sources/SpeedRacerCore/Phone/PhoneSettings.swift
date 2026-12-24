import Foundation
import SystemConfiguration

/// Whether a phone may use the app through a web page, and how it reaches it.
public struct PhoneSettings: Codable, Equatable, Sendable {
    public var isOn = false
    public var port = PhoneSettings.usualPort
    /// What a phone shows to be let in. Made when the page is first turned on.
    public var key = ""
    /// Keeps this Mac from going to sleep while the page is on.
    public var keepsAwake = false

    public static let usualPort = 8377
    /// Ports below these belong to the system.
    public static let portRange = 1024...65535

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try container.decodeIfPresent(Bool.self, forKey: .isOn) ?? false
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? Self.usualPort
        key = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
        keepsAwake = try container.decodeIfPresent(Bool.self, forKey: .keepsAwake) ?? false
    }

    /// The link a phone opens the first time, which hands over the key.
    public func link(host: String) -> String {
        "http://\(host):\(port)/?key=\(key)"
    }
}

/// How this Mac is reached from the network it is on.
public enum LocalAddresses {
    /// What the Mac is called in Sharing settings.
    public static var computerName: String? {
        SCDynamicStoreCopyComputerName(nil, nil) as String?
    }

    /// The Mac's name on the local network, which stays the same when its number changes.
    public static var name: String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" }
    }

    /// The Mac's numbers on the networks it is connected to.
    public static var numbers: [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [String] = []
        var item = list
        while let entry = item {
            item = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            // A number that starts this way means the network gave the Mac none.
            if !text.hasPrefix("169.254."), !found.contains(text) { found.append(text) }
        }
        return found
    }

    /// Every way to reach this Mac, the name first.
    public static var hosts: [String] {
        (name.map { [$0] } ?? []) + numbers
    }
}
