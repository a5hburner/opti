import Foundation

/// The kinds Home sorts your files into.
public enum HomeKind: String, CaseIterable, Identifiable, Sendable {
    case documents = "Documents", images = "Images", videos = "Videos", music = "Music", archives = "Archives", apps = "Apps"
    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .documents: "doc.text"
        case .images: "photo"
        case .videos: "film"
        case .music: "music.note"
        case .archives: "archivebox"
        case .apps: "app.badge"
        }
    }

    /// Spotlight's content-type test for this kind.
    var query: String {
        switch self {
        case .documents: #"((kMDItemContentTypeTree == "com.adobe.pdf" || kMDItemContentTypeTree == "public.composite-content" || kMDItemContentTypeTree == "public.text" || kMDItemContentTypeTree == "public.presentation" || kMDItemContentTypeTree == "public.spreadsheet") && kMDItemContentTypeTree != "public.source-code" && kMDItemContentTypeTree != "public.script" && kMDItemContentTypeTree != "public.json" && kMDItemContentTypeTree != "public.xml" && kMDItemContentTypeTree != "public.log")"#
        case .images: #"kMDItemContentTypeTree == "public.image""#
        case .videos: #"kMDItemContentTypeTree == "public.movie""#
        case .music: #"kMDItemContentTypeTree == "public.audio""#
        case .archives: #"(kMDItemContentTypeTree == "public.archive" || kMDItemContentTypeTree == "public.disk-image")"#
        case .apps: #"kMDItemContentTypeTree == "com.apple.application-bundle""#
        }
    }
}

public struct KindSummary: Identifiable, Sendable {
    public var id: HomeKind { kind }
    public let kind: HomeKind
    public let count: Int
    public let size: Int64
}

/// How a plain-words search was read, shown above the results.
public struct ParsedSearch: Sendable, Equatable {
    public var kind: FileFilter.Kind?
    public var place: FileFilter.Place?
    public var after: Date?
    public var before: Date?
    public var minBytes: Int64?
    public var words: [String] = []
    public var understoodAs: String = ""
}

public enum HomeSearch {
    static let home = NSHomeDirectory()

    /// Runs a Spotlight query limited to your home folder, skipping Library and hidden folders.
    /// Developer and build folders are skipped: their thousands of small files aren't "your files".
    static let skipped = ["/Library/", "/.", ".app/", "/node_modules/", "/.build/", "/build/", "/DerivedData/", "/Pods/", "/vendor/", "/dist/", "/target/"]
    /// Extensions macOS sometimes mistakes for media (".ts" TypeScript files register as MPEG video).
    static let notMedia: Set<String> = ["ts", "tsx", "mts", "cts"]

    /// Runs the query inside Opti's own process (not via the mdfind command), so the folder permissions
    /// you've given Opti apply. A command run on Opti's behalf doesn't get them, and macOS hides results in
    /// Desktop, Documents and Downloads from it without asking.
    public static func spotlight(_ query: String, limit: Int = 500, in folder: String? = nil) -> [URL] {
        guard let q = MDQueryCreate(kCFAllocatorDefault, query as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, [folder ?? home] as CFArray, 0)
        MDQuerySetMaxCount(q, CFIndex(limit * 3))
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var urls: [URL] = []
        for i in 0..<MDQueryGetResultCount(q) {
            guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let p = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            if skipped.contains(where: p.contains) { continue }
            if notMedia.contains((p as NSString).pathExtension.lowercased()) { continue }
            urls.append(URL(fileURLWithPath: p))
            if urls.count >= limit { break }
        }
        return urls
    }

