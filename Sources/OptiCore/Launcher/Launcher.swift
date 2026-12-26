import Foundation
import AppKit
import CryptoKit
import Security
import ApplicationServices

// MARK: - Apps

public struct LaunchApp: Hashable, Sendable {
    public let name: String
    public let url: URL
}

public enum AppSearch {
    public static func all() -> [LaunchApp] {
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    "/System/Library/CoreServices/Applications", NSHomeDirectory() + "/Applications"]
        var seen = Set<String>()
        var out: [LaunchApp] = []
        for d in dirs {
            for u in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? []
            where u.pathExtension == "app" {
                let name = u.deletingPathExtension().lastPathComponent
                if seen.insert(name.lowercased()).inserted { out.append(LaunchApp(name: name, url: u)) }
            }
        }
        return out
    }

    /// Scores how well a query matches an app name: prefix, word start, initials, letters in order, one typo.
    public static func score(_ query: String, _ name: String) -> Int? {
        let q = query.lowercased().filter { !$0.isWhitespace }, n = name.lowercased()
        guard !q.isEmpty else { return nil }
        if n == q { return 1000 }
        if n.hasPrefix(q) { return 900 - n.count }
        let words = n.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." }).map(String.init)
        if words.contains(where: { $0.hasPrefix(q) }) { return 800 - n.count }
        let initials = String(words.compactMap(\.first))
        if initials.hasPrefix(q) && q.count >= 2 { return 750 }
        // CamelCase initials ("vsc" → Visual Studio Code is covered above; "fb" → FaceTime? no) — skip.
        if isSubsequence(q, of: n.filter { !$0.isWhitespace }) && q.count >= 3 { return 500 - n.count }
        if q.count >= 4, words.contains(where: { editDistance(q, String($0.prefix(q.count + 1))) <= 1 || editDistance(q, String($0.prefix(q.count))) <= 1 }) {
            return 300 - n.count
        }
        return nil
    }

    static func isSubsequence(_ q: String, of n: String) -> Bool {
        var it = n.makeIterator()
        return q.allSatisfy { c in while let x = it.next() { if x == c { return true } }; return false }
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in stride(from: 1, through: b.count, by: 1) {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return a.isEmpty ? b.count : prev[b.count]
    }

    /// Best matches; an app you picked before for this query comes first.
    public static func search(_ query: String, in apps: [LaunchApp], learned: [String: String] = [:]) -> [LaunchApp] {
        let key = query.lowercased()
        return apps.compactMap { a -> (LaunchApp, Int)? in
            guard var s = score(query, a.name) else { return nil }
            if learned[key] == a.url.path { s += 2000 }
            return (a, s)
        }
        .sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
    }
}

// MARK: - Calculator

