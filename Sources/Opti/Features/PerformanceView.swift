import SwiftUI
import Charts

@MainActor @Observable
final class PerformanceModel {
    var cpu: Double = 0
    var cpuHistory: [Double] = Array(repeating: 0, count: 60)
    var memory = SystemStats.memory()
    var memHistory: [Double] = Array(repeating: 0, count: 60)
    var disk = SystemStats.disk()
    var processes: [ProcessSample] = []
    var sortByCPU = false

    var pressure: MemoryPressure = .unknown
    var swap: SwapStats?
    var thermal: ProcessInfo.ThermalState = .nominal
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var netDown: Double = 0
    var netUp: Double = 0
    var diskHistory: [Double] = Array(repeating: 0, count: 60)
    var netHistory: [Double] = Array(repeating: 0, count: 60)
    private var meters = (diskRead: RateMeter(), diskWrite: RateMeter(), netDown: RateMeter(), netUp: RateMeter())

    private let stats = SystemStats()
    private let procs = ProcessList()
    private var timer: Timer?

    var topProcesses: [ProcessSample] {
        Array(processes.sorted { sortByCPU ? $0.cpu > $1.cpu : $0.memory > $1.memory }.prefix(12))
    }

    func start() {
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func tick() {
        cpu = stats.cpuUsage()
        memory = SystemStats.memory()
        disk = SystemStats.disk()
        cpuHistory = Array((cpuHistory + [cpu]).suffix(60))
        memHistory = Array((memHistory + [memory.usedFraction]).suffix(60))
        processes = procs.sample()

        pressure = SystemActivity.memoryPressure()
        swap = SystemActivity.swap()
        thermal = SystemActivity.thermalState
        let d = SystemActivity.diskBytes(), n = SystemActivity.networkBytes()
        diskRead = meters.diskRead.rate(d.read); diskWrite = meters.diskWrite.rate(d.written)
        netDown = meters.netDown.rate(n.received); netUp = meters.netUp.rate(n.sent)
        diskHistory = Array((diskHistory + [diskRead + diskWrite]).suffix(60))
        netHistory = Array((netHistory + [netDown + netUp]).suffix(60))
    }

    func quit(_ p: ProcessSample, force: Bool) {
        ProcessList.terminate(p.pid, force: force)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.tick() }
    }

}

struct PerformanceView: View {
    @Bindable var model: PerformanceModel

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                FeatureHeader(section: .performance, subtitle: "Up for \(uptime)") { EmptyView() }
                    .padding(.horizontal, -20)
                HStack(spacing: 16) {
                    GaugeCard(title: "CPU", value: model.cpu, detail: "\(SystemStats.coreCount) cores",
                              history: model.cpuHistory, tint: .indigo)
                    GaugeCard(title: "Memory", value: model.memory.usedFraction,
                              detail: "\(model.memory.used.bytesString) of \(model.memory.total.bytesString)",
                              history: model.memHistory, tint: .purple)
                    GaugeCard(title: "Disk", value: model.disk.usedFraction,
                              detail: "\(model.disk.available.bytesString) free", history: nil, tint: .blue)
                }
                HStack(alignment: .top, spacing: 16) {
                    pressureCard
                    thermalCard
                    RateCard(title: "Disk Activity", tint: .teal, history: model.diskHistory,
                             rows: [("arrow.down.doc", "Read", model.diskRead), ("arrow.up.doc", "Write", model.diskWrite)])
                    RateCard(title: "Network", tint: .blue, history: model.netHistory,
                             rows: [("arrow.down", "Download", model.netDown), ("arrow.up", "Upload", model.netUp)])
                }
                BalanceCard(model: AppModels.shared.balance)
                HealthExtrasCards(model: AppModels.shared.healthExtras)
                memoryBreakdown
                processTable
                Label("To manage what starts with your Mac, use Speed Up → Startup Items.", systemImage: "bolt")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    var pressureCard: some View {
        let (text, color, note): (String, Color, String) = switch model.pressure {
        case .normal: ("Normal", .green, "Apps have the memory they need.")
        case .warning: ("Elevated", .orange, "macOS is compressing and swapping to keep up. Closing big apps or browser tabs will help.")
        case .critical: ("High", .red, "Your Mac is short on memory and will feel slow. Quit apps you aren't using.")
        case .unknown: ("Unknown", .gray, "Couldn't read memory pressure.")
        }
        let swapText = model.swap.map { $0.used == 0 ? "No swap used" : "Swap used: \($0.used.bytesString)" } ?? "Swap: unknown"
        return StatusCard(title: "Memory Pressure", status: text, color: color, detail: swapText, note: note)
    }

