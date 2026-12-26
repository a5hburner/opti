import Foundation

/// One way to put a change back.
public enum UndoOp: Codable, Hashable, Sendable {
    case moved(from: URL, to: URL)          // undo: move `to` back to `from`
    case trashed(original: URL, inTrash: URL)
    case created(URL)                        // undo: move it to the Trash
    case setting(MacSetting, previous: String)
    case keptAwake
}

/// A step after code has worked out exactly what it touches.
public enum PreparedStep: Hashable, Sendable {
    case find([URL], FileFilter)
    case moves([DownloadsOrganizer.Move], title: String)
    case trash([URL])
    case zip([URL], output: URL)
    case email(to: String, subject: String, body: String, attachments: [URL])
    case setting(MacSetting, from: String?, to: String)
    case keepAwake(minutes: Int?)
    case info(MacInfo)
    case openApp(URL)
    case say(String)
    case question(String)
    case nothing(String)
    case expenseReport([URL], folder: URL)
    case remember(MemoryFact)
    case forget(String)
    case recall([MemoryFact])
    case undoLast

    /// Steps that change files wait for a yes.
    public var needsConfirmation: Bool {
        switch self {
        case .moves(let m, _): !m.isEmpty
        case .trash(let f): !f.isEmpty
        default: false
        }
    }
}

public struct StepResult: Hashable, Sendable {
    public let summary: String
    public let detail: [String]
    public let files: [URL]
    public let ok: Bool

    public init(summary: String, detail: [String], files: [URL], ok: Bool) {
        self.summary = summary; self.detail = detail; self.files = files; self.ok = ok
    }
}

/// The record of one request, kept so it can be undone later.
public struct AgentRecord: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public let request: String
    public let date: Date
    public var summary: [String]
    public var undo: [UndoOp]
    public var undone = false

    public init(request: String, date: Date, summary: [String], undo: [UndoOp]) {
        self.request = request
        self.date = date
        self.summary = summary
        self.undo = undo
    }
}

public enum AgentExecutor {
    public static let rules = SafetyRules()

    // MARK: Prepare

