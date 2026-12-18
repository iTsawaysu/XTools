import AppKit
import Darwin
import XToolsCore
import Foundation
import SystemConfiguration

@MainActor
enum MacDeviceInformationCollector {
    private static let hostQueue = DispatchQueue(label: "XTools.DeviceInformation.Host", qos: .userInitiated)

    private struct StaticHardwareIdentity: Sendable {
        let operatingSystemVersion: String
        let architecture: String
        let machineModel: String?
        let cpuName: String?
        let processorCount: Int
        let physicalMemory: UInt64
    }

    private struct DynamicHostSnapshot: Sendable {
        let deviceName: String?
        let hostName: String?
        let localNetworkAddress: DeviceNetworkAddress?
    }

    private static let staticHardware: StaticHardwareIdentity = {
        let process = ProcessInfo.processInfo
        return StaticHardwareIdentity(
            operatingSystemVersion: normalizedOperatingSystemVersion(process.operatingSystemVersionString),
            architecture: architectureName,
            machineModel: sysctlString("hw.model"),
            cpuName: sysctlString("machdep.cpu.brand_string"),
            processorCount: process.processorCount,
            physicalMemory: process.physicalMemory
        )
    }()

    static func capture() async -> DeviceInformationSnapshot {
        // 使用本地 SystemConfiguration + POSIX gethostname 替代已废弃且会触发同步
        // mDNS/DNS 查询的 Host.current()，同时将网卡枚举移出主线程。
        let dynamic: DynamicHostSnapshot = await withCheckedContinuation { continuation in
            hostQueue.async {
                let deviceName = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let hostName = posixHostName()
                let address = DeviceInspector.localNetworkAddress(family: .ipv4)
                continuation.resume(returning: DynamicHostSnapshot(
                    deviceName: deviceName?.isEmpty == false ? deviceName : nil,
                    hostName: hostName,
                    localNetworkAddress: address
                ))
            }
        }
        let process = ProcessInfo.processInfo
        let screens = NSScreen.screens
        let hardware = staticHardware

        return DeviceInformationSnapshot(
            operatingSystemVersion: hardware.operatingSystemVersion,
            architecture: hardware.architecture,
            machineModel: hardware.machineModel,
            cpuName: hardware.cpuName,
            deviceName: dynamic.deviceName,
            hostName: dynamic.hostName,
            timeZoneIdentifier: TimeZone.current.identifier,
            processorCount: hardware.processorCount,
            physicalMemory: hardware.physicalMemory,
            systemUptime: process.systemUptime,
            localNetworkAddress: dynamic.localNetworkAddress,
            displays: screens.map(Self.displaySnapshot)
        )
    }

    private nonisolated static func posixHostName() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&buffer, buffer.count - 1) == 0 else {
            return nil
        }
        let value = DeviceInspector.stringFromCStringBuffer(buffer)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func normalizedOperatingSystemVersion(_ raw: String) -> String {
        var value = raw
        for prefix in ["版本", "Version "] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        return value
    }

    private static var architectureName: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "未知"
        #endif
    }

    private static func displaySnapshot(_ screen: NSScreen) -> DeviceDisplaySnapshot {
        let displayID = displayID(for: screen)
        let role: DeviceDisplayRole
        let connection: DeviceDisplayConnection

        if let displayID {
            role = CGDisplayIsMain(displayID) != 0 ? .main : .extended
            connection = CGDisplayIsBuiltin(displayID) != 0 ? .builtIn : .external
        } else {
            role = .unknown
            connection = .unknown
        }

        return DeviceDisplaySnapshot(
            pixelSize: pixelSize(screen),
            role: role,
            connection: connection,
            rotationDegrees: displayID.map { Int(CGDisplayRotation($0)) } ?? 0
        )
    }

    private static func pixelSize(_ screen: NSScreen) -> DevicePixelSize {
        let logicalSize = screen.frame.size
        let scale = screen.backingScaleFactor
        return DevicePixelSize(
            width: Int(logicalSize.width * scale),
            height: Int(logicalSize.height * scale)
        )
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return screenNumber.map { CGDirectDisplayID(truncating: $0) }
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }

        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            return nil
        }

        let string = DeviceInspector.stringFromCStringBuffer(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return string.isEmpty ? nil : string
    }
}
