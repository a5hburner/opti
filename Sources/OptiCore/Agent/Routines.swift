import Foundation

/// When a routine runs.
public enum RoutineTrigger: Codable, Hashable, Sendable {
    /// `weekdays` uses Calendar numbering (1 = Sunday … 7 = Saturday); empty means every day.
    case schedule(weekdays: [Int], hour: Int, minute: Int)
    case hourly
    /// A new file of `kind` (nil: any) appears in `place`.
    case fileLands(place: FileFilter.Place, kind: FileFilter.Kind?)

    public var description: String {
        switch self {
        case .hourly: return "Every hour"
        case .fileLands(let place, let kind):
            let what = kind.map { $0 == .any ? "a file" : "a " + FileFilter.plural($0).dropLast().lowercased() } ?? "a file"
            return "When \(what == "a pdf" ? "a PDF" : what) lands in \(FileFilter.placeName(place))"
        case .schedule(let days, let h, let m):
            var c = DateComponents(); c.hour = h; c.minute = m
            let time = Calendar.current.date(from: c).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(h):\(m)"
            return "\(Self.daysText(days)) at \(time)"
        }
    }

    static func daysText(_ days: [Int]) -> String {
        let set = Set(days)
        if set.isEmpty || set.count == 7 { return "Every day" }
        if set == [2, 3, 4, 5, 6] { return "Every weekday" }
        if set == [1, 7] { return "Every weekend day" }
        let names = Calendar.current.weekdaySymbols
        return "Every " + days.sorted().map { names[$0 - 1] }.joined(separator: ", ")
    }

    /// The most recent time this schedule was due at or before `now`.
    public func lastDue(before now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .fileLands: return nil
        case .hourly:
            return calendar.date(bySetting: .minute, value: 0, of: now).map { $0 > now ? $0.addingTimeInterval(-3600) : $0 }
                .flatMap { calendar.date(bySetting: .second, value: 0, of: $0) }
        case .schedule(let days, let h, let m):
            for back in 0..<8 {
                guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                      let due = calendar.date(bySettingHour: h, minute: m, second: 0, of: day) else { continue }
                let weekday = calendar.component(.weekday, from: due)
                if due <= now && (days.isEmpty || days.contains(weekday)) { return due }
            }
            return nil
        }
    }
}

public struct RoutineRun: Codable, Hashable, Sendable {
    public let date: Date
    public let summary: String
    public let ok: Bool

    public init(date: Date, summary: String, ok: Bool) {
        self.date = date; self.summary = summary; self.ok = ok
    }
}

public struct Routine: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var sentence: String
    public var trigger: RoutineTrigger
    public var actions: [AgentAction]
    public var paused = false
    public var created = Date()
    public var lastRun: Date?
    public var runs: [RoutineRun] = []
    /// For folder triggers: the files already there, so only new arrivals count.
    public var seen: [String] = []

    public init(sentence: String, trigger: RoutineTrigger, actions: [AgentAction]) {
        self.sentence = sentence; self.trigger = trigger; self.actions = actions
    }
}

public enum RoutineError: LocalizedError {
    case noTrigger, notAllowed(String), nothingToDo
    public var errorDescription: String? {
        switch self {
        case .noTrigger: "I couldn't tell when this should run. Start with when, like \"every weekday at 9\" or \"when a PDF lands in Downloads\"."
        case .notAllowed(let what): "Routines run while you're away, so they can't \(what). They can tidy, move, zip, keep your Mac awake and change settings."
        case .nothingToDo: "I couldn't tell what the routine should do."
        }
    }
}

