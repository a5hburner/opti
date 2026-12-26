import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Clipboard history (off until turned on)

@MainActor @Observable
final class ClipboardMonitor {
    static let shared = ClipboardMonitor()
    var enabled = UserDefaults.standard.bool(forKey: "clipboardHistoryEnabled")
    var keepDays = UserDefaults.standard.object(forKey: "clipboardKeepDays") as? Int ?? 30
    var entries: [ClipEntry] = []
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    /// Set while Opti itself writes to the clipboard, so its own pastes aren't recorded.
    var ignoreNext = false

    func start() {
        guard enabled else { return }
        entries = ClipboardStore.prune(ClipboardStore.load(), days: keepDays)
        lastChange = NSPasteboard.general.changeCount
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "clipboardHistoryEnabled")
        if on { start() } else { timer?.invalidate(); timer = nil; entries = []; ClipboardStore.wipe() }
    }

    func setKeepDays(_ d: Int) {
        keepDays = d
        UserDefaults.standard.set(d, forKey: "clipboardKeepDays")
        entries = ClipboardStore.prune(entries, days: d)
        try? ClipboardStore.save(entries)
    }

    func clear() {
        entries = entries.filter(\.pinned)
        try? ClipboardStore.save(entries)
    }

    func togglePin(_ e: ClipEntry) {
        guard let i = entries.firstIndex(of: e) else { return }
        entries[i].pinned.toggle()
        try? ClipboardStore.save(entries)
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        if ignoreNext { ignoreNext = false; return }
        guard let entry = ClipboardStore.capture(pb, app: NSWorkspace.shared.frontmostApplication) else { return }
        entries.removeAll { $0.text == entry.text && !$0.pinned }
        entries.insert(entry, at: 0)
        entries = ClipboardStore.prune(entries, days: keepDays)
        try? ClipboardStore.save(entries)
    }
}

// MARK: - Rows

struct LauncherItem: Identifiable {
    enum Icon { case symbol(String), file(URL) }
    let id = UUID()
    let group: String
    let title: String
    let subtitle: String?
    let icon: Icon
    let run: @MainActor () -> Void
}

@MainActor @Observable
final class LauncherModel {
    var query = "" { didSet { refresh() } }
    var items: [LauncherItem] = []
    var selection = 0
    var files: [URL] = []
    var hint: String?
    private var apps = AppSearch.all()
    private var learned: [String: String] = UserDefaults.standard.dictionary(forKey: "launcherLearned") as? [String: String] ?? [:]
    private var fileTask: Task<Void, Never>?
    weak var controller: LauncherController?

    func reset() {
        apps = AppSearch.all()
        query = ""
        hint = nil
    }

