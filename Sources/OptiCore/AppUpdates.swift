import Foundation

/// A newer version of an app that the user can install.
public struct UpdateOffer: Sendable, Hashable {
    public enum Source: String, Sendable { case appStore = "App Store", developer = "Developer" }
    public let latest: String
    public let source: Source
    /// App Store product page, or the developer's download link.
    public let actionURL: URL?
    public let notesURL: URL?
    public let notes: String?
    /// Set when the new version needs a newer macOS than this Mac runs.
    public let requiresMacOS: String?
}

public struct AppUpdateStatus: Identifiable, Sendable {
    public enum State: Sendable {
        case available(UpdateOffer)
        case upToDate(UpdateOffer.Source)
        case automatic(String)       // the app or macOS keeps it updated
        case unknown                 // no way to check
        case failed(String)
    }
    public var id: URL { app.url }
    public let app: InstalledApp
    public let state: State
}

/// How an app gets its updates, decided from what's inside its bundle.
public enum UpdateChannel: Equatable, Sendable {
    case appStore
    case sparkle(feed: URL)
    case automatic(String)
    case unknown
}

public enum UpdateChecker {
    // MARK: Classification

    public static func channel(for appURL: URL, bundleID: String?) -> UpdateChannel {
        let fm = FileManager.default
        let contents = appURL.appendingPathComponent("Contents")
        if fm.fileExists(atPath: contents.appendingPathComponent("_MASReceipt/receipt").path) { return .appStore }

        let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
        if let feed = info["SUFeedURL"] as? String, let url = URL(string: feed), url.scheme?.hasPrefix("http") == true {
            return .sparkle(feed: url)
        }
        let id = bundleID ?? ""
        if id.hasPrefix("com.apple.Safari.WebApp") || info["CrAppModeShortcutID"] != nil {
            return .automatic("Web app saved from a browser. Always current")
        }
        if id.hasPrefix("com.apple.") { return .automatic("Updated with macOS in Software Update") }
        let frameworks = contents.appendingPathComponent("Frameworks")
        if fm.fileExists(atPath: frameworks.appendingPathComponent("Squirrel.framework").path)
            || fm.fileExists(atPath: frameworks.appendingPathComponent("Sparkle.framework").path) {
            return .automatic("Updates itself when it's open")
        }
        switch id {
        case "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser":
            return .automatic("The browser updates itself")
        default: break
        }
        if id.hasPrefix("com.microsoft."),
           fm.fileExists(atPath: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app") {
            return .automatic("Updated by Microsoft AutoUpdate")
        }
        return .unknown
    }

    // MARK: Version comparison

