import SwiftUI
import AppKit

@MainActor @Observable
final class UninstallerModel {
    var apps: [InstalledApp] = []
    var loading = false
    var search = ""
    var chosen: InstalledApp.ID?
    var leftovers: [ScannedItem] = []
    var selectedLeftovers: Set<URL> = []
    var findingLeftovers = false
    var mode: RemovalMode = .trash
    var outcome: RemovalOutcome?
    var warning: String?
    var heldBatches: [Holding.Batch] = Holding.list()
    var showHeld = false

    func putBack(_ b: Holding.Batch) {
        let n = Holding.putBack(b)
        heldBatches = Holding.list()
        warning = "Put back \(n) item\(n == 1 ? "" : "s") for \(b.label). If you reinstall the app, it will find its settings again."
    }

    var filtered: [InstalledApp] {
        search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    var current: InstalledApp? { apps.first { $0.id == chosen } }

    func load() {
        guard apps.isEmpty, !loading else { return }
        loading = true
        Task {
            apps = await Task.detached(priority: .userInitiated) { AppInventory.list() }.value
            loading = false
            // Another screen may have picked an app while the list was loading.
            if let c = chosen { select(c) }
        }
    }

    func select(_ id: InstalledApp.ID?) {
        chosen = id
        leftovers = []
        selectedLeftovers = []
        warning = nil
        guard let app = current else { return }
        if app.isApple { warning = "\(app.name) is part of macOS and can't be removed."; return }
        findingLeftovers = true
        Task {
            let found = await Task.detached { LeftoverFinder.find(for: app) }.value
            guard chosen == app.id else { return }
            leftovers = found
            selectedLeftovers = Set(found.map(\.url))
            findingLeftovers = false
        }
    }

    var removalItems: [ScannedItem] {
        guard let app = current else { return [] }
        return [ScannedItem(url: app.url, size: app.size, isDirectory: true)]
            + leftovers.filter { selectedLeftovers.contains($0.url) }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL
                || ($0.bundleIdentifier != nil && $0.bundleIdentifier == app.bundleID)
        }
    }

    func uninstall(_ mode: RemovalMode) {
        guard let app = current else { return }
        if isRunning(app) { warning = "Quit \(app.name) first, then try again."; return }
        let items = removalItems
        Task {
            // The app and its caches and logs go to the Trash (or are deleted); its settings and data wait
            // 30 days in Opti's holding area, where emptying the Trash can't reach them.
            let held = items.filter { Holding.shouldHold($0.url) }
            let rest = items.filter { !Holding.shouldHold($0.url) }
            var r = await Task.detached { Remover().remove(rest, mode: mode) }.value
            if !held.isEmpty, let batch = await Task.detached(operation: { Holding.hold(held.map(\.url), label: app.name) }).value {
                r.removed += batch.items.map(\.original)
                r.freedBytes += held.filter { batch.items.map(\.original).contains($0.url) }.reduce(0) { $0 + $1.size }
                heldBatches = Holding.list()
            }
            outcome = RemovalOutcome(r)
            if r.removed.contains(app.url) {
                apps.removeAll { $0.id == app.id }
                select(nil)
            } else {
                leftovers.removeAll { r.removed.contains($0.url) }
            }
        }
    }
}

struct UninstallerView: View {
    @Bindable var model: UninstallerModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .uninstaller, subtitle: "Remove apps together with the files they leave behind") {
                TextField("Search apps", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            if let o = model.outcome { ResultBanner(result: o) { model.outcome = nil }.padding(.bottom, 8) }
            if !model.heldBatches.isEmpty {
                DisclosureGroup(isExpanded: $model.showHeld) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.heldBatches) { b in
                            HStack {
                                Text(b.label).fontWeight(.medium)
                                Text("removed \(b.date.relative) · \(b.size.bytesString) · kept until \(b.expires().formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Put Back") { model.putBack(b) }
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Label("Removed in the last 30 days (\(model.heldBatches.count))", systemImage: "clock.arrow.circlepath")
                        .help("App settings and data wait here for 30 days, where emptying the Trash can't reach them.")
                }
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
            HSplitView {
                appList.frame(minWidth: 300, maxWidth: 380)
                detail.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { model.load() }
    }

    var appList: some View {
        Group {
            if model.loading {
                ScanningView(text: "Reading installed apps…")
            } else {
                List(model.filtered, selection: Binding(get: { model.chosen }, set: { model.select($0) })) { app in
                    HStack(spacing: 10) {
                        FileIcon(url: app.url, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).lineLimit(1)
                            Text(app.lastUsed.map { "Opened \($0.relative)" } ?? "No recent use recorded")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(app.size.bytesString).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .opacity(app.isApple ? 0.5 : 1)
                    .padding(.vertical, 2)
                    .tag(app.id)
                }
            }
        }
    }

    @ViewBuilder var detail: some View {
        if let app = model.current {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    FileIcon(url: app.url, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.name).font(.title2.weight(.semibold))
                        Text([app.version.map { "Version \($0)" }, app.bundleID].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                }
                .padding(16)
                if let w = model.warning {
                    Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
                }
                if !app.isApple {
                    List {
                        HStack {
                            Image(systemName: "checkmark.square.fill").foregroundStyle(.pink)
                            Text("Application bundle")
                            Spacer()
                            Text(app.size.bytesString).monospacedDigit().foregroundStyle(.secondary)
                        }
                        SwiftUI.Section(model.findingLeftovers ? "Looking for leftovers…" :
                                        model.leftovers.isEmpty ? "No leftover files found" : "Leftover files") {
                            ForEach(model.leftovers) { item in
                                HStack(spacing: 8) {
                                    Toggle("", isOn: Binding(
                                        get: { model.selectedLeftovers.contains(item.url) },
                                        set: { if $0 { model.selectedLeftovers.insert(item.url) } else { model.selectedLeftovers.remove(item.url) } }))
                                        .toggleStyle(.checkbox).labelsHidden()
                                    FileIcon(url: item.url, size: 16)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(item.name).lineLimit(1).truncationMode(.middle)
                                        Text(item.url.deletingLastPathComponent().path
                                                .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(item.size.bytesString).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .contextMenu { Button("Reveal in Finder") { Finder.reveal(item.url) } }
                            }
                        }
                    }
                    RemovalBar(selectedCount: model.removalItems.count,
                               selectedBytes: model.removalItems.reduce(0) { $0 + $1.size },
                               mode: $model.mode, actionTitle: "Uninstall") { model.uninstall($0) }
                } else {
                    Spacer()
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.slash").font(.system(size: 40)).foregroundStyle(.tertiary)
                Text("Select an app to see what it installed").foregroundStyle(.secondary)
            }
        }
    }
}
