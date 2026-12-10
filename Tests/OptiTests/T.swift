import Testing
import Foundation
@testable import OptiCore

/// Creates a fake home folder in a temp dir and cleans it up afterwards.
final class FakeHome {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("opti-test-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ rel: String, bytes: Int = 10_000) throws -> URL {
        let u = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: u)
        return u
    }
}

@Suite struct SafetyRulesTests {
    @Test func blocksSystemAndProtectedPaths() throws {
        let home = try FakeHome()
        let rules = SafetyRules(home: home.url.path)
        let h = home.url
        for bad in ["/System/Library", "/usr/bin/ls", "/Library/Caches", "/etc/hosts",
                    h.path, h.appendingPathComponent("Documents").path,
                    h.appendingPathComponent("Library").path,
                    h.appendingPathComponent("Library/Caches").path,
                    h.appendingPathComponent("Library/Keychains/login.keychain-db").path,
                    h.appendingPathComponent("Library/Mail/V10").path,
                    h.appendingPathComponent("Library/Mobile Documents/x").path,
                    h.appendingPathComponent(".ssh/id_ed25519").path,
                    "/Applications", "/Applications/Safari.app"] {
            #expect(rules.check(URL(fileURLWithPath: bad)) != .allowed, "should block \(bad)")
        }
    }

    @Test func allowsJunkInsideHome() throws {
        let home = try FakeHome()
        let rules = SafetyRules(home: home.url.path)
        for ok in ["Library/Caches/com.example.app", "Library/Logs/thing.log", "Downloads/big.dmg"] {
            #expect(rules.check(home.url.appendingPathComponent(ok)) == .allowed, "should allow \(ok)")
        }
    }

    @Test func blocksSymlinkEscapingHome() throws {
        let home = try FakeHome()
        let link = home.url.appendingPathComponent("Library/Caches/evil")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/usr"))
        #expect(SafetyRules(home: home.url.path).check(link) != .allowed)
    }
}

@Suite struct ScannerTests {
    @Test func sizesAndChildren() throws {
        let home = try FakeHome()
        try home.file("Library/Caches/a/1.bin", bytes: 100_000)
        try home.file("Library/Caches/a/2.bin", bytes: 100_000)
        try home.file("Library/Caches/b.bin", bytes: 50_000)
        let kids = try FileScanner.children(of: home.url.appendingPathComponent("Library/Caches"))
        #expect(kids.count == 2)
        let a = try #require(kids.first { $0.name == "a" })
        #expect(a.size >= 200_000)
        #expect(a.isDirectory)
    }

    @Test func missingFolderIsEmpty() throws {
        #expect(try FileScanner.children(of: URL(fileURLWithPath: "/nope/\(UUID())")).isEmpty)
    }

    @Test func largeFilesRespectsMinSizeAndExclusions() throws {
        let home = try FakeHome()
        try home.file("Movies/big.mov", bytes: 3_000_000)
        try home.file("Movies/small.mov", bytes: 10_000)
        try home.file("Library/huge.bin", bytes: 3_000_000)
        let found = FileScanner.largeFiles(in: home.url, minSize: 1_000_000,
                                           excluding: [home.url.appendingPathComponent("Library")])
        #expect(found.map(\.name) == ["big.mov"])
    }

    @Test func junkScanUsesCategoryFoldersAndSkipNames() throws {
        let home = try FakeHome()
        try home.file("Library/Caches/com.example/x", bytes: 20_000)
        try home.file("Library/Caches/Google/Chrome/y", bytes: 20_000)
        let caches = JunkCategory.standard(home: home.url).first { $0.id == "caches" }!
        let r = JunkScanner.scan(caches)
        #expect(r.items.map(\.name) == ["com.example"])
    }
}

@Suite struct RemoverTests {
    @Test func deletesAllowedAndRefusesBlocked() throws {
        let home = try FakeHome()
        let junk = try home.file("Library/Caches/com.example/data.bin")
        let keep = try home.file("Library/Keychains/login.keychain-db")
        let log = home.url.appendingPathComponent("removals.log")
        let remover = Remover(rules: SafetyRules(home: home.url.path), logURL: log)
        let items = [junk.deletingLastPathComponent(), keep].map {
            ScannedItem(url: $0, size: FileScanner.size(of: $0), isDirectory: false)
        }
        let r = remover.remove(items, mode: .delete)
        #expect(r.removed.count == 1)
        #expect(r.failures.count == 1)
        #expect(!FileManager.default.fileExists(atPath: junk.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(try String(contentsOf: log, encoding: .utf8).contains("DELETE"))
    }
}

