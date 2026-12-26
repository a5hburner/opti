import Foundation
import Security

/// Who signed an app, and whether Apple checked it.
public enum TrustStatus: Hashable, Sendable {
    case apple                 // made by Apple
    case webApp                // a website saved as an app from Safari
    case appStore              // reviewed for the App Store
    case notarized             // Developer ID, scanned by Apple
    case developerID           // Developer ID, but no notarization ticket
    case otherCertificate      // signed with a certificate Apple doesn't vouch for
    case adHoc                 // signed with no identity
    case unsigned
    case broken                // signature doesn't match the app any more

    /// Green: Apple checked it. Orange: worth a look.
    public var checkedByApple: Bool { [.apple, .webApp, .appStore, .notarized].contains(self) }

    public var label: String {
        switch self {
        case .apple: "Made by Apple"
        case .webApp: "Web app from Safari"
        case .appStore: "From the App Store"
        case .notarized: "Checked by Apple"
        case .developerID: "Signed, not checked by Apple"
        case .otherCertificate: "Not checked by Apple"
        case .adHoc: "No developer identity"
        case .unsigned: "Not signed"
        case .broken: "Signature doesn't match"
        }
    }

    public var explanation: String {
        switch self {
        case .apple: "Part of macOS or made by Apple."
        case .webApp: "A website you added to the Dock from Safari. It runs like the website does."
        case .appStore: "Apple reviewed it for the App Store."
        case .notarized: "Its developer is registered with Apple, and Apple scanned it for malware."
        case .developerID: "Its developer is registered with Apple, but Apple has no record of scanning this copy. Often fine for older apps."
        case .otherCertificate: "Signed with a certificate Apple doesn't vouch for."
        case .adHoc: "Signed without saying who made it, as home-made apps are (like Opti itself). Keep it if you know where it came from."
        case .unsigned: "Nothing says who made it. Keep it only if you know where it came from."
        case .broken: "The app was changed after it was signed. It may be damaged, or tampered with. Reinstall it from its maker."
        }
    }
}

public struct AppTrust: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let maker: String?
    public let status: TrustStatus
    public let source: String?
}

public struct StartupTrust: Identifiable, Hashable, Sendable {
    public var id: URL { agent.url }
    public let agent: LaunchAgent
    public let friendlyName: String
    public let appGone: Bool
    public let status: TrustStatus?
    public let maker: String?
}

public struct BrowserExtension: Identifiable, Hashable, Sendable {
    public var id: String { browser + ":" + identifier }
    public let browser: String
    public let identifier: String
    public let name: String
    public let version: String
    public let fromStore: Bool
    public let folder: URL?
}

public enum TrustCheck {
    // MARK: Signatures

