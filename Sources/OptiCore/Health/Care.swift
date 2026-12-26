import Foundation

/// A daily record of free disk space, used to forecast when the disk will fill.
public struct SpaceSample: Codable, Hashable, Sendable {
    public let date: Date
    public let free: Int64
    public init(date: Date, free: Int64) { self.date = date; self.free = free }
}

public struct CareAlert: Codable, Hashable, Identifiable, Sendable {
    public var id: String { key }
    /// Same key = same alert; it isn't repeated until its cooldown passes.
    public let key: String
    public let title: String
    public let body: String
    public let section: String
}

public struct CareState: Codable, Sendable {
    public var samples: [SpaceSample] = []
    public var lastAlerted: [String: Date] = [:]
    public var lastCheck: Date?
    public var lastWeekly: Date?
    public var weeklyReport: [String] = []
    public init() {}
}

/// Brello-style care: watches storage, backups, updates and stability, and speaks up early.
public enum Care {
    static var file: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/care.json")
    }

    public static func load() -> CareState {
        (try? JSONDecoder().decode(CareState.self, from: Data(contentsOf: file))) ?? CareState()
    }

    public static func save(_ s: CareState) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: file)
    }

    /// Keeps one sample per day, for 90 days.
    public static func record(_ state: inout CareState, free: Int64, now: Date = Date()) {
        let cal = Calendar.current
        state.samples.removeAll { cal.isDate($0.date, inSameDayAs: now) || now.timeIntervalSince($0.date) > 90 * 86_400 }
        state.samples.append(SpaceSample(date: now, free: free))
        state.samples.sort { $0.date < $1.date }
    }

    /// Days until free space reaches `floor` at the recent rate, using a least-squares line over the last 30 days.
    /// nil when space isn't shrinking or there's too little history.
    public static func daysUntilFull(_ samples: [SpaceSample], floor: Int64, now: Date = Date()) -> Int? {
        let recent = samples.filter { now.timeIntervalSince($0.date) <= 30 * 86_400 }
        guard recent.count >= 4, let first = recent.first, now.timeIntervalSince(first.date) >= 3 * 86_400 else { return nil }
        let xs = recent.map { $0.date.timeIntervalSince(first.date) / 86_400 }
        let ys = recent.map { Double($0.free) }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let sxx = zip(xs, xs).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mx) }
        guard sxx > 0 else { return nil }
        let slope = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / sxx   // bytes per day
        guard slope < -50_000_000 else { return nil }                                // shrinking by more than ~50 MB a day
        let latest = Double(recent.last!.free)
        let days = (latest - Double(floor)) / -slope
        return days > 0 ? Int(days.rounded()) : 0
    }

    /// The checks Care runs a few times a day. Each alert has a cooldown so it isn't repeated too often.
    public static func check(_ state: inout CareState, report: HealthReport, macOSUpdates: [String], now: Date = Date()) -> [CareAlert] {
        let disk = SystemStats.disk()
        record(&state, free: disk.available, now: now)
        var alerts: [(CareAlert, TimeInterval)] = []

        if let days = daysUntilFull(state.samples, floor: disk.total / 20, now: now), days <= 30 {
            alerts.append((CareAlert(key: "forecast", title: "Your Mac may be full in about \(days) day\(days == 1 ? "" : "s")",
                                     body: "Free space has been shrinking. Opti can find junk and big old files to clear.", section: "Health"), 3 * 86_400))
        }
        if disk.total > 0, Double(disk.available) / Double(disk.total) < 0.1 {
            alerts.append((CareAlert(key: "low-space", title: "Your disk is nearly full",
                                     body: "\(disk.available.bytesString) left. Clear some space before macOS slows down.", section: "System Junk"), 86_400))
        }
        for f in report.findings where f.area == .backups && f.severity >= .warning {
            alerts.append((CareAlert(key: "backup", title: f.title, body: f.detail, section: "Health"), 7 * 86_400))
        }
        for f in report.findings where f.area == .security && f.severity == .critical {
            alerts.append((CareAlert(key: "security-" + f.title, title: f.title, body: f.detail, section: "Protection"), 7 * 86_400))
        }
        if let update = macOSUpdates.first {
            alerts.append((CareAlert(key: "update-" + update, title: "A macOS update is waiting", body: update + ". It includes security fixes.", section: "Updater"), 3 * 86_400))
        }
        if report.findings.contains(where: { $0.area == .memory && $0.severity == .critical }) {
            alerts.append((CareAlert(key: "memory", title: "Your Mac is short on memory", body: "Quitting apps you aren't using will speed it up.", section: "Performance"), 86_400))
        }
        state.lastCheck = now
        return alerts.compactMap { alert, cooldown in
            if let last = state.lastAlerted[alert.key], now.timeIntervalSince(last) < cooldown { return nil }
            state.lastAlerted[alert.key] = now
            return alert
        }
    }

    /// Once a week: a short report.
    public static func weekly(_ state: inout CareState, report: HealthReport, now: Date = Date()) -> CareAlert? {
        if let last = state.lastWeekly, now.timeIntervalSince(last) < 7 * 86_400 { return nil }
        let week = state.samples.filter { now.timeIntervalSince($0.date) <= 7 * 86_400 }
        var lines = ["Health score \(report.score) of 100. \(report.sentence)"]
        if let first = week.first, let last = week.last, first.date != last.date {
            let change = last.free - first.free
            lines.append(change < 0 ? "Free space went down by \((-change).bytesString) this week." : "Free space went up by \(change.bytesString) this week.")
        }
        lines.append(contentsOf: report.needsAttention.prefix(3).map { "• \($0.title)" })
        state.lastWeekly = now
        state.weeklyReport = lines
        return CareAlert(key: "weekly", title: "Your weekly Mac report", body: lines.prefix(2).joined(separator: " "), section: "Health")
    }
}
