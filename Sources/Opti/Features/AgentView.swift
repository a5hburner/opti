import SwiftUI
import AppKit

@MainActor @Observable
final class AgentModel {
    struct Turn: Identifiable {
        enum Phase: Equatable { case planning, preparing, needsConfirm, needsAnswer(String), running, done, failed(String), cancelled }
        let id = UUID()
        let request: String
        var phase: Phase = .planning
        var actions: [AgentAction] = []
        var source: AgentPlan.Source?
        var prepared: [PreparedStep] = []
        var results: [StepResult] = []
        var recordID: UUID?
        var notes: [String] = []
        var routine: Routine?
        var askedFor: String?        // the name an email question was about, e.g. "your accountant"
    }

    var turns: [Turn] = []
    var input = ""
    var records: [AgentRecord] = AgentJournal.load()
    var memory: [MemoryFact] = AgentMemory.load()
    var showHistory = false
    /// Files the last finished request found, moved or made: what "them" and "it" refer to next.
    var contextFiles: [URL] = []
    let status = AgentPlanner.modelStatus
    let modelReady = AgentPlanner.modelAvailable

    static let examples = [
        "Tidy up my Desktop",
        "Move the screenshots on my Desktop into a folder called Screenshots",
        "Zip the PDFs in Downloads from this week",
        "Hide the Dock, turn on Dark Mode and keep my Mac awake for 2 hours",
        "Find videos bigger than 100 MB in Documents",
        "How much disk space do I have?",
        "Remember my accountant is accounts@example.com",
        "Every weekday at 9, tidy my Desktop",
    ]

    var waitingForAnswer: Int? {
        guard let i = turns.indices.last, case .needsAnswer = turns[i].phase else { return nil }
        return i
    }

    func submit(_ text: String? = nil) {
        let request = (text ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        input = ""
        if let i = waitingForAnswer { answer(i, request); return }
        if let i = turns.indices.last, turns[i].phase == .needsConfirm,
           ["never mind", "cancel", "no", "stop", "don't"].contains(request.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!"))) {
            turns[i].phase = .cancelled
            return
        }
        turns.append(Turn(request: request))
        let i = turns.count - 1
        if Routines.looksLikeRoutine(request) {
            Task {
                do {
                    let r = try await RoutinesModel.make(request)
                    turns[i].routine = r
                    turns[i].actions = r.actions
                    turns[i].phase = .needsConfirm
                } catch {
                    turns[i].phase = .failed(error.localizedDescription)
                }
            }
            return
        }
        let context = AgentPlanner.Context(hasFiles: !contextFiles.isEmpty, history: history)
        Task {
            do {
                let plan = try await AgentPlanner.plan(request, context: context)
                turns[i].actions = plan.actions
                turns[i].source = plan.source
                if plan.actions == [.undoLast] { undoLast(i); return }
                prepare(i)
            } catch {
                turns[i].phase = .failed(error.localizedDescription)
            }
        }
    }

    /// An answer to "Who should the email go to?" fills in the address and carries on.
    func answer(_ i: Int, _ reply: String) {
        let address = reply.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression).map { String(reply[$0]) }
        if reply.lowercased().hasPrefix("never mind") || reply.lowercased() == "cancel" {
            turns[i].phase = .cancelled
            return
        }
        guard let address else {
            turns[i].phase = .needsAnswer("That doesn't look like an email address. Type one like name@example.com, or \"never mind\".")
            return
        }
        turns[i].actions = turns[i].actions.map { a in
            if case .email(let asked, let s, let b) = a {
                // Remember the address for next time, when the question was about a name ("your accountant").
                if let asked, !asked.contains("@"), !AgentMemory.normalize(asked).isEmpty {
                    let fact = AgentMemory.remember(asked, address)
                    turns[i].notes.append("I'll remember that \(fact.said) is \(address).")
                    memory = AgentMemory.load()
                }
                return .email(to: address, subject: s, body: b)
            }
            return a
        }
        prepare(i)
    }