    func refresh() {
        selection = 0
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [LauncherItem] = []
        guard !q.isEmpty else {
            if ClipboardMonitor.shared.enabled {
                out += ClipboardMonitor.shared.entries.prefix(6).map(clipItem)
            }
            items = out
            return
        }
        if let v = Calculator.evaluate(q) {
            let text = Calculator.format(v)
            out.append(LauncherItem(group: "Calculator", title: "= " + text, subtitle: "Return copies the answer", icon: .symbol("equal.square")) { [weak self] in
                self?.copy(text)
            })
        }
        if let (v, unit) = Calculator.convert(q) {
            let text = Calculator.format(v) + " " + unit
            out.append(LauncherItem(group: "Convert", title: text, subtitle: "Return copies it", icon: .symbol("arrow.left.arrow.right")) { [weak self] in
                self?.copy(Calculator.format(v))
            })
        }
        for app in AppSearch.search(q, in: apps, learned: learned) {
            out.append(LauncherItem(group: "Apps", title: app.name, subtitle: nil, icon: .file(app.url)) { [weak self] in
                self?.learn(q, app.url.path)
                NSWorkspace.shared.open(app.url)
                self?.controller?.close()
            })
        }
        for pane in SettingsPanes.search(q) {
            out.append(LauncherItem(group: "System Settings", title: pane.title, subtitle: nil, icon: .symbol("gearshape")) { [weak self] in
                if let u = URL(string: pane.url) { NSWorkspace.shared.open(u) }
                self?.controller?.close()
            })
        }
        if let target = controller?.previousApp {
            for snap in WindowSnap.search(q) {
                out.append(LauncherItem(group: "Window", title: snap.rawValue, subtitle: "Moves \(target.localizedName ?? "the front window")", icon: .symbol("rectangle.split.2x1")) { [weak self] in
                    self?.snap(snap, target)
                })
            }
        }
        let snippets = SnippetStore.load().filter { $0.name.localizedCaseInsensitiveContains(q) || $0.keyword.localizedCaseInsensitiveContains(q) }
        for s in snippets.prefix(4) {
            out.append(LauncherItem(group: "Snippets", title: s.name, subtitle: s.keyword + " · " + String(s.text.prefix(60)), icon: .symbol("text.quote")) { [weak self] in
                self?.paste(s.expanded().0)
            })
        }
        if ClipboardMonitor.shared.enabled {
            let clips = ClipboardMonitor.shared.entries.filter { $0.text.localizedCaseInsensitiveContains(q) }
                + (["clipboard", "clip", "cb"].contains(q.lowercased()) ? Array(ClipboardMonitor.shared.entries.prefix(10)) : [])
            var seen = Set<UUID>()
            out += clips.filter { seen.insert($0.id).inserted }.prefix(6).map(clipItem)
        }
        for f in files.prefix(5) {
            out.append(LauncherItem(group: "Files", title: f.lastPathComponent,
                                    subtitle: f.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), icon: .file(f)) { [weak self] in
                NSWorkspace.shared.open(f)
                self?.controller?.close()
            })
        }
        out.append(LauncherItem(group: "Opti", title: "Ask Opti: \(q)", subtitle: "Hands these words to the agent", icon: .symbol("text.bubble")) { [weak self] in
            self?.controller?.close()
            AppModels.shared.router.section = .agent
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
            AppModels.shared.agent.submit(q)
        })
        items = out
        searchFiles(q)
    }

    private func clipItem(_ e: ClipEntry) -> LauncherItem {
        LauncherItem(group: "Clipboard", title: e.text.replacingOccurrences(of: "\n", with: " ").prefix(80).description,
                     subtitle: [e.app, e.date.relative, e.pinned ? "pinned" : nil].compactMap { $0 }.joined(separator: " · "),
                     icon: .symbol(e.kind == "link" ? "link" : e.kind == "file" ? "doc" : e.kind == "color" ? "paintpalette" : "doc.on.clipboard")) { [weak self] in
            self?.paste(e.text)
        }
    }

    private func searchFiles(_ q: String) {
        fileTask?.cancel()
        guard q.count >= 3 else { files = []; return }
        fileTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)   // after typing pauses
            if Task.isCancelled { return }
            let found = await Task.detached {
                Array(Shell.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), "-name", q]).output.split(separator: "\n")
                    .map { URL(fileURLWithPath: String($0)) }.filter { !$0.path.contains("/Library/") && !$0.path.contains("/.") }.prefix(5))
            }.value
            if Task.isCancelled || q != query.trimmingCharacters(in: .whitespaces) { return }
            if found != files { files = found; let sel = selection; refresh(); selection = min(sel, max(items.count - 1, 0)) }
        }
    }

    private func learn(_ q: String, _ path: String) {
        learned[q.lowercased()] = path
        UserDefaults.standard.set(learned, forKey: "launcherLearned")
    }

    private func copy(_ text: String) {
        ClipboardMonitor.shared.ignoreNext = true
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        controller?.close()
    }

    /// Pastes into the app you were in: with Accessibility permission it types ⌘V there; otherwise it's on the clipboard.
    private func paste(_ text: String) {
        ClipboardMonitor.shared.ignoreNext = true
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let target = controller?.previousApp
        controller?.close()
        guard WindowSnap.trusted, let target else { return }
        target.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
            let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        }
    }

    private func snap(_ s: WindowSnap, _ app: NSRunningApplication) {
        guard WindowSnap.trusted else {
            hint = "Moving windows needs Accessibility permission. Allow Opti in the dialog, then try again."
            WindowSnap.requestTrust()
            return
        }
        controller?.close()
        app.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { s.apply(to: app) }
    }

    func move(_ d: Int) {
        guard !items.isEmpty else { return }
        selection = (selection + d + items.count) % items.count
    }

    func runSelected() {
        guard items.indices.contains(selection) else { return }
        items[selection].run()
    }
}

