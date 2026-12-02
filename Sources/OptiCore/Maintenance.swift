import Foundation

/// A one-off maintenance job built from standard macOS command-line tools.
public struct MaintenanceTask: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let detail: String
    public let needsAdmin: Bool
    public let command: String
    /// Shown as a warning when the task has side effects worth knowing about.
    public let caution: String?
    public let selectedByDefault: Bool
}

public enum Maintenance {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    public static let tasks: [MaintenanceTask] = [
        MaintenanceTask(
            id: "dns", title: "Flush DNS Cache", symbol: "network",
            detail: "Clears saved website addresses. Fixes sites that won't load or load an old version.",
            needsAdmin: true, command: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder",
            caution: nil, selectedByDefault: true),
        MaintenanceTask(
            id: "ram", title: "Free Up Memory", symbol: "memorychip",
            detail: "Releases memory macOS is holding as cache. Helps briefly after closing heavy apps.",
            needsAdmin: true, command: "/usr/sbin/purge",
            caution: "macOS manages memory well on its own, so the effect is temporary. Your Mac may pause for a few seconds.",
            selectedByDefault: true),
        MaintenanceTask(
            id: "launchservices", title: "Rebuild \"Open With\" List", symbol: "list.bullet.rectangle",
            detail: "Fixes duplicate or missing apps in Finder's Open With menu and wrong default apps.",
            needsAdmin: false, command: "\(lsregister) -r -domain local -domain system -domain user",
            caution: nil, selectedByDefault: true),
        MaintenanceTask(
            id: "quicklook", title: "Clear Quick Look Cache", symbol: "eye",
            detail: "Clears stored file previews and thumbnails. Fixes previews that are blank or out of date.",
            needsAdmin: false, command: "/usr/bin/qlmanage -r cache >/dev/null; /usr/bin/qlmanage -r >/dev/null",
            caution: nil, selectedByDefault: true),
        MaintenanceTask(
            id: "fonts", title: "Clear Font Caches", symbol: "textformat",
            detail: "Fixes garbled or missing text and fonts that won't show up.",
            needsAdmin: false, command: "/usr/bin/atsutil databases -removeUser",
            caution: "Quit and reopen apps afterwards, or restart, for the change to take effect.",
            selectedByDefault: false),
        MaintenanceTask(
            id: "snapshots", title: "Thin Time Machine Snapshots", symbol: "clock.arrow.circlepath",
            detail: "Removes local Time Machine snapshots stored on this Mac to free disk space. Backups on your backup drive aren't touched.",
            needsAdmin: true, command: "/usr/bin/tmutil thinlocalsnapshots / 999999999999999 4",
            caution: nil, selectedByDefault: false),
        MaintenanceTask(
            id: "spotlight", title: "Reindex Spotlight", symbol: "magnifyingglass",
            detail: "Rebuilds the search index. Fixes Spotlight not finding files or apps.",
            needsAdmin: true, command: "/usr/bin/mdutil -E /",
            caution: "Indexing runs in the background for up to a few hours and uses extra CPU and battery meanwhile.",
            selectedByDefault: false),
    ]

    public struct Outcome: Sendable {
        public var succeeded: Set<String> = []
        public var failed: [String: String] = [:]
        public var cancelled = false
        public init() {}
    }

    /// Runs the given tasks. All admin tasks share one password prompt.
    public static func run(_ selected: [MaintenanceTask]) -> Outcome {
        var outcome = Outcome()
        for t in selected where !t.needsAdmin {
            let r = Shell.run("/bin/zsh", ["-c", t.command])
            if r.status == 0 { outcome.succeeded.insert(t.id) }
            else { outcome.failed[t.id] = r.output.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let admin = selected.filter(\.needsAdmin)
        guard !admin.isEmpty else { return outcome }
        let script = adminScript(admin)
        let r = AdminShell.run(script, prompt: "Opti needs your password to run maintenance tasks.")
        if r.cancelled {
            outcome.cancelled = true
            return outcome
        }
        let codes = parseMarkers(r.output)
        for t in admin {
            if codes[t.id] == 0 { outcome.succeeded.insert(t.id) }
            else { outcome.failed[t.id] = codes[t.id].map { "exit code \($0)" } ?? "didn't run" }
        }
        return outcome
    }

    /// One shell script that runs each task and prints `OPTI_DONE:<id>:<exit code>`.
    static func adminScript(_ tasks: [MaintenanceTask]) -> String {
        tasks.map { "( \($0.command) ) >/dev/null 2>&1; echo OPTI_DONE:\($0.id):$?" }.joined(separator: "; ")
    }

    /// `do shell script` returns lines separated by carriage returns, so split on both.
    public static func parseMarkers(_ output: String) -> [String: Int32] {
        var codes: [String: Int32] = [:]
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: ":")
            guard parts.count == 3, parts[0] == "OPTI_DONE", let code = Int32(parts[2]) else { continue }
            codes[String(parts[1])] = code
        }
        return codes
    }

    /// Number of local Time Machine snapshots on the startup disk.
    public static func localSnapshotCount() -> Int {
        Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).output
            .split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }.count
    }
}
