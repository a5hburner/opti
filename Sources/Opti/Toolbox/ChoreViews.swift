import SwiftUI
import AppKit

// MARK: - Disk Map

@MainActor @Observable
final class DiskMapModel {
    var root: DiskNode?
    var path: [DiskNode] = []
    var scanning = false
    var progress = 0
    var folder = URL(fileURLWithPath: NSHomeDirectory())
    var selected: DiskNode.ID?
    var outcome: RemovalOutcome?
    private var task: Task<Void, Never>?

    var current: DiskNode? { path.last ?? root }
    var selectedNode: DiskNode? { current?.children.first { $0.id == selected } }

    func scan() {
        scanning = true
        progress = 0
        outcome = nil
        let folder = self.folder
        task = Task {
            let node = await Task.detached(priority: .userInitiated) {
                DiskMap.scan(folder) { n in Task { @MainActor in self.progress = n } }
            }.value
            root = node
            path = []
            selected = nil
            scanning = false
        }
    }

    func cancel() { task?.cancel(); scanning = false }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let u = panel.url { folder = u; scan() }
    }

    func open(_ node: DiskNode) {
        guard node.canOpen else { selected = node.id; return }
        path.append(node)
        selected = nil
    }

    func trash(_ node: DiskNode) {
        guard let root, !node.isAggregate else { return }
        let r = Remover().remove([ScannedItem(url: node.url, size: node.size, isDirectory: node.isDirectory)], mode: .trash)
        outcome = RemovalOutcome(r)
        if r.removed.contains(node.url) {
            DiskMap.remove(node, from: root)
            selected = nil
        }
    }
}