public enum Calculator {
    /// "17 × 72.6 + 20%", "20% of 150", "(3+4)*2". nil when it isn't a sum.
    public static func evaluate(_ input: String) -> Double? {
        var s = input.lowercased().replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        s = s.replacingOccurrences(of: #"(?<=\d)x(?=[\d(])"#, with: "*", options: .regularExpression)
        // "20%of150" → (20/100)*150
        s = s.replacingOccurrences(of: #"(\d+(?:\.\d+)?)%of"#, with: "($1/100)*", options: .regularExpression)
        guard s.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789")) != nil,
              s.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/%()")) != nil,
              s.allSatisfy({ "0123456789.+-*/%()".contains($0) }) else { return nil }
        var p = Parser(Array(s))
        guard let v = p.expression(), p.i == p.c.count, v.isFinite else { return nil }
        return v
    }

    /// Tiny recursive-descent parser: + - * / ( ) and "+ 20%" meaning "plus 20 percent of the left side".
    struct Parser {
        let c: [Character]
        var i = 0
        init(_ c: [Character]) { self.c = c }

        mutating func expression() -> Double? {
            guard var left = term() else { return nil }
            while i < c.count, c[i] == "+" || c[i] == "-" {
                let op = c[i]; i += 1
                guard let right = term() else { return nil }
                let r = percentFollows ? left * right / 100 : right
                if percentFollows { i += 1 }
                left = op == "+" ? left + r : left - r
            }
            return left
        }

        var percentFollows: Bool { i < c.count && c[i] == "%" }

        mutating func term() -> Double? {
            guard var left = factor() else { return nil }
            while i < c.count, c[i] == "*" || c[i] == "/" {
                let op = c[i]; i += 1
                guard var right = factor() else { return nil }
                if percentFollows { right /= 100; i += 1 }
                if op == "/" && right == 0 { return nil }
                left = op == "*" ? left * right : left / right
            }
            return left
        }

        mutating func factor() -> Double? {
            guard i < c.count else { return nil }
            if c[i] == "-" { i += 1; return factor().map { -$0 } }
            if c[i] == "(" {
                i += 1
                guard let v = expression(), i < c.count, c[i] == ")" else { return nil }
                i += 1
                return v
            }
            var j = i
            while j < c.count, c[j].isNumber || c[j] == "." { j += 1 }
            guard j > i, let v = Double(String(c[i..<j])) else { return nil }
            i = j
            return v
        }
    }

    public static func format(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(v) < 1 ? 8 : 6
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    // MARK: Units

    static let units: [String: Dimension] = [
        "mm": UnitLength.millimeters, "cm": UnitLength.centimeters, "m": UnitLength.meters, "meter": UnitLength.meters, "meters": UnitLength.meters,
        "km": UnitLength.kilometers, "in": UnitLength.inches, "inch": UnitLength.inches, "inches": UnitLength.inches,
        "ft": UnitLength.feet, "foot": UnitLength.feet, "feet": UnitLength.feet, "yd": UnitLength.yards, "yard": UnitLength.yards, "yards": UnitLength.yards,
        "mi": UnitLength.miles, "mile": UnitLength.miles, "miles": UnitLength.miles,
        "g": UnitMass.grams, "gram": UnitMass.grams, "grams": UnitMass.grams, "kg": UnitMass.kilograms, "kilo": UnitMass.kilograms, "kilos": UnitMass.kilograms,
        "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "pound": UnitMass.pounds, "pounds": UnitMass.pounds, "oz": UnitMass.ounces, "ounce": UnitMass.ounces, "ounces": UnitMass.ounces,
        "stone": UnitMass.stones,
        "c": UnitTemperature.celsius, "celsius": UnitTemperature.celsius, "°c": UnitTemperature.celsius,
        "f": UnitTemperature.fahrenheit, "fahrenheit": UnitTemperature.fahrenheit, "°f": UnitTemperature.fahrenheit,
        "k": UnitTemperature.kelvin, "kelvin": UnitTemperature.kelvin,
        "ml": UnitVolume.milliliters, "l": UnitVolume.liters, "liter": UnitVolume.liters, "liters": UnitVolume.liters, "litre": UnitVolume.liters, "litres": UnitVolume.liters,
        "cup": UnitVolume.cups, "cups": UnitVolume.cups, "gal": UnitVolume.gallons, "gallon": UnitVolume.gallons, "gallons": UnitVolume.gallons,
        "tbsp": UnitVolume.tablespoons, "tsp": UnitVolume.teaspoons, "floz": UnitVolume.fluidOunces,
        "kmh": UnitSpeed.kilometersPerHour, "km/h": UnitSpeed.kilometersPerHour, "mph": UnitSpeed.milesPerHour,
        "b": UnitInformationStorage.bytes, "bytes": UnitInformationStorage.bytes, "kb": UnitInformationStorage.kilobytes,
        "mb": UnitInformationStorage.megabytes, "gb": UnitInformationStorage.gigabytes, "tb": UnitInformationStorage.terabytes,
        "s": UnitDuration.seconds, "sec": UnitDuration.seconds, "seconds": UnitDuration.seconds, "min": UnitDuration.minutes, "mins": UnitDuration.minutes,
        "minute": UnitDuration.minutes, "minutes": UnitDuration.minutes, "h": UnitDuration.hours, "hr": UnitDuration.hours, "hour": UnitDuration.hours, "hours": UnitDuration.hours,
        "sqm": UnitArea.squareMeters, "sqft": UnitArea.squareFeet, "acre": UnitArea.acres, "acres": UnitArea.acres, "hectare": UnitArea.hectares, "hectares": UnitArea.hectares,
        "kcal": UnitEnergy.kilocalories, "kj": UnitEnergy.kilojoules,
    ]

    /// "5 km in miles", "100 f to c", "2 gb in mb".
    public static func convert(_ input: String) -> (value: Double, unit: String)? {
        let t = input.lowercased().trimmingCharacters(in: .whitespaces)
        guard let re = try? NSRegularExpression(pattern: #"^(-?\d+(?:[.,]\d+)?)\s*([a-z°/]+)\s+(?:in|to|as|into)\s+([a-z°/]+)$"#),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let vr = Range(m.range(at: 1), in: t), let fr = Range(m.range(at: 2), in: t), let tr = Range(m.range(at: 3), in: t),
              let value = Double(t[vr].replacingOccurrences(of: ",", with: ".")),
              let from = units[String(t[fr])], let to = units[String(t[tr])],
              type(of: from) == type(of: to) else { return nil }
        let result = Measurement(value: value, unit: from).converted(to: to)
        return (result.value, String(t[tr]))
    }
}

// MARK: - System Settings panes

public enum SettingsPanes {
    public static let panes: [(names: [String], title: String, url: String)] = [
        (["bluetooth"], "Bluetooth", "x-apple.systempreferences:com.apple.BluetoothSettings"),
        (["wi-fi", "wifi", "wireless"], "Wi-Fi", "x-apple.systempreferences:com.apple.wifi-settings-extension"),
        (["network", "firewall"], "Network", "x-apple.systempreferences:com.apple.Network-Settings.extension"),
        (["battery", "energy"], "Battery", "x-apple.systempreferences:com.apple.Battery-Settings.extension"),
        (["login items", "startup", "open at login"], "Login Items", "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"),
        (["display", "displays", "monitor", "resolution"], "Displays", "x-apple.systempreferences:com.apple.Displays-Settings.extension"),
        (["sound", "volume", "audio", "output", "speaker"], "Sound", "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
        (["notifications"], "Notifications", "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
        (["privacy", "security", "permissions"], "Privacy & Security", "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"),
        (["keyboard", "shortcuts"], "Keyboard", "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"),
        (["trackpad"], "Trackpad", "x-apple.systempreferences:com.apple.Trackpad-Settings.extension"),
        (["mouse"], "Mouse", "x-apple.systempreferences:com.apple.Mouse-Settings.extension"),
        (["software update", "update"], "Software Update", "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"),
        (["storage", "disk"], "Storage", "x-apple.systempreferences:com.apple.settings.Storage"),
        (["time machine", "backup"], "Time Machine", "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"),
        (["wallpaper", "background"], "Wallpaper", "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"),
        (["appearance", "dark mode", "light mode"], "Appearance", "x-apple.systempreferences:com.apple.Appearance-Settings.extension"),
        (["dock", "desktop", "stage manager", "hot corners"], "Desktop & Dock", "x-apple.systempreferences:com.apple.Desktop-Settings.extension"),
        (["focus", "do not disturb"], "Focus", "x-apple.systempreferences:com.apple.Focus-Settings.extension"),
        (["users", "groups", "accounts"], "Users & Groups", "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension"),
        (["general", "about"], "General", "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"),
        (["accessibility"], "Accessibility", "x-apple.systempreferences:com.apple.Accessibility-Settings.extension"),
        (["screen time"], "Screen Time", "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension"),
        (["passwords"], "Passwords", "x-apple.systempreferences:com.apple.Passwords-Settings.extension"),
        (["language", "region"], "Language & Region", "x-apple.systempreferences:com.apple.Localization-Settings.extension"),
    ]

    public static func search(_ q: String) -> [(title: String, url: String)] {
        let t = q.lowercased().trimmingCharacters(in: .whitespaces)
        guard t.count >= 3 else { return [] }
        return panes.filter { p in p.names.contains { $0.hasPrefix(t) || t.contains($0) } || p.title.lowercased().hasPrefix(t) }
            .map { ($0.title, $0.url) }
    }
}

// MARK: - Clipboard history (encrypted)

public struct ClipEntry: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public let text: String
    public let kind: String          // "text", "link", "file", "color"
    public let app: String?
    public let date: Date
    public var pinned = false
}

/// Clipboard history sealed with AES-GCM; the key lives in your login keychain.
public enum ClipboardStore {
    static let service = "Opti Clipboard History"
    nonisolated(unsafe) public static var fileOverride: URL?
    static var file: URL {
        fileOverride ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/clipboard.sealed")
    }

    /// Apps whose copies are never kept.
    public static let ignoredApps: Set<String> = ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                                                  "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
                                                  "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc"]

    static func key() throws -> SymmetricKey {
        var item: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "key", kSecReturnData as String: true]
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: "key", kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw ToolError.failed("Couldn't store the clipboard key in your keychain (\(status)).") }
        return key
    }

    public static func load() -> [ClipEntry] {
        guard let sealed = try? Data(contentsOf: file), let box = try? AES.GCM.SealedBox(combined: sealed),
              let k = try? key(), let plain = try? AES.GCM.open(box, using: k) else { return [] }
        return (try? JSONDecoder().decode([ClipEntry].self, from: plain)) ?? []
    }

    public static func save(_ entries: [ClipEntry]) throws {
        let data = try JSONEncoder().encode(entries)
        let box = try AES.GCM.seal(data, using: try key())
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.combined!.write(to: file, options: [.atomic, .completeFileProtection])
    }

    /// Drops unpinned entries older than `days`, newest first, at most 500.
    public static func prune(_ entries: [ClipEntry], days: Int, now: Date = Date()) -> [ClipEntry] {
        Array(entries.filter { $0.pinned || now.timeIntervalSince($0.date) < Double(days) * 86_400 }
            .sorted { ($0.pinned ? 1 : 0, $0.date) > ($1.pinned ? 1 : 0, $1.date) }.prefix(500))
    }

    public static func wipe() {
        try? FileManager.default.removeItem(at: file)
    }

    /// What a pasteboard holds right now, unless it's marked secret or comes from an ignored app.
    public static func capture(_ pb: NSPasteboard, app: NSRunningApplication?) -> ClipEntry? {
        if let id = app?.bundleIdentifier, ignoredApps.contains(id) { return nil }
        let types = pb.types?.map(\.rawValue) ?? []
        if types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType")
            || types.contains("org.nspasteboard.AutoGeneratedType") { return nil }
        let name = app?.localizedName
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], let f = files.first {
            return ClipEntry(text: f.path, kind: "file", app: name, date: Date())
        }
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.count < 20_000 {
            let isLink = URL(string: s)?.scheme?.hasPrefix("http") == true && !s.contains(" ")
            let isColor = s.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil
            return ClipEntry(text: s, kind: isLink ? "link" : isColor ? "color" : "text", app: name, date: Date())
        }
        return nil
    }
}

// MARK: - Snippets

public struct Snippet: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var keyword: String
    public var text: String
    public init(name: String, keyword: String, text: String) { self.name = name; self.keyword = keyword; self.text = text }

