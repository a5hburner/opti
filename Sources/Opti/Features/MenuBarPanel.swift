import SwiftUI
import AppKit
import Carbon.HIToolbox

@MainActor @Observable
final class MenuBarModel {
    var cpu: Double = 0
    var memory = SystemStats.memory()
    var pressure: MemoryPressure = .unknown
    var disk = SystemStats.disk()
    var thermal: ProcessInfo.ThermalState = .nominal
    var query = ""
    var results: [URL] = []
    var searching = false
    var downloads: [URL] = []
    var ask = ""
    private let stats = SystemStats()
    private var timer: Timer?
    private var searchTask: Task<Void, Never>?

    func start() {
        refresh()
        downloads = Self.recentDownloads()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        cpu = stats.cpuUsage()
        memory = SystemStats.memory()
        pressure = SystemActivity.memoryPressure()
        disk = SystemStats.disk()
        thermal = SystemActivity.thermalState
    }

    /// Spotlight search by file name, in your home folder, as you type.
    func search() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)        // wait for typing to pause
            if Task.isCancelled { return }
            let found = await Task.detached {
                Shell.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), "-name", q]).output
                    .split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
                    .filter { !$0.path.contains("/Library/") && !$0.path.contains("/.") }
                    .prefix(12)
            }.value
            if Task.isCancelled { return }
            results = Array(found)
            searching = false
        }
    }

    static func recentDownloads() -> [URL] {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        func added(_ u: URL) -> Date {
            let v = try? u.resourceValues(forKeys: Set(keys))
            return v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast
        }
        return Array(files.sorted { added($0) > added($1) }.prefix(10))
    }

    /// Brings the main window forward on a screen, opening one if it was closed.
    static func show(_ section: Section, openWindow: OpenWindowAction) {
        AppModels.shared.router.section = section
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

struct MenuBarPanel: View {
    @Bindable var model: MenuBarModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            glance
            Divider()
            TextField("Find a file…", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .onChange(of: model.query) { _, _ in model.search() }
            if !model.query.isEmpty { searchResults } else { recentDownloads }
            Divider()
            HStack {
                TextField("Ask Opti to do something…", text: $model.ask)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { askAgent() }
                Button { askAgent() } label: { Image(systemName: "arrow.up.circle.fill") }
                    .buttonStyle(.borderless).disabled(model.ask.isEmpty)
            }
            HStack {
                Button("Balance") {
                    AppModels.shared.balance.balance()
                    MenuBarModel.show(.performance, openWindow: openWindow)
                }
                .help("Balance the Load: move heavy background work to the low-power cores")
                Button("Full Checkup") {
                    MenuBarModel.show(.health, openWindow: openWindow)
                    AppModels.shared.health.runCheckup()
                }
                Toggle("Keep Awake", isOn: Binding(get: { KeepAwake.shared.isOn },
                                                    set: { on in if on { KeepAwake.shared.start(keepDisplayOn: false, minutes: 60) } else { KeepAwake.shared.stop() } }))
                    .toggleStyle(.button)
                    .help("Keeps your Mac awake for an hour")
                Spacer()
                Button("Open Opti") { MenuBarModel.show(.agent, openWindow: openWindow) }
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit Opti")
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    func askAgent() {
        let text = model.ask
        guard !text.isEmpty else { return }
        model.ask = ""
        MenuBarModel.show(.agent, openWindow: openWindow)
        AppModels.shared.agent.submit(text)
    }

    var glance: some View {
        let pressureText: (String, Color) = switch model.pressure {
        case .normal: ("Normal", .green); case .warning: ("Elevated", .orange); case .critical: ("High", .red); case .unknown: ("–", .gray)
        }
        let hot = model.thermal == .serious || model.thermal == .critical
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                stat("Processor", "\(Int(model.cpu * 100))%", model.cpu > 0.85 ? .red : .primary)
                stat("Memory", pressureText.0, pressureText.1)
            }
            GridRow {
                stat("Disk", "\(model.disk.available.bytesString) free", model.disk.usedFraction > 0.9 ? .orange : .primary)
                stat("Temperature", hot ? "Hot" : model.thermal == .fair ? "Warm" : "Normal", hot ? .red : .green)
            }
        }
    }

    func stat(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).foregroundStyle(color).monospacedDigit()
        }
        .frame(minWidth: 150, alignment: .leading)
    }

    var searchResults: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.searching && model.results.isEmpty { ProgressView().controlSize(.small) }
            else if model.results.isEmpty { Text("No files named like that.").font(.callout).foregroundStyle(.secondary) }
            ForEach(model.results, id: \.self) { fileRow($0) }
        }
    }

    var recentDownloads: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent downloads").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if model.downloads.isEmpty { Text("Nothing in Downloads.").font(.callout).foregroundStyle(.secondary) }
            ForEach(model.downloads, id: \.self) { fileRow($0) }
        }
    }

    func fileRow(_ url: URL) -> some View {
        HStack(spacing: 8) {
            FileIcon(url: url, size: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { Finder.reveal(url) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Show in Finder")
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help("Double-click to open, or drag into another app")
    }
}

/// Global shortcuts: ⌃⌥Space brings Opti forward on the Agent screen, ⌥Space opens the launcher.
/// Carbon hotkeys need no extra permission.
final class GlobalHotKey {
    static let shared = GlobalHotKey()
    private var refs: [EventHotKeyRef?] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var installed = false
    var action: () -> Void {
        get { actions[1] ?? {} }
        set { actions[1] = newValue }
    }

    func register() {
        install()
        add(id: 1, key: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
        add(id: 2, key: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        actions[2] = { Task { @MainActor in LauncherController.shared.toggle() } }
        setWindowKeys(UserDefaults.standard.bool(forKey: "windowKeysEnabled"))
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let which = id.id
            DispatchQueue.main.async { GlobalHotKey.shared.actions[which]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private var byID: [UInt32: EventHotKeyRef] = [:]

    private func add(id: UInt32, key: UInt32, modifiers: UInt32) {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: OSType(0x4F505449), id: id), GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
        if let ref { byID[id] = ref }
    }

    private func remove(id: UInt32) {
        if let ref = byID.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    /// ⌃⌥← left half, ⌃⌥→ right half, ⌃⌥↑ fill the screen, ⌃⌥↓ center. Off until turned on.
    func setWindowKeys(_ on: Bool) {
        install()
        let keys: [(UInt32, Int, WindowSnap)] = [(10, kVK_LeftArrow, .leftHalf), (11, kVK_RightArrow, .rightHalf),
                                                 (12, kVK_UpArrow, .maximize), (13, kVK_DownArrow, .center)]
        for (id, key, snap) in keys {
            remove(id: id)
            guard on else { continue }
            add(id: id, key: UInt32(key), modifiers: UInt32(controlKey | optionKey))
            actions[id] = {
                Task { @MainActor in
                    guard WindowSnap.trusted else { WindowSnap.requestTrust(); return }
                    if let app = NSWorkspace.shared.frontmostApplication { snap.apply(to: app) }
                }
            }
        }
    }
}
