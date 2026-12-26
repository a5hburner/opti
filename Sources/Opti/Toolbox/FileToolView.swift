import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor @Observable
final class FileToolState {
    struct Outcome: Identifiable {
        let id = UUID()
        let input: String
        let inputSize: Int64
        let outputs: [URL]
        let outputSize: Int64
        let error: String?
        var report: String? = nil
    }

    let tool: ToolSpec
    var inputs: [URL] = []
    var values: [String: String] = [:]
    var running = false
    var progress = ""
    var outcomes: [Outcome] = []
    private var task: Task<Void, Never>?

    init(tool: ToolSpec) {
        self.tool = tool
        if case .files(let ft) = tool.kind {
            for o in ft.options { values[o.id] = o.defaultString }
        }
    }

    func add(_ urls: [URL], tool ft: FileTool) {
        let accepted = urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return ft.accepts.contains { type.conforms(to: $0) }
        }
        if ft.multiple {
            inputs += accepted.filter { !inputs.contains($0) }
        } else if let first = accepted.first {
            inputs = [first]
        }
        outcomes = []
    }

    func run(_ ft: FileTool) {
        guard !inputs.isEmpty || ft.noInput else { return }
        running = true
        outcomes = []
        let inputs = self.inputs
        let vals = ToolValues(raw: values)
        task = Task {
            switch ft.run {
            case .each(let work):
                for (i, url) in inputs.enumerated() {
                    if Task.isCancelled { break }
                    progress = inputs.count > 1 ? "Working on \(i + 1) of \(inputs.count): \(url.lastPathComponent)" : "Working on \(url.lastPathComponent)…"
                    outcomes.append(await Self.perform(name: url.lastPathComponent, size: OutputNaming.fileSize(url)) {
                        try await work(url, vals)
                    })
                }
            case .report(let work):
                for url in inputs {
                    progress = "Reading \(url.lastPathComponent)…"
                    do {
                        let text = try await work(url, vals)
                        outcomes.append(Outcome(input: url.lastPathComponent, inputSize: OutputNaming.fileSize(url), outputs: [], outputSize: 0, error: nil, report: text))
                    } catch {
                        outcomes.append(Outcome(input: url.lastPathComponent, inputSize: 0, outputs: [], outputSize: 0, error: error.localizedDescription))
                    }
                }
            case .all(let work):
                progress = inputs.isEmpty ? "Working…" : "Working on \(inputs.count) files…"
                let total = inputs.reduce(Int64(0)) { $0 + OutputNaming.fileSize($1) }
                outcomes.append(await Self.perform(name: inputs.isEmpty ? tool.title : "\(inputs.count) files", size: total) { try await work(inputs, vals) })
            }
            running = false
            progress = ""
        }
    }

    func cancel() { task?.cancel() }

    static func perform(name: String, size: Int64, _ work: @escaping () async throws -> [URL]) async -> Outcome {
        do {
            let outs = try await work()
            return Outcome(input: name, inputSize: size, outputs: outs,
                           outputSize: outs.reduce(0) { $0 + OutputNaming.fileSize($1) }, error: nil)
        } catch is CancellationError {
            return Outcome(input: name, inputSize: size, outputs: [], outputSize: 0, error: "Stopped.")
        } catch {
            return Outcome(input: name, inputSize: size, outputs: [], outputSize: 0, error: error.localizedDescription)
        }
    }

    func choose(_ ft: FileTool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = ft.multiple
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ft.accepts
        if panel.runModal() == .OK { add(panel.urls, tool: ft) }
    }
}

struct FileToolView: View {
    @Bindable var state: FileToolState
    let tool: FileTool
    private let targeted = State(initialValue: false)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !tool.noInput { dropZone }
                if !state.inputs.isEmpty { inputList }
                if !tool.options.isEmpty { optionsCard }
                runBar
                if !state.outcomes.isEmpty { results }
                Text(tool.noInput ? "Results are saved to your Desktop." : "Results are saved next to the originals with a new name. Your original files are never changed.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
    }