@Suite struct LeftoverTests {
    @Test func matchesBundleIDVariantsOnly() {
        let t = ["com.vendor.app", "coolapp"]
        #expect(LeftoverFinder.matches("com.vendor.app", tokens: t))
        #expect(LeftoverFinder.matches("com.vendor.app.plist", tokens: t))
        #expect(LeftoverFinder.matches("abcde12345.com.vendor.app", tokens: t))
        #expect(LeftoverFinder.matches("coolapp", tokens: t))
        #expect(!LeftoverFinder.matches("com.vendor.application", tokens: t))
        #expect(!LeftoverFinder.matches("notcoolapp", tokens: t))
    }
}

@Suite struct SystemStatsTests {
    @Test func readsPlausibleNumbers() {
        let m = SystemStats.memory()
        #expect(m.total > 1_000_000_000)
        #expect(m.used <= m.total)
        let d = SystemStats.disk()
        #expect(d.total > 0 && d.available > 0)
        #expect(!ProcessList().sample().isEmpty)
    }
}

@Suite struct InventoryTests {
    @Test func listsInstalledAppsQuickly() {
        let start = Date()
        let apps = AppInventory.list()
        let secs = Date().timeIntervalSince(start)
        print("inventory: \(apps.count) apps in \(secs)s")
        #expect(!apps.isEmpty)
    }
}

@Suite struct SecurityStatusTests {
    @Test func parsesSIP() {
        #expect(SecurityStatus.parseSIP("System Integrity Protection status: enabled.") == .on)
        #expect(SecurityStatus.parseSIP("System Integrity Protection status: disabled.") == .off)
        #expect(SecurityStatus.parseSIP("") == .unknown)
    }

    @Test func parsesGatekeeper() {
        #expect(SecurityStatus.parseGatekeeper("assessments enabled\n") == .on)
        #expect(SecurityStatus.parseGatekeeper("assessments disabled\n") == .off)
        #expect(SecurityStatus.parseGatekeeper("spctl: error") == .unknown)
    }

    @Test func parsesFileVault() {
        #expect(SecurityStatus.parseFileVault("FileVault is On.\n") == .on)
        #expect(SecurityStatus.parseFileVault("FileVault is Off.\n") == .off)
        #expect(SecurityStatus.parseFileVault("") == .unknown)
    }

    @Test func parsesFirewall() {
        #expect(SecurityStatus.parseFirewall("Firewall is enabled. (State = 1)") == .on)
        #expect(SecurityStatus.parseFirewall("Firewall is disabled. (State = 0)") == .off)
        #expect(SecurityStatus.parseFirewall("Firewall is blocking all non-essential incoming connections. (State = 2)") == .on)
        #expect(SecurityStatus.parseFirewall("") == .unknown)
    }

    @Test func xprotectAge() {
        let now = Date()
        #expect(SecurityStatus.xprotectState(updated: now.addingTimeInterval(-86_400 * 5), now: now) == .on)
        #expect(SecurityStatus.xprotectState(updated: now.addingTimeInterval(-86_400 * 90), now: now) == .off)
        #expect(SecurityStatus.xprotectState(updated: nil, now: now) == .unknown)
    }

    @Test func liveChecksReturnFive() {
        let checks = SecurityStatus.checks()
        for c in checks { print("protection: \(c.title) = \(c.state)") }
        #expect(checks.count == 5)
    }
}

@Suite struct SpeedTests {
    @Test func quotesSafely() {
        #expect(AdminShell.shellQuote("/Library/It's here") == #"'/Library/It'\''s here'"#)
        #expect(AdminShell.appleScriptString(#"say "hi" \ bye"#) == #""say \"hi\" \\ bye""#)
    }

    @Test func parsesMarkersWithCarriageReturns() {
        let codes = Maintenance.parseMarkers("OPTI_DONE:dns:0\rnoise\rOPTI_DONE:ram:1\nOPTI_DONE:bad\n")
        #expect(codes == ["dns": 0, "ram": 1])
    }

