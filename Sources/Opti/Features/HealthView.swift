import SwiftUI
import AppKit

@MainActor @Observable
final class HealthModel {
    enum Phase: Equatable { case idle, checking, report, fixing, fixed }
    var phase: Phase = .idle
    var report: HealthReport?
    var progress = ""
    var ticked: Set<String> = []
    var fixSummary: [String] = []
    var scoreBefore: Int?
    var recordID: UUID?
    var undone = false
    var confirming = false

    var score: Int? { report?.score }
    var tickedItems: [FixItem] { report?.fixes.filter { ticked.contains($0.id) } ?? [] }
    var tickedSize: Int64 { tickedItems.reduce(0) { $0 + $1.size } }

    func loadQuick() {
        guard report == nil else { return }
        Task {
            let r = await Task.detached(priority: .userInitiated) { HealthChecker.quick() }.value
            if report == nil { report = r }
        }
    }

    func runCheckup() {
        phase = .checking
        fixSummary = []
        recordID = nil
        undone = false
        Task {
            let r = await HealthChecker.full { area in Task { @MainActor in self.progress = area } }
            report = r
            ticked = Set(r.fixes.filter(\.tickedByDefault).map(\.id))
            phase = .report
        }
    }

    func fix() {
        let items = tickedItems
        scoreBefore = report?.score
        phase = .fixing
        Task {
            let (summary, undo) = await Task.detached { HealthChecker.fix(items) }.value
            fixSummary = summary
            if !undo.isEmpty {
                let record = AgentRecord(request: "Full Checkup: Review and Fix", date: Date(), summary: summary, undo: undo)
                var records = AgentJournal.load()
                records.append(record)
                AgentJournal.save(records)
                AppModels.shared.agent.records = records
                recordID = record.id
            }
            // Read the Mac again so the score reflects what changed.
            let fresh = await HealthChecker.full { area in Task { @MainActor in self.progress = area } }
            report = fresh
            ticked = Set(fresh.fixes.filter(\.tickedByDefault).map(\.id))
            phase = .fixed
        }
    }

    func undo() {
        guard let id = recordID else { return }
        AppModels.shared.agent.undo(id)
        undone = true
        fixSummary.append("Undone: everything was put back.")
    }
}

struct HealthView: View {
    @Bindable var model: HealthModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    FeatureHeader(section: .health, subtitle: model.report?.sentence ?? "Checking your Mac…") {
                        if model.phase != .checking && model.phase != .fixing {
                            Button(model.report?.full == true ? "Check Again" : "Run Full Checkup", systemImage: "stethoscope") { model.runCheckup() }
                                .buttonStyle(.borderedProminent).tint(Section.health.tint)
                        }
                    }
                    .padding(.horizontal, -20)
                    scoreCard
                    areaGrid
                    CareCard(care: AppModels.shared.care)
                    switch model.phase {
                    case .checking, .fixing:
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(model.phase == .fixing ? "Fixing, then checking again… \(model.progress)" : "Checking \(model.progress)…")
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    case .report, .fixed:
                        if !model.fixSummary.isEmpty { fixedCard }
                        if let r = model.report { reportView(r) }
                    case .idle:
                        if let r = model.report { findingsList("Needs attention", r.needsAttention, color: .orange) }
                        Text("Full Checkup also looks for junk, old installers, big old videos, startup items left by deleted apps, and updates. Nothing changes until you say yes.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
            if model.phase == .report, !(model.report?.fixes.isEmpty ?? true) { fixBar }
        }
        .onAppear { model.loadQuick() }
    }

    // MARK: Score