    var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 30)).foregroundStyle(.secondary)
            Text(tool.multiple ? "Drop files here" : "Drop a file here").font(.headline)
            Button(tool.multiple ? "Choose Files…" : "Choose File…") { state.choose(tool) }
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .background(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            .foregroundStyle(targeted.wrappedValue ? Color.accentColor : Color.secondary.opacity(0.4)))
        .background(RoundedRectangle(cornerRadius: 14).fill(targeted.wrappedValue ? Color.accentColor.opacity(0.08) : .clear))
        .dropDestination(for: URL.self) { urls, _ in
            state.add(urls, tool: tool)
            return true
        } isTargeted: { targeted.wrappedValue = $0 }
    }

    var inputList: some View {
        Card(title: tool.ordered ? "Files, in order" : "Files (\(state.inputs.count))") {
            Button("Clear") { state.inputs = []; state.outcomes = [] }.buttonStyle(.borderless)
        } content: {
            ForEach(Array(state.inputs.enumerated()), id: \.element) { i, url in
                HStack(spacing: 8) {
                    if tool.ordered { Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary).frame(width: 24) }
                    FileIcon(url: url, size: 18)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(OutputNaming.fileSize(url).bytesString).font(.caption).foregroundStyle(.secondary)
                    if tool.ordered {
                        Button { move(i, by: -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                        Button { move(i, by: 1) } label: { Image(systemName: "arrow.down") }.disabled(i == state.inputs.count - 1)
                    }
                    Button { state.inputs.remove(at: i) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
                .buttonStyle(.borderless)
            }
        }
    }

    func move(_ i: Int, by d: Int) {
        let j = i + d
        guard state.inputs.indices.contains(j) else { return }
        state.inputs.swapAt(i, j)
    }

    var optionsCard: some View {
        Card(title: "Options") {
            ForEach(tool.options, id: \.id) { option in
                switch option {
                case .choice(let id, let label, let options, _):
                    Picker(label, selection: binding(id)) {
                        ForEach(options, id: \.self) { Text(Self.choiceLabel($0)).tag($0) }
                    }
                    .frame(maxWidth: 360)
                case .number(let id, let label, _, let unit):
                    HStack {
                        Text(label)
                        TextField("", text: binding(id)).frame(width: 70).textFieldStyle(.roundedBorder)
                        Text(unit).foregroundStyle(.secondary)
                    }
                case .toggle(let id, let label, _):
                    Toggle(label, isOn: Binding(get: { state.values[id] == "1" }, set: { state.values[id] = $0 ? "1" : "0" }))
                case .text(let id, let label, let placeholder, let secure):
                    HStack {
                        Text(label).frame(width: 110, alignment: .leading)
                        if secure { SecureField(placeholder, text: binding(id)).textFieldStyle(.roundedBorder) }
                        else { TextField(placeholder, text: binding(id)).textFieldStyle(.roundedBorder) }
                    }
                }
            }
        }
    }

    static func choiceLabel(_ s: String) -> String {
        if let q = VideoQuality(rawValue: s) { return "\(s) — \(q.detail)" }
        if Int(s) != nil && s.count >= 3 { return "\(s) px" }
        return s
    }

    func binding(_ id: String) -> Binding<String> {
        Binding(get: { state.values[id] ?? "" }, set: { state.values[id] = $0 })
    }

    var runBar: some View {
        HStack(spacing: 12) {
            if state.running {
                ProgressView().controlSize(.small)
                Text(state.progress).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop") { state.cancel() }
            } else {
                Spacer()
                Button {
                    state.run(tool)
                } label: {
                    Text(state.inputs.count > 1 ? "Run on \(state.inputs.count) Files" : "Run").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(state.inputs.isEmpty && !tool.noInput)
            }
        }
    }

    var results: some View {
        Card(title: "Results") {
            ForEach(state.outcomes) { o in
                VStack(alignment: .leading, spacing: 4) {
                    if let error = o.error {
                        Label("\(o.input): \(error)", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    } else if let report = o.report {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(o.input).font(.headline)
                            Text(report).font(.callout.monospaced()).textSelection(.enabled)
                            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report, forType: .string) }
                                .buttonStyle(.borderless)
                        }
                    } else {
                        ForEach(o.outputs, id: \.self) { out in
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                FileIcon(url: out, size: 18)
                                Text(out.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Show in Finder") { Finder.reveal(out) }.buttonStyle(.borderless)
                                Button("Open") { NSWorkspace.shared.open(out) }.buttonStyle(.borderless)
                            }
                        }
                        if o.outputs.count == 1 || o.outputs.count > 1 {
                            Text(sizeNote(o)).font(.caption).foregroundStyle(.secondary).padding(.leading, 26)
                        }
                    }
                }
                Divider()
            }
        }
    }

    func sizeNote(_ o: FileToolState.Outcome) -> String {
        guard o.inputSize > 0, o.outputSize > 0 else { return "" }
        let pct = Int((1 - Double(o.outputSize) / Double(o.inputSize)) * 100)
        let change = pct > 0 ? " — \(pct)% smaller" : pct < 0 ? " — \(-pct)% larger" : ""
        return "\(o.inputSize.bytesString) → \(o.outputSize.bytesString)\(change)"
    }
}
