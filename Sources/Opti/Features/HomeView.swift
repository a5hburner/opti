import SwiftUI
import AppKit

@MainActor @Observable
final class HomeModel {
    enum Mode: Equatable { case overview, kind(HomeKind), search, downloads }
    var mode: Mode = .overview
    var summary: [KindSummary] = []
    var files: [URL] = []
    var query = ""
    var understood = ""
    var loading = false
    var downloads: [(site: String, files: [URL])] = []
    var saved: [String] = UserDefaults.standard.stringArray(forKey: "homeSavedSearches") ?? []

    func load() {
        guard summary.isEmpty || summary.allSatisfy({ $0.count == 0 }) else { return }
        Task {
            summary = await Task.detached(priority: .userInitiated) {
                HomeSearch.requestFolderAccess()
                return HomeSearch.summary()
            }.value
        }
    }

    func show(_ kind: HomeKind) {
        mode = .kind(kind); loading = true; files = []
        Task {
            files = await Task.detached { HomeSearch.files(of: kind) }.value
            loading = false
        }
    }

    func search(_ text: String? = nil) {
        if let text { query = text }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { mode = .overview; return }
        mode = .search; loading = true
        Task {
            let (p, r) = await Task.detached { HomeSearch.search(q) }.value
            understood = p.understoodAs
            files = r
            loading = false
        }
    }

    func showDownloads() {
        mode = .downloads; loading = true
        Task {
            downloads = await Task.detached { HomeSearch.downloadedFrom() }.value
            loading = false
        }
    }

    func saveSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !saved.contains(q) else { return }
        saved.append(q)
        UserDefaults.standard.set(saved, forKey: "homeSavedSearches")
    }

    func removeSaved(_ q: String) {
        saved.removeAll { $0 == q }
        UserDefaults.standard.set(saved, forKey: "homeSavedSearches")
    }
}

struct HomeView: View {
    @Bindable var model: HomeModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .home, subtitle: "Your files, found by what you remember") {
                HStack {
                    if model.mode != .overview { Button("All Kinds", systemImage: "square.grid.2x2") { model.mode = .overview } }
                    Button("Downloaded From", systemImage: "arrow.down.circle") { model.showDownloads() }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Try “PDFs from last week over 5 MB” or “the contract I signed in March”", text: $model.query)
                    .textFieldStyle(.plain).onSubmit { model.search() }
                if model.mode == .search && !model.query.isEmpty {
                    Button("Save Search") { model.saveSearch() }.buttonStyle(.borderless)
                        .disabled(model.saved.contains(model.query))
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
            .padding(.horizontal, 20)
            if !model.saved.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(model.saved, id: \.self) { q in
                            Button { model.search(q) } label: { Label(q, systemImage: "bookmark") }
                                .buttonStyle(.bordered).controlSize(.small)
                                .contextMenu { Button("Remove Saved Search") { model.removeSaved(q) } }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 8)
            }
            content.padding(.top, 10)
        }
        .onAppear { model.load() }
    }

    @ViewBuilder var content: some View {
        switch model.mode {
        case .overview: overview
        case .kind(let k): fileList(title: k.rawValue)
        case .search: fileList(title: model.understood)
        case .downloads: downloadsList
        }
    }

    var overview: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                ForEach(model.summary) { s in
                    Button { model.show(s.kind) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: s.kind.symbol).font(.title2).foregroundStyle(Section.home.tint).frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.kind.rawValue).font(.headline)
                                Text("\(s.count.formatted()) · \(s.size.bytesString)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            if model.summary.isEmpty { ProgressView().padding(40) }
            Text("Home reads your home folder with Spotlight, skipping the Library and developer folders. Nothing leaves your Mac. If a folder seems missing, allow Opti in System Settings → Privacy & Security → Files & Folders.")
                .font(.caption).foregroundStyle(.tertiary).padding(20)
        }
    }

    func fileList(title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 20)
            if model.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.files.isEmpty {
                Text("Nothing found.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.files, id: \.self) { HomeFileRow(url: $0) }
            }
        }
    }

    var downloadsList: some View {
        Group {
            if model.loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                List {
                    ForEach(model.downloads, id: \.site) { g in
                        SwiftUI.Section("\(g.site) (\(g.files.count))") {
                            ForEach(g.files, id: \.self) { HomeFileRow(url: $0) }
                        }
                    }
                }
            }
        }
    }
}

struct HomeFileRow: View {
    let url: URL
    var body: some View {
        HStack(spacing: 10) {
            FileIcon(url: url, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(OutputNaming.fileSize(url).bytesString).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                Text(d.relative).font(.caption).foregroundStyle(.tertiary).frame(width: 90, alignment: .trailing)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Quick Look") { Finder.quickLook(url) }
            Button("Show in Finder") { Finder.reveal(url) }
        }
        .help("Double-click to open. Right-click for Quick Look.")
    }
}
