#if os(macOS)
import AgentTermProtocol
import CoreServices
import Darwin
import Foundation
import SystemConfiguration

/// This Mac's addresses on the user's own network.
public enum LocalNetwork {
    /// The name other devices on the network find this Mac by ("mac.local"),
    /// which stays when the router gives it another address.
    public static func hostName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    public static func addresses() -> [String] {
        addresses(among: InterfaceAddress.all())
    }

    /// Only a private address, on Wi-Fi or a wire: a Mac given a public one
    /// is never opened to the internet, and a tunnel's is another way's.
    static func addresses(among found: [InterfaceAddress]) -> [String] {
        found.filter { $0.interface.hasPrefix("en") && isPrivate($0.value) }.map(\.text)
    }

    private static func isPrivate(_ address: UInt32) -> Bool {
        address & 0xFF00_0000 == 0x0A00_0000  // 10.0.0.0/8
            || address & 0xFFF0_0000 == 0xAC10_0000  // 172.16.0.0/12
            || address & 0xFFFF_0000 == 0xC0A8_0000  // 192.168.0.0/16
    }
}

/// An IPv4 address of an interface that is up.
struct InterfaceAddress: Equatable {
    var interface: String
    var value: UInt32

    var text: String { "\(value >> 24).\((value >> 16) & 0xff).\((value >> 8) & 0xff).\(value & 0xff)" }

    static func all() -> [InterfaceAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [InterfaceAddress] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                entry.pointee.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            found.append(InterfaceAddress(interface: String(cString: entry.pointee.ifa_name), value: value))
        }
        return found
    }
}
#endif
