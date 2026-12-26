import SwiftUI
import AppKit
import Combine

@main
struct OptiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Opti", id: "main") {
            RootView()
                .frame(minWidth: 940, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra("Opti", systemImage: "gauge.with.dots.needle.67percent") {
            MenuBarPanel(model: AppModels.shared.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running from `swift run` has no bundle; make sure we still get a Dock icon and focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        GlobalHotKey.shared.register()
        Task { @MainActor in
            AppModels.shared.routines.start()
            AppActivity.shared.start()
            AppModels.shared.care.start()
            ClipboardMonitor.shared.start()
            SnippetExpander.shared.start()
            AppModels.shared.healthExtras.startHistory()
            // App data held for more than 30 days goes to the Trash.
            Task.detached(priority: .background) { Holding.expire() }
        }
    }
    // Opti stays in the menu bar after its window is closed; Quit is in the menu bar panel and the app menu.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum Section: String, CaseIterable, Identifiable {
    case agent = "Agent"
    case home = "Home"
    case routines = "Routines"
    case health = "Health"
    case junk = "System Junk"
    case large = "Large & Old Files"
    case uninstaller = "Uninstaller"
    case updater = "Updater"
    case performance = "Performance"
    case speed = "Speed Up"
    case toolbox = "Toolbox"
    case protection = "Protection"
    case trust = "Trust Check"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .agent: "text.bubble"
        case .home: "house"
        case .routines: "clock.arrow.2.circlepath"
        case .health: "heart.text.square"
        case .junk: "sparkles"
        case .large: "doc.viewfinder"
        case .uninstaller: "trash.square"
        case .updater: "arrow.down.app"
        case .performance: "gauge.with.dots.needle.67percent"
        case .speed: "bolt"
        case .toolbox: "wrench.and.screwdriver"
        case .protection: "checkmark.shield"
        case .trust: "person.badge.shield.checkmark"
        }
    }
    var tint: Color {
        switch self {
        case .agent: .blue
        case .home: .brown
        case .routines: .purple
        case .health: .red
        case .junk: .teal
        case .large: .orange
        case .uninstaller: .pink
        case .updater: .mint
        case .performance: .indigo
        case .speed: .orange
        case .toolbox: .cyan
        case .protection: .green
        case .trust: .mint
        }
    }
}

/// Which screen is showing; any screen can send you to another.
@MainActor @Observable
final class Router {
    var section: Section? = .agent
    func go(_ name: String) { if let s = Section(rawValue: name) { section = s } }
}

@MainActor
final class AppModels {
    static let shared = AppModels()
    let router = Router()
    let agent = AgentModel()
    let home = HomeModel()
    let health = HealthModel()
    let routines = RoutinesModel()
    let menuBar = MenuBarModel()
    let balance = BalanceModel()
    let care = CareMonitor()
    let launcherSettings = LauncherSettingsModel()
    let healthExtras = HealthExtrasModel()
    let junk = JunkModel()
    let large = LargeFilesModel()
    let apps = UninstallerModel()
    let updater = UpdaterModel()
    let perf = PerformanceModel()
    let speed = SpeedModel()
    let toolbox = ToolboxModel()
    let protection = ProtectionModel()
    let trust = TrustModel()
}

struct RootView: View {
    // `State` is used as a plain DynamicProperty: the @State macro plugin ships only with full Xcode.
    private let models = AppModels.shared
    @Bindable private var router = AppModels.shared.router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(selection: $router.section) {
                ForEach(Section.allCases) { s in
                    Label { Text(s.rawValue) } icon: {
                        Image(systemName: s.symbol).foregroundStyle(s.tint)
                    }
                    .tag(s)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) { DiskFooter() }
            .onAppear {
                let open = openWindow
                GlobalHotKey.shared.action = { MenuBarModel.show(.agent, openWindow: open) }
            }
        } detail: {
            switch router.section ?? .agent {
            case .agent: AgentView(model: models.agent)
            case .home: HomeView(model: models.home)
            case .routines: RoutinesView(model: models.routines)
            case .health: HealthView(model: models.health)
            case .junk: JunkView(model: models.junk)
            case .large: LargeFilesView(model: models.large)
            case .uninstaller: UninstallerView(model: models.apps)
            case .updater: UpdaterView(model: models.updater)
            case .performance: PerformanceView(model: models.perf)
            case .speed: SpeedView(model: models.speed)
            case .toolbox: ToolboxView(model: models.toolbox)
            case .protection: ProtectionView(model: models.protection)
            case .trust: TrustView(model: models.trust)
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