public enum Routines {
    static var file: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/routines.json")
    }
    nonisolated(unsafe) public static var fileOverride: URL?
    static var url: URL { fileOverride ?? file }

    public static func load() -> [Routine] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Routine].self, from: d)) ?? []
    }

    public static func save(_ r: [Routine]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(r).write(to: url)
    }

    /// Does this sentence describe a routine? ("every …", "each …", "when a … lands/arrives …")
    public static func looksLikeRoutine(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"^(every|each|daily|weekly|hourly|on weekdays|on mondays|whenever|when (a|an|new) .+ (lands|arrives|appears|is downloaded|is added|shows up))"#,
                       options: .regularExpression) != nil
    }

    /// Splits "every weekday at 9, tidy my desktop" into a trigger and the rest ("tidy my desktop").
    public static func parseTrigger(_ text: String) -> (RoutineTrigger, String)? {
        let t = text.lowercased()
        // Folder triggers: "when a PDF lands in Downloads, …"
        if let r = t.range(of: #"^(when|whenever) (a|an|new|any) ?(.+?) (lands|arrives|appears|is downloaded|is added|shows up)( in| to)? ?(my )?(the )?(downloads|desktop|documents)?( folder)?[,:]? *"#,
                           options: .regularExpression) {
            let head = String(t[r])
            let place: FileFilter.Place = head.contains("desktop") ? .desktop : head.contains("documents") ? .documents : .downloads
            let facts = RequestFacts(head)
            let rest = String(text[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
            return (.fileLands(place: place, kind: facts.kind), rest)
        }
        // Times: "every weekday at 9", "every friday at 5pm", "every day at 18:30", "every hour"
        guard t.range(of: #"^(every|each|on|daily|weekly|hourly)\b"#, options: .regularExpression) != nil else { return nil }
        var head: String
        var rest: String
        if let comma = text.firstIndex(of: ",") {
            head = String(text[..<comma]).lowercased()
            rest = String(text[text.index(after: comma)...])
        } else if let r = t.range(of: #"\bat \d{1,2}(:\d{2})? ?(am|pm|a\.m\.|p\.m\.)?"#, options: .regularExpression) {
            head = String(t[..<r.upperBound]); rest = String(text[r.upperBound...])
        } else if let r = t.range(of: #"\b(hour|day|morning|evening|night|weekday|weekend|monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?\b"#, options: .regularExpression) {
            head = String(t[..<r.upperBound]); rest = String(text[r.upperBound...])
        } else { return nil }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,:"))
        if head.contains("hour") && !head.contains(" at ") { return (.hourly, rest) }

        var days: [Int] = []
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if head.contains("weekday") { days = [2, 3, 4, 5, 6] }
        else if head.contains("weekend") { days = [1, 7] }
        else { days = names.enumerated().filter { head.contains($0.element) || head.contains(String($0.element.prefix(3)) + " ") }.map { $0.offset + 1 } }

        var hour = 9, minute = 0
        if head.contains("evening") { hour = 18 } else if head.contains("night") { hour = 21 } else if head.contains("morning") { hour = 9 }
        if let tr = head.range(of: #"at (\d{1,2})(:(\d{2}))? ?(am|pm|a\.m\.|p\.m\.)?"#, options: .regularExpression) {
            let s = String(head[tr]).replacingOccurrences(of: "at ", with: "")
            let digits = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            hour = digits.first ?? 9
            minute = digits.count > 1 ? digits[1] : 0
            let pm = s.contains("pm") || s.contains("p.m.")
            let am = s.contains("am") || s.contains("a.m.")
            if pm && hour < 12 { hour += 12 }
            if am && hour == 12 { hour = 0 }
            // "at 5" with no am/pm for an office routine means 5 pm; "at 9" means 9 am.
            if !pm && !am && hour >= 1 && hour <= 6 { hour += 12 }
        }
        guard hour < 24, minute < 60 else { return nil }
        return (.schedule(weekdays: days, hour: hour, minute: minute), rest)
    }

    /// What routines may do with nobody at the Mac: nothing is deleted, sent, or opened.
    public static func check(_ actions: [AgentAction]) throws {
        for a in actions {
            switch a {
            case .trash: throw RoutineError.notAllowed("delete files")
            case .email: throw RoutineError.notAllowed("write emails")
            case .openApp: throw RoutineError.notAllowed("open apps")
            case .remember, .forget, .recall, .undoLast, .say, .info: throw RoutineError.nothingToDo
            default: continue
            }
        }
    }

    /// For a folder trigger, steps act on the new files only.
    public static func forNewFiles(_ actions: [AgentAction], place: FileFilter.Place) -> [AgentAction] {
        actions.map { a in
            switch a {
            case .move(_, let name): .move(FileFilter(place: place), folderName: name)
            case .zip: .zip(nil, name: nil)
            case .find: .find(FileFilter(place: place))
            default: a
            }
        }.filter { if case .find = $0 { false } else { true } }
    }

    /// "Finance by month" files into "Finance/2026-12".
    public static func expandFolderName(_ actions: [AgentAction], sentence: String, now: Date = Date()) -> [AgentAction] {
        guard sentence.lowercased().contains("by month") else { return actions }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"
        return actions.map { a in
            if case .move(let filter, let name) = a {
                let base = name.replacingOccurrences(of: #"(?i)\s*by month$"#, with: "", options: .regularExpression)
                return .move(filter, folderName: base + "/" + f.string(from: now))
            }
            return a
        }
    }

    /// Files currently in a routine's watched folder.
    public static func snapshot(_ place: FileFilter.Place, home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileFilter.folder(place, home: home).path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// New, finished files that match a folder trigger.
    public static func arrivals(_ routine: Routine, home: URL = URL(fileURLWithPath: NSHomeDirectory()), now: Date = Date()) -> [URL] {
        guard case .fileLands(let place, let kind) = routine.trigger else { return [] }
        let dir = FileFilter.folder(place, home: home)
        let seen = Set(routine.seen)
        return snapshot(place, home: home).filter { !seen.contains($0) }.map { dir.appendingPathComponent($0) }.filter { url in
            let ext = url.pathExtension.lowercased()
            if ["download", "crdownload", "part", "tmp"].contains(ext) { return false }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue && url.pathExtension != "app" { return false }
            // Wait until a download has settled for a few seconds.
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) < 5 { return false }
            return kind.map { FileFilter.matches(url, kind: $0) } ?? true
        }
    }

    /// Runs one routine. Returns a summary and Undo steps; folder routines act on `newFiles`.
    public static func run(_ routine: Routine, newFiles: [URL] = [], now: Date = Date()) -> (summary: String, ok: Bool, undo: [UndoOp]) {
        var actions = expandFolderName(routine.actions, sentence: routine.sentence, now: now)
        if case .fileLands(let place, _) = routine.trigger { actions = forNewFiles(actions, place: place) }
        let steps = AgentExecutor.prepare(actions, startingFiles: newFiles)
        if steps.contains(where: { if case .question = $0 { true } else { false } }) {
            return ("Waiting for you: it needs an answer only you can give.", false, [])
        }
        let (results, undo) = AgentExecutor.execute(steps) { minutes in KeepAwake.shared.start(keepDisplayOn: false, minutes: minutes) }
        return (results.map(\.summary).joined(separator: " "), results.allSatisfy(\.ok), undo)
    }
}