    @Test func adminScriptReportsEachTask() {
        let tasks = Maintenance.tasks.filter(\.needsAdmin)
        let script = Maintenance.adminScript(tasks)
        for t in tasks { #expect(script.contains("OPTI_DONE:\(t.id):$?")) }
    }

    @Test func taskIDsAreUniqueAndToolsExist() {
        #expect(Set(Maintenance.tasks.map(\.id)).count == Maintenance.tasks.count)
        for t in Maintenance.tasks {
            let tool = String(t.command.split(separator: " ").first!)
            #expect(FileManager.default.isExecutableFile(atPath: tool), "\(t.id): \(tool)")
        }
    }

    @Test func userAgentToggleRoundTrip() throws {
        let home = try FakeHome()
        let plist = home.url.appendingPathComponent("Library/LaunchAgents/com.example.helper.plist")
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (["Label": "com.example.helper", "Program": "/usr/bin/true"] as NSDictionary).write(to: plist)

        let root = home.url.appendingPathComponent("fake-root")   // no system agents here
        var agents = LoginItems.list(home: home.url, root: root)
        #expect(agents.map(\.label) == ["com.example.helper"])
        #expect(agents[0].enabled && agents[0].scope == .user)

        try LoginItems.setEnabled(agents[0], false)
        agents = LoginItems.list(home: home.url, root: root)
        #expect(!agents[0].enabled)
        #expect(agents[0].url.deletingLastPathComponent().lastPathComponent == "Opti Disabled")

        try LoginItems.setEnabled(agents[0], true)
        agents = LoginItems.list(home: home.url, root: root)
        #expect(agents[0].enabled)
        #expect(agents[0].url.standardizedFileURL.path == plist.standardizedFileURL.path, "\(agents[0].url.path) vs \(plist.path)")
    }

    @Test func systemDestinationsStayInTheirFolder() {
        let a = LaunchAgent(url: URL(fileURLWithPath: "/Library/LaunchDaemons/com.x.updater.plist"),
                            label: "com.x.updater", program: nil, enabled: true, scope: .systemDaemon)
        #expect(LoginItems.destination(for: a, enabled: false).path == "/Library/LaunchDaemons/Opti Disabled/com.x.updater.plist")
        let off = LaunchAgent(url: URL(fileURLWithPath: "/Library/LaunchDaemons/Opti Disabled/com.x.updater.plist"),
                              label: "com.x.updater", program: nil, enabled: false, scope: .systemDaemon)
        #expect(LoginItems.destination(for: off, enabled: true).path == "/Library/LaunchDaemons/com.x.updater.plist")
    }

    @Test func parsesLoginItemNames() {
        #expect(OpenAtLogin.parseNames("Fliqlo, Google Drive, Zoom\n") == ["Fliqlo", "Google Drive", "Zoom"])
        #expect(OpenAtLogin.parseNames("\n").isEmpty)
    }

    @Test func listsRealStartupItems() {
        let agents = LoginItems.list()
        print("startup: \(agents.count) launchd items; open at login: \(OpenAtLogin.list().names)")
        #expect(Maintenance.localSnapshotCount() >= 0)
    }
}

@Suite struct ActivityTests {
    @Test func pressureLevels() {
        #expect(MemoryPressure(level: 1) == .normal)
        #expect(MemoryPressure(level: 2) == .warning)
        #expect(MemoryPressure(level: 4) == .critical)
        #expect(MemoryPressure(level: 0) == .unknown)
    }

    @Test func rateMeter() {
        var m = RateMeter()
        #expect(m.rate(1_000, at: 10) == 0)          // first sample
        #expect(m.rate(3_000, at: 12) == 1_000)      // 2000 bytes over 2 s
        #expect(m.rate(500, at: 13) == 0)            // counter reset
    }

    @Test func liveReadings() {
        let p = SystemActivity.memoryPressure()
        let swap = SystemActivity.swap()
        let d = SystemActivity.diskBytes(), n = SystemActivity.networkBytes()
        print("activity: pressure=\(p) swap=\(swap.map { "\($0.used)/\($0.total)" } ?? "nil") thermal=\(SystemActivity.thermalState.rawValue) disk=\(d) net=\(n)")
        #expect(p != .unknown)
        #expect(swap != nil)
        #expect(d.read > 0)
        #expect(n.received > 0)
    }
}

@Suite struct UpdaterTests {
    @Test func versionComparison() {
        #expect(UpdateChecker.isNewer("10.4.6", than: "10.4.4"))
        #expect(UpdateChecker.isNewer("10.4.10", than: "10.4.9"))
        #expect(!UpdateChecker.isNewer("2.0", than: "2"))
        #expect(!UpdateChecker.isNewer("16.115.3", than: "16.115.3"))
        #expect(UpdateChecker.isNewer("1.2.1", than: "1.2"))
    }

