import SwiftUI
import AppKit

@MainActor @Observable
final class JunkModel {
    enum Phase { case idle, scanning, ready }

    var phase: Phase = .idle
    var results: [JunkScanResult] = []
    var selected: Set<URL> = []
    var expanded: Set<String> = []
    var trashSize: Int64?
    var mode: RemovalMode = .trash
    var outcome: RemovalOutcome?
    var progressText = ""
    var unusedApps: [InstalledApp] = []
    var confirmEmptyTrash = false

    var deniedFolders: [URL] { results.flatMap(\.deniedFolders) }
    var allItems: [ScannedItem] { results.flatMap(\.items) }
    var selectedItems: [ScannedItem] { allItems.filter { selected.contains($0.url) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var totalFound: Int64 { results.reduce(0) { $0 + $1.total } }

    func scan() {
        phase = .scanning
        outcome = nil
        results = []
        selected = []
        Task {
            var collected: [JunkScanResult] = []
            for cat in JunkCategory.standard() {
                progressText = "Scanning \(cat.title)…"
                let r = await Task.detached(priority: .userInitiated) { JunkScanner.scan(cat) }.value
                collected.append(r)
            }
            progressText = "Looking for old screenshots and installers…"
            collected += await Task.detached { JunkScanner.extras() }.value
            progressText = "Checking which apps you haven't opened lately…"
            unusedApps = await Task.detached { JunkScanner.unusedApps() }.value
            progressText = "Measuring Trash…"
            let trash = await Task.detached { JunkScanner.trashSize() }.value
            results = collected
            trashSize = trash
            selected = Set(collected.filter { $0.category.selectedByDefault }.flatMap { $0.items.map(\.url) })
            phase = .ready
        }
    }

    func clean(_ mode: RemovalMode) {
        let items = selectedItems
        Task {
            let r = await Task.detached { Remover().remove(items, mode: mode) }.value
            outcome = RemovalOutcome(r)
            let removed = Set(r.removed)
            for i in results.indices { results[i].items.removeAll { removed.contains($0.url) } }
            selected.subtract(removed)
        }
    }

    func isCategorySelected(_ r: JunkScanResult) -> Bool? {
        let urls = r.items.map(\.url)
        let n = urls.filter(selected.contains).count
        if n == 0 { return false }
        return n == urls.count ? true : nil
    }

    func toggleCategory(_ r: JunkScanResult) {
        let urls = Set(r.items.map(\.url))
        if isCategorySelected(r) == true { selected.subtract(urls) } else { selected.formUnion(urls) }
    }

    func emptyTrash() {
        let script = NSAppleScript(source: "tell application \"Finder\" to empty trash")
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
        trashSize = JunkScanner.trashSize()
    }
}

struct JunkView: View {
    @Bindable var model: JunkModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .junk, subtitle: subtitle) {
                if model.phase == .ready { Button("Rescan", systemImage: "arrow.clockwise") { model.scan() } }
            }
            switch model.phase {
            case .idle:
                ScanPrompt(section: .junk,
                           message: "Find caches, logs, browser data and developer leftovers that are safe to clear.",
                           button: "Scan for Junk") { model.scan() }
            case .scanning:
                ScanningView(text: model.progressText)
            case .ready:
                content
            }
        }
    }

    var subtitle: String {
        model.phase == .ready ? "\(model.totalFound.bytesString) of junk found" : "Clear out temporary files"
    }

    @ViewBuilder var content: some View {
        if let o = model.outcome { ResultBanner(result: o) { model.outcome = nil }.padding(.bottom, 8) }
        if !model.deniedFolders.isEmpty { PermissionBanner(folders: model.deniedFolders).padding(.bottom, 8) }
        List {
            ForEach(model.results, id: \.category.id) { r in
                categoryRow(r)
                if model.expanded.contains(r.category.id) {
                    ForEach(r.items.prefix(300)) { item in itemRow(item) }
                    if r.items.count > 300 {
                        Text("+ \(r.items.count - 300) more").font(.caption).foregroundStyle(.secondary).padding(.leading, 64)
                    }
                }
            }
            if !model.unusedApps.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "app.dashed").font(.title3).frame(width: 28).foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text("Apps you haven't opened in 3 months").font(.headline)
                        Text(model.unusedApps.prefix(4).map(\.name).joined(separator: ", ") + (model.unusedApps.count > 4 ? " and \(model.unusedApps.count - 4) more" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(model.unusedApps.reduce(Int64(0)) { $0 + $1.size }.bytesString).monospacedDigit()
                    Button("Review in Uninstaller") { AppModels.shared.router.section = .uninstaller }
                }
                .padding(.vertical, 6)
            }
            if let t = model.trashSize {
                HStack(spacing: 12) {
                    Image(systemName: "trash").font(.title3).frame(width: 28).foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text("Trash").font(.headline)
                        Text("Items already in your Trash.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(t.bytesString).monospacedDigit()
                    Button("Empty Trash…") { model.confirmEmptyTrash = true }.disabled(t == 0)
                        .confirmationDialog("Permanently erase \(t.bytesString) in the Trash?",
                                            isPresented: $model.confirmEmptyTrash, titleVisibility: .visible) {
                            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("This cannot be undone.") }
                }
                .padding(.vertical, 6)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        RemovalBar(selectedCount: model.selected.count, selectedBytes: model.selectedBytes,
                   mode: $model.mode, actionTitle: "Clean") { model.clean($0) }
    }

    func categoryRow(_ r: JunkScanResult) -> some View {
        let state = model.isCategorySelected(r)
        return HStack(spacing: 12) {
            Button { model.toggleCategory(r) } label: {
                Image(systemName: state == true ? "checkmark.square.fill" : state == nil ? "minus.square.fill" : "square")
                    .font(.title3).foregroundStyle(state == false ? Color.secondary : Color.teal)
            }
            .buttonStyle(.plain).disabled(r.items.isEmpty)
            Image(systemName: r.category.symbol).font(.title3).frame(width: 28).foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.category.title).font(.headline)
                Text(r.category.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(r.items.isEmpty ? "Clean" : r.total.bytesString)
                .monospacedDigit().foregroundStyle(r.items.isEmpty ? .secondary : .primary)
            Button {
                if model.expanded.contains(r.category.id) { model.expanded.remove(r.category.id) }
                else { model.expanded.insert(r.category.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(model.expanded.contains(r.category.id) ? 90 : 0))
            }
            .buttonStyle(.borderless).disabled(r.items.isEmpty)
        }
        .padding(.vertical, 6)
    }

    func itemRow(_ item: ScannedItem) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { model.selected.contains(item.url) },
                set: { if $0 { model.selected.insert(item.url) } else { model.selected.remove(item.url) } }))
                .toggleStyle(.checkbox).labelsHidden()
            FileIcon(url: item.url, size: 18)
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(item.size.bytesString).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.leading, 34)
        .contextMenu { Button("Reveal in Finder") { Finder.reveal(item.url) } }
    }
}
