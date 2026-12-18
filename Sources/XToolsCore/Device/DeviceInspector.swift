import Darwin
import Foundation

struct NetworkInterfaceSnapshot: Equatable {
    let name: String
    let family: DeviceNetworkAddress.Family
    let address: String
    let prefixLength: Int?
    let isUp: Bool
    let isLoopback: Bool
}

public enum DeviceInspector {
    public static func localNetworkAddress(
        interfaceName: String? = nil,
        family: DeviceNetworkAddress.Family = .ipv4
    ) -> DeviceNetworkAddress? {
        let interfaces = networkInterfaceSnapshots(
            targetFamily: family,
            targetInterfaceName: interfaceName
        )
        guard let interfaceName else {
            return selectPreferredLocalNetworkAddress(from: interfaces, family: family)
        }

        return selectLocalNetworkAddress(
            from: interfaces,
            interfaceName: interfaceName,
            family: family
        )
    }

    static func selectPreferredLocalNetworkAddress(
        from interfaces: [NetworkInterfaceSnapshot],
        family targetFamily: DeviceNetworkAddress.Family
    ) -> DeviceNetworkAddress? {
        interfaces
            .enumerated()
            .compactMap { offset, interface -> (DeviceNetworkAddress, Int, Int)? in
                guard interface.family == targetFamily,
                      interface.isUp,
                      !interface.isLoopback,
                      isUsefulLocalAddress(interface.address, family: interface.family) else {
                    return nil
                }

                return (
                    DeviceNetworkAddress(
                        interfaceName: interface.name,
                        address: interface.address,
                        prefixLength: interface.prefixLength,
                        family: interface.family
                    ),
                    interfacePriority(interface.name),
                    offset
                )
            }
            .min { lhs, rhs in
                if lhs.1 != rhs.1 {
                    return lhs.1 < rhs.1
                }
                return lhs.2 < rhs.2
            }?
            .0
    }

    static func selectLocalNetworkAddress(
        from interfaces: [NetworkInterfaceSnapshot],
        interfaceName targetInterfaceName: String,
        family targetFamily: DeviceNetworkAddress.Family
    ) -> DeviceNetworkAddress? {
        for interface in interfaces {
            guard interface.name == targetInterfaceName,
                  interface.family == targetFamily,
                  interface.isUp,
                  !interface.isLoopback,
                  isUsefulLocalAddress(interface.address, family: interface.family) else {
                continue
            }

            return DeviceNetworkAddress(
                interfaceName: interface.name,
                address: interface.address,
                prefixLength: interface.prefixLength,
                family: interface.family
            )
        }

        return nil
    }

    private static func networkInterfaceSnapshots(
        targetFamily: DeviceNetworkAddress.Family? = nil,
        targetInterfaceName: String? = nil
    ) -> [NetworkInterfaceSnapshot] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let firstInterface = interfaces else {
            return []
        }
        defer { freeifaddrs(interfaces) }

        var snapshots: [NetworkInterfaceSnapshot] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = firstInterface

        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else {
                continue
            }

            guard let socketAddress = current.pointee.ifa_addr,
                  let family = DeviceNetworkAddress.Family(socketFamily: socketAddress.pointee.sa_family) else {
                continue
            }
            if let targetFamily, family != targetFamily {
                continue
            }

            guard let namePointer = current.pointee.ifa_name else {
                continue
            }
            if let targetInterfaceName {
                let matchesName = targetInterfaceName.withCString { targetCString in
                    strcmp(namePointer, targetCString) == 0
                }
                guard matchesName else { continue }
            }

            let length = socketLength(for: socketAddress.pointee.sa_family)
            guard socketAddress.pointee.sa_len >= length else { continue }
            guard let address = numericHostAddress(from: socketAddress, family: family) else {
                continue
            }

            snapshots.append(
                NetworkInterfaceSnapshot(
                    name: String(cString: namePointer),
                    family: family,
                    address: address,
                    prefixLength: prefixLength(from: current.pointee.ifa_netmask, family: socketAddress.pointee.sa_family),
                    isUp: true,
                    isLoopback: false
                )
            )
        }

        return snapshots
    }

    private static func numericHostAddress(
        from socketAddress: UnsafePointer<sockaddr>,
        family: DeviceNetworkAddress.Family
    ) -> String? {
        let raw = UnsafeRawPointer(socketAddress)
        switch family {
        case .ipv4:
            var addr = raw.loadUnaligned(as: sockaddr_in.self).sin_addr
            return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET_ADDRSTRLEN)) { buffer in
                guard let base = buffer.baseAddress,
                      inet_ntop(AF_INET, &addr, base, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return nil
                }
                return String(cString: base)
            }
        case .ipv6:
            var addr = raw.loadUnaligned(as: sockaddr_in6.self).sin6_addr
            return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET6_ADDRSTRLEN)) { buffer in
                guard let base = buffer.baseAddress,
                      inet_ntop(AF_INET6, &addr, base, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return nil
                }
                return String(cString: base)
            }
        }
    }

    private static func socketLength(for family: sa_family_t) -> socklen_t {
        Int32(family) == AF_INET
            ? socklen_t(MemoryLayout<sockaddr_in>.size)
            : socklen_t(MemoryLayout<sockaddr_in6>.size)
    }

    private static func isUsefulLocalAddress(_ address: String, family: DeviceNetworkAddress.Family) -> Bool {
        switch family {
        case .ipv4:
            return address != "0.0.0.0"
                && address != "255.255.255.255"
                && !address.hasPrefix("127.")
                && !address.hasPrefix("169.254.")
        case .ipv6:
            let lowercased = address.lowercased()
            return lowercased != "::"
                && lowercased != "::1"
                && !lowercased.hasPrefix("fe80:")
        }
    }

    private static func interfacePriority(_ name: String) -> Int {
        if name == "en0" { return 0 }
        if name.hasPrefix("en") { return 1 }
        if name.hasPrefix("bridge") { return 2 }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") { return 3 }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") { return 4 }
        return 5
    }

    static func prefixLength(from netmask: UnsafePointer<sockaddr>?, family: sa_family_t) -> Int? {
        guard let netmask else { return nil }

        let offset: Int?
        let byteCount: Int
        switch Int32(family) {
        case AF_INET:
            offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)
            byteCount = MemoryLayout<in_addr>.size
        case AF_INET6:
            offset = MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)
            byteCount = MemoryLayout<in6_addr>.size
        default:
            return nil
        }
        guard let offset else { return nil }
        // Darwin netmasks can omit trailing zero bytes.
        let bytes = UnsafeRawBufferPointer(start: netmask, count: Int(netmask.pointee.sa_len))
        return bytes.dropFirst(offset).prefix(byteCount).reduce(0) { $0 + $1.nonzeroBitCount }
    }

    public static func stringFromCStringBuffer(_ buffer: [CChar]) -> String {
        let endIndex = buffer.firstIndex(of: 0) ?? buffer.endIndex
        let bytes = buffer[..<endIndex].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension DeviceNetworkAddress.Family {
    init?(socketFamily: sa_family_t) {
        switch Int32(socketFamily) {
        case AF_INET:
            self = .ipv4
        case AF_INET6:
            self = .ipv6
        default:
            return nil
        }
    }
}
