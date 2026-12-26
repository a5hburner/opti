import Foundation

/// A 30-day holding area for app settings and data removed by the Uninstaller.
/// Kept in Opti's own folder, where emptying the Trash can't reach it, then moved to the Trash.
public enum Holding {
    public struct Item: Codable, Hashable, Sendable {
        public let original: URL
        public let held: URL
    }
    public struct Batch: Codable, Identifiable, Hashable, Sendable {
        public var id: String { folder.lastPathComponent }
        public let label: String
        public let date: Date
        public let folder: URL
        public var items: [Item]
        public var size: Int64 { items.reduce(0) { $0 + FileScanner.size(of: $1.held) } }
        public func expires(days: Int = 30) -> Date { date.addingTimeInterval(Double(days) * 86_400) }
    }

    nonisolated(unsafe) public static var rootOverride: URL?
    public static var root: URL {
        rootOverride ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/Held")
    }

    /// Moves items into a new batch. Returns the batch, with the items that were moved.
    public static func hold(_ urls: [URL], label: String, rules: SafetyRules = SafetyRules(), now: Date = Date()) -> Batch? {
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let folder = OutputNaming.unique(root.appendingPathComponent("\(f.string(from: now)) \(label.replacingOccurrences(of: "/", with: "-"))"))
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        var items: [Item] = []
        for (i, u) in urls.enumerated() where rules.check(u) == .allowed {
            let dest = folder.appendingPathComponent("\(i)-\(u.lastPathComponent)")
            if (try? fm.moveItem(at: u, to: dest)) != nil { items.append(Item(original: u, held: dest)) }
        }
        let batch = Batch(label: label, date: now, folder: folder, items: items)
        try? JSONEncoder().encode(batch).write(to: folder.appendingPathComponent("manifest.json"))
        return batch
    }

    public static func list() -> [Batch] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("manifest.json"))).flatMap { try? JSONDecoder().decode(Batch.self, from: $0) }
        }
        .sorted { $0.date > $1.date }
    }

    /// Puts everything in a batch back where it was. Returns how many items went back.
    @discardableResult
    public static func putBack(_ batch: Batch) -> Int {
        let fm = FileManager.default
        var n = 0
        for item in batch.items where fm.fileExists(atPath: item.held.path) && !fm.fileExists(atPath: item.original.path) {
            try? fm.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: item.held, to: item.original)) != nil { n += 1 }
        }
        try? fm.removeItem(at: batch.folder)
        return n
    }

    /// Batches older than `days` go to the Trash.
    @discardableResult
    public static func expire(days: Int = 30, now: Date = Date()) -> Int {
        var n = 0
        for b in list() where b.expires(days: days) < now {
            if (try? FileManager.default.trashItem(at: b.folder, resultingItemURL: nil)) != nil { n += 1 }
        }
        return n
    }

    /// Settings and data are held; caches, logs and web data go straight to the Trash.
    public static func shouldHold(_ url: URL) -> Bool {
        let p = url.path
        return ["/Library/Application Support/", "/Library/Preferences/", "/Library/Containers/", "/Library/Group Containers/",
                "/Library/Saved Application State/", "/Library/Application Scripts/"].contains { p.contains($0) }
    }
}
