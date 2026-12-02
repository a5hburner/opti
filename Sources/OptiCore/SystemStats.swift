import Foundation
import Darwin

public struct MemoryStats: Sendable {
    public let total: UInt64
    public let used: UInt64        // app + wired + compressed
    public let app: UInt64
    public let wired: UInt64
    public let compressed: UInt64
    public let cached: UInt64      // file-backed + purgeable
    public let free: UInt64
    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

public struct DiskStats: Sendable {
    public let total: Int64
    public let available: Int64
    public var used: Int64 { total - available }
    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

/// Reads CPU / memory / disk figures from the Mach kernel APIs.
public final class SystemStats: @unchecked Sendable {
    private var previousTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []

    public init() { _ = cpuUsage() }

    /// Overall CPU busy fraction (0…1) since the previous call.
    public func cpuUsage() -> Double {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return 0 }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var ticks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
        for i in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * i
            ticks.append((UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))))
        }
        defer { previousTicks = ticks }
        guard previousTicks.count == ticks.count else { return 0 }
        var busy: UInt64 = 0, total: UInt64 = 0
        for (now, before) in zip(ticks, previousTicks) {
            let u = now.user &- before.user, s = now.system &- before.system
            let i = now.idle &- before.idle, n = now.nice &- before.nice
            busy &+= u &+ s &+ n
            total &+= u &+ s &+ n &+ i
        }
        return total == 0 ? 0 : Double(busy) / Double(total)
    }

    public static var coreCount: Int { ProcessInfo.processInfo.activeProcessorCount }

    public static func memory() -> MemoryStats {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard kr == KERN_SUCCESS else {
            return MemoryStats(total: total, used: 0, app: 0, wired: 0, compressed: 0, cached: 0, free: total)
        }
        let page = UInt64(vm_kernel_page_size)
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        let cached = (UInt64(stats.external_page_count) + purgeable) * page
        let used = app + wired + compressed
        return MemoryStats(total: total, used: min(used, total), app: app, wired: wired,
                           compressed: compressed, cached: cached,
                           free: total > used ? total - used : 0)
    }

    public static func disk(_ url: URL = URL(fileURLWithPath: "/")) -> DiskStats {
        let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return DiskStats(total: Int64(v?.volumeTotalCapacity ?? 0),
                         available: v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    public static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