    /// Compares dotted versions numerically: "10.4.10" > "10.4.9", "2.0" == "2".
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] { s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        let pa = parts(a), pb = parts(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, installed) == .orderedDescending
    }

    static var currentMacOS: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func tooNew(_ minimum: String?) -> String? {
        guard let minimum, !minimum.isEmpty, isNewer(minimum, than: currentMacOS) else { return nil }
        return minimum
    }

    // MARK: Checking

    /// Checks every app. Network requests go to Apple's App Store lookup service (bundle IDs of App Store apps)
    /// and to each Sparkle app's own update feed — the same places the apps themselves check.
    public static func check(_ apps: [InstalledApp], session: URLSession = .shared) async -> [AppUpdateStatus] {
        var results: [URL: AppUpdateStatus.State] = [:]
        var storeApps: [InstalledApp] = []
        var sparkleApps: [(InstalledApp, URL)] = []

        for app in apps {
            switch channel(for: app.url, bundleID: app.bundleID) {
            case .appStore: storeApps.append(app)
            case .sparkle(let feed): sparkleApps.append((app, feed))
            case .automatic(let why): results[app.url] = .automatic(why)
            case .unknown: results[app.url] = .unknown
            }
        }

        let storeList = storeApps
        async let store = checkAppStore(storeList, session: session)
        let sparkle = await withTaskGroup(of: (URL, AppUpdateStatus.State).self) { group in
            for (app, feed) in sparkleApps {
                group.addTask { (app.url, await checkSparkle(app, feed: feed, session: session)) }
            }
            var out: [URL: AppUpdateStatus.State] = [:]
            for await (url, state) in group { out[url] = state }
            return out
        }
        results.merge(await store) { $1 }
        results.merge(sparkle) { $1 }
        return apps.map { AppUpdateStatus(app: $0, state: results[$0.url] ?? .unknown) }
    }

    // MARK: App Store

    struct StoreEntry: Equatable {
        let bundleID: String
        let version: String
        let trackID: Int
        let minimumOS: String?
        let notes: String?
    }

    static func parseStoreLookup(_ data: Data) -> [String: StoreEntry] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return [:] }
        var out: [String: StoreEntry] = [:]
        for r in results {
            guard let id = r["bundleId"] as? String, let v = r["version"] as? String, let track = r["trackId"] as? Int else { continue }
            out[id] = StoreEntry(bundleID: id, version: v, trackID: track,
                                 minimumOS: r["minimumOsVersion"] as? String, notes: r["releaseNotes"] as? String)
        }
        return out
    }

    static func checkAppStore(_ apps: [InstalledApp], session: URLSession) async -> [URL: AppUpdateStatus.State] {
        let withIDs = apps.filter { $0.bundleID != nil }
        guard !withIDs.isEmpty else { return [:] }
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        var entries: [String: StoreEntry] = [:]
        var failure: String?
        for chunk in stride(from: 0, to: withIDs.count, by: 50).map({ Array(withIDs[$0..<min($0 + 50, withIDs.count)]) }) {
            var c = URLComponents(string: "https://itunes.apple.com/lookup")!
            c.queryItems = [URLQueryItem(name: "bundleId", value: chunk.compactMap(\.bundleID).joined(separator: ",")),
                            URLQueryItem(name: "entity", value: "macSoftware"),
                            URLQueryItem(name: "country", value: country)]
            var request = URLRequest(url: c.url!)
            request.timeoutInterval = 20
            do {
                let (data, _) = try await session.data(for: request)
                entries.merge(parseStoreLookup(data)) { $1 }
            } catch {
                failure = "Couldn't reach the App Store."
            }
        }
        var out: [URL: AppUpdateStatus.State] = [:]
        for app in withIDs {
            guard let id = app.bundleID, let e = entries[id] else {
                out[app.url] = failure.map { .failed($0) } ?? .unknown
                continue
            }
            if let installed = app.version, isNewer(e.version, than: installed) {
                out[app.url] = .available(UpdateOffer(
                    latest: e.version, source: .appStore,
                    actionURL: URL(string: "macappstore://apps.apple.com/app/id\(e.trackID)"),
                    notesURL: nil, notes: e.notes, requiresMacOS: tooNew(e.minimumOS)))
            } else {
                out[app.url] = .upToDate(.appStore)
            }
        }
        return out
    }

    // MARK: Sparkle appcasts

    public struct AppcastItem: Equatable, Sendable {
        public var shortVersion: String?
        public var version: String?
        public var downloadURL: String?
        public var notesURL: String?
        public var channel: String?
        public var minimumOS: String?
        public var displayVersion: String? { shortVersion ?? version }
    }

    /// Picks the newest item on the default channel.
    public static func latest(in items: [AppcastItem]) -> AppcastItem? {
        items.filter { $0.channel == nil && $0.displayVersion != nil }
            .max { compare($0.displayVersion!, $1.displayVersion!) == .orderedAscending }
    }

    public static func parseAppcast(_ data: Data) -> [AppcastItem] {
        let delegate = AppcastParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    static func checkSparkle(_ app: InstalledApp, feed: URL, session: URLSession) async -> AppUpdateStatus.State {
        var request = URLRequest(url: feed)
        request.timeoutInterval = 20
        guard let (data, _) = try? await session.data(for: request) else { return .failed("Couldn't reach the update feed.") }
        guard let item = latest(in: parseAppcast(data)) else { return .unknown }

        let info = NSDictionary(contentsOf: app.url.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let installedShort = info["CFBundleShortVersionString"] as? String
        let installedBuild = info["CFBundleVersion"] as? String
        let newer: Bool
        if let s = item.shortVersion, let i = installedShort { newer = isNewer(s, than: i) }
        else if let v = item.version, let b = installedBuild { newer = isNewer(v, than: b) }
        else { return .unknown }
        guard newer else { return .upToDate(.developer) }
        return .available(UpdateOffer(
            latest: item.displayVersion ?? "?", source: .developer,
            actionURL: item.downloadURL.flatMap(URL.init(string:)),
            notesURL: item.notesURL.flatMap(URL.init(string:)), notes: nil,
            requiresMacOS: tooNew(item.minimumOS)))
    }

    // MARK: macOS

    /// Titles of pending macOS software updates. Slow (asks Apple's servers); run off the main thread.
    public static func macOSUpdates() -> [String] {
        parseSoftwareUpdate(Shell.run("/usr/sbin/softwareupdate", ["--list"]).output)
    }

    public static func parseSoftwareUpdate(_ output: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("Title:") else { return nil }
            let fields = t.dropFirst("Title:".count).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let title = fields.first ?? ""
            let version = fields.first { $0.hasPrefix("Version:") }?.dropFirst("Version:".count)
                .trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return nil }
            return version.map { title.hasSuffix($0) ? title : "\(title) \($0)" } ?? title
        }
    }
}

/// Reads Sparkle appcast feeds (RSS with sparkle: extensions).
final class AppcastParser: NSObject, XMLParserDelegate {
    var items: [UpdateChecker.AppcastItem] = []
    private var current: UpdateChecker.AppcastItem?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "item" { current = UpdateChecker.AppcastItem() }
        if name == "enclosure", var item = current {
            item.downloadURL = attributes["url"] ?? item.downloadURL
            item.version = item.version ?? attributes["sparkle:version"]
            item.shortVersion = item.shortVersion ?? attributes["sparkle:shortVersionString"]
            current = item
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }
        guard current != nil else { return }
        switch name {
        case "item":
            if let c = current { items.append(c) }
            current = nil
        case "sparkle:version" where !value.isEmpty: current?.version = value
        case "sparkle:shortVersionString" where !value.isEmpty: current?.shortVersion = value
        case "sparkle:releaseNotesLink" where !value.isEmpty: current?.notesURL = value
        case "sparkle:channel" where !value.isEmpty: current?.channel = value
        case "sparkle:minimumSystemVersion" where !value.isEmpty: current?.minimumOS = value
        default: break
        }
    }
}
