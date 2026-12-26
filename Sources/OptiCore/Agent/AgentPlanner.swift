import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct AgentPlan: Sendable {
    public enum Source: String, Sendable { case rules, model }
    public let actions: [AgentAction]
    public let source: Source
}

public enum AgentPlannerError: LocalizedError {
    case notUnderstood(String)
    public var errorDescription: String? {
        switch self { case .notUnderstood(let why): why }
    }
}

/// Facts code can read straight from the words, used to check and correct the model's choices.
public struct RequestFacts: Sendable, Equatable {
    public var place: FileFilter.Place?
    public var kind: FileFilter.Kind?
    public var olderThanDays: Int?
    public var newerThanDays: Int?
    public var minSizeMB: Double?
    public var folderName: String?
    public var email: String?
    public var minutes: Int??   // .some(nil) means "until I turn it off"

    public init(_ text: String) {
        let t = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }

        let places: [(FileFilter.Place, [String])] = [(.desktop, ["desktop"]), (.downloads, ["download"]), (.documents, ["documents folder", "my documents", "in documents", "from documents"])]
        let found = places.filter { p in p.1.contains { t.contains($0) } }
        if found.count == 1 { place = found[0].0 }

        let kinds: [(FileFilter.Kind, [String])] = [
            (.screenshot, ["screenshot", "screen shot"]), (.pdf, ["pdf"]), (.image, ["photo", "image", "picture", "jpg", "jpeg", "png", "heic"]),
            (.video, ["video", "movie", ".mov", "mp4"]), (.audio, ["audio", "song", "music", "mp3"]),
            (.installer, ["installer", "dmg", ".pkg"]), (.document, ["document", "word file", "spreadsheet", "doc"]),
        ]
        let k = kinds.filter { kd in kd.1.contains { t.contains($0) } }.map(\.0)
        // "PDF documents" means PDFs; screenshots are images too.
        if k.contains(.screenshot) { kind = .screenshot }
        else if k.contains(.pdf) { kind = .pdf }
        else if k.count == 1 { kind = k[0] }

        func number(_ pattern: String) -> Double? {
            guard let r = t.range(of: pattern, options: .regularExpression) else { return nil }
            return Double(String(t[r]).filter { $0.isNumber || $0 == "." })
        }
        func days(unit: String) -> Double {
            unit.hasPrefix("week") ? 7 : unit.hasPrefix("month") ? 30 : unit.hasPrefix("year") ? 365 : 1
        }
        if let r = t.range(of: #"older than (\d+|a|an|one) (day|week|month|year)s?"#, options: .regularExpression) {
            let s = String(t[r]).split(separator: " ")
            let n = Double(s[2]) ?? 1
            olderThanDays = Int(n * days(unit: String(s[3])))
        } else if let r = t.range(of: #"(\d+|a|an|one) (day|week|month|year)s? old"#, options: .regularExpression) {
            let s = String(t[r]).split(separator: " ")
            olderThanDays = Int((Double(s[0]) ?? 1) * days(unit: String(s[1])))
        }
        if has("today") { newerThanDays = 1 }
        else if has("yesterday") { newerThanDays = 2 }
        else if has("this week", "last week", "past week") { newerThanDays = 7 }
        else if has("this month", "last month", "past month") { newerThanDays = 31 }
        if let mb = number(#"(over|bigger than|larger than|more than|above) \d+(\.\d+)? ?mb"#) { minSizeMB = mb }
        if let gb = number(#"(over|bigger than|larger than|more than|above) \d+(\.\d+)? ?gb"#) { minSizeMB = gb * 1000 }

        // "a folder called Taxes", "a new folder named Old screenshots", "into Receipts folder"
        let original = text
        if let r = original.range(of: #"(?i)folder (called|named) [\"“']?([^\"”',.]+)"#, options: .regularExpression) {
            let s = String(original[r])
            if let m = s.range(of: #"(?i)(called|named) [\"“']?"#, options: .regularExpression) {
                folderName = String(s[m.upperBound...]).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"(?i) (and|then) .*$"#, with: "", options: .regularExpression)
            }
        }
        if let r = original.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) {
            email = String(original[r])
        }
        if has("awake", "caffeinate", "don't let my mac sleep", "stop my mac from sleeping") {
            if has("until i", "indefinitely", "forever", "all night") { minutes = .some(nil) }
            else if has("half an hour") { minutes = 30 }
            else if let r = t.range(of: #"(\d+(\.\d+)?|an?|one) ?(hours?|hrs?|h|minutes?|mins?|m)\b"#, options: .regularExpression) {
                let s = String(t[r])
                let n = Double(s.filter { $0.isNumber || $0 == "." }) ?? 1
                minutes = s.contains("h") && !s.contains("min") ? Int(n * 60) : Int(n)
            } else { minutes = 60 }
        }
    }