    /// Fills {date}, {time}, {weekday} and {clipboard}; returns the text and where {cursor} was (characters from the end).
    public func expanded(clipboard: String? = NSPasteboard.general.string(forType: .string), now: Date = Date()) -> (String, Int?) {
        var s = text
        s = s.replacingOccurrences(of: "{date}", with: now.formatted(date: .abbreviated, time: .omitted))
        s = s.replacingOccurrences(of: "{time}", with: now.formatted(date: .omitted, time: .shortened))
        let wd = DateFormatter(); wd.dateFormat = "EEEE"
        s = s.replacingOccurrences(of: "{weekday}", with: wd.string(from: now))
        s = s.replacingOccurrences(of: "{clipboard}", with: clipboard ?? "")
        if let r = s.range(of: "{cursor}") {
            let fromEnd = s.distance(from: r.upperBound, to: s.endIndex)
            s.removeSubrange(r)
            return (s, fromEnd)
        }
        return (s, nil)
    }
}

public enum SnippetStore {
    static var file: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/snippets.json") }
    public static func load() -> [Snippet] { (try? JSONDecoder().decode([Snippet].self, from: Data(contentsOf: file))) ?? [] }
    public static func save(_ s: [Snippet]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: file)
    }
}

// MARK: - Windows

public enum WindowSnap: String, CaseIterable, Sendable {
    case leftHalf = "Left Half", rightHalf = "Right Half", topHalf = "Top Half", bottomHalf = "Bottom Half"
    case leftThird = "Left Third", centerThird = "Center Third", rightThird = "Right Third"
    case leftTwoThirds = "Left Two Thirds", rightTwoThirds = "Right Two Thirds"
    case maximize = "Fill Screen", center = "Center"