// MARK: - Window

final class LauncherPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor
final class LauncherController: NSObject, NSWindowDelegate {
    static let shared = LauncherController()
    let model = LauncherModel()
    private var panel: LauncherPanelWindow?
    private(set) var previousApp: NSRunningApplication?

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? previousApp : front
        model.controller = self
        if panel == nil {
            let p = LauncherPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                                        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isMovableByWindowBackground = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.standardWindowButton(.closeButton)?.isHidden = true
            p.standardWindowButton(.miniaturizeButton)?.isHidden = true
            p.standardWindowButton(.zoomButton)?.isHidden = true
            p.delegate = self
            p.contentView = NSHostingView(rootView: LauncherView(model: model))
            panel = p
        }
        model.reset()
        if let screen = NSScreen.main ?? NSScreen.screens.first, let p = panel {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - f.height * 0.25 - p.frame.height))
        }
        panel?.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in self.close() }
    }
}

struct LauncherView: View {
    @Bindable var model: LauncherModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                LauncherField(text: $model.query, onUp: { model.move(-1) }, onDown: { model.move(1) }, onEnter: { model.runSelected() })
                    .frame(height: 30)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            if let hint = model.hint {
                Label(hint, systemImage: "hand.raised").font(.callout).foregroundStyle(.orange).padding(10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                            if i == 0 || model.items[i - 1].group != item.group {
                                Text(item.group).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 12).padding(.top, 8)
                            }
                            row(item, selected: i == model.selection)
                                .id(item.id)
                                .onTapGesture { model.selection = i; model.runSelected() }
                        }
                        if model.items.isEmpty {
                            Text(model.query.isEmpty ? "Type an app, a sum like 17 × 72.6 + 20%, “5 km in miles”, a setting, “left half”, a snippet, or a request for Opti."
                                                     : "No matches.")
                                .font(.callout).foregroundStyle(.secondary).padding(16)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.selection) { _, s in
                    if model.items.indices.contains(s) { proxy.scrollTo(model.items[s].id) }
                }
            }
        }
        .frame(width: 640, height: 420)
        .background(.regularMaterial)
    }

    func row(_ item: LauncherItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            switch item.icon {
            case .symbol(let s): Image(systemName: s).frame(width: 24).foregroundStyle(selected ? .white : .secondary)
            case .file(let u): FileIcon(url: u, size: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).fontWeight(.medium)
                if let s = item.subtitle { Text(s).font(.caption).lineLimit(1).foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary) }
            }
            Spacer()
            if selected { Text("↩").foregroundStyle(.white.opacity(0.8)) }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }
}

/// An AppKit text field so arrow keys and Return reach the launcher reliably.
struct LauncherField: NSViewRepresentable {
    @Binding var text: String
    let onUp: () -> Void, onDown: () -> Void, onEnter: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 22)
        f.placeholderString = "Search apps, do sums, or ask Opti…"
        f.delegate = context.coordinator
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != text { f.stringValue = text }
        if text.isEmpty { DispatchQueue.main.async { f.window?.makeFirstResponder(f) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let parent: LauncherField
        init(_ p: LauncherField) { parent = p }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveUp(_:)): parent.onUp(); return true
            case #selector(NSResponder.moveDown(_:)): parent.onDown(); return true
            case #selector(NSResponder.insertNewline(_:)): parent.onEnter(); return true
            case #selector(NSResponder.cancelOperation(_:)): control.window?.orderOut(nil); return true
            default: return false
            }
        }
    }
}

// MARK: - Settings screen for the launcher, clipboard and snippets

@MainActor @Observable
final class LauncherSettingsModel {
    var snippets = SnippetStore.load()
    var newName = ""
    var newKeyword = ""
    var newText = ""

