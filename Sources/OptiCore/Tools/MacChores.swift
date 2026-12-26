import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac (and optionally the display) awake using a power assertion, like `caffeinate`.
public final class KeepAwake: @unchecked Sendable {
    /// One shared instance, so the Toolbox and the agent see the same state.
    public static let shared = KeepAwake()
    private var assertion: IOPMAssertionID = 0
    private var generation = 0
    public private(set) var isOn = false
    public private(set) var until: Date?

    public init() {}

    @discardableResult
    public func start(keepDisplayOn: Bool, until: Date?) -> Bool {
        stop()
        let type = (keepDisplayOn ? kIOPMAssertionTypeNoDisplaySleep : kIOPMAssertionTypeNoIdleSleep) as CFString
        let ok = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Opti Keep Awake" as CFString, &assertion) == kIOReturnSuccess
        isOn = ok
        self.until = ok ? until : nil
        return ok
    }

    /// Starts, and stops by itself after `minutes` (nil: until stopped).
    @discardableResult
    public func start(keepDisplayOn: Bool, minutes: Int?) -> Bool {
        let ok = start(keepDisplayOn: keepDisplayOn, until: minutes.map { Date().addingTimeInterval(Double($0) * 60) })
        generation += 1
        let mine = generation
        if ok, let minutes {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(minutes * 60)) { [weak self] in
                guard let self, self.generation == mine else { return }
                self.stop()
            }
        }
        return ok
    }

    public func stop() {
        if isOn { IOPMAssertionRelease(assertion) }
        isOn = false
        until = nil
    }

    deinit { stop() }
}

/// macOS settings that exist but aren't in System Settings, changed with `defaults`.
public struct HiddenSetting: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case toggle(onValue: String, valueType: String)            // e.g. ("1", "-bool")
        case choice(options: [String], labels: [String], defaultValue: String)
    }
    public let id: String
    public let title: String
    public let detail: String
    public let domain: String
    public let key: String
    public let kind: Kind
    /// App to restart so the change takes effect.
    public let restart: String?
}

public enum HiddenSettings {
    public static let all: [HiddenSetting] = [
        HiddenSetting(id: "hidden-files", title: "Show hidden files in Finder",
                      detail: "Shows files whose names start with a dot. You can also press ⌘⇧. in Finder.",
                      domain: "com.apple.finder", key: "AppleShowAllFiles", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Finder"),
        HiddenSetting(id: "path-bar", title: "Show the path bar in Finder",
                      detail: "Shows which folder you're in along the bottom of Finder windows.",
                      domain: "com.apple.finder", key: "ShowPathbar", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Finder"),
        HiddenSetting(id: "status-bar", title: "Show the status bar in Finder",
                      detail: "Shows the number of items and free space at the bottom of Finder windows.",
                      domain: "com.apple.finder", key: "ShowStatusBar", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Finder"),
        HiddenSetting(id: "extensions", title: "Show all file extensions",
                      detail: "Always shows endings like .pdf and .jpg, which helps spot fake files.",
                      domain: "NSGlobalDomain", key: "AppleShowAllExtensions", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Finder"),
        HiddenSetting(id: "folders-first", title: "Keep folders on top in Finder",
                      detail: "Lists folders before files when sorting by name.",
                      domain: "com.apple.finder", key: "_FXSortFoldersFirst", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Finder"),
        HiddenSetting(id: "no-dsstore", title: "Don't leave .DS_Store files on network drives",
                      detail: "Stops Finder writing its hidden view-settings files to shared drives.",
                      domain: "com.apple.desktopservices", key: "DSDontWriteNetworkStores", kind: .toggle(onValue: "1", valueType: "-bool"), restart: nil),
        HiddenSetting(id: "shot-shadow", title: "Window screenshots without a shadow",
                      detail: "Removes the large shadow around screenshots of a single window.",
                      domain: "com.apple.screencapture", key: "disable-shadow", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "SystemUIServer"),
        HiddenSetting(id: "shot-format", title: "Screenshot file format",
                      detail: "The format screenshots are saved in.",
                      domain: "com.apple.screencapture", key: "type",
                      kind: .choice(options: ["png", "jpg", "heic", "pdf"], labels: ["PNG", "JPEG", "HEIC", "PDF"], defaultValue: "png"),
                      restart: "SystemUIServer"),
        HiddenSetting(id: "dock-instant", title: "Show a hidden Dock instantly",
                      detail: "Removes the pause before an auto-hidden Dock appears.",
                      domain: "com.apple.dock", key: "autohide-delay", kind: .toggle(onValue: "0", valueType: "-float"), restart: "Dock"),
        HiddenSetting(id: "dock-running", title: "Show only open apps in the Dock",
                      detail: "Hides apps you've kept in the Dock until they're running.",
                      domain: "com.apple.dock", key: "static-only", kind: .toggle(onValue: "1", valueType: "-bool"), restart: "Dock"),
    ]

    /// The raw value, or nil when the setting isn't set (macOS default).
    public static func read(_ s: HiddenSetting) -> String? {
        let r = Shell.run("/usr/bin/defaults", ["read", s.domain, s.key])
        guard r.status == 0 else { return nil }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isOn(_ s: HiddenSetting, value: String?) -> Bool {
        guard case .toggle(let on, let type) = s.kind, let value else { return false }
        if type == "-float" { return Double(value) == Double(on) }
        return value == on || (on == "1" && value.lowercased() == "true")
    }

    public static func setToggle(_ s: HiddenSetting, on: Bool) {
        guard case .toggle(let onValue, let type) = s.kind else { return }
        if on { Shell.run("/usr/bin/defaults", ["write", s.domain, s.key, type, onValue]) }
        else { Shell.run("/usr/bin/defaults", ["delete", s.domain, s.key]) }   // back to the macOS default
        restartIfNeeded(s)
    }

    public static func setChoice(_ s: HiddenSetting, value: String) {
        guard case .choice(_, _, let def) = s.kind else { return }
        if value == def { Shell.run("/usr/bin/defaults", ["delete", s.domain, s.key]) }
        else { Shell.run("/usr/bin/defaults", ["write", s.domain, s.key, "-string", value]) }
        restartIfNeeded(s)
    }

    static func restartIfNeeded(_ s: HiddenSetting) {
        if let app = s.restart { Shell.run("/usr/bin/killall", [app]) }
    }
}
