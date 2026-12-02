import Foundation

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let bundleID: String?
    public let version: String?
    public let size: Int64
    public let lastUsed: Date?
    public let isApple: Bool
}

public enum AppInventory {
    public static func defaultFolders(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [URL] {
        [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
    }

    /// Lists .app bundles (one level deep, plus one level of subfolders like /Applications/Utilities-style vendors).
    public static func list(folders: [URL] = defaultFolders()) -> [InstalledApp] {
        let fm = FileManager.default
        var apps: [URL] = []
        for folder in folders {
            guard let kids = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for kid in kids {
                if kid.pathExtension == "app" { apps.append(kid); continue }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: kid.path, isDirectory: &isDir), isDir.boolValue,
                   let sub = try? fm.contentsOfDirectory(at: kid, includingPropertiesForKeys: nil) {
                    apps += sub.filter { $0.pathExtension == "app" }
                }
            }
        }
        // Sizing bundles is the slow part; do it in parallel.
        var described = [InstalledApp?](repeating: nil, count: apps.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let d = describe(apps[i])
            lock.lock(); described[i] = d; lock.unlock()
        }
        return described.compactMap { $0 }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func describe(_ url: URL) -> InstalledApp {
        let b = Bundle(url: url)
        let id = b?.bundleIdentifier
        let name = (b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (b?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return InstalledApp(url: url, name: name, bundleID: id,
                            version: b?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                            size: FileScanner.size(of: url),
                            lastUsed: FileScanner.lastUsedDate(url),
                            isApple: id?.hasPrefix("com.apple.") ?? false)
    }
}

/// Finds files an app leaves behind in the user's Library.
public enum LeftoverFinder {
    static let searchFolders = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers",
        "Saved Application State", "HTTPStorages", "WebKit", "LaunchAgents", "Logs",
        "Application Scripts", "Cookies",
    ]

    public static func find(for app: InstalledApp,
                            home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [ScannedItem] {
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")
        let appName = app.url.deletingPathExtension().lastPathComponent
        var tokens: [String] = []
        if let id = app.bundleID, !id.isEmpty { tokens.append(id.lowercased()) }
        // Name matching only for distinctive names (avoid "Notes" matching everything).
        if appName.count >= 4 { tokens.append(appName.lowercased()) }
        guard !tokens.isEmpty else { return [] }

        var found: [ScannedItem] = []
        for sub in searchFolders {
            let folder = lib.appendingPathComponent(sub)
            guard let kids = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for kid in kids where matches(kid.lastPathComponent.lowercased(), tokens: tokens) {
                var isDir: ObjCBool = false
                fm.fileExists(atPath: kid.path, isDirectory: &isDir)
                found.append(ScannedItem(url: kid, size: FileScanner.size(of: kid), isDirectory: isDir.boolValue))
            }
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Matches "com.vendor.app", "com.vendor.app.plist", "com.vendor.app.savedState", "AppName",
    /// or "<TEAMID>.com.vendor.app" group containers — but not unrelated items that merely contain the name.
    static func matches(_ name: String, tokens: [String]) -> Bool {
        for t in tokens {
            if name == t { return true }
            if name.hasPrefix(t + ".") { return true }          // com.x.app.plist / .savedState / .helper
            if name.hasSuffix("." + t) { return true }          // TEAMID.com.x.app
            if name.contains("." + t + ".") { return true }
        }
        return false
    }
}
