import Foundation

/// Settings the agent may change. Each is read before and after, so changes can be confirmed and undone.
public enum MacSetting: String, Codable, CaseIterable, Sendable {
    case darkMode = "dark_mode"
    case dockAutohide = "dock_autohide"
    case mute
    case volume
    case showHiddenFiles = "show_hidden_files"
    case showExtensions = "show_extensions"
    case showPathBar = "show_path_bar"

    public var title: String {
        switch self {
        case .darkMode: "Dark Mode"
        case .dockAutohide: "Hide the Dock automatically"
        case .mute: "Mute sound"
        case .volume: "Volume"
        case .showHiddenFiles: "Show hidden files in Finder"
        case .showExtensions: "Show file extensions"
        case .showPathBar: "Show Finder's path bar"
        }
    }
}

public enum MacSettings {
    public static func describe(_ s: MacSetting, value: String) -> String {
        if s == .volume { return "\(value)%" }
        return value == "on" ? "on" : "off"
    }

    /// Normalizes what a person or the model said into "on", "off", or a 0–100 number for volume.
    public static func normalize(_ s: MacSetting, _ raw: String?) -> String? {
        let v = (raw ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if s == .volume {
            let digits = v.filter(\.isNumber)
            guard let n = Int(digits) else { return nil }
            return String(min(max(n, 0), 100))
        }
        if ["on", "true", "yes", "enable", "enabled", "1", "hide", "show", "mute", "muted", "dark"].contains(v) || v.isEmpty { return "on" }
        if ["off", "false", "no", "disable", "disabled", "0", "unmute", "unmuted", "light"].contains(v) { return "off" }
        return nil
    }

    static func osa(_ script: String) -> (ok: Bool, out: String) {
        let r = Shell.run("/usr/bin/osascript", ["-e", script])
        return (r.status == 0, r.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func hidden(_ id: String) -> HiddenSetting { HiddenSettings.all.first { $0.id == id }! }

    /// Current value as "on"/"off" or a volume number.
    public static func read(_ s: MacSetting) -> String? {
        switch s {
        case .darkMode:
            let r = Shell.run("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"])
            return r.status == 0 && r.output.contains("Dark") ? "on" : "off"
        case .dockAutohide:
            let r = Shell.run("/usr/bin/defaults", ["read", "com.apple.dock", "autohide"])
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? "on" : "off"
        case .mute:
            let r = osa("output muted of (get volume settings)")
            return r.ok ? (r.out == "true" ? "on" : "off") : nil
        case .volume:
            let r = osa("output volume of (get volume settings)")
            return r.ok ? r.out : nil
        case .showHiddenFiles:
            let h = hidden("hidden-files"); return HiddenSettings.isOn(h, value: HiddenSettings.read(h)) ? "on" : "off"
        case .showExtensions:
            let h = hidden("extensions"); return HiddenSettings.isOn(h, value: HiddenSettings.read(h)) ? "on" : "off"
        case .showPathBar:
            let h = hidden("path-bar"); return HiddenSettings.isOn(h, value: HiddenSettings.read(h)) ? "on" : "off"
        }
    }

    /// Changes a setting, then reads it back. Returns what macOS now reports.
    @discardableResult
    public static func write(_ s: MacSetting, _ value: String) -> String? {
        let on = value == "on"
        switch s {
        case .darkMode:
            _ = osa("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)")
        case .dockAutohide:
            Shell.run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", on ? "true" : "false"])
            Shell.run("/usr/bin/killall", ["Dock"])
        case .mute:
            _ = osa("set volume output muted \(on)")
        case .volume:
            _ = osa("set volume output volume \(Int(value) ?? 50)")
        case .showHiddenFiles: HiddenSettings.setToggle(hidden("hidden-files"), on: on)
        case .showExtensions: HiddenSettings.setToggle(hidden("extensions"), on: on)
        case .showPathBar: HiddenSettings.setToggle(hidden("path-bar"), on: on)
        }
        return read(s)
    }

    public static func info(_ i: MacInfo) -> String {
        switch i {
        case .diskSpace:
            let d = SystemStats.disk()
            return "\(d.available.bytesString) free of \(d.total.bytesString)."
        case .memory:
            let m = SystemStats.memory()
            let pressure: String = switch SystemActivity.memoryPressure() {
            case .normal: "normal"; case .warning: "elevated"; case .critical: "high"; case .unknown: "unknown"
            }
            return "\(m.used.bytesString) of \(m.total.bytesString) in use. Memory pressure is \(pressure)."
        case .cpu:
            let s = SystemStats()
            Thread.sleep(forTimeInterval: 0.5)
            return "The processor is \(Int(s.cpuUsage() * 100))% busy right now."
        case .uptime:
            let f = DateComponentsFormatter(); f.allowedUnits = [.day, .hour, .minute]; f.unitsStyle = .full
            return "Your Mac was last restarted \(f.string(from: SystemStats.uptime) ?? "a while") ago."
        case .macosVersion:
            return "This Mac runs macOS \(ProcessInfo.processInfo.operatingSystemVersionString)."
        case .darkMode:
            return read(.darkMode) == "on" ? "Dark Mode is on." : "Dark Mode is off."
        }
    }
}