    public func applied(to f: FileFilter) -> FileFilter {
        var f = f
        if let place { f.place = place }
        if let kind { f.kind = kind }
        if let olderThanDays { f.olderThanDays = olderThanDays }
        if let newerThanDays { f.newerThanDays = newerThanDays }
        if let minSizeMB { f.minSizeMB = minSizeMB }
        return f
    }
}

/// Reads common requests with plain code: settings, keep awake, tidying a folder, questions about the Mac, opening apps.
public enum AgentRules {
    static let splitter = #"\s*(?:,\s*(?:and\s+)?then\s+|\s+and\s+then\s+|\s+then\s+|,\s*and\s+|\s+and\s+|,\s*|;\s*)"#

    public static func clauses(_ text: String) -> [String] {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
            .replacingOccurrences(of: splitter, with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Every clause understood, or nil so the model takes the request.
    public static func parse(_ text: String) -> [AgentAction]? {
        var actions: [AgentAction] = []
        for clause in clauses(text) {
            guard let a = parseClause(clause) else { return nil }
            actions.append(a)
        }
        return actions.isEmpty ? nil : actions
    }

    /// "Remember my accountant is sam@example.com", "my accountant's email is …", "forget my accountant",
    /// "what do you remember", "undo that".
    public static func memoryClause(_ clause: String) -> AgentAction? {
        let c = clause.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        let t = c.lowercased()
        if t.range(of: #"^(please )?(undo|undo (that|it|this|the last( one| change)?)|put (it|them|those) back|revert (that|it))$"#, options: .regularExpression) != nil {
            return .undoLast
        }
        if t.range(of: #"^(what do you (remember|know)( about me)?|show (me )?(your )?memory|what have you remembered)$"#, options: .regularExpression) != nil {
            return .recall
        }
        if let r = c.range(of: #"(?i)^(please )?forget (about )?"#, options: .regularExpression) {
            let what = String(c[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            return what.isEmpty ? nil : .forget(what)
        }
        // "remember (that) X is Y" or "X's email is Y" / "my X is Y" when Y is an email address.
        let pattern = #"(?i)^(?:please )?(?:remember (?:that )?)?(.+?)(?:'s|’s)?(?: email(?: address)?)? (?:is|=) (.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)),
              let kr = Range(m.range(at: 1), in: c), let vr = Range(m.range(at: 2), in: c) else { return nil }
        let key = String(c[kr]), value = String(c[vr]).trimmingCharacters(in: .whitespaces)
        let explicit = t.hasPrefix("remember") || t.hasPrefix("please remember")
        guard explicit || (value.contains("@") && t.hasPrefix("my ")) else { return nil }
        return .remember(key, value: value)
    }

    /// File jobs read from the verbs in the request, in the order they're said. Used to check the model's plan.
    public static func verbPlan(_ request: String) -> [AgentAction] {
        let t = request.lowercased()
        let facts = RequestFacts(request)
        let filter = facts.applied(to: FileFilter())
        func first(_ patterns: [String]) -> Int? {
            patterns.compactMap { t.range(of: $0, options: .regularExpression)?.lowerBound }
                .map { t.distance(from: t.startIndex, to: $0) }.min()
        }
        var found: [(Int, AgentAction)] = []
        let tidyAt = first([#"\b(tidy|declutter|organi[sz]e)\b"#, #"\bclean up (my |the )?(desktop|downloads)"#])
        let findAt = first([#"\b(find|list|search for|look for|where are|which)\b"#, #"\bshow me\b"#])
        let moveAt = first([#"\b(move|put)\b"#])
        let trashAt = first([#"\b(delete|trash|bin|throw away)\b"#, #"\bremove\b"#, #"\bget rid of\b"#])
        let zipAt = first([#"\b(zip|compress)\b"#])
        let emailAt = first([#"\b(e-?mail|mail)\b"#, #"\bsend (it|them|this|that|these)\b"#])

        // "an expense report from my receipts" (folder: "my Receipts folder" → a folder named Receipts in Documents or Desktop)
        if let i = first([#"expense report"#, #"expenses report"#, #"report (of|from) (my )?receipts"#]) {
            var f = FileFilter(place: facts.place, kind: nil)
            if let r = t.range(of: #"(?:in|from) (?:my |the )?([a-z0-9 _-]+?) folder"#, options: .regularExpression) {
                let name = String(t[r]).replacingOccurrences(of: #"^(in|from) (my |the )?"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: " folder", with: "")
                if !["desktop", "downloads", "documents"].contains(name) { f.nameContains = "folder:" + name }
            }
            found.append((i, .expenseReport(f)))
            if let e = emailAt { _ = e }   // email handled below, after the report
        }
        if let i = tidyAt, moveAt == nil { found.append((i, .tidy(place: filter.place == FileFilter.Place.downloads ? FileFilter.Place.downloads : FileFilter.Place.desktop))) }
        if let i = moveAt { found.append((i, .move(filter, folderName: facts.folderName ?? "New Folder"))) }
        if let i = trashAt { found.append((i, .trash(filter))) }
        if let i = zipAt {
            if findAt == nil && (filter.kind != nil || facts.place != nil) { found.append((i - 1, .find(filter))) }
            found.append((i, .zip(nil, name: nil)))
        }
        if let i = findAt, zipAt == nil || i < zipAt! { found.append((i, .find(filter))) }
        if let i = emailAt {
            var to = facts.email
            if to == nil, let r = request.range(of: #"(?i)(?:e-?mail|mail|send)(?: (?:it|them|this|that|these))? to ([^,.;]+)"#, options: .regularExpression) {
                let phrase = String(request[r]).replacingOccurrences(of: #"(?i)^.*? to "#, with: "", options: .regularExpression)
                to = phrase.replacingOccurrences(of: #"(?i)^my "#, with: "your ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            found.append((i, .email(to: to, subject: nil, body: nil)))
        }
        var seen = Set<String>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert(kindName($0)).inserted }
    }

    static func kindName(_ a: AgentAction) -> String {
        switch a {
        case .tidy: "tidy"; case .find: "find"; case .move: "move"; case .trash: "trash"; case .zip: "zip"
        case .email: "email"; case .setting(let s, _): "setting-\(s.rawValue)"; case .keepAwake: "awake"
        case .info: "info"; case .openApp: "open"; case .say: "say"
        case .remember: "remember"; case .forget: "forget"; case .recall: "recall"; case .undoLast: "undo"
        case .expenseReport: "expense"
        }
    }

    static func parseClause(_ clause: String) -> AgentAction? {
        let t = clause.lowercased()
        if let m = memoryClause(clause) { return m }
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        let off = has("turn off", "switch off", "disable", " off", "stop ", "don't", "do not", "no longer")
        let isQuestion = t.hasPrefix("is ") || t.hasPrefix("how ") || t.hasPrefix("what") || t.hasPrefix("when") || t.hasSuffix("?")

        // Questions about the Mac.
        if isQuestion || has("tell me", "show me how much") {
            if has("dark mode") { return .info(.darkMode) }
            if has("disk", "storage", "space", "free") { return .info(.diskSpace) }
            if has("memory", "ram") { return .info(.memory) }
            if has("cpu", "processor") { return .info(.cpu) }
            if has("uptime", "restart", "rebooted", "been on") { return .info(.uptime) }
            if has("version", "macos") { return .info(.macosVersion) }
        }

        if has("awake", "caffeinate") {
            let f = RequestFacts(clause)
            if off { return nil }
            return .keepAwake(minutes: f.minutes ?? 60)
        }
        if has("dark mode") { return .setting(.darkMode, value: off ? "off" : "on") }
        if has("light mode") { return .setting(.darkMode, value: off ? "on" : "off") }
        if has("dock") {
            if has("hide", "auto-hide", "autohide", "auto hide") && !off { return .setting(.dockAutohide, value: "on") }
            if has("show", "stop hiding", "always") || off { return .setting(.dockAutohide, value: "off") }
        }
        if has("unmute") { return .setting(.mute, value: "off") }
        if has("mute") { return .setting(.mute, value: off ? "off" : "on") }
        if has("volume"), let r = t.range(of: #"\d+"#, options: .regularExpression) {
            return .setting(.volume, value: String(t[r]))
        }
        if has("hidden files") { return .setting(.showHiddenFiles, value: has("hide", "stop showing") || off ? "off" : "on") }
        if has("extension") { return .setting(.showExtensions, value: has("hide") || off ? "off" : "on") }
        if has("path bar") { return .setting(.showPathBar, value: has("hide") || off ? "off" : "on") }

        if t.range(of: #"^(please )?(tidy|clean up|clean|organi[sz]e|sort|declutter)( up| out)?( my| the)? (desktop|downloads|downloads folder)$"#,
                   options: .regularExpression) != nil {
            return .tidy(place: has("download") ? .downloads : .desktop)
        }
        if let r = t.range(of: #"^(open|launch|start) (the )?"#, options: .regularExpression), !has("folder", "file") {
            let name = String(clause[r.upperBound...]).replacingOccurrences(of: #"(?i)^the |\s+app$"#, with: "", options: .regularExpression)
            return name.isEmpty ? nil : .openApp(name)
        }
        return nil
    }
}

public enum AgentPlanner {
    public static var modelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    public static var modelStatus: String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Apple's on-device model is ready."
            case .unavailable(let reason): return "Apple's on-device model isn't available (\(reason)). Opti can still handle simple requests."
            }
        }
        #endif
        return "This Mac can't run Apple's on-device model. Opti can still handle simple requests."
    }

    /// What the conversation so far gives a follow-up to work with.
    public struct Context: Sendable {
        public var hasFiles: Bool
        public var history: [String]
        public init(hasFiles: Bool = false, history: [String] = []) { self.hasFiles = hasFiles; self.history = history }
    }

    /// "zip them", "move those into a folder called Old", "email it to Sam": refers back to the last request's files.
    public static func isFollowUp(_ request: String) -> Bool {
        let t = " " + request.lowercased() + " "
        let pronoun = [" them ", " those ", " these ", " it ", " that ", " the same ", " them.", " it."].contains { t.contains($0) }
        let f = RequestFacts(request)
        return pronoun && f.place == nil && f.kind == nil
    }

    public static func plan(_ request: String, context: Context = Context()) async throws -> AgentPlan {
        if let actions = AgentRules.parse(request) { return AgentPlan(actions: actions, source: .rules) }
        // Follow-ups about the previous files are read by code, so the model can't swap in other files.
        if context.hasFiles && isFollowUp(request) {
            let verbs = AgentRules.verbPlan(request)
            if !verbs.isEmpty { return AgentPlan(actions: verbs, source: .rules) }
        }
        // Expense reports, and every file job on Macs without the model, are read by code.
        let verbs = AgentRules.verbPlan(request)
        if verbs.contains(where: { if case .expenseReport = $0 { true } else { false } }) || (!modelAvailable && !verbs.isEmpty) {
            return AgentPlan(actions: verbs, source: .rules)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26, *), modelAvailable {
            let raw = try await ModelPlanner.steps(for: request, history: context.history)
            if ProcessInfo.processInfo.environment["OPTI_AGENT_DEBUG"] != nil { print("agent raw: \(raw)") }
            var checked = validate(raw, request: request)
            checked = reconcile(checked, with: AgentRules.verbPlan(request))
            if checked.isEmpty {
                throw AgentPlannerError.notUnderstood("I'm not sure what to do with that. Try something like \"move the screenshots on my Desktop into a folder called Screenshots\".")
            }
            return AgentPlan(actions: checked, source: .model)
        }
        #endif
        throw AgentPlannerError.notUnderstood("I can only do simple requests on this Mac, like \"tidy my Desktop\", \"turn on Dark Mode\" or \"keep my Mac awake for 2 hours\".")
    }

    static let notNames: Set<String> = ["pdf", "pdfs", "file", "files", "big", "bigger", "large", "larger", "huge", "small", "old", "older",
                                        "new", "newer", "recent", "video", "videos", "movie", "movies", "screenshot", "screenshots",
                                        "photo", "photos", "image", "images", "picture", "pictures", "document", "documents", "doc", "docs",
                                        "installer", "installers", "audio", "music", "song", "songs", "zip", "archive", "archives",
                                        "desktop", "downloads", "download", "the", "my", "all"]

    /// A name filter is only kept for a word the person actually used that isn't a kind, size or place.
    static func acceptedName(_ name: String?, request: String) -> String? {
        guard let n = name?.trimmingCharacters(in: .whitespaces).lowercased(), n.count >= 2,
              !notNames.contains(n), request.lowercased().contains(n) else { return nil }
        // "invoices" in the request should match "invoice.pdf".
        return n.hasSuffix("s") && n.count > 3 ? String(n.dropLast()) : n
    }

    /// When the verbs in the request call for different file jobs than the model chose, the verbs win.
    /// The model's extras (an email's wording, part of a file name) are kept.
    public static func reconcile(_ model: [AgentAction], with verbs: [AgentAction]) -> [AgentAction] {
        guard !verbs.isEmpty else { return model }
        let fileKinds: Set<String> = ["tidy", "find", "move", "trash", "zip", "email"]
        let modelFileKinds = Set(model.map(AgentRules.kindName).filter(fileKinds.contains))
        let verbKinds = Set(verbs.map(AgentRules.kindName))
        // "find" is only a helper step, so it doesn't decide anything on its own.
        let verbEmail = verbs.first { if case .email = $0 { true } else { false } }
        guard modelFileKinds.subtracting(["find"]) != verbKinds.subtracting(["find"]) else {
            // Same jobs: keep the model's plan, but the address comes from the words.
            return model.map { a in
                if case .email(let to, let subject, let body) = a, case .email(let vto, _, _)? = verbEmail,
                   let vto, to == nil || !(to!.contains("@")) || vto.contains("@") {
                    return .email(to: vto, subject: subject, body: body)
                }
                return a
            }
        }
        let others = model.filter { !fileKinds.contains(AgentRules.kindName($0)) }
        let modelEmail = model.first { if case .email = $0 { true } else { false } }
        let merged: [AgentAction] = verbs.map { v in
            if case .email(let to, _, _) = v, case .email(let mto, let subject, let body)? = modelEmail {
                return .email(to: to ?? mto, subject: subject, body: body)
            }
            return v
        }
        return merged + others
    }

    /// The model's raw step, before code checks it.
    public struct RawStep: Sendable, Equatable {
        public var action: String
        public var place: String?
        public var kind: String?
        public var nameContains: String?
        public var folderName: String?
        public var setting: String?
        public var value: String?
        public var recipient: String?
        public var subject: String?
        public var body: String?
        public var topic: String?
        public var app: String?
        public var text: String?

        public init(action: String, place: String? = nil, kind: String? = nil, nameContains: String? = nil, folderName: String? = nil,
                    setting: String? = nil, value: String? = nil, recipient: String? = nil, subject: String? = nil,
                    body: String? = nil, topic: String? = nil, app: String? = nil, text: String? = nil) {
            self.action = action; self.place = place; self.kind = kind; self.nameContains = nameContains; self.folderName = folderName
            self.setting = setting; self.value = value; self.recipient = recipient; self.subject = subject; self.body = body
            self.topic = topic; self.app = app; self.text = text
        }
    }

    /// Code checks every step against the words of the request: an action is kept only if the request asks for
    /// that kind of thing, and folder, kind, dates, sizes, names and addresses read from the words win over the model's.
    public static func validate(_ raw: [RawStep], request: String) -> [AgentAction] {
        let t = request.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        let facts = RequestFacts(request)
        var out: [AgentAction] = []

        for s in raw {
            var filter = FileFilter(place: s.place.flatMap { FileFilter.Place(rawValue: $0.lowercased()) },
                                    kind: s.kind.flatMap { FileFilter.Kind(rawValue: $0.lowercased()) },
                                    nameContains: acceptedName(s.nameContains, request: request))
            filter = facts.applied(to: filter)
            if filter.kind == .any { filter.kind = nil }

            switch s.action {
            case "tidy_folder" where has("tidy", "organi", "sort", "clean up", "clean my", "declutter", "clear up"):
                out.append(.tidy(place: filter.place == .downloads ? .downloads : .desktop))
            case "find_files" where has("find", "show", "list", "which", "where", "search", "look for", "zip", "email", "move", "send"):
                out.append(.find(filter))
            case "move_files" where has("move", "put ", "file ", "into a folder", "into folder", "into the folder"):
                let name = facts.folderName ?? s.folderName ?? "New Folder"
                out.append(.move(filter, folderName: name))
            case "trash_files" where has("delete", "remove", "trash", "bin", "get rid", "throw away"):
                out.append(.trash(filter))
            case "zip_files" where has("zip", "compress", "archive"):
                let zipFilter: FileFilter? = filter.kind == nil && filter.nameContains == nil && facts.place == nil ? nil : filter
                out.append(.zip(zipFilter, name: s.folderName))
            case "draft_email" where has("email", "e-mail", "mail", "send"):
                let to = facts.email ?? (s.recipient?.contains("@") == true ? s.recipient : s.recipient?.isEmpty == false ? s.recipient : nil)
                out.append(.email(to: to, subject: s.subject, body: s.body))
            case "set_setting":
                guard let setting = s.setting.flatMap(MacSetting.init(rawValue:)), let v = MacSettings.normalize(setting, s.value) else { continue }
                let gate: Bool = switch setting {
                case .darkMode: has("dark", "light")
                case .dockAutohide: has("dock")
                case .mute: has("mute", "sound", "silent", "quiet")
                case .volume: has("volume", "louder", "quieter")
                case .showHiddenFiles: has("hidden")
                case .showExtensions: has("extension")
                case .showPathBar: has("path bar")
                }
                if gate { out.append(.setting(setting, value: v)) }
            case "keep_awake" where has("awake", "sleep", "caffeinate"):
                out.append(.keepAwake(minutes: facts.minutes ?? 60))
            case "mac_info":
                if let topic = s.topic.flatMap(MacInfo.init(rawValue:)) { out.append(.info(topic)) }
            case "open_app" where has("open", "launch", "start"):
                if let a = s.app, !a.isEmpty { out.append(.openApp(a)) }
            case "reply":
                if let text = s.text, !text.isEmpty { out.append(.say(text)) }
            default:
                continue
            }
        }
        // A plain reply only makes sense on its own.
        if out.count > 1 { out.removeAll { if case .say = $0 { true } else { false } } }
        // Dedupe identical steps the model sometimes repeats.
        var seen = Set<AgentAction>()
        return out.filter { seen.insert($0).inserted }
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
enum ModelPlanner {
    static let actions = ["tidy_folder", "find_files", "move_files", "trash_files", "zip_files", "draft_email",
                          "set_setting", "keep_awake", "mac_info", "open_app", "reply"]

    static func schema() throws -> GenerationSchema {
        func str(_ d: String? = nil) -> DynamicGenerationSchema { DynamicGenerationSchema(type: String.self) }
        let step = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "action", schema: DynamicGenerationSchema(name: "Action", anyOf: actions)),
            .init(name: "place", schema: DynamicGenerationSchema(name: "Place", anyOf: FileFilter.Place.allCases.map(\.rawValue)), isOptional: true),
            .init(name: "kind", schema: DynamicGenerationSchema(name: "Kind", anyOf: FileFilter.Kind.allCases.map(\.rawValue)), isOptional: true),
            .init(name: "name_contains", description: "only if the user named part of a file name", schema: str(), isOptional: true),
            .init(name: "folder_name", description: "name of the new folder or zip file", schema: str(), isOptional: true),
            .init(name: "setting", schema: DynamicGenerationSchema(name: "Setting", anyOf: MacSetting.allCases.map(\.rawValue)), isOptional: true),
            .init(name: "value", description: "on, off, or a number from 0 to 100 for volume", schema: str(), isOptional: true),
            .init(name: "recipient", description: "email address or name of who the email is to", schema: str(), isOptional: true),
            .init(name: "subject", schema: str(), isOptional: true),
            .init(name: "body", description: "the email text, short and polite", schema: str(), isOptional: true),
            .init(name: "topic", schema: DynamicGenerationSchema(name: "Topic", anyOf: MacInfo.allCases.map(\.rawValue)), isOptional: true),
            .init(name: "app", schema: str(), isOptional: true),
            .init(name: "text", description: "a short reply when no action fits", schema: str(), isOptional: true),
        ])
        let plan = DynamicGenerationSchema(name: "Plan", properties: [
            .init(name: "steps", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Step"), minimumElements: 1, maximumElements: 5)),
        ])
        return try GenerationSchema(root: plan, dependencies: [step])
    }

    static let instructions = """
    You plan work on the user's Mac. Turn the request into the fewest steps, using only the listed actions, in order.
    Only include steps the user asked for. Never add extra steps.
    tidy_folder: sort the loose files of desktop or downloads into folders by kind.
    find_files: find files by place, kind, part of the name.
    move_files: move matching files into a new folder named folder_name, in the same place.
    trash_files: move matching files to the Trash. Only when the user says delete, remove or trash.
    zip_files: zip the files found by the step before, or the files described.
    draft_email: write an email draft to recipient, attaching what the steps before made. Never send.
    set_setting: change one setting to value. Use one step per setting.
    keep_awake: keep the Mac from sleeping.
    mac_info: answer a question about this Mac's disk space, memory, processor, uptime, macOS version or dark mode.
    open_app: open the app named app.
    reply: a short answer when no action fits, such as a request about the world or something you can't do.
    Examples:
    "zip the invoices in Downloads and email them to sam@example.com" -> find_files(place downloads, name_contains invoice), zip_files, draft_email(recipient sam@example.com)
    "move old installers in downloads to a folder called Installers" -> move_files(place downloads, kind installer, folder_name Installers)
    "delete the screenshots on my desktop" -> trash_files(place desktop, kind screenshot)
    """

    static func steps(for request: String, history: [String] = []) async throws -> [AgentPlanner.RawStep] {
        let session = LanguageModelSession(instructions: instructions)
        let prompt = history.isEmpty ? request
            : "Earlier in this conversation:\n" + history.suffix(4).map { "- " + $0 }.joined(separator: "\n") + "\n\nNew request: " + request
        let response = try await session.respond(to: prompt, schema: try schema(), options: GenerationOptions(sampling: .greedy))
        let steps = try response.content.value([GeneratedContent].self, forProperty: "steps")
        return steps.map { c in
            func v(_ k: String) -> String? { (try? c.value(String?.self, forProperty: k)) ?? nil }
            return AgentPlanner.RawStep(action: v("action") ?? "", place: v("place"), kind: v("kind"), nameContains: v("name_contains"),
                                        folderName: v("folder_name"), setting: v("setting"), value: v("value"), recipient: v("recipient"),
                                        subject: v("subject"), body: v("body"), topic: v("topic"), app: v("app"), text: v("text"))
        }
    }
}
#endif