    var scoreCard: some View {
        HStack(spacing: 24) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 12)
                Circle().trim(from: 0, to: CGFloat(model.score ?? 0) / 100)
                    .stroke(scoreColor.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(model.score.map(String.init) ?? "–").font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("of 100").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 120, height: 120)
            VStack(alignment: .leading, spacing: 6) {
                Text(headline).font(.title2.weight(.semibold))
                Text(model.report?.sentence ?? "").foregroundStyle(.secondary)
                if let before = model.scoreBefore, let now = model.score, model.phase == .fixed, now != before {
                    Text("Score \(before) → \(now) after fixing.").font(.callout).foregroundStyle(.green)
                }
                if let r = model.report, !r.full {
                    Text("Quick check. Run Full Checkup for updates, junk and old files.").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 16).fill(.background.secondary))
    }

    var scoreColor: Color {
        guard let s = model.score else { return .gray }
        return s >= 85 ? .green : s >= 65 ? .orange : .red
    }

    var headline: String {
        guard let s = model.score else { return "Checking…" }
        return s >= 85 ? "Healthy" : s >= 65 ? "A few things to look at" : "Needs attention"
    }

    var areaGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            ForEach(HealthArea.allCases, id: \.self) { area in
                let state = model.report?.state(of: area)
                let hasData = model.report?.findings.contains { $0.area == area } ?? false
                HStack(spacing: 10) {
                    Image(systemName: area.symbol).font(.title3).frame(width: 26)
                        .foregroundStyle(hasData ? color(state ?? .good) : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(area.rawValue).font(.headline)
                        Text(hasData ? label(state ?? .good) : "Checked in Full Checkup").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
            }
        }
    }

    func color(_ s: Severity) -> Color { [.good: .green, .info: .blue, .warning: .orange, .critical: .red][s]! }
    func label(_ s: Severity) -> String { [.good: "Good", .info: "Fine, with a note", .warning: "Worth a look", .critical: "Important"][s]! }

    // MARK: Report

    @ViewBuilder func reportView(_ r: HealthReport) -> some View {
        findingsList("Needs attention", r.needsAttention, color: .orange)
        if !r.fixes.isEmpty { fixList(r) }
        findingsList("Notes", r.notes, color: .blue)
        DisclosureGroup("All good (\(r.good.count))") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(r.good) { f in
                    Label { Text("\(f.title). ").fontWeight(.medium) + Text(f.detail).foregroundStyle(.secondary) } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .font(.callout)
                }
            }
            .padding(.top, 6)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }

    @ViewBuilder func findingsList(_ title: String, _ findings: [HealthFinding], color: Color) -> some View {
        if !findings.isEmpty {
            Card(title: "\(title) (\(findings.count))") {
                ForEach(findings) { f in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: f.area.symbol).foregroundStyle(self.color(f.severity)).frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(f.title).font(.headline)
                                if f.severity == .critical {
                                    Text("Important").font(.caption2.weight(.semibold)).foregroundStyle(.red)
                                        .padding(.horizontal, 6).background(Capsule().fill(Color.red.opacity(0.12)))
                                }
                            }
                            Text(f.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if let action = f.action, let t = f.actionTitle {
                            Button(t) { perform(action) }
                        }
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        }
    }

    func perform(_ action: HealthFinding.Action) {
        switch action {
        case .openURL(let s): if let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .openSection(let name): AppModels.shared.router.go(name)
        }
    }

    func fixList(_ r: HealthReport) -> some View {
        let safe = r.fixes.filter { !$0.ownFiles }, own = r.fixes.filter(\.ownFiles)
        return Card(title: "Space you can get back") {
            if !safe.isEmpty {
                Text("Ready to clear safely").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(safe) { fixRow($0) }
            }
            if !own.isEmpty {
                Text("Your own files: yours to decide").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                ForEach(own) { fixRow($0) }
            }
            Text("Everything goes to the Trash or is turned off, and Undo puts it back.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    func fixRow(_ item: FixItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { model.ticked.contains(item.id) },
                                     set: { if $0 { model.ticked.insert(item.id) } else { model.ticked.remove(item.id) } }))
                .toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).fontWeight(.medium)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if item.size > 0 { Text(item.size.bytesString).monospacedDigit().foregroundStyle(.secondary) }
            if case .trash(let urls) = item.kind, let first = urls.first {
                Button { Finder.reveal(first) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                    .help("Show in Finder")
            }
        }
        .padding(.vertical, 3)
    }

    var fixBar: some View {
        HStack {
            Text(model.tickedItems.isEmpty ? "Nothing ticked" : "\(model.tickedItems.count) item\(model.tickedItems.count == 1 ? "" : "s")\(model.tickedSize > 0 ? " · \(model.tickedSize.bytesString)" : "")")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Review and Fix") { model.confirming = true }
                .buttonStyle(.borderedProminent).tint(Section.health.tint).controlSize(.large)
                .disabled(model.tickedItems.isEmpty)
                .confirmationDialog("Fix \(model.tickedItems.count) item\(model.tickedItems.count == 1 ? "" : "s")?",
                                    isPresented: $model.confirming, titleVisibility: .visible) {
                    Button("Fix") { model.fix() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(model.tickedItems.map { "• \($0.title)\($0.size > 0 ? " (\($0.size.bytesString))" : "")" }.joined(separator: "\n")
                         + "\n\nFiles go to the Trash and startup items are turned off. Undo puts everything back.")
                }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    var fixedCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Done", systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(.green)
            ForEach(model.fixSummary, id: \.self) { Text($0).font(.callout) }
            if model.recordID != nil && !model.undone {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.green.opacity(0.1)))
    }
}