    /// Touches the protected folders once, so macOS asks you to allow Opti to see them.
    public static func requestFolderAccess() {
        for name in ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"] {
            _ = try? FileManager.default.contentsOfDirectory(atPath: home + "/" + name)
        }
    }

    /// Count and total size of each kind of file in your home folder.
    public static func summary() -> [KindSummary] {
        var out = [KindSummary?](repeating: nil, count: HomeKind.allCases.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: HomeKind.allCases.count) { i in
            let kind = HomeKind.allCases[i]
            let files = spotlight(kind.query, limit: 100_000)
            let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            lock.lock(); out[i] = KindSummary(kind: kind, count: files.count, size: size); lock.unlock()
        }
        return out.compactMap { $0 }
    }

    public static func files(of kind: HomeKind, limit: Int = 300) -> [URL] {
        sortedByDate(spotlight(kind.query, limit: 5000)).prefix(limit).map { $0 }
    }

    static func sortedByDate(_ urls: [URL]) -> [URL] {
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return urls.map { ($0, date($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static let stopWords: Set<String> = ["the", "a", "an", "my", "i", "that", "this", "from", "in", "on", "of", "with", "for", "to", "and",
                                          "file", "files", "find", "show", "me", "where", "is", "are", "which", "was", "were", "last", "past",
                                          "this", "week", "month", "year", "today", "yesterday", "over", "bigger", "larger", "than", "more",
                                          "under", "mb", "gb", "kb", "ago", "days", "day", "weeks", "months", "about", "called", "named",
                                          "pdf", "pdfs", "desktop", "downloads", "download", "documents", "folder", "photo", "photos", "image", "images", "picture", "pictures", "video", "videos", "movie",
                                          "movies", "screenshot", "screenshots", "document", "documents", "doc", "docs", "song", "songs", "music",
                                          "audio", "installer", "installers", "zip", "zips", "spreadsheet", "spreadsheets", "presentation"]

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// "the contract I signed in March", "PDFs from last week over 5 MB", "photos from yesterday"
    public static func parse(_ text: String, now: Date = Date()) -> ParsedSearch {
        let t = text.lowercased()
        let facts = RequestFacts(text)
        var p = ParsedSearch(kind: facts.kind, place: facts.place)
        let cal = Calendar.current
        var parts: [String] = []

        if let d = facts.newerThanDays { p.after = cal.startOfDay(for: now.addingTimeInterval(-Double(d - 1) * 86_400)) }
        if let d = facts.olderThanDays { p.before = now.addingTimeInterval(-Double(d) * 86_400) }
        if t.contains("last week") || t.contains("last month") {
            // "last week" means the previous week, not just the last 7 days, but either is fine for finding files.
        }
        // "in March", "from March": the most recent March, up to now.
        for (i, m) in months.enumerated() where t.range(of: #"\b(in|from|during|since)? ?"# + m + #"\b"#, options: .regularExpression) != nil {
            var c = cal.dateComponents([.year], from: now)
            c.month = i + 1; c.day = 1
            if let start = cal.date(from: c) {
                let s = start > now ? cal.date(byAdding: .year, value: -1, to: start)! : start
                p.after = s
                p.before = cal.date(byAdding: .month, value: 1, to: s)
                parts.append("in \(m.capitalized) \(cal.component(.year, from: s))")
            }
        }
        if let mb = facts.minSizeMB { p.minBytes = Int64(mb * 1_000_000) }

        p.words = t.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) && !months.contains($0) && Int($0) == nil }
        // "signed", "sent" and the like are how people remember a file, not words in it; keep them anyway but last.

        var summary: [String] = []
        summary.append(p.kind.map { FileFilter.plural($0).capitalizingFirst } ?? "Files")
        if let place = p.place { summary.append("\(place == .desktop ? "on" : "in") \(FileFilter.placeName(place))") }
        if !p.words.isEmpty { summary.append("matching " + p.words.map { "“\($0)”" }.joined(separator: " and ")) }
        if let d = facts.newerThanDays { summary.append(d == 1 ? "from today" : "from the last \(d) days") }
        if let d = facts.olderThanDays { summary.append("older than \(d) days") }
        summary.append(contentsOf: parts)
        if let b = p.minBytes { summary.append("over \(b.bytesString)") }
        p.understoodAs = summary.joined(separator: " · ")
        return p
    }

    /// Builds the Spotlight query for a parsed search.
    public static func query(_ p: ParsedSearch) -> String {
        var clauses: [String] = []
        if let k = p.kind {
            switch k {
            case .pdf: clauses.append(#"kMDItemContentTypeTree == "com.adobe.pdf""#)
            case .image: clauses.append(HomeKind.images.query)
            case .screenshot: clauses.append(#"kMDItemIsScreenCapture == 1"#)
            case .video: clauses.append(HomeKind.videos.query)
            case .audio: clauses.append(HomeKind.music.query)
            case .document: clauses.append(HomeKind.documents.query)
            case .archive: clauses.append(HomeKind.archives.query)
            case .installer: clauses.append(#"(kMDItemContentTypeTree == "public.disk-image" || kMDItemContentTypeTree == "com.apple.installer-package-archive")"#)
            case .any: break
            }
        }
        let iso = ISO8601DateFormatter()
        if let a = p.after { clauses.append("kMDItemFSContentChangeDate >= $time.iso(\(iso.string(from: a)))") }
        if let b = p.before { clauses.append("kMDItemFSContentChangeDate < $time.iso(\(iso.string(from: b)))") }
        if let s = p.minBytes { clauses.append("kMDItemFSSize > \(s)") }
        // Each word must appear in the name or the contents. Words that match nothing are dropped by the caller's retry.
        for w in p.words {
            let safe = w.replacingOccurrences(of: "\"", with: "")
            clauses.append("(kMDItemDisplayName == \"*\(safe)*\"cd || kMDItemTextContent == \"\(safe)*\"cd)")
        }
        return clauses.isEmpty ? #"kMDItemFSName == "*""# : clauses.joined(separator: " && ")
    }

    /// Searches; if the words find nothing, retries with fewer words ("signed" is often how you remember it, not what's in it).
    public static func search(_ text: String) -> (ParsedSearch, [URL]) {
        var p = parse(text)
        let folder = p.place.map { FileFilter.folder($0).path }
        var results = sortedByDate(spotlight(query(p), limit: 300, in: folder))
        while results.isEmpty && p.words.count > 1 {
            p.words.removeLast()
            results = sortedByDate(spotlight(query(p), limit: 300, in: folder))
        }
        if results.isEmpty == false && p.words != parse(text).words {
            p.understoodAs += " (some words left out)"
        }
        return (p, results)
    }

    // MARK: Downloaded From

    /// Downloads grouped by the website they came from.
    public static func downloadedFrom() -> [(site: String, files: [URL])] {
        let dl = URL(fileURLWithPath: home).appendingPathComponent("Downloads")
        let files = (try? FileManager.default.contentsOfDirectory(at: dl, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var groups: [String: [URL]] = [:]
        for f in files {
            var site = "Unknown"
            if let item = MDItemCreateWithURL(nil, f as CFURL),
               let froms = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String],
               let host = froms.compactMap({ URL(string: $0)?.host }).last {
                site = host.replacingOccurrences(of: "www.", with: "")
            } else if let agent = TrustCheck.quarantineAgent(f) {
                site = agent
            }
            groups[site, default: []].append(f)
        }
        return groups.map { ($0.key, sortedByDate($0.value)) }.sorted { ($0.site == "Unknown" ? 1 : 0, -$0.files.count) < ($1.site == "Unknown" ? 1 : 0, -$1.files.count) }
    }
}

extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}
