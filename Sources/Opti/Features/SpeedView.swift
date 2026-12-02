import SwiftUI
import AppKit

@MainActor @Observable
final class SpeedModel {
    enum Tab: String, CaseIterable, Identifiable {
        case maintenance = "Maintenance"
        case startup = "Startup Items"
        var id: String { rawValue }
    }

    var tab: Tab = .maintenance

    // Maintenance
    var selected: Set<String> = Set(Maintenance.tasks.filter(\.selectedByDefault).map(\.id))
    var running = false
    var outcome: Maintenance.Outcome?
    var snapshotCount: Int?
    var lastRun: [String: Date] = SpeedModel.loadLastRun()

    // Startup items
    var openAtLogin: [String] = []
    var openAtLoginError: String?
    var agents: [LaunchAgent] = []
    var agentError: String?
    var busyAgent: URL?
    var loadedStartup = false

    var selectedTasks: [MaintenanceTask] { Maintenance.tasks.filter { selected.contains($0.id) } }
    var needsPassword: Bool { selectedTasks.contains(where: \.needsAdmin) }

    func appear() {
        if snapshotCount == nil {
            Task { snapshotCount = await Task.detached { Maintenance.localSnapshotCount() }.value }
        }
    }

    func runSelected() {
        let tasks = selectedTasks
        guard !tasks.isEmpty else { return }
        running = true
        outcome = nil
        Task {
            let o = await Task.detached(priority: .userInitiated) { Maintenance.run(tasks) }.value
            outcome = o
            let now = Date()
            for id in o.succeeded { lastRun[id] = now }
            UserDefaults.standard.set(lastRun.mapValues(\.timeIntervalSince1970), forKey: "maintenanceLastRun")
            running = false
            if o.succeeded.contains("snapshots") {
                snapshotCount = await Task.detached { Maintenance.localSnapshotCount() }.value
            }
        }
    }

    static func loadLastRun() -> [String: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: "maintenanceLastRun") as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    func loadStartup() {
        loadedStartup = true
        Task {
            let (listing, agents) = await Task.detached {
                (OpenAtLogin.list(), LoginItems.list())
            }.value
            openAtLogin = listing.names
            openAtLoginError = listing.error
            self.agents = agents
        }
    }

    func removeLoginItem(_ name: String) {
        Task {
            let ok = await Task.detached { OpenAtLogin.remove(name) }.value
            if !ok { openAtLoginError = "Couldn't remove \(name)." }
            loadStartup()
        }
    }

    func toggle(_ agent: LaunchAgent) {
        busyAgent = agent.url
        agentError = nil
        Task {
            let error: String? = await Task.detached {
                do { try LoginItems.setEnabled(agent, !agent.enabled); return nil }
                catch LoginItems.ToggleError.cancelled { return nil }
                catch { return "\(agent.label): \(error.localizedDescription)" }
            }.value
            agentError = error
            agents = await Task.detached { LoginItems.list() }.value
            busyAgent = nil
        }
    }
}

