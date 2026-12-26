import Foundation

/// Which files a step is about. Every field is optional; code resolves it against the disk.
public struct FileFilter: Codable, Hashable, Sendable {
    public enum Place: String, Codable, CaseIterable, Sendable { case desktop, downloads, documents, home }
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case pdf, image, screenshot, video, audio, document, archive, installer, any
    }
    public var place: Place?
    public var kind: Kind?
    public var nameContains: String?
    public var olderThanDays: Int?
    public var newerThanDays: Int?
    public var minSizeMB: Double?

    public init(place: Place? = nil, kind: Kind? = nil, nameContains: String? = nil,
                olderThanDays: Int? = nil, newerThanDays: Int? = nil, minSizeMB: Double? = nil) {
        self.place = place; self.kind = kind; self.nameContains = nameContains
        self.olderThanDays = olderThanDays; self.newerThanDays = newerThanDays; self.minSizeMB = minSizeMB
    }

    public var isEmpty: Bool {
        kind == nil && nameContains == nil && olderThanDays == nil && newerThanDays == nil && minSizeMB == nil
    }

    /// "PDFs in Downloads older than 30 days", for showing how a request was understood.
    public var summary: String {
        var parts: [String] = []
        parts.append(kind.map { $0 == .any ? "files" : Self.plural($0) } ?? "files")
        if let n = nameContains { parts.append("named like \"\(n)\"") }
        let p = place ?? .desktop
        parts.append("\(p == .desktop ? "on" : "in") \(Self.placeName(p))")
        if let d = olderThanDays { parts.append("older than \(d) day\(d == 1 ? "" : "s")") }
        if let d = newerThanDays { parts.append("from the last \(d) day\(d == 1 ? "" : "s")") }
        if let s = minSizeMB { parts.append("over \(s.formatted()) MB") }
        return parts.joined(separator: " ")
    }

    static func plural(_ k: Kind) -> String {
        switch k {
        case .pdf: "PDFs"
        case .image: "images"
        case .screenshot: "screenshots"
        case .video: "videos"
        case .audio: "audio files"
        case .document: "documents"
        case .archive: "zip files and disk images"
        case .installer: "installers"
        case .any: "files"
        }
    }

    public static func placeName(_ p: Place) -> String {
        switch p { case .desktop: "your Desktop"; case .downloads: "Downloads"; case .documents: "Documents"; case .home: "your home folder" }
    }

    public static func folder(_ p: Place, home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL {
        switch p {
        case .desktop: home.appendingPathComponent("Desktop")
        case .downloads: home.appendingPathComponent("Downloads")
        case .documents: home.appendingPathComponent("Documents")
        case .home: home
        }
    }

    public static func isScreenshot(_ url: URL) -> Bool {
        let n = url.lastPathComponent
        if n.hasPrefix("Screenshot ") || n.hasPrefix("Screen Shot ") || n.hasPrefix("Screen Recording ") { return true }
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let flag = MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? Bool { return flag }
        return false
    }

    public static func matches(_ url: URL, kind: Kind) -> Bool {
        switch kind {
        case .any: return true
        case .screenshot: return isScreenshot(url)
        case .pdf: return url.pathExtension.lowercased() == "pdf"
        case .image: return DownloadsOrganizer.category(for: url) == "Images"
        case .video: return DownloadsOrganizer.category(for: url) == "Videos"
        case .audio: return DownloadsOrganizer.category(for: url) == "Music & Audio"
        case .document: return DownloadsOrganizer.category(for: url) == "Documents"
        case .archive: return DownloadsOrganizer.category(for: url) == "Archives & Disk Images"
        case .installer: return DownloadsOrganizer.category(for: url) == "Installers"
                || ["dmg", "pkg"].contains(url.pathExtension.lowercased())
        }
    }

    /// Finds matching files. Desktop and Downloads are searched at the top level only, so files you've
    /// already filed away into folders stay put; Documents and home are searched a few levels deep.
    public func resolve(home: URL = URL(fileURLWithPath: NSHomeDirectory()), now: Date = Date()) -> [URL] {
        let place = self.place ?? .desktop
        let root = Self.folder(place, home: home)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey,
                                      .totalFileAllocatedSizeKey, .fileSizeKey]
        let fm = FileManager.default
        var candidates: [URL] = []
        if place == .desktop || place == .downloads {
            candidates = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        } else if let e = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            let rootDepth = root.pathComponents.count
            for case let u as URL in e {
                if u.pathComponents.count - rootDepth > 4 { e.skipDescendants(); continue }
                if u.lastPathComponent == "Library" && u.deletingLastPathComponent() == home { e.skipDescendants(); continue }
                candidates.append(u)
                if candidates.count > 50_000 { break }
            }
        }
        return candidates.filter { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            let isFile = v.isRegularFile == true || (v.isDirectory == true && v.isPackage == true)
            guard isFile else { return false }
            if let k = kind, !Self.matches(url, kind: k) { return false }
            if let n = nameContains?.lowercased(), !n.isEmpty, !url.lastPathComponent.lowercased().contains(n) { return false }
            let modified = v.contentModificationDate ?? .distantPast
            if let d = olderThanDays, modified > now.addingTimeInterval(-Double(d) * 86_400) { return false }
            if let d = newerThanDays, modified < now.addingTimeInterval(-Double(d) * 86_400) { return false }
            if let mb = minSizeMB, Double(v.fileSize ?? 0) < mb * 1_000_000 { return false }
            return true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

/// The only things the agent can do. The model chooses among these; code does the work.
public enum AgentAction: Codable, Hashable, Sendable {
    case tidy(place: FileFilter.Place)
    case find(FileFilter)
    case move(FileFilter, folderName: String)
    case trash(FileFilter)
    case zip(FileFilter?, name: String?)
    case email(to: String?, subject: String?, body: String?)
    case setting(MacSetting, value: String)
    case keepAwake(minutes: Int?)
    case info(MacInfo)
    case openApp(String)
    case say(String)
    case remember(String, value: String)
    case forget(String)
    case recall
    case undoLast
    case expenseReport(FileFilter)

    /// "Understood as" line shown before anything runs.
    public var understoodAs: String {
        switch self {
        case .tidy(let p): "Sort the files on \(FileFilter.placeName(p)) into folders by kind"
        case .find(let f): "Find \(f.summary)"
        case .move(let f, let name): "Move \(f.isEmpty ? "those files" : f.summary) into a folder called \"\(name)\""
        case .trash(let f): "Move \(f.summary) to the Trash"
        case .zip(let f, _): "Zip \(f.map { $0.isEmpty ? "those files" : $0.summary } ?? "those files")"
        case .email(let to, _, _): "Draft an email\(to.map { " to \($0)" } ?? "") (not sent)"
        case .setting(let s, let v): "\(s.title): \(MacSettings.describe(s, value: v))"
        case .keepAwake(let m): m.map { "Keep your Mac awake for \(Self.duration($0))" } ?? "Keep your Mac awake until you turn it off"
        case .info(let i): "Tell you \(i.title.lowercased())"
        case .openApp(let a): "Open \(a)"
        case .say(let t): t
        case .remember(let k, let v): "Remember that \(AgentMemory.normalize(k).isEmpty ? k : "your " + AgentMemory.normalize(k)) is \(v)"
        case .forget(let k): "Forget \(k)"
        case .recall: "Show what I remember"
        case .undoLast: "Undo the last change"
        case .expenseReport(let f): "Make an expense report from the receipts \(f.place == .desktop || f.place == nil ? "on" : "in") \(FileFilter.placeName(f.place ?? .desktop))"
        }
    }

    public static func duration(_ minutes: Int) -> String {
        if minutes % 60 == 0 { let h = minutes / 60; return "\(h) hour\(h == 1 ? "" : "s")" }
        return "\(minutes) minute\(minutes == 1 ? "" : "s")"
    }
}

public enum MacInfo: String, Codable, CaseIterable, Sendable {
    case diskSpace = "disk_space", memory, cpu, uptime, macosVersion = "macos_version", darkMode = "dark_mode_status"
    public var title: String {
        switch self {
        case .diskSpace: "Free disk space"
        case .memory: "Memory use"
        case .cpu: "Processor load"
        case .uptime: "Time since restart"
        case .macosVersion: "macOS version"
        case .darkMode: "Whether Dark Mode is on"
        }
    }
}
