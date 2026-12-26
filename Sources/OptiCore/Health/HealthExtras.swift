import Foundation

// MARK: - AI agents

public struct AgentUsage: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let pids: [pid_t]
    public let cpu: Double
    public let memory: UInt64
    /// The app's bundle, when it's an app (Quit); nil for command-line agents (End Session).
    public let appPath: String?
}

/// Finds AI agents and assistants, and adds up everything each one started.
public enum AIAgents {
    /// (display name, how to recognize its own process)
    static let known: [(String, (ProcessSample) -> Bool)] = [
        ("ChatGPT", { $0.path.contains("/ChatGPT.app/") }),
        ("Claude", { $0.path.contains("/Claude.app/") }),
        ("Claude Code", { ($0.path as NSString).lastPathComponent == "claude" }),
        ("Codex", { ($0.path as NSString).lastPathComponent == "codex" || $0.path.contains("/Codex.app/") }),
        ("Cursor", { $0.path.contains("/Cursor.app/") }),
        ("Windsurf", { $0.path.contains("/Windsurf.app/") }),
        ("GitHub Copilot", { $0.path.lowercased().contains("copilot") }),
        ("Gemini", { ($0.path as NSString).lastPathComponent == "gemini" || $0.path.contains("/Gemini.app/") }),
        ("LM Studio", { $0.path.contains("/LM Studio.app/") || ($0.path as NSString).lastPathComponent == "lms" }),
        ("Ollama", { $0.path.lowercased().contains("ollama") }),
        ("Perplexity", { $0.path.contains("/Perplexity.app/") }),
        ("aider", { ($0.path as NSString).lastPathComponent == "aider" }),
    ]

    public static func usage(_ samples: [ProcessSample]) -> [AgentUsage] {
        let byPid = Dictionary(uniqueKeysWithValues: samples.map { ($0.pid, $0) })
        var children: [pid_t: [pid_t]] = [:]
        for s in samples where s.parent > 1 { children[s.parent, default: []].append(s.pid) }

        func tree(_ root: pid_t) -> Set<pid_t> {
            var seen: Set<pid_t> = [root], stack = [root]
            while let p = stack.popLast() {
                for c in children[p] ?? [] where seen.insert(c).inserted { stack.append(c) }
            }
            return seen
        }

        var claimed = Set<pid_t>()
        var out: [AgentUsage] = []
        for (name, matches) in known {
            let roots = samples.filter(matches).map(\.pid).filter { !claimed.contains($0) }
            guard !roots.isEmpty else { continue }
            var all = Set<pid_t>()
            for r in roots { all.formUnion(tree(r)) }
            all.subtract(claimed)
            claimed.formUnion(all)
            let members = all.compactMap { byPid[$0] }
            let appPath = members.lazy.compactMap { s -> String? in
                guard let r = s.path.range(of: ".app/") else { return nil }
                return String(s.path[..<r.lowerBound]) + ".app"
            }.first
            out.append(AgentUsage(name: name, pids: Array(all).sorted(), cpu: members.reduce(0) { $0 + $1.cpu },
                                  memory: members.reduce(0) { $0 + $1.memory }, appPath: name == "Claude Code" || name == "Codex" && appPath == nil ? nil : appPath))
        }
        return out.sorted { $0.memory > $1.memory }
    }
}

// MARK: - What keeps the Mac awake

public struct WakeReason: Identifiable, Hashable, Sendable {
    public var id: String { "\(pid)-\(kind)-\(reason)" }
    public let pid: Int
    public let app: String
    public let kind: String
    public let reason: String
    public let duration: String

    /// Plain words for macOS's assertion types.
    public var what: String {
        switch kind {
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep": "keeping your Mac awake"
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion": "keeping the screen on"
        default: "keeping it busy"
        }
    }
}

public enum WakeReasons {
    /// Parses `pmset -g assertions`; skips macOS's own short-lived housekeeping.
    public static func parse(_ text: String) -> [WakeReason] {
        guard let start = text.range(of: "Listed by owning process:") else { return [] }
        let re = try! NSRegularExpression(pattern: #"pid (\d+)\(([^)]*)\): \[[^\]]+\] (\d+:\d+:\d+) (\w+) named: "([^"]*)""#)
        var out: [WakeReason] = []
        for line in text[start.upperBound...].split(separator: "\n") {
            let l = String(line)
            guard let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
                  let pidR = Range(m.range(at: 1), in: l), let appR = Range(m.range(at: 2), in: l),
                  let durR = Range(m.range(at: 3), in: l), let kindR = Range(m.range(at: 4), in: l), let nameR = Range(m.range(at: 5), in: l) else { continue }
            let kind = String(l[kindR])
            guard ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep",
                   "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains(kind) else { continue }
            let app = String(l[appR])
            if ["powerd", "WindowServer", "coreaudiod", "hidd"].contains(app) { continue }
            out.append(WakeReason(pid: Int(l[pidR]) ?? 0, app: app, kind: kind, reason: String(l[nameR]), duration: String(l[durR])))
        }
        return out
    }

    public static func current() -> [WakeReason] {
        parse(Shell.run("/usr/bin/pmset", ["-g", "assertions"]).output)
    }
}

// MARK: - History

public struct HistorySample: Codable, Sendable {
    public let t: Date
    public let cpu: Double
    public let mem: Double       // used fraction
    public let pressure: Int     // 0 normal, 1 warning, 2 critical
    public let freeGB: Double
    public let thermal: Int

    public init(t: Date, cpu: Double, mem: Double, pressure: Int, freeGB: Double, thermal: Int) {
        self.t = t; self.cpu = cpu; self.mem = mem; self.pressure = pressure; self.freeGB = freeGB; self.thermal = thermal
    }
}

/// One sample a minute, kept for 7 days on this Mac.
public enum HealthHistory {
    static var file: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/history.json")
    }

    public static func load() -> [HistorySample] {
        (try? JSONDecoder().decode([HistorySample].self, from: Data(contentsOf: file))) ?? []
    }

    public static func save(_ s: [HistorySample]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: file)
    }

    public static func trim(_ s: [HistorySample], now: Date = Date()) -> [HistorySample] {
        s.filter { now.timeIntervalSince($0.t) <= 7 * 86_400 }
    }

    /// Averages samples into `buckets` evenly spaced points over the last `span` seconds.
    public static func series(_ s: [HistorySample], span: TimeInterval, buckets: Int, now: Date = Date(),
                              value: (HistorySample) -> Double) -> [(Date, Double)] {
        let start = now.addingTimeInterval(-span), step = span / Double(buckets)
        var sums = [Double](repeating: 0, count: buckets), counts = [Int](repeating: 0, count: buckets)
        for x in s where x.t >= start {
            let i = min(buckets - 1, Int(x.t.timeIntervalSince(start) / step))
            sums[i] += value(x); counts[i] += 1
        }
        return (0..<buckets).compactMap { i in counts[i] == 0 ? nil : (start.addingTimeInterval(step * (Double(i) + 0.5)), sums[i] / Double(counts[i])) }
    }
}