    static func satisfies(_ code: SecStaticCode, _ requirement: String) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), req) == errSecSuccess
    }

    /// The signature's status and the maker's name ("Google LLC").
    public static func signature(_ url: URL) -> (TrustStatus, String?) {
        var sc: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &sc) == errSecSuccess, let code = sc else { return (.unsigned, nil) }
        let validity = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil)
        if validity == errSecCSUnsigned { return (.unsigned, nil) }
        var infoRef: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef)
        let info = infoRef as? [String: Any] ?? [:]
        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let leaf = certs.first.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? ""
        if validity != errSecSuccess { return (.broken, makerName(leaf)) }
        if certs.isEmpty { return (.adHoc, nil) }
        if satisfies(code, "anchor apple") { return (.apple, "Apple") }
        if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]")
            || leaf.contains("Apple iPhone OS Application Signing") || leaf.contains("Apple Mac OS Application Signing") {
            return (.appStore, nil)
        }
        let devID = satisfies(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]")
        if devID { return (satisfies(code, "notarized") ? .notarized : .developerID, makerName(leaf)) }
        return (.otherCertificate, makerName(leaf))
    }

    /// "Developer ID Application: Google LLC (EQHXZ8M8AV)" → "Google LLC".
    public static func makerName(_ leaf: String) -> String? {
        guard let colon = leaf.firstIndex(of: ":") else { return leaf.isEmpty ? nil : leaf }
        var name = String(leaf[leaf.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        name = name.replacingOccurrences(of: #"\s*\([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
        return name.isEmpty ? nil : name
    }

    /// Where the app came from, as far as this Mac recorded it.
    public static func source(_ url: URL) -> String? {
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt").path)
            || FileManager.default.fileExists(atPath: url.appendingPathComponent("Wrapper").path) {
            return "App Store"
        }
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let froms = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String],
           let host = froms.compactMap({ URL(string: $0)?.host }).first {
            return host.replacingOccurrences(of: "www.", with: "")
        }
        if let q = quarantineAgent(url) { return q }
        return nil
    }

    static func quarantineAgent(_ url: URL) -> String? {
        let size = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        getxattr(url.path, "com.apple.quarantine", &buf, size, 0, 0)
        let fields = String(decoding: buf, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        guard fields.count >= 3 else { return nil }
        let agent = String(fields[2])
        switch agent {
        case "sharingd": return "AirDrop"
        case "": return nil
        default: return "Downloaded with \(agent)"
        }
    }

    // MARK: Apps

    public static func apps(_ installed: [InstalledApp] = AppInventory.list()) -> [AppTrust] {
        var out = [AppTrust?](repeating: nil, count: installed.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: installed.count) { i in
            let app = installed[i]
            var (status, signer) = signature(app.url)
            if app.bundleID?.hasPrefix("com.apple.Safari.WebApp") == true { status = .webApp; signer = "Safari" }
            let maker = signer ?? copyrightHolder(app.url)
            let t = AppTrust(url: app.url, name: app.name, maker: maker, status: status, source: source(app.url))
            lock.lock(); out[i] = t; lock.unlock()
        }
        return out.compactMap { $0 }.sorted {
            if $0.status.checkedByApple != $1.status.checkedByApple { return !$0.status.checkedByApple }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// For App Store apps the signature is Apple's, so the maker comes from the app's copyright line.
    static func copyrightHolder(_ url: URL) -> String? {
        guard let c = Bundle(url: url)?.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String else { return nil }
        let cleaned = c.replacingOccurrences(of: #"(?i)(copyright|©|\(c\)|all rights reserved\.?|\d{4}(\s*[-–]\s*\d{4})?|,)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .")).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return cleaned.isEmpty || cleaned.count > 60 ? nil : cleaned
    }

    // MARK: Startup items

    public static func startup() -> [StartupTrust] {
        LoginItems.list().filter { !$0.isApple }.map { a in
            let program = a.program.map { URL(fileURLWithPath: $0) }
            let gone = program.map { $0.path.hasPrefix("/") && !FileManager.default.fileExists(atPath: $0.path) } ?? false
            var status: TrustStatus?
            var maker: String?
            if let program, !gone {
                // Sign checks are on the enclosing app when the helper lives inside one.
                let target = enclosingApp(program) ?? program
                (status, maker) = signature(target)
            }
            return StartupTrust(agent: a, friendlyName: friendlyName(a), appGone: gone, status: status, maker: maker)
        }
        .sorted { ($0.appGone ? 0 : 1, $0.friendlyName) < ($1.appGone ? 0 : 1, $1.friendlyName) }
    }

    static func enclosingApp(_ url: URL) -> URL? {
        guard let r = url.path.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(url.path[..<r.lowerBound]) + ".app")
    }

    /// "com.microsoft.update.agent" → "Microsoft Update Agent"; "us.zoom.ZoomDaemon" → "Zoom Daemon".
    public static func friendlyName(_ a: LaunchAgent) -> String {
        if let p = a.program, let app = enclosingApp(URL(fileURLWithPath: p)) {
            let appName = app.deletingPathExtension().lastPathComponent
            let helper = URL(fileURLWithPath: p).lastPathComponent
            return helper == appName ? appName : "\(appName): \(helper)"
        }
        var parts = a.label.split(separator: ".").map(String.init)
        if parts.count > 2 { parts.removeFirst() }    // drop "com" / "us" / "org"
        let words = parts.joined(separator: " ")
            .replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "-", with: " ")
        var result: [String] = []
        for w in words.split(separator: " ").map({ $0.prefix(1).uppercased() + $0.dropFirst() }) where result.last != w {
            result.append(w)
        }
        return result.joined(separator: " ")
    }

    // MARK: Browser extensions

    public static func extensions(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [BrowserExtension] {
        let chromium: [(String, String)] = [("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser")]
        var out: [BrowserExtension] = []
        let fm = FileManager.default
        for (browser, path) in chromium {
            let base = home.appendingPathComponent("Library/Application Support").appendingPathComponent(path)
            guard let profiles = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { continue }
            for profile in profiles where profile.lastPathComponent == "Default" || profile.lastPathComponent.hasPrefix("Profile ") {
                let extDir = profile.appendingPathComponent("Extensions")
                for ext in (try? fm.contentsOfDirectory(at: extDir, includingPropertiesForKeys: nil)) ?? [] where ext.lastPathComponent.count == 32 {
                    guard let version = (try? fm.contentsOfDirectory(at: ext, includingPropertiesForKeys: nil))?.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first,
                          let data = try? Data(contentsOf: version.appendingPathComponent("manifest.json")),
                          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let name = localizedName(manifest["name"] as? String ?? ext.lastPathComponent, in: version, defaultLocale: manifest["default_locale"] as? String)
                    // Chrome's own built-in components aren't listed in the profile; anything with Google's update URL came from the store.
                    let update = manifest["update_url"] as? String ?? ""
                    let fromStore = update.contains("clients2.google.com") || update.contains("edge.microsoft.com")
                    if out.contains(where: { $0.browser == browser && $0.identifier == ext.lastPathComponent }) { continue }
                    out.append(BrowserExtension(browser: browser, identifier: ext.lastPathComponent, name: name,
                                                version: manifest["version"] as? String ?? "", fromStore: fromStore, folder: ext))
                }
            }
        }
        // Safari extensions are app extensions registered with macOS.
        let r = Shell.run("/usr/bin/pluginkit", ["-mAvvv", "-p", "com.apple.Safari.web-extension"])
        var current: (id: String, name: String?, path: String?)?
        func flush() {
            if let c = current {
                out.append(BrowserExtension(browser: "Safari", identifier: c.id, name: c.name ?? c.id, version: "",
                                            fromStore: true, folder: c.path.map { URL(fileURLWithPath: $0) }))
            }
        }
        for line in r.output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let m = t.range(of: #"^[+\-!=? ]*\s*([A-Za-z0-9._-]+)\(.*\)$"#, options: .regularExpression), t.contains("(") && !t.contains(" = ") {
                flush()
                let id = String(t[m]).replacingOccurrences(of: #"^[+\-!=? ]*\s*"#, with: "", options: .regularExpression)
                current = (id: String(id.prefix { $0 != "(" }), name: nil, path: nil)
            } else if t.hasPrefix("Display Name = ") {
                current?.name = String(t.dropFirst("Display Name = ".count))
            } else if t.hasPrefix("Path = ") {
                current?.path = String(t.dropFirst("Path = ".count))
            }
        }
        flush()
        return out.sorted { ($0.fromStore ? 1 : 0, $0.browser, $0.name) < ($1.fromStore ? 1 : 0, $1.browser, $1.name) }
    }

    /// Chrome extension names like "__MSG_appName__" are looked up in the extension's _locales.
    static func localizedName(_ raw: String, in dir: URL, defaultLocale: String?) -> String {
        guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw }
        let key = String(raw.dropFirst(6).dropLast(2))
        for locale in [defaultLocale ?? "en", "en", "en_US"] {
            let file = dir.appendingPathComponent("_locales/\(locale)/messages.json")
            if let data = try? Data(contentsOf: file),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let entry = json.first { $0.key.lowercased() == key.lowercased() }?.value as? [String: Any]
                if let msg = entry?["message"] as? String { return msg }
            }
        }
        return key
    }
}