    var thermalCard: some View {
        let (text, color, note): (String, Color, String) = switch model.thermal {
        case .nominal: ("Normal", .green, "Running at full speed.")
        case .fair: ("Warm", .yellow, "Slightly warm. Full speed for now.")
        case .serious: ("Hot", .orange, "macOS is slowing the chip to cool down. Check that the vents aren't blocked.")
        case .critical: ("Critical", .red, "Heavily slowed to prevent overheating. Quit heavy apps and let it cool.")
        @unknown default: ("Unknown", .gray, "Couldn't read the thermal state.")
        }
        return StatusCard(title: "Temperature", status: text, color: color,
                          detail: model.thermal == .nominal || model.thermal == .fair ? "No slowdown" : "Slowing down",
                          note: note)
    }

    var uptime: String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .abbreviated
        return f.string(from: SystemStats.uptime) ?? ""
    }

    var memoryBreakdown: some View {
        let m = model.memory
        let parts: [(String, UInt64, Color)] = [("App", m.app, .purple), ("Wired", m.wired, .orange),
                                                ("Compressed", m.compressed, .pink), ("Cached files", m.cached, .gray)]
        return Card(title: "Memory breakdown") {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { p in
                        RoundedRectangle(cornerRadius: 3).fill(p.2.gradient)
                            .frame(width: max(2, geo.size.width * CGFloat(p.1) / CGFloat(max(m.total, 1))))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            HStack(spacing: 18) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 6) {
                        Circle().fill(p.2).frame(width: 8, height: 8)
                        Text(p.0).foregroundStyle(.secondary)
                        Text(p.1.bytesString).monospacedDigit()
                    }.font(.caption)
                }
                Spacer()
            }
            Text("Cached files are released automatically when apps need memory — high usage there is normal.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    var processTable: some View {
        Card(title: "Top processes") {
            Picker("", selection: $model.sortByCPU) {
                Text("By Memory").tag(false)
                Text("By CPU").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200)
        } content: {
            VStack(spacing: 0) {
                ForEach(model.topProcesses) { p in
                    HStack {
                        Text(p.name).lineLimit(1)
                        if !p.isMine { Text("system").font(.caption2).foregroundStyle(.tertiary) }
                        Spacer()
                        Text(String(format: "%.1f%%", p.cpu * 100)).monospacedDigit().frame(width: 70, alignment: .trailing)
                            .foregroundStyle(model.sortByCPU ? .primary : .secondary)
                        Text(p.memory.bytesString).monospacedDigit().frame(width: 90, alignment: .trailing)
                            .foregroundStyle(model.sortByCPU ? .secondary : .primary)
                        Menu {
                            Button("Quit") { model.quit(p, force: false) }
                            Button("Force Quit", role: .destructive) { model.quit(p, force: true) }
                        } label: { Image(systemName: "xmark.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30)
                        .disabled(!p.isMine || p.pid == getpid())
                    }
                    .padding(.vertical, 5)
                    Divider()
                }
            }
        }
    }
}

struct Card<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(title).font(.headline); Spacer(); accessory }
            content
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }
}

extension Card where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = EmptyView()
        self.content = content()
    }
}

struct GaugeCard: View {
    let title: String
    let value: Double
    let detail: String
    let history: [Double]?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("\(Int((value * 100).rounded()))%").font(.title2.weight(.bold)).monospacedDigit()
                    .foregroundStyle(value > 0.85 ? .red : tint)
            }
            if let history {
                Chart(Array(history.enumerated()), id: \.offset) { i, v in
                    AreaMark(x: .value("t", i), y: .value("v", v))
                        .foregroundStyle(tint.opacity(0.25).gradient)
                    LineMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(tint)
                }
                .chartYScale(domain: 0...1)
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(height: 60)
            } else {
                ProgressView(value: value).tint(tint).frame(height: 60)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }
}

/// A card with a colored status word, a detail line and a short explanation.
struct StatusCard: View {
    let title: String
    let status: String
    let color: Color
    let detail: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(status).font(.title2.weight(.bold)).foregroundStyle(color)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(note).font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }
}

/// A card showing two live transfer speeds and a sparkline of their total.
struct RateCard: View {
    let title: String
    let tint: Color
    let history: [Double]
    let rows: [(String, String, Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(rows, id: \.1) { symbol, label, rate in
                HStack(spacing: 6) {
                    Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
                    Text(label).foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.speed(rate)).monospacedDigit().fontWeight(.semibold)
                }
                .font(.callout)
            }
            Chart(Array(history.enumerated()), id: \.offset) { i, v in
                AreaMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(tint.opacity(0.25).gradient)
                LineMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(tint)
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .frame(height: 40)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        Int64(bytesPerSecond).bytesString + "/s"
    }
}
