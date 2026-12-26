import Foundation

public enum HealthArea: String, CaseIterable, Codable, Sendable {
    case performance = "Performance", storage = "Storage", memory = "Memory", security = "Security"
    case updates = "Updates", backups = "Backups", stability = "Stability", startup = "Startup"

    public var symbol: String {
        switch self {
        case .performance: "speedometer"
        case .storage: "internaldrive"
        case .memory: "memorychip"
        case .security: "lock.shield"
        case .updates: "arrow.down.app"
        case .backups: "clock.arrow.circlepath"
        case .stability: "waveform.path.ecg"
        case .startup: "power"
        }
    }
}

public enum Severity: Int, Comparable, Codable, Sendable {
    case good = 0, info = 1, warning = 2, critical = 3
    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

/// Something to clear or turn off, with Undo.
public struct FixItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case trash([URL])
        case disableAgent(LaunchAgent)
    }
    public let id: String
    public let title: String
    public let detail: String
    public let size: Int64
    public let kind: Kind
    /// Only what's safe and can be put back starts ticked. Your own files never do.
    public let tickedByDefault: Bool
    public let ownFiles: Bool
}

public struct HealthFinding: Identifiable, Hashable, Sendable {
    public enum Action: Hashable, Sendable {
        case openURL(String)      // System Settings pane or similar
        case openSection(String)  // an Opti screen, by name
    }
    public var id: String { area.rawValue + title }
    public let area: HealthArea
    public let severity: Severity
    public let title: String
    public let detail: String
    public let action: Action?
    public let actionTitle: String?

    public init(_ area: HealthArea, _ severity: Severity, _ title: String, _ detail: String,
                action: Action? = nil, actionTitle: String? = nil) {
        self.area = area; self.severity = severity; self.title = title; self.detail = detail
        self.action = action; self.actionTitle = actionTitle
    }
}

public struct HealthReport: Sendable {
    public var findings: [HealthFinding]
    public var fixes: [FixItem]
    public var date = Date()
    public var full: Bool

    public var score: Int { HealthChecker.score(findings) }
    public var needsAttention: [HealthFinding] { findings.filter { $0.severity >= .warning }.sorted { $0.severity > $1.severity } }
    public var notes: [HealthFinding] { findings.filter { $0.severity == .info } }
    public var good: [HealthFinding] { findings.filter { $0.severity == .good } }

    public func state(of area: HealthArea) -> Severity {
        findings.filter { $0.area == area }.map(\.severity).max() ?? .good
    }

    public var sentence: String {
        let attention = needsAttention.count, important = findings.filter { $0.severity == .critical }.count
        if attention == 0 { return "Your Mac is in great shape." }
        let base = "\(attention) thing\(attention == 1 ? "" : "s") to look at"
        return important > 0 ? base + ", \(important) important." : base + "."
    }
}

public enum HealthChecker {
    /// 100 minus a penalty per finding.
    public static func score(_ findings: [HealthFinding]) -> Int {
        let penalty = findings.reduce(0) { sum, f in
            sum + [Severity.good: 0, .info: 1, .warning: 8, .critical: 20][f.severity]!
        }
        return max(0, min(100, 100 - penalty))
    }

    /// Fast checks only (a second or two): for the score shown when the screen opens.
    public static func quick() -> HealthReport {
        HealthReport(findings: storage() + memory() + performance() + security() + backups() + stability() + startup().0,
                     fixes: [], full: false)
    }

