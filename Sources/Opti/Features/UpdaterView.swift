import SwiftUI
import AppKit

@MainActor @Observable
final class UpdaterModel {
    enum Phase { case idle, checking, ready }
    var phase: Phase = .idle
    var statuses: [AppUpdateStatus] = []
    var macOSUpdates: [String] = []
    var checkingMacOS = false
    var lastChecked: Date?

    var available: [(AppUpdateStatus, UpdateOffer)] {
        statuses.compactMap { s in if case .available(let o) = s.state { (s, o) } else { nil } }
    }
    var upToDate: [AppUpdateStatus] { statuses.filter { if case .upToDate = $0.state { true } else { false } } }
    var automatic: [(AppUpdateStatus, String)] {
        statuses.compactMap { s in if case .automatic(let why) = s.state { (s, why) } else { nil } }
    }
    var unknown: [AppUpdateStatus] {
        statuses.filter {
            switch $0.state { case .unknown, .failed: true
            default: false }
        }
    }
    var storeUpdates: Int { available.filter { $0.1.source == .appStore }.count }

    func check() {
        phase = .checking
        Task {
            let apps = await Task.detached(priority: .userInitiated) { AppInventory.list() }.value
            statuses = await UpdateChecker.check(apps)
            lastChecked = Date()
            phase = .ready
        }
        checkingMacOS = true
        Task {
            macOSUpdates = await Task.detached { UpdateChecker.macOSUpdates() }.value
            checkingMacOS = false
        }
    }
}

struct UpdaterView: View {
    @Bindable var model: UpdaterModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .updater, subtitle: subtitle) {
                if model.phase == .ready {
                    Button("Check Again", systemImage: "arrow.clockwise") { model.check() }
                }
            }
            switch model.phase {
            case .idle:
                ScanPrompt(section: .updater,
                           message: "See which of your apps have newer versions. Opti asks the App Store and each app's own update feed. Nothing is installed without you.",
                           button: "Check for Updates") { model.check() }
            case .checking:
                ScanningView(text: "Checking your apps for updates…")
            case .ready:
                content
            }
        }
    }

    var subtitle: String {
        guard model.phase == .ready else { return "Keep your apps up to date" }
        let n = model.available.count
        return n == 0 ? "All checkable apps are up to date" : "\(n) update\(n == 1 ? "" : "s") available"
    }

    var content: some View {
        ScrollView {
            VStack(spacing: 16) {
                macOSCard
                availableCard
                groupCard(title: "Up to date", count: model.upToDate.count, symbol: "checkmark.circle.fill", color: .green,
                          note: nil) {
                    ForEach(model.upToDate) { s in
                        AppLine(app: s.app, trailing: s.app.version ?? "")
                    }
                }
                groupCard(title: "Updates itself", count: model.automatic.count, symbol: "arrow.triangle.2.circlepath",
                          color: .blue, note: "These apps install their own updates, or macOS does it for them.") {
                    ForEach(model.automatic, id: \.0.id) { s, why in
                        AppLine(app: s.app, trailing: why)
                    }
                }
                groupCard(title: "Can't check", count: model.unknown.count, symbol: "questionmark.circle", color: .gray,
                          note: "These apps don't publish update information Opti can read. Check the developer's website or the app's own menu, usually under the app name → Check for Updates.") {
                    ForEach(model.unknown) { s in
                        AppLine(app: s.app, trailing: {
                            if case .failed(let why) = s.state { return why }
                            return s.app.version.map { "Version \($0)" } ?? ""
                        }())
                    }
                }
                Text("To check, Opti sends the IDs of your App Store apps to Apple's App Store, and contacts the update feed of apps that have one. It's the same information those apps and the App Store already use.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
    }

    @ViewBuilder var macOSCard: some View {
        if model.checkingMacOS {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Checking for macOS updates…").foregroundStyle(.secondary)
                Spacer()
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        } else if !model.macOSUpdates.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "apple.logo").font(.title2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS updates available").font(.headline)
                    ForEach(model.macOSUpdates, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Open Software Update") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!)
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.12)))
        }
    }

    var availableCard: some View {
        Card(title: "Updates available (\(model.available.count))") {
            if model.storeUpdates > 0 {
                Button("Open App Store Updates") {
                    NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
                }
                .buttonStyle(.borderedProminent).tint(Section.updater.tint)
            }
        } content: {
            if model.available.isEmpty {
                Label("No updates found for apps Opti can check.", systemImage: "checkmark.seal")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.available, id: \.0.id) { status, offer in
                UpdateRow(app: status.app, offer: offer)
                Divider()
            }
        }
    }

    func groupCard<Rows: View>(title: String, count: Int, symbol: String, color: Color, note: String?,
                               @ViewBuilder rows: @escaping () -> Rows) -> some View {
        Group {
            if count > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 0) {
                            if let note { Text(note).font(.caption).foregroundStyle(.secondary).padding(.bottom, 6) }
                            rows()
                        }
                        .padding(.top, 6)
                    } label: {
                        Label("\(title) (\(count))", systemImage: symbol).font(.headline).foregroundStyle(color)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
            }
        }
    }
}

struct AppLine: View {
    let app: InstalledApp
    let trailing: String
    var body: some View {
        HStack(spacing: 10) {
            FileIcon(url: app.url, size: 22)
            Text(app.name)
            Spacer()
            Text(trailing).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

struct UpdateRow: View {
    let app: InstalledApp
    let offer: UpdateOffer
    private let showNotes = State(initialValue: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                FileIcon(url: app.url, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline)
                    HStack(spacing: 6) {
                        Text(app.version ?? "?").foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        Text(offer.latest).fontWeight(.semibold)
                        Text(offer.source.rawValue).font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary))
                    }
                    .font(.callout).monospacedDigit()
                }
                Spacer()
                if offer.notes != nil {
                    Button(showNotes.wrappedValue ? "Hide Notes" : "What's New") { showNotes.wrappedValue.toggle() }
                        .buttonStyle(.borderless)
                } else if let notes = offer.notesURL {
                    Button("What's New") { NSWorkspace.shared.open(notes) }.buttonStyle(.borderless)
                }
                actions
            }
            if let requires = offer.requiresMacOS {
                Label("Needs macOS \(requires) or later. Update macOS first.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if showNotes.wrappedValue, let notes = offer.notes {
                Text(notes).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder var actions: some View {
        switch offer.source {
        case .appStore:
            Button("Update") { if let u = offer.actionURL { NSWorkspace.shared.open(u) } }
                .help("Opens this app's page in the App Store, where you can update it")
        case .developer:
            Button("Open App") { NSWorkspace.shared.open(app.url) }
                .help("Opens the app; it will offer to install the update")
            if let download = offer.actionURL {
                Button("Download") { NSWorkspace.shared.open(download) }
                    .help("Downloads the new version in your browser")
            }
        }
    }
}
