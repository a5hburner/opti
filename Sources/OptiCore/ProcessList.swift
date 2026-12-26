import Foundation
import Darwin

public struct ProcessSample: Identifiable, Hashable, Sendable {
    public var id: pid_t { pid }
    public let pid: pid_t
    public let name: String
    public let memory: UInt64          // physical footprint
    public let cpu: Double             // fraction of one core since last sample
    public let isMine: Bool
    public var path: String = ""
    public var parent: pid_t = 0
}

/// Samples processes with libproc. Only processes owned by the current user expose full info.
public final class ProcessList: @unchecked Sendable {
    private var lastCPU: [pid_t: (time: UInt64, at: UInt64)] = [:]
    private let uid = getuid()
    private let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t
    }()

    public init() {}

    public func sample() -> [ProcessSample] {
        let n = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) / MemoryLayout<pid_t>.size + 16)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let count = Int(bytes) / MemoryLayout<pid_t>.size
        let now = mach_absolute_time()
        var out: [ProcessSample] = []
        var nextCPU: [pid_t: (UInt64, UInt64)] = [:]

        for pid in pids.prefix(count) where pid > 0 {
            var usage = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            } == 0
            guard ok else { continue }

            var bsd = proc_bsdinfo()
            let isMine = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0
                && bsd.pbi_uid == uid

            // CPU time units from rusage are mach absolute time units.
            let cpuTime = usage.ri_user_time + usage.ri_system_time
            var cpu = 0.0
            if let prev = lastCPU[pid], now > prev.at, cpuTime >= prev.time {
                cpu = Double(cpuTime - prev.time) / Double(now - prev.at)
            }
            nextCPU[pid] = (cpuTime, now)
            var sample = ProcessSample(pid: pid, name: Self.name(of: pid), memory: usage.ri_phys_footprint,
                                     cpu: cpu, isMine: isMine)
            sample.path = Self.path(of: pid)
            sample.parent = isMine ? pid_t(bsd.pbi_ppid) : 0
            out.append(sample)
        }
        lastCPU = nextCPU.mapValues { (time: $0.0, at: $0.1) }
        return out
    }

    static func path(of pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    static func name(of pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(cString: buf)
            // Prefer the .app name for app processes.
            if let r = path.range(of: ".app/Contents/MacOS/") {
                return URL(fileURLWithPath: String(path[..<r.lowerBound])).lastPathComponent
            }
            return URL(fileURLWithPath: path).lastPathComponent
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        let n = String(cString: nameBuf)
        return n.isEmpty ? "pid \(pid)" : n
    }

    /// Sends SIGTERM (or SIGKILL when forced). Refuses other users' processes and Opti itself.
    @discardableResult
    public static func terminate(_ pid: pid_t, force: Bool) -> Bool {
        guard pid != getpid() else { return false }
        var bsd = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
              bsd.pbi_uid == getuid() else { return false }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }
}