    /// Every check, including the slow ones (updates, junk, old files). `progress` reports each area as it finishes.
    public static func full(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> HealthReport {
        var findings: [HealthFinding] = []
        var fixes: [FixItem] = []
        progress("Storage"); findings += storage()
        progress("Memory"); findings += memory()
        progress("Performance"); findings += performance()
        progress("Security"); findings += security()
        progress("Backups"); findings += backups()
        progress("Stability"); findings += stability()
        progress("Startup items")
        let (s, sf) = startup(); findings += s; fixes += sf
        progress("Junk")
        let (j, jf) = junk(); findings += j; fixes += jf
        progress("Old installers and big old videos")
        fixes += oldFiles()
        progress("Updates")
        findings += await updates()
        return HealthReport(findings: findings, fixes: fixes, full: true)
    }

    // MARK: Areas

    static func storage() -> [HealthFinding] {
        let d = SystemStats.disk()
        guard d.total > 0 else { return [] }
        let free = Double(d.available) / Double(d.total)
        let text = "\(d.available.bytesString) free of \(d.total.bytesString)."
        if free < 0.05 { return [HealthFinding(.storage, .critical, "Your disk is almost full", text + " macOS slows down and updates can fail when space runs out.", action: .openSection("System Junk"), actionTitle: "Free Up Space")] }
        if free < 0.12 { return [HealthFinding(.storage, .warning, "Disk space is getting low", text + " Clearing junk and old files would help.", action: .openSection("System Junk"), actionTitle: "Free Up Space")] }
        return [HealthFinding(.storage, .good, "Plenty of space", text)]
    }

    static func memory() -> [HealthFinding] {
        let swap = SystemActivity.swap()?.used ?? 0
        let swapText = swap > 0 ? " \(swap.bytesString) of swap in use." : ""
        switch SystemActivity.memoryPressure() {
        case .critical:
            return [HealthFinding(.memory, .critical, "Your Mac is short on memory", "Apps will feel slow." + swapText + " Quit apps you aren't using.", action: .openSection("Performance"), actionTitle: "See What's Using It")]
        case .warning:
            return [HealthFinding(.memory, .warning, "Memory is under pressure", "macOS is compressing and swapping to keep up." + swapText, action: .openSection("Performance"), actionTitle: "See What's Using It")]
        default:
            return [HealthFinding(.memory, .good, "Memory is fine", "Apps have the memory they need." + swapText)]
        }
    }

    static func performance() -> [HealthFinding] {
        var out: [HealthFinding] = []
        switch SystemActivity.thermalState {
        case .serious, .critical:
            out.append(HealthFinding(.performance, .critical, "Your Mac is hot and slowing down", "macOS is reducing speed to cool down. Check the vents aren't blocked and quit heavy apps."))
        case .fair:
            out.append(HealthFinding(.performance, .info, "Your Mac is warm", "Still running at full speed."))
        default: break
        }
        // Two samples a second apart to see what's busy right now.
        let list = ProcessList()
        _ = list.sample()
        Thread.sleep(forTimeInterval: 1)
        let busy = list.sample().filter { $0.cpu > 0.8 && $0.pid != getpid() }.sorted { $0.cpu > $1.cpu }
        for p in busy.prefix(3) {
            out.append(HealthFinding(.performance, .warning, "\(p.name) is very busy", "Using \(Int(p.cpu * 100))% of a processor core right now. If you're not using it, quitting it will cool things down.",
                                     action: .openSection("Performance"), actionTitle: "Open Performance"))
        }
        if out.isEmpty { out.append(HealthFinding(.performance, .good, "Running smoothly", "Nothing is working unusually hard.")) }
        return out
    }

    static func security() -> [HealthFinding] {
        let checks = SecurityStatus.checks()
        let off = checks.filter { $0.state == .off }
        if off.isEmpty { return [HealthFinding(.security, .good, "Protections are on", "Gatekeeper, XProtect, FileVault and System Integrity Protection are working.")] }
        return off.map { c in
            HealthFinding(.security, c.id == "sip" || c.id == "gatekeeper" ? .critical : .warning,
                          "\(c.title) is \(c.id == "xprotect" ? "out of date" : "off")", c.advice,
                          action: c.settingsURL.map { .openURL($0) }, actionTitle: c.settingsURL == nil ? nil : "Open Settings")
        }
    }

    static func backups() -> [HealthFinding] {
        let dest = Shell.run("/usr/bin/tmutil", ["destinationinfo"]).output
        if dest.contains("No destinations configured") {
            return [HealthFinding(.backups, .warning, "Time Machine isn't set up",
                                  "Nothing on this Mac is being backed up. If the drive fails, files that aren't in iCloud are lost. Plug in an external drive and turn on Time Machine.",
                                  action: .openURL("x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"), actionTitle: "Set Up Time Machine")]
        }
        let latest = Shell.run("/usr/bin/tmutil", ["latestbackup"]).output
        if let r = latest.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
            if let d = f.date(from: String(latest[r])) {
                let days = Int(Date().timeIntervalSince(d) / 86_400)
                if days > 7 {
                    return [HealthFinding(.backups, .warning, "Last backup was \(days) days ago", "Connect your backup drive so Time Machine can catch up.",
                                          action: .openURL("x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"), actionTitle: "Open Time Machine")]
                }
                return [HealthFinding(.backups, .good, "Backed up recently", "Time Machine last backed up \(RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())).")]
            }
        }
        return [HealthFinding(.backups, .info, "Time Machine is set up", "Opti couldn't read the date of the last backup. Its drive may not be connected right now.")]
    }

