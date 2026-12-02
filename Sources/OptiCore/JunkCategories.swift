import Foundation

/// A kind of junk and the folders whose *contents* make it up.
public struct JunkCategory: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let symbol: String
    public let folders: [URL]
    /// Whether items start selected after a scan.
    public let selectedByDefault: Bool
    /// Skip children whose name matches (e.g. our own caches, items the system depends on).
    public let skipNames: Set<String>

    public init(id: String, title: String, detail: String, symbol: String, folders: [URL],
                selectedByDefault: Bool = true, skipNames: Set<String> = []) {
        self.id = id; self.title = title; self.detail = detail; self.symbol = symbol
        self.folders = folders; self.selectedByDefault = selectedByDefault; self.skipNames = skipNames
    }

    public static func standard(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [JunkCategory] {
        let lib = home.appendingPathComponent("Library")
        func l(_ p: String) -> URL { lib.appendingPathComponent(p) }
        return [
            JunkCategory(id: "caches", title: "App Caches",
                         detail: "Temporary data apps rebuild automatically.",
                         symbol: "shippingbox", folders: [l("Caches")],
                         // Browser caches have their own category; CloudKit/keychain-ish caches are left alone.
                         skipNames: ["com.apple.Safari", "Google", "Firefox", "com.apple.bird",
                                     "CloudKit", "com.apple.akd", "com.apple.nsurlsessiond", "com.apple.HomeKit"]),
            JunkCategory(id: "logs", title: "Log Files",
                         detail: "Diagnostic logs written by apps.",
                         symbol: "doc.text", folders: [l("Logs")], skipNames: ["Opti"]),
            JunkCategory(id: "browser", title: "Browser Caches",
                         detail: "Cached web pages and images. Logins and history are kept.",
                         symbol: "globe",
                         folders: [l("Caches/com.apple.Safari"), l("Caches/Google/Chrome"),
                                   l("Caches/Firefox/Profiles"), l("Caches/BraveSoftware"),
                                   l("Caches/Microsoft Edge")]),
            JunkCategory(id: "xcode", title: "Developer Junk",
                         detail: "Xcode build products, old device support, simulator caches.",
                         symbol: "hammer",
                         folders: [l("Developer/Xcode/DerivedData"), l("Developer/Xcode/iOS DeviceSupport"),
                                   l("Developer/CoreSimulator/Caches")]),
            JunkCategory(id: "archives", title: "Xcode Archives",
                         detail: "Old app builds. Keep any you still need to symbolicate.",
                         symbol: "archivebox", folders: [l("Developer/Xcode/Archives")],
                         selectedByDefault: false),
            JunkCategory(id: "backups", title: "iPhone & iPad Backups",
                         detail: "Local device backups. Review carefully before removing.",
                         symbol: "iphone", folders: [l("Application Support/MobileSync/Backup")],
                         selectedByDefault: false),
        ]
    }
}

public struct JunkScanResult: Sendable {
    public let category: JunkCategory
    public var items: [ScannedItem]
    public var deniedFolders: [URL]
    public var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

public enum JunkScanner {
    public static func scan(_ category: JunkCategory) -> JunkScanResult {
        var items: [ScannedItem] = []
        var denied: [URL] = []
        for folder in category.folders {
            do {
                let kids = try FileScanner.children(of: folder)
                items += kids.filter { !category.skipNames.contains($0.name) && $0.size > 0 }
            } catch {
                denied.append(folder)
            }
        }
        return JunkScanResult(category: category, items: items.sorted { $0.size > $1.size },
                              deniedFolders: denied)
    }

    /// Size of the user's Trash (may need Full Disk Access).
    public static func trashSize(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> Int64? {
        let trash = home.appendingPathComponent(".Trash")
        guard (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) != nil else { return nil }
        return FileScanner.size(of: trash)
    }
}
