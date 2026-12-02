import Foundation

/// Decides which paths Opti is ever allowed to remove.
/// Everything is resolved to a standardized, symlink-free path before checking.
public struct SafetyRules: Sendable {
    public let home: String
    public let allowedRoots: [String]
    public let blockedPaths: [String]

    public init(home: String = NSHomeDirectory(), extraBlocked: [String] = []) {
        let home = SafetyRules.normalize(home)
        self.home = home
        self.allowedRoots = [home, "/Applications"]
        var blocked = [
            "/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/opt", "/etc", "/var",
            "\(home)/Library/Keychains",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Mobile Documents",      // iCloud Drive
            "\(home)/Library/CloudStorage",          // Dropbox / OneDrive / Google Drive mounts
            "\(home)/Library/Photos",
            "\(home)/Pictures/Photos Library.photoslibrary",
            "\(home)/Library/Accounts",
            "\(home)/Library/Cookies",
            "\(home)/.ssh",
            "\(home)/.gnupg",
        ]
        if let me = Bundle.main.bundlePath as String?, me.hasSuffix(".app") {
            blocked.append(SafetyRules.normalize(me))
        }
        // A system prefix that contains home itself (e.g. a test home under /private/var) must not block everything.
        blocked.removeAll { SafetyRules.isInside(home, $0) }
        blocked.append(contentsOf: extraBlocked.map(SafetyRules.normalize))
        self.blockedPaths = blocked
    }

    public static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public enum Verdict: Equatable, Sendable {
        case allowed
        case denied(String)
    }

    public func check(_ url: URL) -> Verdict {
        let path = SafetyRules.normalize(url.path)

        // Never remove a root itself (home folder, /Applications).
        if allowedRoots.contains(path) { return .denied("Refusing to remove a top-level folder") }

        // Never remove a top-level standard folder in home (Documents, Desktop, Library…).
        let protectedHomeFolders = ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Applications", "Public"]
        if protectedHomeFolders.map({ "\(home)/\($0)" }).contains(path) {
            return .denied("Refusing to remove a standard home folder")
        }
        // Never remove the immediate container folders we clean inside (we clean their contents).
        let containers = ["Caches", "Logs", "Application Support", "Preferences", "Containers", "Group Containers"]
        if containers.map({ "\(home)/Library/\($0)" }).contains(path) {
            return .denied("Refusing to remove a Library container folder")
        }

        for blocked in blockedPaths where SafetyRules.isInside(path, blocked) {
            return .denied("Protected location: \(blocked)")
        }
        guard allowedRoots.contains(where: { SafetyRules.isInside(path, $0) }) else {
            return .denied("Outside your home folder and /Applications")
        }
        if path.hasPrefix("/Applications/"), Self.isAppleApp(at: path) {
            return .denied("Apple system app")
        }
        return .allowed
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func isAppleApp(at path: String) -> Bool {
        // Only check the .app bundle itself (path may be inside it).
        guard let range = path.range(of: ".app", options: .caseInsensitive) else { return false }
        let appPath = String(path[..<range.upperBound])
        if let id = Bundle(path: appPath)?.bundleIdentifier, id.hasPrefix("com.apple.") { return true }
        return false
    }
}