struct SpeedView: View {
    @Bindable var model: SpeedModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .speed, subtitle: "Tune-up tasks and what starts with your Mac") {
                Picker("", selection: $model.tab) {
                    ForEach(SpeedModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            }
            switch model.tab {
            case .maintenance: maintenance
            case .startup: startup
            }
        }
        .onAppear { model.appear() }
    }

    // MARK: Maintenance

    var maintenance: some View {
        VStack(spacing: 0) {
            if let o = model.outcome { MaintenanceBanner(outcome: o) { model.outcome = nil }.padding(.bottom, 8) }
            List {
                ForEach(Maintenance.tasks) { task in taskRow(task) }
            }
            .listStyle(.inset)
            HStack(spacing: 12) {
                if model.needsPassword {
                    Label("Some tasks will ask for your password", systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
                Button {
                    model.runSelected()
                } label: {
                    Text(model.selected.isEmpty ? "Run" : "Run \(model.selected.count) Task\(model.selected.count == 1 ? "" : "s")")
                        .frame(minWidth: 100)
                }
                .buttonStyle(.borderedProminent).tint(Section.speed.tint).controlSize(.large)
                .disabled(model.selected.isEmpty || model.running)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.bar)
        }
    }

    func taskRow(_ task: MaintenanceTask) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: Binding(
                get: { model.selected.contains(task.id) },
                set: { if $0 { model.selected.insert(task.id) } else { model.selected.remove(task.id) } }))
                .toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
            Image(systemName: task.symbol).font(.title3).frame(width: 28).foregroundStyle(Section.speed.tint)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(task.title).font(.headline)
                    if task.needsAdmin {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("Needs your password")
                    }
                    statusIcon(task)
                }
                Text(detail(task)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let caution = task.caution {
                    Label(caution, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(model.lastRun[task.id].map { "Last run \($0.relative)" } ?? "Never run")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
    }

    func detail(_ task: MaintenanceTask) -> String {
        guard task.id == "snapshots", let n = model.snapshotCount else { return task.detail }
        return task.detail + (n == 0 ? " There are none on this Mac right now." : " \(n) snapshot\(n == 1 ? "" : "s") on this Mac.")
    }

    @ViewBuilder func statusIcon(_ task: MaintenanceTask) -> some View {
        if let o = model.outcome {
            if o.succeeded.contains(task.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let why = o.failed[task.id] {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red).help(why)
            }
        }
    }

    // MARK: Startup items

    var startup: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: "Open at login") {
                    Button("Open Login Items Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                    }
                } content: {
                    Text("Apps that open when you log in. Removing one here doesn't uninstall it.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let e = model.openAtLoginError {
                        HStack {
                            Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                            Spacer()
                            Button("Try Again") { model.loadStartup() }
                        }
                    } else if model.openAtLogin.isEmpty {
                        Text("No apps open at login.").foregroundStyle(.secondary)
                    }
                    ForEach(model.openAtLogin, id: \.self) { name in
                        LoginItemRow(name: name) { model.removeLoginItem(name) }
                        Divider()
                    }
                }

                agentCard(title: "Your background items",
                          note: "Helpers that run in the background while you're logged in.",
                          scopes: [.user])
                agentCard(title: "System-wide background items",
                          note: "Helpers installed for every user, often updaters from Microsoft, Adobe, Zoom and others. Turning one off asks for your password and can be undone here anytime. Items from Apple can't be changed.",
                          scopes: [.systemAgent, .systemDaemon])
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .onAppear { if !model.loadedStartup { model.loadStartup() } }
    }

    func agentCard(title: String, note: String, scopes: [AgentScope]) -> some View {
        let items = model.agents.filter { scopes.contains($0.scope) }
        return Card(title: title) {
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = model.agentError, scopes.contains(where: { s in model.agents.contains { $0.scope == s } }) {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            if items.isEmpty { Text("None.").foregroundStyle(.secondary) }
            ForEach(items) { a in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(a.label).lineLimit(1).truncationMode(.middle)
                            if a.scope == .systemDaemon {
                                Text("daemon").font(.caption2).foregroundStyle(.secondary)
                                    .padding(.horizontal, 5).background(Capsule().fill(.quaternary))
                            }
                        }
                        if let p = a.program {
                            Text(p).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if model.busyAgent == a.url { ProgressView().controlSize(.small) }
                    Button { Finder.reveal(a.url) } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.borderless).help("Reveal in Finder")
                    if a.scope.needsAdmin { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.tertiary) }
                    Toggle("", isOn: Binding(get: { a.enabled }, set: { _ in model.toggle(a) }))
                        .toggleStyle(.switch).labelsHidden()
                        .disabled(a.isApple || model.busyAgent != nil)
                }
                .padding(.vertical, 3)
                Divider()
            }
        }
    }
}

struct LoginItemRow: View {
    let name: String
    let remove: () -> Void
    private let confirming = State(initialValue: false)

    var body: some View {
        HStack {
            Text(name)
            Spacer()
            Button("Remove") { confirming.wrappedValue = true }
                .confirmationDialog("Stop \(name) from opening at login?", isPresented: confirming.projectedValue) {
                    Button("Remove from Login Items", action: remove)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The app stays installed. You can add it back in System Settings → General → Login Items.")
                }
        }
        .padding(.vertical, 3)
    }
}

struct MaintenanceBanner: View {
    let outcome: Maintenance.Outcome
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(message).font(.callout.weight(.semibold))
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.borderless)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.6)))
        .padding(.horizontal, 20)
    }

    var icon: String { outcome.failed.isEmpty && !outcome.cancelled ? "checkmark.seal.fill" : "exclamationmark.triangle.fill" }
    var color: Color { outcome.failed.isEmpty && !outcome.cancelled ? .green : .orange }
    var message: String {
        var parts = ["\(outcome.succeeded.count) task\(outcome.succeeded.count == 1 ? "" : "s") done"]
        if !outcome.failed.isEmpty { parts.append("\(outcome.failed.count) failed (hover the red icon for details)") }
        if outcome.cancelled { parts.append("password tasks skipped because the prompt was cancelled") }
        return parts.joined(separator: " · ")
    }
}
