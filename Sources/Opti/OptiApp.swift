import SwiftUI
import AppKit
import Combine

@main
struct OptiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Opti") {
            RootView()
                .frame(minWidth: 940, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running from `swift run` has no bundle; make sure we still get a Dock icon and focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum Section: String, CaseIterable, Identifiable {
    case junk = "System Junk"
    case large = "Large & Old Files"
    case uninstaller = "Uninstaller"
    case updater = "Updater"
    case performance = "Performance"
    case speed = "Speed Up"
    case toolbox = "Toolbox"
    case protection = "Protection"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .junk: "sparkles"
        case .large: "doc.viewfinder"
        case .uninstaller: "trash.square"
        case .updater: "arrow.down.app"
        case .performance: "gauge.with.dots.needle.67percent"
        case .speed: "bolt"
        case .toolbox: "wrench.and.screwdriver"
        case .protection: "checkmark.shield"
        }
    }
    var tint: Color {
        switch self {
        case .junk: .teal
        case .large: .orange
        case .uninstaller: .pink
        case .updater: .mint
        case .performance: .indigo
        case .speed: .orange
        case .toolbox: .cyan
        case .protection: .green
        }
    }
}

@MainActor
final class AppModels {
    static let shared = AppModels()
    let junk = JunkModel()
    let large = LargeFilesModel()
    let apps = UninstallerModel()
    let updater = UpdaterModel()
    let perf = PerformanceModel()
    let speed = SpeedModel()
    let toolbox = ToolboxModel()
    let protection = ProtectionModel()
}

struct RootView: View {
    // `State` is used as a plain DynamicProperty: the @State macro plugin ships only with full Xcode.
    private let section = State<Section?>(initialValue: .junk)
    private let models = AppModels.shared

    var body: some View {
        NavigationSplitView {
            List(selection: section.projectedValue) {
                ForEach(Section.allCases) { s in
                    Label { Text(s.rawValue) } icon: {
                        Image(systemName: s.symbol).foregroundStyle(s.tint)
                    }
                    .tag(s)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) { DiskFooter() }
        } detail: {
            switch section.wrappedValue ?? .junk {
            case .junk: JunkView(model: models.junk)
            case .large: LargeFilesView(model: models.large)
            case .uninstaller: UninstallerView(model: models.apps)
            case .updater: UpdaterView(model: models.updater)
            case .performance: PerformanceView(model: models.perf)
            case .speed: SpeedView(model: models.speed)
            case .toolbox: ToolboxView(model: models.toolbox)
            case .protection: ProtectionView(model: models.protection)
            }
        }
    }
}

/// Small disk-usage meter pinned to the bottom of the sidebar.
struct DiskFooter: View {
    private let disk = State(initialValue: SystemStats.disk())
    let timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        let d = disk.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "internaldrive")
                Text("Macintosh HD").font(.caption.weight(.semibold))
                Spacer()
            }
            ProgressView(value: d.usedFraction).tint(d.usedFraction > 0.9 ? .red : .accentColor)
            Text("\(d.available.bytesString) free of \(d.total.bytesString)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .onReceive(timer) { _ in self.disk.wrappedValue = SystemStats.disk() }
    }
}
