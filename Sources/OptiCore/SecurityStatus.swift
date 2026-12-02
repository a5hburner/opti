import Foundation

/// Runs a command-line tool and captures its output (stdout + stderr).
public enum Shell {
    @discardableResult
    public static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// One built-in macOS protection and whether it is on.
public struct ProtectionCheck: Identifiable, Sendable {
    public enum State: Sendable, Equatable { case on, off, unknown }
    public let id: String
    public let title: String
    public let symbol: String
    public let state: State
    public let detail: String
    /// How to fix it when it isn't on.
    public let advice: String
    /// System Settings deep link to fix it (nil when it can't be fixed from Settings).
    public let settingsURL: String?
}

/// Reads macOS's built-in protections. None of these commands need admin rights.
public enum SecurityStatus {
    public static func checks() -> [ProtectionCheck] {
        [gatekeeper(), xprotect(), firewall(), fileVault(), sip()]
    }

    // MARK: Parsers (pure, unit-tested)

    public static func parseSIP(_ out: String) -> ProtectionCheck.State {
        let o = out.lowercased()
        if o.contains("status: enabled") { return .on }
        if o.contains("status: disabled") { return .off }
        return .unknown
    }

    public static func parseGatekeeper(_ out: String) -> ProtectionCheck.State {
        let o = out.lowercased()
        if o.contains("assessments enabled") { return .on }
        if o.contains("assessments disabled") { return .off }
        return .unknown
    }

    public static func parseFileVault(_ out: String) -> ProtectionCheck.State {
        let o = out.lowercased()
        if o.contains("filevault is on") { return .on }
        if o.contains("filevault is off") { return .off }
        return .unknown
    }

    public static func parseFirewall(_ out: String) -> ProtectionCheck.State {
        let o = out.lowercased()
        if o.contains("disabled") || o.contains("state = 0") { return .off }
        if o.contains("enabled") || o.contains("state = 1") || o.contains("state = 2") { return .on }
        return .unknown
    }

    /// XProtect is "on" when its definitions were updated in the last `maxAgeDays`.
    public static func xprotectState(updated: Date?, now: Date = Date(), maxAgeDays: Double = 60) -> ProtectionCheck.State {
        guard let updated else { return .unknown }
        return now.timeIntervalSince(updated) > maxAgeDays * 86_400 ? .off : .on
    }

    // MARK: Checks

    static func sip() -> ProtectionCheck {
        ProtectionCheck(
            id: "sip", title: "System Integrity Protection", symbol: "lock.shield",
            state: parseSIP(Shell.run("/usr/bin/csrutil", ["status"]).output),
            detail: "Stops any software, even with admin rights, from changing macOS system files.",
            advice: "Restart into Recovery, open Terminal there, and run: csrutil enable",
            settingsURL: nil)
    }

    static func gatekeeper() -> ProtectionCheck {
        ProtectionCheck(
            id: "gatekeeper", title: "Gatekeeper", symbol: "checkmark.seal",
            state: parseGatekeeper(Shell.run("/usr/sbin/spctl", ["--status"]).output),
            detail: "Blocks apps that aren't signed and checked by Apple before they can open.",
            advice: "In Privacy & Security, set \"Allow applications from\" to App Store or App Store & Known Developers.",
            settingsURL: "x-apple.systempreferences:com.apple.preference.security?General")
    }

    static func fileVault() -> ProtectionCheck {
        ProtectionCheck(
            id: "filevault", title: "FileVault", symbol: "externaldrive.badge.checkmark",
            state: parseFileVault(Shell.run("/usr/bin/fdesetup", ["status"]).output),
            detail: "Encrypts your disk so your files can't be read if the Mac is lost or stolen.",
            advice: "Turn on FileVault in Privacy & Security. Keep the recovery key somewhere safe.",
            settingsURL: "x-apple.systempreferences:com.apple.preference.security?FileVault")
    }

    static func firewall() -> ProtectionCheck {
        ProtectionCheck(
            id: "firewall", title: "Firewall", symbol: "flame",
            state: parseFirewall(Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"]).output),
            detail: "Blocks unwanted incoming network connections to your Mac.",
            advice: "Turn on the firewall in Network → Firewall.",
            settingsURL: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")
    }

    static func xprotect() -> ProtectionCheck {
        let paths = ["/Library/Apple/System/Library/CoreServices/XProtect.bundle",
                     "/System/Library/CoreServices/XProtect.bundle"]
        let bundleURL = paths.map(URL.init(fileURLWithPath:)).first { FileManager.default.fileExists(atPath: $0.path) }
        let plist = bundleURL?.appendingPathComponent("Contents/Info.plist")
        let version = plist.flatMap { NSDictionary(contentsOf: $0)?["CFBundleShortVersionString"] as? String }
        let updated = plist.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }

        var detail = "Apple's built-in malware scanner. It runs automatically in the background."
        if let version, let updated {
            let when = RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: Date())
            detail += " Definitions version \(version), updated \(when)."
        }
        return ProtectionCheck(
            id: "xprotect", title: "XProtect", symbol: "shield.lefthalf.filled",
            state: xprotectState(updated: updated),
            detail: detail,
            advice: "Definitions look out of date. In Software Update → Automatic Updates, turn on \"Install Security Responses and system files\".",
            settingsURL: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
    }
}
