import Foundation
import Darwin

/// Moves heavy background work to background priority (the efficiency cores) so the app in front stays smooth.
public enum LoadBalancer {
    public struct Busy: Identifiable, Hashable, Sendable {
        public var id: pid_t { pid }
        public let pid: pid_t
        public let name: String
        public let cpu: Double
    }

    /// Your own processes using more than `threshold` of a core, except the app in front and Opti.
    public static func heavyBackground(threshold: Double = 0.3, frontmost: pid_t?, sampleSeconds: Double = 1) -> [Busy] {
        let list = ProcessList()
        _ = list.sample()
        Thread.sleep(forTimeInterval: sampleSeconds)
        let me = getpid()
        return list.sample()
            .filter { $0.isMine && $0.cpu >= threshold && $0.pid != me && $0.pid != frontmost && !isBackground($0.pid) }
            .sorted { $0.cpu > $1.cpu }
            .map { Busy(pid: $0.pid, name: $0.name, cpu: $0.cpu) }
    }

    public static func isBackground(_ pid: pid_t) -> Bool {
        var info = proc_taskinfo()
        // Background processes show a very low base priority (4).
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 else { return false }
        return info.pti_priority <= 4
    }

    /// Sends a process to the background (or back). Only works on your own processes.
    @discardableResult
    public static func setBackground(_ pid: pid_t, _ on: Bool) -> Bool {
        setpriority(PRIO_DARWIN_PROCESS, id_t(pid), on ? PRIO_DARWIN_BG : 0) == 0
    }
}
