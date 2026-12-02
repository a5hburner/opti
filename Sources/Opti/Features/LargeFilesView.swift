import SwiftUI

@MainActor @Observable
final class LargeFilesModel {
    enum Phase { case idle, scanning, ready }
    enum Age: Int, CaseIterable, Identifiable {
        case any = 0, month1 = 1, month3 = 3, month6 = 6, year1 = 12
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .any: "Any time"
            case .month1: "1 month+"
            case .month3: "3 months+"
            case .month6: "6 months+"
            case .year1: "1 year+"
            }
        }
    }
    enum Kind: String, CaseIterable, Identifiable {
        case all = "All", video = "Video", archive = "Archives & Disk Images", audio = "Audio", image = "Images", doc = "Documents", other = "Other"
        var id: String { rawValue }
        static func of(_ url: URL) -> Kind {
            switch url.pathExtension.lowercased() {
            case "mov", "mp4", "m4v", "mkv", "avi", "webm": .video
            case "zip", "dmg", "iso", "pkg", "tar", "gz", "tgz", "rar", "7z", "xip": .archive
            case "mp3", "wav", "aiff", "flac", "m4a", "aac": .audio
            case "jpg", "jpeg", "png", "heic", "tiff", "raw", "cr2", "nef", "psd": .image
            case "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "key", "pages", "numbers": .doc
            default: .other
            }
        }
    }

    var phase: Phase = .idle
    var files: [ScannedItem] = []
    var selected: Set<URL> = []
    var minSizeMB: Double = 100
    var age: Age = .any
    var kind: Kind = .all
    var sortOrder = [KeyPathComparator(\ScannedItem.size, order: .reverse)]
    var mode: RemovalMode = .trash
    var outcome: RemovalOutcome?
    var scannedCount = 0
    private var scanTask: Task<Void, Never>?

    var visible: [ScannedItem] {
        let cutoff = Calendar.current.date(byAdding: .month, value: -age.rawValue, to: Date()) ?? Date()
        return files.filter { f in
            f.size >= Int64(minSizeMB * 1_000_000)
                && (kind == .all || Kind.of(f.url) == kind)
                && (age == .any || (f.lastUsed ?? f.modified ?? .distantPast) < cutoff)
        }
        .sorted(using: sortOrder)
    }
    var selectedItems: [ScannedItem] { files.filter { selected.contains($0.url) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func scan() {
        phase = .scanning
        outcome = nil
        selected = []
        scannedCount = 0
        let home = URL(fileURLWithPath: NSHomeDirectory())
        // Scan at the smallest size the slider allows so filtering afterwards is instant.
        let floor: Int64 = 50_000_000
        let excluded = ["Library", ".Trash", "Library/Mobile Documents"].map { home.appendingPathComponent($0) }
        scanTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                FileScanner.largeFiles(in: home, minSize: floor, excluding: excluded) { n in
                    Task { @MainActor in self.scannedCount = n }
                }
            }.value
            files = found
            phase = .ready
        }
    }

    func cancel() { scanTask?.cancel(); phase = files.isEmpty ? .idle : .ready }

    func remove(_ mode: RemovalMode) {
        let items = selectedItems
        Task {
            let r = await Task.detached { Remover().remove(items, mode: mode) }.value
            outcome = RemovalOutcome(r)
            let removed = Set(r.removed)
            files.removeAll { removed.contains($0.url) }
            selected.subtract(removed)
        }
    }
}

struct LargeFilesView: View {
    @Bindable var model: LargeFilesModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .large, subtitle: subtitle) {
                if model.phase == .ready { Button("Rescan", systemImage: "arrow.clockwise") { model.scan() } }
            }
            switch model.phase {
            case .idle:
                ScanPrompt(section: .large,
                           message: "Find big files in your home folder that you haven't opened in a while.",
                           button: "Find Large Files") { model.scan() }
            case .scanning:
                VStack {
                    ScanningView(text: "Looked at \(model.scannedCount.formatted()) files…")
                    Button("Stop") { model.cancel() }.padding(.bottom, 40)
                }
            case .ready:
                content
            }
        }
    }

    var subtitle: String {
        guard model.phase == .ready else { return "Reclaim space from forgotten files" }
        let v = model.visible
        return "\(v.count) files · \(v.reduce(Int64(0)) { $0 + $1.size }.bytesString)"
    }

    @ViewBuilder var content: some View {
        if let o = model.outcome { ResultBanner(result: o) { model.outcome = nil }.padding(.bottom, 8) }
        HStack(spacing: 18) {
            HStack {
                Text("At least")
                Slider(value: $model.minSizeMB, in: 50...5000, step: 50).frame(width: 160)
                Text(Int64(model.minSizeMB * 1_000_000).bytesString).monospacedDigit().frame(width: 70, alignment: .leading)
            }
            Picker("Not opened", selection: $model.age) {
                ForEach(LargeFilesModel.Age.allCases) { Text($0.label).tag($0) }
            }.frame(width: 200)
            Picker("Kind", selection: $model.kind) {
                ForEach(LargeFilesModel.Kind.allCases) { Text($0.rawValue).tag($0) }
            }.frame(width: 230)
            Spacer()
        }
        .padding(.horizontal, 20).padding(.bottom, 10)

        Table(model.visible, selection: $model.selected, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { f in
                HStack(spacing: 8) {
                    FileIcon(url: f.url, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name).lineLimit(1)
                        Text(f.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .width(min: 260)
            TableColumn("Size", value: \.size) { f in Text(f.size.bytesString).monospacedDigit() }
                .width(90)
            TableColumn("Last Opened") { f in
                Text((f.lastUsed ?? f.modified).map(\.relative) ?? "Never").foregroundStyle(.secondary)
            }
            .width(120)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let u = urls.first {
                Button("Reveal in Finder") { Finder.reveal(u) }
                Button("Quick Look") { Finder.quickLook(u) }
            }
        } primaryAction: { urls in
            if let u = urls.first { Finder.quickLook(u) }
        }
        RemovalBar(selectedCount: model.selected.count, selectedBytes: model.selectedBytes,
                   mode: $model.mode, actionTitle: "Remove") { model.remove($0) }
    }
}