struct DiskMapView: View {
    @Bindable var model: DiskMapModel
    private let confirming = State(initialValue: false)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Folder:").foregroundStyle(.secondary)
                Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).fontWeight(.medium)
                Button("Change…") { model.chooseFolder() }
                Spacer()
                if model.scanning {
                    ProgressView().controlSize(.small)
                    Text("Looked at \(model.progress.formatted()) items…").foregroundStyle(.secondary).monospacedDigit()
                    Button("Stop") { model.cancel() }
                } else {
                    Button(model.root == nil ? "Scan" : "Rescan") { model.scan() }.buttonStyle(.borderedProminent)
                }
            }
            if let o = model.outcome { ResultBanner(result: o) { model.outcome = nil }.padding(.horizontal, -20) }
            if let current = model.current {
                breadcrumb
                GeometryReader { geo in treemap(current, size: geo.size) }
                    .frame(minHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                selectionBar
            } else if !model.scanning {
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.3x3.square").font(.system(size: 44)).foregroundStyle(.tertiary)
                    Text("Scan to see which folders and files take up the most space.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
    }

    var breadcrumb: some View {
        HStack(spacing: 4) {
            Button(model.root?.name ?? "") { model.path = []; model.selected = nil }.buttonStyle(.borderless)
            ForEach(Array(model.path.enumerated()), id: \.element.id) { i, n in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Button(n.name) { model.path = Array(model.path.prefix(i + 1)); model.selected = nil }.buttonStyle(.borderless)
            }
            Spacer()
            if let c = model.current { Text(c.size.bytesString).fontWeight(.semibold).monospacedDigit() }
        }
    }

    func treemap(_ node: DiskNode, size: CGSize) -> some View {
        let items = Array(node.children.prefix(80))
        let rects = Treemap.layout(items.map { Double($0.size) }, in: .init(x: 0, y: 0, w: size.width, h: size.height))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                TreemapCell(node: item, rect: rects[index], index: index, selected: model.selected == item.id,
                            open: { model.open(item) }, select: { model.selected = item.id })
            }
        }
    }

    @ViewBuilder var selectionBar: some View {
        HStack(spacing: 10) {
            if let n = model.selectedNode {
                Image(systemName: n.isAggregate ? "doc.on.doc" : n.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(.secondary)
                Text(n.name).fontWeight(.semibold).lineLimit(1)
                Text(n.size.bytesString).foregroundStyle(.secondary).monospacedDigit()
                if n.unreadable { Text("couldn't read all of it").font(.caption).foregroundStyle(.orange) }
                Spacer()
                if n.canOpen { Button("Open Folder") { model.open(n) } }
                if !n.isAggregate {
                    Button("Show in Finder") { Finder.reveal(n.url) }
                    Button("Move to Trash…") { confirming.wrappedValue = true }
                        .confirmationDialog("Move \"\(n.name)\" (\(n.size.bytesString)) to the Trash?", isPresented: confirming.projectedValue) {
                            Button("Move to Trash") { model.trash(n) }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("You can put it back from the Trash until you empty it.") }
                }
            } else {
                Text("Click a block to select it. Double-click a folder to look inside.").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.callout)
    }
}

// MARK: - Duplicates

@MainActor @Observable
final class DuplicatesModel {
    var folder = URL(fileURLWithPath: NSHomeDirectory())
    var minSize = "1 MB"
    var groups: [DuplicateGroup] = []
    var selected: Set<URL> = []
    var scanning = false
    var scanned = false
    var progress = ""
    var mode: RemovalMode = .trash
    var outcome: RemovalOutcome?
    private var task: Task<Void, Never>?

    static let sizes: [String: Int64] = ["100 KB": 100_000, "1 MB": 1_000_000, "10 MB": 10_000_000, "100 MB": 100_000_000]

    var selectedItems: [ScannedItem] { groups.flatMap(\.files).filter { selected.contains($0.url) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func scan() {
        scanning = true
        outcome = nil
        let folder = self.folder, min = Self.sizes[minSize] ?? 1_000_000
        let excluded = [URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")]
        task = Task {
            let found = await Task.detached(priority: .userInitiated) {
                DuplicateFinder.find(in: folder, minSize: min, excluding: excluded) { p in Task { @MainActor in self.progress = p } }
            }.value
            groups = found
            // Suggest keeping the oldest copy of each.
            selected = Set(found.flatMap { $0.files.dropFirst().map(\.url) })
            scanning = false
            scanned = true
        }
    }

    func cancel() { task?.cancel(); scanning = false }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let u = panel.url { folder = u }
    }

    func remove(_ mode: RemovalMode) {
        // Never remove every copy of a file.
        let safe = groups.flatMap { g in
            g.files.filter { selected.contains($0.url) }.count == g.files.count ? Array(g.files.dropFirst()) : g.files.filter { selected.contains($0.url) }
        }
        Task {
            let r = await Task.detached { Remover().remove(safe, mode: mode) }.value
            outcome = RemovalOutcome(r)
            let gone = Set(r.removed)
            groups = groups.compactMap { g in
                let left = g.files.filter { !gone.contains($0.url) }
                return left.count > 1 ? DuplicateGroup(size: g.size, files: left) : nil
            }
            selected.subtract(gone)
        }
    }
}

struct DuplicatesView: View {
    @Bindable var model: DuplicatesModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Look in:").foregroundStyle(.secondary)
                Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).fontWeight(.medium)
                Button("Change…") { model.chooseFolder() }
                Picker("Files over", selection: $model.minSize) {
                    ForEach(["100 KB", "1 MB", "10 MB", "100 MB"], id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 170)
                Spacer()
                if model.scanning {
                    ProgressView().controlSize(.small)
                    Text(model.progress).foregroundStyle(.secondary).lineLimit(1)
                    Button("Stop") { model.cancel() }
                } else {
                    Button("Find Duplicates") { model.scan() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
            if let o = model.outcome { ResultBanner(result: o) { model.outcome = nil }.padding(.bottom, 8) }

            if model.groups.isEmpty {
                Text(model.scanned ? "No duplicates found. Nice and tidy." : "Opti compares file contents, not just names, so only true copies are listed. Your Library folder is skipped.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 460).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("\(model.groups.count) sets of copies · \(model.groups.reduce(Int64(0)) { $0 + $1.wasted }.bytesString) taken by extra copies. The oldest copy of each is left unticked.")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                List {
                    ForEach(model.groups) { g in
                        SwiftUI.Section("\(g.files.count) copies · \(g.size.bytesString) each") {
                            ForEach(g.files) { f in
                                HStack(spacing: 8) {
                                    Toggle("", isOn: Binding(get: { model.selected.contains(f.url) },
                                                             set: { if $0 { model.selected.insert(f.url) } else { model.selected.remove(f.url) } }))
                                        .toggleStyle(.checkbox).labelsHidden()
                                    FileIcon(url: f.url, size: 18)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(f.name).lineLimit(1)
                                        Text(f.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if let d = f.modified { Text("Created \(d.relative)").font(.caption).foregroundStyle(.tertiary) }
                                    Button { Finder.reveal(f.url) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
                RemovalBar(selectedCount: model.selected.count, selectedBytes: model.selectedBytes,
                           mode: $model.mode, actionTitle: "Remove Copies") { model.remove($0) }
            }
        }
    }
}

// MARK: - Organize Downloads

@MainActor @Observable
final class OrganizerModel {
    var folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    var plan: [DownloadsOrganizer.Move] = []
    var lastMoves: [DownloadsOrganizer.Move] = DownloadsOrganizer.lastMoves()
    var message: String?

    var byCategory: [(String, [DownloadsOrganizer.Move])] {
        let groups = Dictionary(grouping: plan) { $0.to.deletingLastPathComponent().lastPathComponent }
        return DownloadsOrganizer.folderNames.compactMap { name in groups[name].map { (name, $0) } }
    }

    func refresh() { plan = DownloadsOrganizer.plan(folder) }

    func organize() {
        let done = DownloadsOrganizer.apply(plan)
        lastMoves = done
        message = "Moved \(done.count) file\(done.count == 1 ? "" : "s") into folders."
        refresh()
    }

    func undo() {
        let n = DownloadsOrganizer.undo(lastMoves)
        lastMoves = []
        message = "Put \(n) file\(n == 1 ? "" : "s") back where they were."
        refresh()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let u = panel.url { folder = u; refresh() }
    }
}

struct OrganizerView: View {
    @Bindable var model: OrganizerModel

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Folder:").foregroundStyle(.secondary)
                Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).fontWeight(.medium)
                Button("Change…") { model.chooseFolder() }
                Spacer()
                if !model.lastMoves.isEmpty { Button("Undo Last Organize") { model.undo() } }
                Button("Organize \(model.plan.count) File\(model.plan.count == 1 ? "" : "s")") { model.organize() }
                    .buttonStyle(.borderedProminent).disabled(model.plan.isEmpty)
            }
            if let m = model.message {
                Label(m, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.plan.isEmpty {
                Text("Nothing to sort: there are no loose files in this folder.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("Here's where each file will go. Folders already inside, and downloads still in progress, are left alone.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                List {
                    ForEach(model.byCategory, id: \.0) { name, moves in
                        SwiftUI.Section("\(name) (\(moves.count))") {
                            ForEach(moves, id: \.self) { m in
                                HStack {
                                    FileIcon(url: m.from, size: 16)
                                    Text(m.from.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    if m.to.lastPathComponent != m.from.lastPathComponent {
                                        Text("→ \(m.to.lastPathComponent)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        .onAppear { model.refresh() }
    }
}

// MARK: - Keep Awake

@MainActor @Observable
final class KeepAwakeModel {
    let awake = KeepAwake.shared
    var isOn = KeepAwake.shared.isOn
    var until: Date? = KeepAwake.shared.until
    var duration = "1 hour"
    var keepDisplayOn = true
    private var timer: Timer?

    static let durations: [(String, TimeInterval?)] = [("30 minutes", 1800), ("1 hour", 3600), ("2 hours", 7200),
                                                         ("4 hours", 14400), ("Until I turn it off", nil)]

    func toggle(_ on: Bool) {
        timer?.invalidate()
        if on {
            let seconds = Self.durations.first { $0.0 == duration }?.1 ?? nil
            let end = seconds.map { Date().addingTimeInterval($0) }
            isOn = awake.start(keepDisplayOn: keepDisplayOn, until: end)
            until = end
            if let seconds {
                timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.toggle(false) }
                }
            }
        } else {
            awake.stop()
            isOn = false
            until = nil
        }
    }
}

struct KeepAwakeView: View {
    @Bindable var model: KeepAwakeModel

    var body: some View {
        content.onAppear { model.isOn = model.awake.isOn; model.until = model.awake.until }
    }

    var content: some View {
        VStack(spacing: 20) {
            Image(systemName: model.isOn ? "cup.and.saucer.fill" : "moon.zzz")
                .font(.system(size: 64)).foregroundStyle(model.isOn ? Color.cyan : .secondary)
            Text(model.isOn ? (model.until.map { "Your Mac will stay awake until \($0.formatted(date: .omitted, time: .shortened))." }
                                 ?? "Your Mac will stay awake until you turn this off.")
                 : "Your Mac sleeps normally.")
                .font(.title3)
            Toggle("Keep awake", isOn: Binding(get: { model.isOn }, set: { model.toggle($0) }))
                .toggleStyle(.switch).controlSize(.large)
            Form {
                Picker("For", selection: $model.duration) {
                    ForEach(KeepAwakeModel.durations, id: \.0) { Text($0.0).tag($0.0) }
                }
                Toggle("Keep the screen on too", isOn: $model.keepDisplayOn)
            }
            .formStyle(.grouped).frame(maxWidth: 420).disabled(model.isOn)
            Text("Quitting Opti also lets your Mac sleep again.").font(.caption).foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Hidden settings

@MainActor @Observable
final class HiddenSettingsModel {
    var values: [String: String?] = [:]
    var loaded = false

    func load() {
        Task {
            let v = await Task.detached { Dictionary(uniqueKeysWithValues: HiddenSettings.all.map { ($0.id, HiddenSettings.read($0)) }) }.value
            values = v
            loaded = true
        }
    }

    func isOn(_ s: HiddenSetting) -> Bool { HiddenSettings.isOn(s, value: values[s.id] ?? nil) }

    func set(_ s: HiddenSetting, on: Bool) {
        Task {
            await Task.detached { HiddenSettings.setToggle(s, on: on) }.value
            load()
        }
    }

    func choice(_ s: HiddenSetting) -> String {
        guard case .choice(_, _, let def) = s.kind else { return "" }
        return (values[s.id] ?? nil) ?? def
    }

    func setChoice(_ s: HiddenSetting, _ value: String) {
        Task {
            await Task.detached { HiddenSettings.setChoice(s, value: value) }.value
            load()
        }
    }
}

struct HiddenSettingsView: View {
    @Bindable var model: HiddenSettingsModel

    var body: some View {
        Form {
            SwiftUI.Section {
                ForEach(HiddenSettings.all) { s in
                    switch s.kind {
                    case .toggle:
                        Toggle(isOn: Binding(get: { model.isOn(s) }, set: { model.set(s, on: $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title)
                                Text(s.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    case .choice(let options, let labels, _):
                        Picker(selection: Binding(get: { model.choice(s) }, set: { model.setChoice(s, $0) })) {
                            ForEach(Array(zip(options, labels)), id: \.0) { Text($0.1).tag($0.0) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title)
                                Text(s.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } footer: {
                Text("Finder, the Dock or the menu bar may flicker for a moment while a change takes effect. Turning a setting off returns it to the macOS default.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .disabled(!model.loaded)
        .onAppear { model.load() }
    }
}

/// One block in the disk map.
struct TreemapCell: View {
    let node: DiskNode
    let rect: Treemap.Rect
    let index: Int
    let selected: Bool
    let open: () -> Void
    let select: () -> Void

    var color: Color {
        if node.isAggregate { return .gray }
        let shift = Double((index * 37) % 360) / 360
        return node.isDirectory ? Color(hue: 0.55 + shift * 0.2, saturation: 0.55, brightness: 0.75)
                                : Color(hue: 0.02 + shift * 0.1, saturation: 0.6, brightness: 0.85)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        let border: Color = selected ? .white : .black.opacity(0.15)
        return shape.fill(color.gradient)
            .overlay(shape.strokeBorder(border, lineWidth: selected ? 3 : 1))
            .overlay(alignment: .topLeading) { label }
            .frame(width: max(rect.w - 2, 0), height: max(rect.h - 2, 0))
            .offset(x: rect.x + 1, y: rect.y + 1)
            .help("\(node.name) — \(node.size.bytesString)")
            .onTapGesture(count: 2, perform: open)
            .onTapGesture(perform: select)
    }

    @ViewBuilder var label: some View {
        if rect.w > 70 && rect.h > 34 {
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text(node.size.bytesString).font(.caption2)
            }
            .foregroundStyle(.white).padding(5)
        }
    }
}