    public var keywords: [String] {
        switch self {
        case .leftHalf: ["left half", "left", "half left"]
        case .rightHalf: ["right half", "right", "half right"]
        case .topHalf: ["top half", "top"]
        case .bottomHalf: ["bottom half", "bottom"]
        case .leftThird: ["left third", "third left"]
        case .centerThird: ["center third", "middle third", "third"]
        case .rightThird: ["right third", "third right"]
        case .leftTwoThirds: ["left two thirds", "two thirds left"]
        case .rightTwoThirds: ["right two thirds", "two thirds right"]
        case .maximize: ["fill", "maximize", "maximise", "full", "fullscreen", "fill screen"]
        case .center: ["center", "centre", "middle"]
        }
    }

    public static func search(_ q: String) -> [WindowSnap] {
        let t = q.lowercased().trimmingCharacters(in: .whitespaces)
        guard t.count >= 3 else { return [] }
        return allCases.filter { s in s.keywords.contains { $0.hasPrefix(t) || t == $0 } || s.rawValue.lowercased().hasPrefix(t) }
    }

    /// The frame in a visible screen area (AppKit coordinates, origin bottom-left).
    public func frame(in v: CGRect, current: CGSize) -> CGRect {
        let w = v.width, h = v.height
        switch self {
        case .leftHalf: return CGRect(x: v.minX, y: v.minY, width: w / 2, height: h)
        case .rightHalf: return CGRect(x: v.minX + w / 2, y: v.minY, width: w / 2, height: h)
        case .topHalf: return CGRect(x: v.minX, y: v.minY + h / 2, width: w, height: h / 2)
        case .bottomHalf: return CGRect(x: v.minX, y: v.minY, width: w, height: h / 2)
        case .leftThird: return CGRect(x: v.minX, y: v.minY, width: w / 3, height: h)
        case .centerThird: return CGRect(x: v.minX + w / 3, y: v.minY, width: w / 3, height: h)
        case .rightThird: return CGRect(x: v.minX + 2 * w / 3, y: v.minY, width: w / 3, height: h)
        case .leftTwoThirds: return CGRect(x: v.minX, y: v.minY, width: 2 * w / 3, height: h)
        case .rightTwoThirds: return CGRect(x: v.minX + w / 3, y: v.minY, width: 2 * w / 3, height: h)
        case .maximize: return v
        case .center:
            let cw = min(current.width, w), ch = min(current.height, h)
            return CGRect(x: v.midX - cw / 2, y: v.midY - ch / 2, width: cw, height: ch)
        }
    }

    public static var trusted: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show the Accessibility permission prompt.
    public static func requestTrust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// Moves the front window of `app`. Needs Accessibility permission.
    @discardableResult
    public func apply(to app: NSRunningApplication) -> Bool {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &winRef) == .success, let win = winRef else { return false }
        let window = win as! AXUIElement
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef)
        AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef)
        var pos = CGPoint.zero, size = CGSize.zero
        if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pos) }
        if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &size) }
        // The screen the window is on. AX uses top-left origin; AppKit uses bottom-left.
        guard let primary = NSScreen.screens.first else { return false }
        let topLeftToAppKit = { (r: CGRect) in CGRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height) }
        let winAppKit = topLeftToAppKit(CGRect(origin: pos, size: size))
        let screen = NSScreen.screens.first { $0.frame.intersects(winAppKit) } ?? primary
        var target = frame(in: screen.visibleFrame, current: size)
        target = topLeftToAppKit(target)   // the same flip turns it back into AX coordinates
        var newPos = target.origin, newSize = target.size
        guard let posValue = AXValueCreate(.cgPoint, &newPos), let sizeValue = AXValueCreate(.cgSize, &newSize) else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        return true
    }
}