    /// Works out what each step touches, without changing anything. Later steps can use earlier steps' files
    /// ("zip them", "email it").
    public static func prepare(_ actions: [AgentAction], home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                               rules: SafetyRules = AgentExecutor.rules, startingFiles: [URL] = []) -> [PreparedStep] {
        var lastFiles: [URL] = startingFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        var lastCreated: URL?
        var out: [PreparedStep] = []
        for action in actions {
            switch action {
            case .tidy(let place):
                let folder = FileFilter.folder(place, home: home)
                let moves = tidyPlan(folder)
                out.append(moves.isEmpty ? .nothing("\(FileFilter.placeName(place)) has no loose files to sort.")
                                         : .moves(moves, title: "Sort \(moves.count) file\(moves.count == 1 ? "" : "s") on \(FileFilter.placeName(place)) into folders"))
                lastFiles = moves.map(\.to)
            case .find(let f):
                let files = f.resolve(home: home)
                out.append(.find(files, f))
                lastFiles = files
            case .move(let f, let name):
                if f.isEmpty && f.place == nil && lastFiles.isEmpty {
                    out.append(.question("Which files should I move? For example \"the PDFs in Downloads\"."))
                    continue
                }
                let files = f.isEmpty && !lastFiles.isEmpty ? lastFiles : f.resolve(home: home)
                let base = FileFilter.folder(f.place ?? .desktop, home: home)
                let dest = base.appendingPathComponent(sanitize(name))
                let moves = files.filter { $0.deletingLastPathComponent() != dest }
                    .map { DownloadsOrganizer.Move(from: $0, to: uniqueIn(dest, $0.lastPathComponent)) }
                out.append(moves.isEmpty ? .nothing("No \(f.summary) to move.")
                                         : .moves(moves, title: "Move \(moves.count) file\(moves.count == 1 ? "" : "s") into \"\(sanitize(name))\""))
                lastFiles = moves.map(\.to)
            case .trash(let f):
                if f.isEmpty && f.place == nil && lastFiles.isEmpty {
                    out.append(.question("Which files should I remove? For example \"the screenshots on my Desktop\"."))
                    continue
                }
                let files = (f.isEmpty && !lastFiles.isEmpty ? lastFiles : f.resolve(home: home))
                    .filter { rules.check($0) == .allowed }
                out.append(files.isEmpty ? .nothing("No \(f.summary) to remove.") : .trash(files))
                lastFiles = []
            case .zip(let f, let name):
                let files = (f == nil || f!.isEmpty) && !lastFiles.isEmpty ? lastFiles : (f ?? FileFilter()).resolve(home: home)
                guard !files.isEmpty else { out.append(.nothing("There were no files to zip.")); continue }
                let dir = files[0].deletingLastPathComponent()
                let zipName = sanitize(name ?? (files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : "Archive"))
                let output = OutputNaming.url(named: zipName.hasSuffix(".zip") ? String(zipName.dropLast(4)) : zipName, ext: "zip", in: dir)
                out.append(.zip(files, output: output))
                lastCreated = output
            case .email(let to, let subject, let body):
                let attachments = lastCreated.map { [$0] } ?? lastFiles
                let to = to.flatMap { $0.contains("@") ? $0 : (AgentMemory.email(for: $0) ?? $0) }
                guard let to, to.contains("@") else {
                    out.append(.question(to.map { "What is \($0)'s email address?" } ?? "Who should the email go to? Type their email address."))
                    continue
                }
                out.append(.email(to: to, subject: subject ?? defaultSubject(attachments), body: body ?? defaultBody(attachments), attachments: attachments))
            case .setting(let s, let value):
                guard let v = MacSettings.normalize(s, value) else { out.append(.nothing("I couldn't tell what to set \(s.title) to.")); continue }
                out.append(.setting(s, from: MacSettings.read(s), to: v))
            case .keepAwake(let m):
                out.append(.keepAwake(minutes: m))
            case .info(let i):
                out.append(.info(i))
            case .openApp(let name):
                if let url = findApp(name) { out.append(.openApp(url)) }
                else { out.append(.nothing("I couldn't find an app called \"\(name)\".")) }
            case .say(let t):
                out.append(.say(t))
            case .expenseReport(let f):
                // "folder:Receipts" means a folder of that name, looked for in Documents, Desktop and Downloads.
                var files: [URL] = []
                var folder = FileFilter.folder(f.place ?? .desktop, home: home)
                if let n = f.nameContains, n.hasPrefix("folder:") {
                    let name = String(n.dropFirst(7)).lowercased()
                    let fm = FileManager.default
                    for base in ["Documents", "Desktop", "Downloads"].map({ home.appendingPathComponent($0) }) {
                        if let hit = ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [])
                            .first(where: { $0.lastPathComponent.lowercased() == name }) { folder = hit; break }
                    }
                    files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                } else if !lastFiles.isEmpty {
                    files = lastFiles
                } else {
                    files = FileFilter(place: f.place ?? .desktop).resolve(home: home)
                }
                files = files.filter { FileFilter.matches($0, kind: .image) || $0.pathExtension.lowercased() == "pdf" }
                if files.isEmpty { out.append(.nothing("I didn't find any receipts (photos or PDFs) there.")); continue }
                out.append(.expenseReport(files, folder: folder))
                lastCreated = folder.appendingPathComponent("Expense Report.pdf")   // replaced with the real file when it runs
            case .remember(let k, let v):
                out.append(.remember(MemoryFact(key: AgentMemory.normalize(k), value: v, said: "your " + AgentMemory.normalize(k))))
            case .forget(let k):
                out.append(.forget(k))
            case .recall:
                out.append(.recall(AgentMemory.load()))
            case .undoLast:
                out.append(.undoLast)
            }
        }
        return out
    }

    /// Like Organize Downloads, but screenshots get their own folder.
    public static func tidyPlan(_ folder: URL) -> [DownloadsOrganizer.Move] {
        DownloadsOrganizer.plan(folder).map { m in
            guard FileFilter.isScreenshot(m.from) else { return m }
            return DownloadsOrganizer.Move(from: m.from, to: uniqueIn(folder.appendingPathComponent("Screenshots"), m.from.lastPathComponent))
        }
    }

    static func uniqueIn(_ dir: URL, _ name: String) -> URL {
        OutputNaming.unique(dir.appendingPathComponent(name))
    }

    /// A safe folder name. "Finance/2026-12" is allowed (two levels at most); "..", leading "/" and ":" are not.
    static func sanitize(_ name: String) -> String {
        let parts = name.split(separator: "/").map { part -> String in
            let p = part.replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
            return p.hasPrefix(".") ? "" : p
        }.filter { !$0.isEmpty }.prefix(2)
        return parts.isEmpty ? "New Folder" : parts.joined(separator: "/")
    }

    static func defaultSubject(_ files: [URL]) -> String {
        files.count == 1 ? files[0].lastPathComponent : "Files"
    }

    static func defaultBody(_ files: [URL]) -> String {
        files.isEmpty ? "Hi," : "Hi,\n\nPlease find \(files.count == 1 ? files[0].lastPathComponent : "the files") attached.\n\nThanks"
    }

    static func findApp(_ name: String) -> URL? {
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var candidates: [URL] = []
        for d in dirs {
            candidates += ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "app" }
        }
        let names = candidates.map { ($0, $0.deletingPathExtension().lastPathComponent.lowercased()) }
        return names.first { $0.1 == wanted }?.0 ?? names.first { $0.1.hasPrefix(wanted) }?.0 ?? names.first { $0.1.contains(wanted) }?.0
    }

    // MARK: Execute

    /// Runs prepared steps in order. `keepAwake` is called for keep-awake steps (the app owns the timer).
    public static func execute(_ steps: [PreparedStep], rules: SafetyRules = AgentExecutor.rules,
                               keepAwake: (Int?) -> Bool) -> (results: [StepResult], undo: [UndoOp]) {
        var results: [StepResult] = []
        var undo: [UndoOp] = []
        var lastReport: URL?
        let fm = FileManager.default
        for step in steps {
            switch step {
            case .find(let files, let f):
                results.append(StepResult(summary: files.isEmpty ? "No \(f.summary) found." : "Found \(files.count) \(f.summary).",
                                          detail: [], files: files, ok: true))
            case .moves(let moves, let title):
                var done = 0
                for m in moves where rules.check(m.from) == .allowed {
                    do {
                        try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.moveItem(at: m.from, to: m.to)
                        undo.append(.moved(from: m.from, to: m.to))
                        done += 1
                    } catch { continue }
                }
                let folders = Set(moves.map { $0.to.deletingLastPathComponent().lastPathComponent }).sorted()
                results.append(StepResult(summary: done == moves.count ? "\(title.replacingOccurrences(of: "Sort", with: "Sorted").replacingOccurrences(of: "Move ", with: "Moved ")). Nothing was deleted."
                                                                       : "Moved \(done) of \(moves.count) files.",
                                          detail: folders.map { "→ \($0)" }, files: moves.map(\.to), ok: done > 0))
            case .trash(let files):
                var gone: [URL] = []
                for f in files where rules.check(f) == .allowed {
                    var trashed: NSURL?
                    if (try? fm.trashItem(at: f, resultingItemURL: &trashed)) != nil, let t = trashed as URL? {
                        undo.append(.trashed(original: f, inTrash: t))
                        gone.append(f)
                    }
                }
                results.append(StepResult(summary: "Moved \(gone.count) file\(gone.count == 1 ? "" : "s") to the Trash.",
                                          detail: gone.prefix(8).map(\.lastPathComponent), files: [], ok: !gone.isEmpty))
            case .zip(let files, let output):
                let staging = fm.temporaryDirectory.appendingPathComponent("opti-zip-\(UUID().uuidString)")
                let inner = staging.appendingPathComponent(output.deletingPathExtension().lastPathComponent)
                try? fm.createDirectory(at: inner, withIntermediateDirectories: true)
                for f in files { try? fm.copyItem(at: f, to: inner.appendingPathComponent(f.lastPathComponent)) }
                let r = Shell.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", inner.path, output.path])
                try? fm.removeItem(at: staging)
                if r.status == 0 {
                    undo.append(.created(output))
                    results.append(StepResult(summary: "Zipped \(files.count) file\(files.count == 1 ? "" : "s") into \(output.lastPathComponent) (\(OutputNaming.fileSize(output).bytesString)).",
                                              detail: [], files: [output], ok: true))
                } else {
                    results.append(StepResult(summary: "Couldn't make the zip file.", detail: [r.output], files: [], ok: false))
                }
            case .email(let to, let subject, let body, var attachments):
                // A report made in this same request replaces its placeholder name.
                if let rep = lastReport { attachments = attachments.map { $0.lastPathComponent == "Expense Report.pdf" ? rep : $0 } }
                let ok = draftEmail(to: to, subject: subject, body: body, attachments: attachments)
                results.append(StepResult(summary: ok ? "Drafted an email to \(to) in Mail\(attachments.isEmpty ? "" : " with \(attachments.count) attachment\(attachments.count == 1 ? "" : "s")"). It hasn't been sent: check it and press Send when you're ready."
                                                     : "Couldn't open a draft in Mail. Is Mail set up, and is Opti allowed to control it in Privacy & Security → Automation?",
                                          detail: [], files: [], ok: ok))
            case .setting(let s, let from, let to):
                let now = MacSettings.write(s, to)
                if let from { undo.append(.setting(s, previous: from)) }
                let ok = now == to
                results.append(StepResult(summary: ok ? "\(s.title) is now \(MacSettings.describe(s, value: to))."
                                                     : "Tried to set \(s.title), but macOS reports \(now.map { MacSettings.describe(s, value: $0) } ?? "nothing"). You may need to allow Opti in Privacy & Security → Automation.",
                                          detail: [], files: [], ok: ok))
            case .keepAwake(let m):
                let ok = keepAwake(m)
                if ok { undo.append(.keptAwake) }
                results.append(StepResult(summary: ok ? (m.map { "Your Mac will stay awake for \(AgentAction.duration($0))." } ?? "Your Mac will stay awake until you turn it off in Toolbox → Keep Awake.")
                                                     : "Couldn't keep your Mac awake.", detail: [], files: [], ok: ok))
            case .info(let i):
                results.append(StepResult(summary: MacSettings.info(i), detail: [], files: [], ok: true))
            case .openApp(let url):
                let ok = Shell.run("/usr/bin/open", [url.path]).status == 0
                results.append(StepResult(summary: ok ? "Opened \(url.deletingPathExtension().lastPathComponent)." : "Couldn't open it.", detail: [], files: [], ok: ok))
            case .say(let t):
                results.append(StepResult(summary: t, detail: [], files: [], ok: true))
            case .question(let q):
                results.append(StepResult(summary: q, detail: [], files: [], ok: false))
            case .nothing(let why):
                results.append(StepResult(summary: why, detail: [], files: [], ok: true))
            case .expenseReport(let files, let folder):
                do {
                    let r = try ExpenseReport.make(from: files, into: folder)
                    undo.append(.created(r.pdf)); undo.append(.created(r.csv))
                    lastReport = r.pdf
                    let totals = r.totals.sorted { $0.key < $1.key }.map { ExpenseReport.money($0.value, $0.key) }.joined(separator: " + ")
                    var detail = ["\(r.receipts.count) receipt\(r.receipts.count == 1 ? "" : "s"), total \(totals)."]
                    if !r.duplicates.isEmpty { detail.append("Counted once: " + r.duplicates.map(\.lastPathComponent).joined(separator: ", ")) }
                    if !r.skipped.isEmpty { detail.append("Left out, not receipts: " + r.skipped.map(\.lastPathComponent).joined(separator: ", ")) }
                    results.append(StepResult(summary: "Made \(r.pdf.lastPathComponent) and a spreadsheet (CSV).", detail: detail, files: [r.pdf, r.csv], ok: true))
                } catch {
                    results.append(StepResult(summary: error.localizedDescription, detail: [], files: [], ok: false))
                }
            case .remember(let fact):
                AgentMemory.remember(fact.key, fact.value)
                results.append(StepResult(summary: "Got it. I'll remember that \(fact.said) is \(fact.value).", detail: [], files: [], ok: true))
            case .forget(let k):
                let ok = AgentMemory.forget(k)
                results.append(StepResult(summary: ok ? "Forgotten." : "I didn't have anything saved about \(k).", detail: [], files: [], ok: true))
            case .recall(let facts):
                results.append(StepResult(summary: facts.isEmpty ? "I don't remember anything yet. Tell me things like \"remember my accountant is sam@example.com\"."
                                                                : "Here's what I remember:",
                                          detail: facts.map { "\($0.said.prefix(1).uppercased() + $0.said.dropFirst()): \($0.value)" }, files: [], ok: true))
            case .undoLast:
                results.append(StepResult(summary: "Nothing to undo.", detail: [], files: [], ok: true))
            }
        }
        return (results, undo)
    }

    static func draftEmail(to: String, subject: String, body: String, attachments: [URL]) -> Bool {
        let q = AdminShell.appleScriptString
        var lines = [
            "tell application \"Mail\"",
            "set m to make new outgoing message with properties {subject:\(q(subject)), content:\(q(body + "\n\n")), visible:true}",
            "tell m",
            "make new to recipient at end of to recipients with properties {address:\(q(to))}",
        ]
        for a in attachments {
            lines.append("make new attachment with properties {file name:(POSIX file \(q(a.path)) as alias)} at after the last paragraph")
        }
        lines += ["end tell", "activate", "end tell"]
        return Shell.run("/usr/bin/osascript", lines.flatMap { ["-e", $0] }).status == 0
    }

    // MARK: Undo

    /// Reverses a request's changes, newest first. Returns how many were put back.
    @discardableResult
    public static func undo(_ ops: [UndoOp], stopKeepAwake: () -> Void) -> (done: Int, failed: [String]) {
        let fm = FileManager.default
        var done = 0
        var failed: [String] = []
        var touchedDirs = Set<URL>()
        for op in ops.reversed() {
            switch op {
            case .moved(let from, let to):
                if fm.fileExists(atPath: to.path), !fm.fileExists(atPath: from.path), (try? fm.moveItem(at: to, to: from)) != nil {
                    done += 1; touchedDirs.insert(to.deletingLastPathComponent())
                } else { failed.append(to.lastPathComponent) }
            case .trashed(let original, let inTrash):
                if fm.fileExists(atPath: inTrash.path), !fm.fileExists(atPath: original.path), (try? fm.moveItem(at: inTrash, to: original)) != nil {
                    done += 1
                } else { failed.append("\(original.lastPathComponent) (the Trash may have been emptied)") }
            case .created(let url):
                if fm.fileExists(atPath: url.path), (try? fm.trashItem(at: url, resultingItemURL: nil)) != nil { done += 1 }
            case .setting(let s, let previous):
                if MacSettings.write(s, previous) == previous { done += 1 } else { failed.append(s.title) }
            case .keptAwake:
                stopKeepAwake(); done += 1
            }
        }
        // Remove folders the request created that are now empty.
        for dir in touchedDirs {
            if let left = try? fm.contentsOfDirectory(atPath: dir.path), left.filter({ $0 != ".DS_Store" }).isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        return (done, failed)
    }
}

/// Keeps every request and how to undo it, on disk, so Undo works after Opti restarts.
public enum AgentJournal {
    static var file: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/agent-requests.json")
    }

    public static func load() -> [AgentRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([AgentRecord].self, from: data)) ?? []
    }

    public static func save(_ records: [AgentRecord]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(records.suffix(200))).write(to: file)
    }
}