    func add() {
        guard !newName.isEmpty, !newText.isEmpty else { return }
        snippets.append(Snippet(name: newName, keyword: newKeyword.isEmpty ? ";" + newName.lowercased().prefix(3) : newKeyword, text: newText))
        SnippetStore.save(snippets)
        SnippetExpander.shared.reloadSnippets()
        newName = ""; newKeyword = ""; newText = ""
    }

    func delete(_ s: Snippet) {
        snippets.removeAll { $0.id == s.id }
        SnippetStore.save(snippets)
        SnippetExpander.shared.reloadSnippets()
    }
}

struct LauncherSettingsView: View {
    @Bindable var model: LauncherSettingsModel
    @Bindable var clip = ClipboardMonitor.shared

    var body: some View {
        Form {
            SwiftUI.Section {
                LabeledContent("Open the launcher", value: "⌥ Space, from any app")
                LabeledContent("Open Opti's agent", value: "⌃⌥ Space")
                HStack {
                    Text(WindowSnap.trusted ? "Accessibility is allowed: snippets and clipboard items paste straight in, and window moves work."
                                            : "Allow Accessibility so the launcher can paste into the app you're in and move windows.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if !WindowSnap.trusted { Button("Allow…") { WindowSnap.requestTrust() } }
                }
                Toggle("Window keys: ⌃⌥← left half, ⌃⌥→ right half, ⌃⌥↑ fill, ⌃⌥↓ center", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: "windowKeysEnabled") },
                    set: { on in
                        UserDefaults.standard.set(on, forKey: "windowKeysEnabled")
                        GlobalHotKey.shared.setWindowKeys(on)
                        if on && !WindowSnap.trusted { WindowSnap.requestTrust() }
                    }))
                Button("Open the Launcher Now") { LauncherController.shared.show() }
            } header: { Text("Launcher") }

            SwiftUI.Section {
                Toggle("Keep clipboard history", isOn: Binding(get: { clip.enabled }, set: { clip.setEnabled($0) }))
                Picker("Keep copies for", selection: Binding(get: { clip.keepDays }, set: { clip.setKeepDays($0) })) {
                    Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("Forever").tag(36_500)
                }
                .disabled(!clip.enabled)
                Text("Off until you turn it on. While it's off, nothing you copy is read. Copies are sealed with AES-GCM on this Mac, with the key in your login keychain. Copies from Passwords, Keychain Access, 1Password, Bitwarden and anything an app marks secret are never kept.")
                    .font(.caption).foregroundStyle(.secondary)
                if clip.enabled {
                    ForEach(clip.entries.prefix(15)) { e in
                        HStack {
                            Text(e.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(1)
                            Spacer()
                            Text(e.app ?? "").font(.caption).foregroundStyle(.secondary)
                            Button { clip.togglePin(e) } label: { Image(systemName: e.pinned ? "pin.fill" : "pin") }.buttonStyle(.borderless)
                        }
                    }
                    Button("Clear History (keeps pinned)", role: .destructive) { clip.clear() }
                }
            } header: { Text("Clipboard History") }

            SwiftUI.Section {
                ForEach(model.snippets) { s in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading) {
                            Text(s.name).fontWeight(.medium)
                            Text(s.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(s.keyword).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Button(role: .destructive) { model.delete(s) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
                TextField("Name (e.g. Home address)", text: $model.newName)
                TextField("Keyword (e.g. ;addr)", text: $model.newKeyword)
                TextField("Text: {date}, {time}, {weekday}, {clipboard} and {cursor} are filled in", text: $model.newText, axis: .vertical)
                    .lineLimit(2...5)
                Button("Add Snippet") { model.add() }.disabled(model.newName.isEmpty || model.newText.isEmpty)
                Toggle("Expand keywords as I type, in any app", isOn: Binding(get: { SnippetExpander.shared.enabled },
                                                                              set: { SnippetExpander.shared.setEnabled($0) }))
                if SnippetExpander.shared.enabled && !SnippetExpander.shared.status.isEmpty {
                    Text(SnippetExpander.shared.status).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Snippets") } footer: {
                Text("Find a snippet in the launcher by its name or keyword and press Return, or turn on expansion and type its keyword anywhere. Expansion needs Input Monitoring and Accessibility permission, and never runs in password fields.").font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}
