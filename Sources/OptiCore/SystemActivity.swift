import Foundation
import Darwin
import IOKit

/// The kernel's own judgment of how short on memory the Mac is (what Activity Monitor graphs).
public enum MemoryPressure: Sendable, Equatable {
    case normal, warning, critical, unknown

    /// Values of `kern.memorystatus_vm_pressure_level`.
    public init(level: Int32) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }
}

public struct SwapStats: Sendable {
    public let total: UInt64
    public let used: UInt64
}

/// Turns an ever-increasing byte counter into bytes per second.
public struct RateMeter: Sendable {
    private var last: (value: UInt64, time: TimeInterval)?
    public init() {}

    public mutating func rate(_ value: UInt64, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        defer { last = (value, time) }
        guard let last, time > last.time, value >= last.value else { return 0 }   // first sample or counter reset
        return Double(value - last.value) / (time - last.time)
    }
}

public enum SystemActivity {
    public static func memoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .unknown }
        return MemoryPressure(level: level)
    }

    public static func swap() -> SwapStats? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapStats(total: usage.xsu_total, used: usage.xsu_used)
    }

    public static var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }

    /// Total bytes read from and written to all disks since startup.
    public static func diskBytes() -> (read: UInt64, written: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS
        else { return (0, 0) }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, written)
    }

    /// Total bytes received and sent on Ethernet and Wi-Fi (en*) since startup.
    /// Reads the interface MIB, whose counters are full 64-bit (the routing-table listing wraps at 4 GB).
    public static func networkBytes() -> (received: UInt64, sent: UInt64) {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("net.link.generic.system.ifcount", &count, &size, nil, 0) == 0, count > 0 else { return (0, 0) }
        var received: UInt64 = 0, sent: UInt64 = 0
        for index in 1...count {
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, index, IFDATA_GENERAL]
            var data = ifmibdata()
            var length = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, 6, &data, &length, nil, 0) == 0 else { continue }
            let name = withUnsafeBytes(of: data.ifmd_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            guard name.hasPrefix("en") else { continue }
            received += data.ifmd_data.ifi_ibytes
            sent += data.ifmd_data.ifi_obytes
        }
        return (received, sent)
    }
}
