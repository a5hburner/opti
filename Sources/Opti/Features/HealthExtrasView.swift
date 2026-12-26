import SwiftUI
import AppKit
import Charts

@MainActor @Observable
final class HealthExtrasModel {
    var agents: [AgentUsage] = []
    var wake: [WakeReason] = []
    var history: [HistorySample] = HealthHistory.load()
    var span: TimeInterval = 3600
    var confirmEnd: AgentUsage?
    private let procs = ProcessList()
    private var timer: Timer?
    private var tick = 0

    /// Samples once a minute (and the agents and wake reasons every 5 seconds while Performance is open).
    func startHistory() {
        guard timer == nil else { return }
        record()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.record() } }
    }

    private func record() {
        Task {
            // Measured off the main thread: reading the processor needs a short pause between two samples.
            let sample = await Task.detached(priority: .utility) { () -> HistorySample in
                let stats = SystemStats()
                Thread.sleep(forTimeInterval: 0.5)
                let p: Int = switch SystemActivity.memoryPressure() { case .warning: 1; case .critical: 2; default: 0 }
                let thermal: Int = switch SystemActivity.thermalState { case .fair: 1; case .serious: 2; case .critical: 3; default: 0 }
                return HistorySample(t: Date(), cpu: stats.cpuUsage(), mem: SystemStats.memory().usedFraction, pressure: p,
                                     freeGB: Double(SystemStats.disk().available) / 1e9, thermal: thermal)
            }.value
            history.append(sample)
            history = HealthHistory.trim(history)
            tick += 1
            if tick % 10 == 1 { let h = history; Task.detached(priority: .background) { HealthHistory.save(h) } }
        }
    }

    func refreshLive() {
        _ = procs.sample()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.agents = AIAgents.usage(self.procs.sample())
            self.wake = WakeReasons.current()
        }
    }

    func quit(_ a: AgentUsage) {
        if let path = a.appPath, let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == path }) {
            app.terminate()
        } else {
            for pid in a.pids where pid != getpid() { kill(pid, SIGTERM) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refreshLive() }
    }
}

struct HealthExtrasCards: View {
    @Bindable var model: HealthExtrasModel
    let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 16) {
            historyCard
            HStack(alignment: .top, spacing: 16) { agentsCard; wakeCard }
        }
        .onAppear { model.refreshLive() }
        .onReceive(timer) { _ in model.refreshLive() }
    }

    var historyCard: some View {
        Card(title: "History") {
            Picker("", selection: $model.span) {
                Text("Hour").tag(3600.0); Text("Day").tag(86_400.0); Text("Week").tag(604_800.0)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
        } content: {
            let cpu = HealthHistory.series(model.history, span: model.span, buckets: 60) { $0.cpu * 100 }
            let mem = HealthHistory.series(model.history, span: model.span, buckets: 60) { $0.mem * 100 }
            if cpu.count < 2 {
                Text("Opti records a reading every minute while it's open. The graph fills in as it goes; a week is kept on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(cpu, id: \.0) { LineMark(x: .value("Time", $0.0), y: .value("%", $0.1), series: .value("", "Processor")).foregroundStyle(.indigo) }
                    ForEach(mem, id: \.0) { LineMark(x: .value("Time", $0.0), y: .value("%", $0.1), series: .value("", "Memory")).foregroundStyle(.purple) }
                }
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                .frame(height: 140)
                HStack(spacing: 16) {
                    Label("Processor", systemImage: "circle.fill").foregroundStyle(.indigo)
                    Label("Memory in use", systemImage: "circle.fill").foregroundStyle(.purple)
                }
                .font(.caption)
            }
        }
    }

    var agentsCard: some View {
        Card(title: "AI Agents") {
            Text("\(model.agents.count) running").font(.caption).foregroundStyle(.secondary)
        } content: {
            if model.agents.isEmpty {
                Text("No AI apps or agents are running.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.agents) { a in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.name).fontWeight(.medium)
                        Text("\(a.pids.count) process\(a.pids.count == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(String(format: "%.0f%%", a.cpu * 100)).monospacedDigit().foregroundStyle(.secondary)
                    Text(a.memory.bytesString).monospacedDigit().frame(width: 80, alignment: .trailing)
                    Button(a.appPath == nil ? "End…" : "Quit…") { model.confirmEnd = a }.buttonStyle(.borderless)
                }
            }
            Text("Each agent includes every helper process it started.").font(.caption2).foregroundStyle(.tertiary)
        }
        .confirmationDialog(model.confirmEnd.map { $0.appPath == nil ? "End the \($0.name) session?" : "Quit \($0.name)?" } ?? "",
                            isPresented: Binding(get: { model.confirmEnd != nil }, set: { if !$0 { model.confirmEnd = nil } })) {
            Button(model.confirmEnd?.appPath == nil ? "End Session" : "Quit", role: .destructive) {
                if let a = model.confirmEnd { model.quit(a) }
                model.confirmEnd = nil
            }
            Button("Cancel", role: .cancel) { model.confirmEnd = nil }
        } message: {
            Text("Any unfinished work in it may be lost.")
        }
    }

    var wakeCard: some View {
        Card(title: "What's keeping your Mac awake") {
            if model.wake.isEmpty {
                Text("Nothing is stopping your Mac from sleeping.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.wake) { w in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(w.app) is \(w.what)").fontWeight(.medium)
                    Text("For \(w.duration) · \(w.reason)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}
