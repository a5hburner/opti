import Foundation

/// Where a launchd job lives, which decides who it runs for and whether changing it needs a password.
public enum AgentScope: String, CaseIterable, Sendable {
    case user           // ~/Library/LaunchAgents: runs for you
    case systemAgent    // /Library/LaunchAgents: runs for every user who logs in
    case systemDaemon   // /Library/LaunchDaemons: runs in the background for the whole Mac

    public var needsAdmin: Bool { self != .user }
}

/// A launchd job (launch agent or daemon). Disabling moves its file into an "Opti Disabled"
/// subfolder, which launchd ignores, so turning it back on simply moves it back.
public struct LaunchAgent: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let label: String
    public let program: String?
    public let enabled: Bool
    public let scope: AgentScope

    public var isApple: Bool { label.hasPrefix("com.apple.") }
}

public enum LoginItems {
    public static let disabledFolderName = "Opti Disabled"

    public static func folder(for scope: AgentScope,
                              home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                              root: URL = URL(fileURLWithPath: "/")) -> URL {
        switch scope {
        case .user: home.appendingPathComponent("Library/LaunchAgents")
        case .systemAgent: root.appendingPathComponent("Library/LaunchAgents")
        case .systemDaemon: root.appendingPathComponent("Library/LaunchDaemons")
        }
    }

    public static func agentsFolder(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL {
        folder(for: .user, home: home)
    }
    public static func disabledFolder(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL {
        agentsFolder(home: home).appendingPathComponent(disabledFolderName)
    }

    public static func list(scopes: [AgentScope] = AgentScope.allCases,
                            home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                            root: URL = URL(fileURLWithPath: "/")) -> [LaunchAgent] {
        func read(_ folder: URL, enabled: Bool, scope: AgentScope) -> [LaunchAgent] {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "plist" }.map { url in
                let dict = NSDictionary(contentsOf: url) as? [String: Any]
                let program = (dict?["Program"] as? String) ?? (dict?["ProgramArguments"] as? [String])?.first
                return LaunchAgent(url: url,
                                   label: dict?["Label"] as? String ?? url.deletingPathExtension().lastPathComponent,
                                   program: program, enabled: enabled, scope: scope)
            }
        }
        return scopes.flatMap { scope -> [LaunchAgent] in
            let dir = folder(for: scope, home: home, root: root)
            return read(dir, enabled: true, scope: scope)
                + read(dir.appendingPathComponent(disabledFolderName), enabled: false, scope: scope)
        }
        .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    public enum ToggleError: LocalizedError {
        case cancelled
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .cancelled: "Cancelled."
            case .failed(let why): why
            }
        }
    }

    /// Where the agent's file goes when turned on or off.
    public static func destination(for agent: LaunchAgent, enabled: Bool) -> URL {
        let currentDir = agent.url.deletingLastPathComponent()
        let enabledDir = agent.enabled ? currentDir : currentDir.deletingLastPathComponent()
        let dir = enabled ? enabledDir : enabledDir.appendingPathComponent(disabledFolderName)
        return dir.appendingPathComponent(agent.url.lastPathComponent)
    }

    @discardableResult
    public static func setEnabled(_ agent: LaunchAgent, _ enabled: Bool) throws -> URL {
        let target = destination(for: agent, enabled: enabled)
        let uid = getuid()
        let domain = agent.scope == .systemDaemon ? "system" : "gui/\(uid)"

        if !agent.scope.needsAdmin {
            let fm = FileManager.default
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !enabled { Shell.run("/bin/launchctl", ["bootout", domain, agent.url.path]) }
            try fm.moveItem(at: agent.url, to: target)
            if enabled { Shell.run("/bin/launchctl", ["bootstrap", domain, target.path]) }
            return target
        }

        let q = AdminShell.shellQuote
        var steps = ["/bin/mkdir -p \(q(target.deletingLastPathComponent().path))"]
        if !enabled { steps.append("/bin/launchctl bootout \(domain) \(q(agent.url.path)) 2>/dev/null; true") }
        steps.append("/bin/mv \(q(agent.url.path)) \(q(target.path))")
        if enabled { steps.append("/bin/launchctl bootstrap \(domain) \(q(target.path)) 2>/dev/null; true") }
        let r = AdminShell.run(steps.joined(separator: " && "),
                               prompt: "Opti needs your password to turn \(enabled ? "on" : "off") \"\(agent.label)\".")
        if r.cancelled { throw ToggleError.cancelled }
        if !r.ok { throw ToggleError.failed(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return target
    }
}

/// Apps listed under "Open at Login" in System Settings, read and changed through System Events.
/// The first use asks you to allow Opti to control System Events.
public enum OpenAtLogin {
    public struct Listing: Sendable {
        public let names: [String]
        public let error: String?
    }

    public static func list() -> Listing {
        let r = Shell.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to get the name of every login item"])
        guard r.status == 0 else {
            let denied = r.output.contains("-1743") || r.output.localizedCaseInsensitiveContains("not allowed")
            return Listing(names: [], error: denied
                ? "Opti isn't allowed to read your login items. Allow it in Privacy & Security → Automation, then try again."
                : "Couldn't read login items.")
        }
        return Listing(names: parseNames(r.output), error: nil)
    }

    /// osascript prints a list as "A, B, C".
    public static func parseNames(_ output: String) -> [String] {
        output.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: ", ")
            .filter { !$0.isEmpty }
    }

    public static func remove(_ name: String) -> Bool {
        let script = "tell application \"System Events\" to delete login item \(AdminShell.appleScriptString(name))"
        return Shell.run("/usr/bin/osascript", ["-e", script]).status == 0
    }
}