    static func stability() -> [HealthFinding] {
        var out: [HealthFinding] = []
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/DiagnosticReports")
        let week = Date().addingTimeInterval(-7 * 86_400)
        let reports = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["ips", "crash"].contains($0.pathExtension) }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > week }
        // Only real crash reports: skip resource and fault diagnostics, which aren't crashes.
        let crashes = reports.filter { url in
            let n = url.lastPathComponent
            return !["ExcUserFault", "JetsamEvent", "ExcResource", "LowBatteryLog", "Sandbox", "WakeUps", "CPU"].contains { n.hasPrefix($0) }
                && !n.contains(".cpu_resource") && !n.contains(".wakeups_resource") && !n.contains(".diskwrites_resource")
        }
        let byName = Dictionary(grouping: crashes) { url -> String in
            let n = url.deletingPathExtension().lastPathComponent
            return n.replacingOccurrences(of: #"[-_]\d{4}-\d{2}-\d{2}.*$"#, with: "", options: .regularExpression)
        }
        let appDirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        func isApp(_ name: String) -> Bool {
            appDirs.contains { FileManager.default.fileExists(atPath: "\($0)/\(name).app") }
        }
        var systemCrashes = 0
        for (name, list) in byName.sorted(by: { $0.value.count > $1.value.count }) {
            if isApp(name) {
                if list.count >= 2 {
                    out.append(HealthFinding(.stability, .warning, "\(name) crashed \(list.count) times this week",
                                             "Updating it often fixes crashes. If it keeps happening, reinstall it.",
                                             action: .openSection("Updater"), actionTitle: "Check for Updates"))
                }
            } else {
                systemCrashes += list.count
            }
        }
        if systemCrashes >= 10 {
            out.append(HealthFinding(.stability, .info, "Background parts of macOS crashed \(systemCrashes) times this week",
                                     "These are macOS's own helpers, not your apps, and macOS restarts them by itself. A restart of your Mac usually settles them."))
        }
        if SystemStats.uptime > 21 * 86_400 {
            out.append(HealthFinding(.stability, .info, "It's been \(Int(SystemStats.uptime / 86_400)) days since your last restart",
                                     "A restart now and then clears out memory and finishes pending updates."))
        }
        if out.isEmpty { out.append(HealthFinding(.stability, .good, "No repeated crashes", "No app crashed again and again this week.")) }
        return out
    }

    /// Background items whose program no longer exists (their app was deleted).
    static func startup() -> ([HealthFinding], [FixItem]) {
        let orphans = LoginItems.list().filter { a in
            guard a.enabled, !a.isApple, let p = a.program, p.hasPrefix("/") else { return false }
            return !FileManager.default.fileExists(atPath: p)
        }
        guard !orphans.isEmpty else {
            return ([HealthFinding(.startup, .good, "Startup items look fine", "Every background item still has its app.")], [])
        }
        let fixes = orphans.map { a in
            FixItem(id: "agent:" + a.url.path, title: "Turn off \(a.label)", detail: "Its app is gone (\(a.program ?? "")).", size: 0,
                    kind: .disableAgent(a), tickedByDefault: a.scope == .user, ownFiles: false)
        }
        return ([HealthFinding(.startup, .warning, "\(orphans.count) startup item\(orphans.count == 1 ? "" : "s") left behind by deleted apps",
                               "They try to start something that's no longer there. Safe to turn off.")], fixes)
    }

    static func junk() -> ([HealthFinding], [FixItem]) {
        var fixes: [FixItem] = []
        for cat in JunkCategory.standard() where cat.selectedByDefault {
            let r = JunkScanner.scan(cat)
            // Leave alone anything changed in the last day (the app may be using it).
            let day = Date().addingTimeInterval(-86_400)
            let items = r.items.filter { ($0.modified ?? .distantPast) < day }
            let size = items.reduce(Int64(0)) { $0 + $1.size }
            guard size > 1_000_000 else { continue }
            fixes.append(FixItem(id: "junk:" + cat.id, title: cat.title, detail: cat.detail, size: size,
                                 kind: .trash(items.map(\.url)), tickedByDefault: true, ownFiles: false))
        }
        let total = fixes.reduce(Int64(0)) { $0 + $1.size }
        let finding = total > 2_000_000_000
            ? HealthFinding(.storage, .info, "\(total.bytesString) of junk can be cleared", "Caches and logs that apps rebuild when needed.")
            : HealthFinding(.storage, .good, "Little junk", "Only \(total.bytesString) of caches and logs.")
        return ([finding], fixes)
    }

    /// Your own files: listed, never ticked for you.
    static func oldFiles() -> [FixItem] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        var fixes: [FixItem] = []
        let installers = FileFilter(place: .downloads, kind: .installer, olderThanDays: 14).resolve(home: home)
        if !installers.isEmpty {
            let size = installers.reduce(Int64(0)) { $0 + OutputNaming.fileSize($1) }
            fixes.append(FixItem(id: "old-installers", title: "Old installers in Downloads",
                                 detail: "\(installers.count) disk image\(installers.count == 1 ? "" : "s") and installer\(installers.count == 1 ? "" : "s") over 2 weeks old. Once an app is installed, these aren't needed.",
                                 size: size, kind: .trash(installers), tickedByDefault: false, ownFiles: true))
        }
        let sixMonths = Date().addingTimeInterval(-182 * 86_400)
        var videos: [ScannedItem] = []
        for folder in ["Downloads", "Desktop", "Movies"] {
            videos += FileScanner.largeFiles(in: home.appendingPathComponent(folder), minSize: 100_000_000)
                .filter { FileFilter.matches($0.url, kind: .video) && ($0.lastUsed ?? $0.modified ?? .distantPast) < sixMonths }
        }
        if !videos.isEmpty {
            fixes.append(FixItem(id: "old-videos", title: "Big videos you haven't opened in 6 months",
                                 detail: videos.prefix(3).map(\.name).joined(separator: ", ") + (videos.count > 3 ? " and \(videos.count - 3) more" : ""),
                                 size: videos.reduce(0) { $0 + $1.size }, kind: .trash(videos.map(\.url)), tickedByDefault: false, ownFiles: true))
        }
        return fixes
    }

    static func updates() async -> [HealthFinding] {
        async let macOS = Task.detached { UpdateChecker.macOSUpdates() }.value
        let statuses = await UpdateChecker.check(AppInventory.list())
        let apps = statuses.filter { if case .available = $0.state { true } else { false } }
        var out: [HealthFinding] = []
        let pending = await macOS
        if !pending.isEmpty {
            out.append(HealthFinding(.updates, .warning, "A macOS update is waiting", pending.joined(separator: ", ") + ". Updates include security fixes.",
                                     action: .openURL("x-apple.systempreferences:com.apple.Software-Update-Settings.extension"), actionTitle: "Open Software Update"))
        }
        if !apps.isEmpty {
            out.append(HealthFinding(.updates, .info, "\(apps.count) app update\(apps.count == 1 ? "" : "s") available",
                                     apps.prefix(4).map(\.app.name).joined(separator: ", ") + (apps.count > 4 ? " and more" : "") + ".",
                                     action: .openSection("Updater"), actionTitle: "Open Updater"))
        }
        if out.isEmpty { out.append(HealthFinding(.updates, .good, "Up to date", "macOS and your apps are current.")) }
        return out
    }

    // MARK: Fix

    /// Applies the chosen fixes. Everything is undoable: files go to the Trash, startup items to "Opti Disabled".
    public static func fix(_ items: [FixItem], rules: SafetyRules = SafetyRules()) -> (summary: [String], undo: [UndoOp]) {
        var undo: [UndoOp] = []
        var summary: [String] = []
        let fm = FileManager.default
        for item in items {
            switch item.kind {
            case .trash(let urls):
                var count = 0
                var freed: Int64 = 0
                for u in urls where rules.check(u) == .allowed {
                    let size = OutputNaming.fileSize(u)
                    var trashed: NSURL?
                    if (try? fm.trashItem(at: u, resultingItemURL: &trashed)) != nil, let t = trashed as URL? {
                        undo.append(.trashed(original: u, inTrash: t)); count += 1; freed += size
                    }
                }
                summary.append("\(item.title): moved \(count) item\(count == 1 ? "" : "s") to the Trash (\(freed.bytesString)).")
            case .disableAgent(let agent):
                if let dest = try? LoginItems.setEnabled(agent, false) {
                    undo.append(.moved(from: agent.url, to: dest))
                    summary.append("Turned off \(agent.label).")
                } else {
                    summary.append("Couldn't turn off \(agent.label).")
                }
            }
        }
        return (summary, undo)
    }
}
