import SwiftUI
import AppKit
import ServiceManagement

@MainActor @Observable
final class RoutinesModel {
    var routines: [Routine] = Routines.load()
    var input = ""
    var message: String?
    var opensAtLogin = SMAppService.mainApp.status == .enabled
    private var timer: Timer?
    private var running = false

    /// Starts checking routines every 30 seconds. Called once at launch.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick()
    }

    func tick(now: Date = Date()) {
        guard !running else { return }
        for (i, r) in routines.enumerated() where !r.paused {
            switch r.trigger {
            case .fileLands:
                let arrived = Routines.arrivals(r, now: now)
                if !arrived.isEmpty { run(i, newFiles: arrived) }
            default:
                // Run once if a due time has passed since the last run (catches up once, not for every missed time).
                if let due = r.trigger.lastDue(before: now), due > (r.lastRun ?? r.created) { run(i) }
            }
        }
    }

    func run(_ i: Int, newFiles: [URL] = []) {
        running = true
        let routine = routines[i]
        Task {
            let (summary, ok, undo) = await Task.detached { Routines.run(routine, newFiles: newFiles) }.value
            guard let idx = routines.firstIndex(where: { $0.id == routine.id }) else { running = false; return }
            routines[idx].lastRun = Date()
            routines[idx].runs.append(RoutineRun(date: Date(), summary: summary, ok: ok))
            routines[idx].runs = Array(routines[idx].runs.suffix(20))
            if case .fileLands(let place, _) = routine.trigger { routines[idx].seen = Routines.snapshot(place) }
            if !undo.isEmpty {
                let record = AgentRecord(request: "Routine: \(routine.sentence)", date: Date(), summary: [summary], undo: undo)
                var records = AgentJournal.load(); records.append(record); AgentJournal.save(records)
                AppModels.shared.agent.records = records
            }
            Routines.save(routines)
            running = false
        }
    }

    func add(_ routine: Routine) {
        var r = routine
        if case .fileLands(let place, _) = r.trigger { r.seen = Routines.snapshot(place) }
        // A schedule starts from now: it doesn't run for times before it was made.
        r.lastRun = nil
        r.created = Date()
        routines.append(r)
        Routines.save(routines)
    }

    func togglePause(_ r: Routine) {
        guard let i = routines.firstIndex(of: r) else { return }
        routines[i].paused.toggle()
        if case .fileLands(let place, _) = routines[i].trigger, !routines[i].paused { routines[i].seen = Routines.snapshot(place) }
        Routines.save(routines)
    }

    func delete(_ r: Routine) {
        routines.removeAll { $0.id == r.id }
        Routines.save(routines)
    }

    func runNow(_ r: Routine) {
        guard let i = routines.firstIndex(of: r) else { return }
        if case .fileLands = r.trigger {
            let arrived = Routines.arrivals(r)
            if arrived.isEmpty { message = "No new files have arrived since this routine last ran."; return }
            run(i, newFiles: arrived)
        } else {
            run(i)
        }
    }

    /// New routine from the box on this screen; same reading as the agent's.
    func create() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Task {
            do {
                let r = try await RoutinesModel.make(text)
                add(r)
                input = ""
                message = "Saved: \(r.trigger.description), \(r.actions.map(\.understoodAs).joined(separator: ", then ").lowercasedFirst)."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    static func make(_ text: String) async throws -> Routine {
        guard let (trigger, rest) = Routines.parseTrigger(text) else { throw RoutineError.noTrigger }
        guard !rest.isEmpty else { throw RoutineError.nothingToDo }
        // "file it into Finance" means "move it into a folder called Finance".
        let wording = rest.replacingOccurrences(of: #"(?i)^(file|put|move) (it|them|each one|each) into ([^,]+)$"#,
                                                with: "move it into a folder called $3", options: .regularExpression)
        let plan = try await AgentPlanner.plan(wording, context: AgentPlanner.Context(hasFiles: { if case .fileLands = trigger { true } else { false } }()))
        try Routines.check(plan.actions)
        return Routine(sentence: text, trigger: trigger, actions: plan.actions)
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Couldn't change that: \(error.localizedDescription). You can add Opti in System Settings → General → Login Items."
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

struct RoutinesView: View {
    @Bindable var model: RoutinesModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .routines, subtitle: "Chores that run by themselves") {
                Toggle("Open Opti at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpenAtLogin($0) }))
                    .toggleStyle(.switch)
                    .help("Routines run while Opti is open, including when it's only in the menu bar.")
            }
            HStack(spacing: 10) {
                TextField("Every weekday at 9, tidy my Desktop", text: $model.input)
                    .textFieldStyle(.roundedBorder).onSubmit { model.create() }
                Button("Add Routine") { model.create() }.buttonStyle(.borderedProminent).tint(Section.routines.tint).disabled(model.input.isEmpty)
            }
            .padding(.horizontal, 20)
            if let m = model.message {
                HStack { Label(m, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true); Spacer()
                    Button("Dismiss") { model.message = nil }.buttonStyle(.borderless) }
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            if model.routines.isEmpty { empty } else { list }
            Text("Routines run while Opti is open, in its window or only in the menu bar. If a time is missed while your Mac sleeps, the routine runs once when it wakes. Routines never delete, send or open anything, and every run can be undone from Agent → History.")
                .font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Say when, then what. For example:").font(.headline)
            ForEach(["Every weekday at 9, tidy my Desktop",
                     "When a PDF lands in Downloads, move it into a folder called Finance by month",
                     "Every Friday at 5pm, move the screenshots on my Desktop into a folder called Screenshots",
                     "When an installer lands in Downloads, move it into a folder called Installers"], id: \.self) { ex in
                Button { model.input = ex } label: {
                    Label(ex, systemImage: "clock.arrow.2.circlepath").frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20)
    }

    var list: some View {
        List(model.routines) { r in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Image(systemName: { if case .fileLands = r.trigger { "tray.and.arrow.down" } else { "clock" } }())
                        .font(.title3).foregroundStyle(r.paused ? Color.secondary : Section.routines.tint).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.trigger.description).font(.headline)
                        Text(r.actions.map(\.understoodAs).joined(separator: ", then ")).font(.callout)
                        Text("“\(r.sentence)”").font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if r.paused { Text("Paused").font(.caption).foregroundStyle(.secondary) }
                    Button(r.paused ? "Resume" : "Pause") { model.togglePause(r) }
                    Button("Run Now") { model.runNow(r) }
                    Menu { Button("Delete Routine", role: .destructive) { model.delete(r) } } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30)
                }
                if let last = r.runs.last {
                    Label("Last ran \(last.date.relative): \(last.summary)", systemImage: last.ok ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.caption).foregroundStyle(last.ok ? Color.secondary : Color.orange).padding(.leading, 34).lineLimit(2)
                } else {
                    Text("Hasn't run yet.").font(.caption).foregroundStyle(.secondary).padding(.leading, 34)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