    /// Recent requests and what came of them, so the model can read a follow-up in context.
    var history: [String] {
        turns.suffix(4).compactMap { t in
            guard t.phase == .done else { return nil }
            return "\"\(t.request)\" → " + t.results.map(\.summary).joined(separator: " ")
        }
    }

    func undoLast(_ i: Int) {
        guard let r = records.lastIndex(where: { !$0.undone }) else {
            turns[i].results = [StepResult(summary: "There's nothing to undo.", detail: [], files: [], ok: true)]
            turns[i].phase = .done
            return
        }
        let ops = records[r].undo, what = records[r].request
        turns[i].phase = .running
        Task {
            let (done, failed) = await Task.detached { AgentExecutor.undo(ops) { KeepAwake.shared.stop() } }.value
            records[r].undone = true
            records[r].summary.append("Undone.")
            AgentJournal.save(records)
            contextFiles = []
            turns[i].results = [StepResult(summary: failed.isEmpty ? "Undid “\(what)”: \(done) change\(done == 1 ? "" : "s") put back."
                                                                     : "Undid “\(what)”, except: \(failed.joined(separator: ", ")).",
                                           detail: [], files: [], ok: failed.isEmpty)]
            turns[i].phase = .done
        }
    }

    func forget(_ fact: MemoryFact) {
        AgentMemory.forget(id: fact.id)
        memory = AgentMemory.load()
    }

    func prepare(_ i: Int) {
        let actions = turns[i].actions
        let starting = contextFiles
        turns[i].phase = .preparing
        turns[i].askedFor = actions.compactMap { if case .email(let to, _, _) = $0 { to } else { nil } }.first
        Task {
            let steps = await Task.detached(priority: .userInitiated) { AgentExecutor.prepare(actions, startingFiles: starting) }.value
            turns[i].prepared = steps
            if let q = steps.compactMap({ if case .question(let q) = $0 { q } else { nil } }).first {
                turns[i].phase = .needsAnswer(q)
            } else if steps.contains(where: \.needsConfirmation) {
                turns[i].phase = .needsConfirm
            } else {
                run(i)
            }
        }
    }

    func confirm(_ i: Int) { run(i) }
    func cancel(_ i: Int) { turns[i].phase = .cancelled }

    func run(_ i: Int) {
        if let r = turns[i].routine {
            AppModels.shared.routines.add(r)
            turns[i].results = [StepResult(summary: "Routine saved: \(r.trigger.description.lowercasedFirst). It runs while Opti is open, and you can pause or delete it under Routines.",
                                           detail: [], files: [], ok: true)]
            turns[i].phase = .done
            return
        }
        turns[i].phase = .running
        let steps = turns[i].prepared
        let request = turns[i].request
        Task {
            let (results, undo) = await Task.detached(priority: .userInitiated) {
                AgentExecutor.execute(steps) { minutes in KeepAwake.shared.start(keepDisplayOn: false, minutes: minutes) }
            }.value
            turns[i].results = results
            turns[i].phase = .done
            memory = AgentMemory.load()
            if let files = results.last(where: { !$0.files.isEmpty })?.files { contextFiles = files }
            if !undo.isEmpty {
                let record = AgentRecord(request: request, date: Date(), summary: results.map(\.summary), undo: undo)
                records.append(record)
                turns[i].recordID = record.id
                AgentJournal.save(records)
            }
        }
    }

    func record(_ id: UUID?) -> AgentRecord? { records.first { $0.id == id } }

    func undo(_ id: UUID) {
        guard let r = records.firstIndex(where: { $0.id == id }), !records[r].undone else { return }
        let ops = records[r].undo
        Task {
            let (done, failed) = await Task.detached { AgentExecutor.undo(ops) { KeepAwake.shared.stop() } }.value
            records[r].undone = true
            records[r].summary.append(failed.isEmpty ? "Undone: \(done) change\(done == 1 ? "" : "s") put back."
                                                     : "Undone, except: \(failed.joined(separator: ", ")).")
            AgentJournal.save(records)
        }
    }

    func clear() { turns = []; contextFiles = [] }
}