    @Test func parsesAppcastAndSkipsBetaChannel() {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
          <item><title>1.4</title><sparkle:version>140</sparkle:version><sparkle:shortVersionString>1.4</sparkle:shortVersionString>
            <enclosure url="https://example.com/App-1.4.zip" length="1"/></item>
          <item><title>1.5</title><enclosure url="https://example.com/App-1.5.zip" sparkle:version="150" sparkle:shortVersionString="1.5"/>
            <sparkle:releaseNotesLink>https://example.com/notes</sparkle:releaseNotesLink><sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion></item>
          <item><title>2.0 beta</title><sparkle:channel>beta</sparkle:channel><enclosure url="https://example.com/beta.zip" sparkle:version="200" sparkle:shortVersionString="2.0b1"/></item>
        </channel></rss>
        """
        let items = UpdateChecker.parseAppcast(Data(xml.utf8))
        #expect(items.count == 3)
        let latest = UpdateChecker.latest(in: items)
        #expect(latest?.shortVersion == "1.5")
        #expect(latest?.downloadURL == "https://example.com/App-1.5.zip")
        #expect(latest?.notesURL == "https://example.com/notes")
        #expect(latest?.minimumOS == "13.0")
    }

    @Test func parsesStoreLookup() {
        let json = #"{"resultCount":1,"results":[{"bundleId":"com.apple.iMovieApp","version":"10.4.6","trackId":408981434,"minimumOsVersion":"26.6","releaseNotes":"Fixes"}]}"#
        let e = UpdateChecker.parseStoreLookup(Data(json.utf8))["com.apple.iMovieApp"]
        #expect(e?.version == "10.4.6")
        #expect(e?.trackID == 408981434)
        #expect(e?.notes == "Fixes")
    }

    @Test func parsesSoftwareUpdateList() {
        let out = """
        Software Update Tool

        Finding available software
        Software Update found the following new or updated software:
        * Label: macOS Tahoe 27.0.2-26A500
        \tTitle: macOS Tahoe 27.0.2, Version: 27.0.2, Size: 1234567KiB, Recommended: YES, Action: restart,
        * Label: Safari27.1
        \tTitle: Safari, Version: 27.1, Size: 200000KiB, Recommended: YES,
        """
        #expect(UpdateChecker.parseSoftwareUpdate(out) == ["macOS Tahoe 27.0.2", "Safari 27.1"])
        #expect(UpdateChecker.parseSoftwareUpdate("No new software available.").isEmpty)
    }

    @Test func classifiesBundles() throws {
        let home = try FakeHome()
        func app(_ name: String, info: [String: Any], extra: [String] = []) throws -> URL {
            let url = home.url.appendingPathComponent("\(name).app")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
            for e in extra {
                let p = contents.appendingPathComponent(e)
                try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
                if e.hasSuffix(".framework") { try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true) }
                else { try Data().write(to: p) }
            }
            return url
        }
        let store = try app("Store", info: ["CFBundleIdentifier": "com.x.store"], extra: ["_MASReceipt/receipt"])
        let sparkle = try app("Sparkly", info: ["CFBundleIdentifier": "com.x.sparkly", "SUFeedURL": "https://example.com/appcast.xml"])
        let squirrel = try app("Electron", info: ["CFBundleIdentifier": "com.x.electron"], extra: ["Frameworks/Squirrel.framework"])
        let plain = try app("Plain", info: ["CFBundleIdentifier": "com.x.plain"])

        #expect(UpdateChecker.channel(for: store, bundleID: "com.x.store") == .appStore)
        #expect(UpdateChecker.channel(for: sparkle, bundleID: "com.x.sparkly") == .sparkle(feed: URL(string: "https://example.com/appcast.xml")!))
        #expect(UpdateChecker.channel(for: squirrel, bundleID: "com.x.electron") == .automatic("Updates itself when it's open"))
        #expect(UpdateChecker.channel(for: plain, bundleID: "com.x.plain") == .unknown)
        #expect(UpdateChecker.channel(for: plain, bundleID: "com.apple.Safari") == .automatic("Updated with macOS in Software Update"))
        #expect(UpdateChecker.channel(for: plain, bundleID: "com.apple.Safari.WebApp.64E9D854") == .automatic("Web app saved from a browser. Always current"))
    }

    @Test func liveCheck() async {
        let statuses = await UpdateChecker.check(AppInventory.list())
        for s in statuses {
            let state: String = switch s.state {
            case .available(let o): "UPDATE \(s.app.version ?? "?") -> \(o.latest) [\(o.source.rawValue)]\(o.requiresMacOS.map { " needs macOS \($0)" } ?? "")"
            case .upToDate(let src): "up to date [\(src.rawValue)]"
            case .automatic(let why): "auto: \(why)"
            case .unknown: "unknown"
            case .failed(let why): "failed: \(why)"
            }
            print("updater: \(s.app.name) — \(state)")
        }
        #expect(!statuses.isEmpty)
    }
}