struct AgentView: View {
    @Bindable var model: AgentModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .agent, subtitle: model.modelReady ? "Ask in plain words. It runs on your Mac, with Undo." : "Simple requests only on this Mac") {
                HStack {
                    Button(model.showHistory ? "Back to Chat" : "History & Memory") { model.showHistory.toggle() }
                    if !model.turns.isEmpty && !model.showHistory { Button("New Chat") { model.clear() } }
                }
            }
            if model.showHistory { history } else { chat }
        }
    }

    // MARK: Chat

    var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if model.turns.isEmpty { welcome }
                        ForEach(Array(model.turns.enumerated()), id: \.element.id) { i, turn in
                            TurnView(turn: turn, record: model.record(turn.recordID),
                                     confirm: { model.confirm(i) }, cancel: { model.cancel(i) },
                                     undo: { if let id = turn.recordID { model.undo(id) } })
                                .id(turn.id)
                        }
                    }
                    .padding(20)
                }
                .onChange(of: model.turns.count) { _, _ in
                    if let last = model.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            inputBar
        }
    }

    var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What should I do?").font(.title2.weight(.semibold))
            Text("Opti can sort and move files, find them, zip them, draft an email (never sent without you), change settings, keep your Mac awake and answer questions about your Mac. It shows what it understood, asks before changing files, and everything it changes can be undone.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Label(model.status, systemImage: model.modelReady ? "cpu" : "exclamationmark.triangle")
                .font(.caption).foregroundStyle(model.modelReady ? Color.secondary : Color.orange)
            Text("Try:").font(.headline).padding(.top, 6)
            ForEach(AgentModel.examples, id: \.self) { ex in
                Button { model.submit(ex) } label: {
                    HStack {
                        Image(systemName: "text.bubble")
                        Text(ex)
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }

    var inputBar: some View {
        HStack(spacing: 10) {
            TextField(model.waitingForAnswer != nil ? "Type your answer…" : "Ask Opti to do something…", text: $model.input, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
                .onSubmit { model.submit() }
            Button { model.submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                .buttonStyle(.plain)
                .foregroundStyle(model.input.isEmpty ? Color.secondary : Section.agent.tint)
                .disabled(model.input.isEmpty)
                .keyboardShortcut(.return, modifiers: [])
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: History

    var history: some View {
        List {
            SwiftUI.Section("Memory") {
                if model.memory.isEmpty {
                    Text("Nothing remembered yet. Say \"remember my accountant is sam@example.com\", or answer when Opti asks who an email is for.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.memory) { f in
                    HStack {
                        Image(systemName: f.isEmail ? "person.crop.circle" : "brain")
                        Text(f.said.prefix(1).uppercased() + f.said.dropFirst()).fontWeight(.medium)
                        Text(f.value).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        Button("Forget") { model.forget(f) }.buttonStyle(.borderless)
                    }
                }
                Text("Kept only on this Mac.").font(.caption).foregroundStyle(.tertiary)
            }
            SwiftUI.Section("Requests") {
            if model.records.isEmpty {
                Text("Requests that change something appear here, with Undo.").foregroundStyle(.secondary)
            }
            ForEach(model.records.reversed()) { r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("“\(r.request)”").font(.headline)
                        Spacer()
                        Text(r.date.relative).font(.caption).foregroundStyle(.secondary)
                        if r.undone {
                            Text("Undone").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Undo") { model.undo(r.id) }
                        }
                    }
                    ForEach(r.summary, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
            }
            }
        }
    }
}

struct TurnView: View {
    let turn: AgentModel.Turn
    let record: AgentRecord?
    let confirm: () -> Void
    let cancel: () -> Void
    let undo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 80)
                Text(turn.request)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Section.agent.tint.opacity(0.18)))
                    .textSelection(.enabled)
            }
            reply
        }
    }

    @ViewBuilder var reply: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !turn.actions.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Understood as").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(turn.actions.enumerated()), id: \.offset) { _, a in
                        Label(a.understoodAs, systemImage: "checkmark.circle").font(.callout)
                    }
                }
            }
            switch turn.phase {
            case .planning:
                HStack { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
            case .preparing:
                VStack(alignment: .leading, spacing: 4) {
                    HStack { ProgressView().controlSize(.small); Text("Looking at your files…").foregroundStyle(.secondary) }
                    Text("The first time, macOS may ask whether Opti can access this folder. Click Allow in that dialog to continue.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .needsAnswer(let q):
                Label(q, systemImage: "questionmark.bubble").foregroundStyle(.blue)
            case .needsConfirm:
                preview
                HStack {
                    Button(turn.routine == nil ? "Do It" : "Save Routine", action: confirm).buttonStyle(.borderedProminent).tint(Section.agent.tint)
                    Button("Cancel", action: cancel)
                }
            case .running:
                HStack { ProgressView().controlSize(.small); Text("Working…").foregroundStyle(.secondary) }
            case .done:
                results
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case .cancelled:
                Text("Cancelled. Nothing was changed.").foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: 680, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }

    @ViewBuilder var preview: some View {
        if let r = turn.routine {
            VStack(alignment: .leading, spacing: 4) {
                Label("New routine: \(r.trigger.description)", systemImage: "clock.arrow.2.circlepath").font(.callout.weight(.semibold))
                Text("Each time, it will: " + r.actions.map(\.understoodAs).joined(separator: ", then ").lowercasedFirst + ".").font(.callout)
                Text("Routines never delete, send or open anything. Every run can be undone.").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            filePreview
        }
    }

    var filePreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Here's what will change:").font(.callout.weight(.semibold))
            ForEach(Array(turn.prepared.enumerated()), id: \.offset) { _, step in
                switch step {
                case .moves(let moves, let title):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title + ". Nothing is deleted.").font(.callout)
                        ForEach(moves.prefix(8), id: \.self) { m in
                            Text("\(m.from.lastPathComponent) → \(m.to.deletingLastPathComponent().lastPathComponent)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        if moves.count > 8 { Text("and \(moves.count - 8) more").font(.caption).foregroundStyle(.secondary) }
                    }
                case .trash(let files):
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Move \(files.count) file\(files.count == 1 ? "" : "s") to the Trash (\(files.reduce(Int64(0)) { $0 + OutputNaming.fileSize($1) }.bytesString)). Undo can put them back until you empty the Trash.")
                            .font(.callout).foregroundStyle(.orange)
                        ForEach(files.prefix(10), id: \.self) { f in
                            Text(f.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        if files.count > 10 { Text("and \(files.count - 10) more").font(.caption).foregroundStyle(.secondary) }
                    }
                case .zip(let files, let output):
                    Text("Make \(output.lastPathComponent) from \(files.count) file\(files.count == 1 ? "" : "s").").font(.callout)
                case .email(let to, _, _, let attachments):
                    Text("Draft an email to \(to)\(attachments.isEmpty ? "" : " with \(attachments.count) attachment\(attachments.count == 1 ? "" : "s")"). It won't be sent.").font(.callout)
                case .setting(let s, let from, let to):
                    Text("\(s.title): \(from.map { MacSettings.describe(s, value: $0) } ?? "?") → \(MacSettings.describe(s, value: to))").font(.callout)
                default:
                    EmptyView()
                }
            }
        }
    }

    var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(turn.results.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 4) {
                    Label(r.summary, systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(r.ok ? Color.primary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(r.detail, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).padding(.leading, 24) }
                    if !r.files.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.files.prefix(12), id: \.self) { f in
                                HStack(spacing: 6) {
                                    FileIcon(url: f, size: 16)
                                    Text(f.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button("Show") { Finder.reveal(f) }.buttonStyle(.borderless).font(.caption)
                                }
                            }
                            if r.files.count > 12 { Text("and \(r.files.count - 12) more").font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(.leading, 24)
                    }
                }
            }
            ForEach(turn.notes, id: \.self) { Label($0, systemImage: "brain").font(.callout).foregroundStyle(.secondary) }
            if let record {
                HStack {
                    if record.undone {
                        Label(record.summary.last ?? "Undone.", systemImage: "arrow.uturn.backward").font(.callout).foregroundStyle(.secondary)
                    } else {
                        Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                    }
                }
            }
        }
    }
}
