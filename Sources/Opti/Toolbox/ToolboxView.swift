import SwiftUI

@MainActor @Observable
final class ToolboxModel {
    var category: ToolCategory = .all
    var search = ""
    var openTool: String?
    var fileStates: [String: FileToolState] = [:]
    let diskMap = DiskMapModel()
    let duplicates = DuplicatesModel()
    let organizer = OrganizerModel()
    let keepAwake = KeepAwakeModel()
    let hidden = HiddenSettingsModel()
    let recorder = RecorderModel()
    let photos = PhotosSearchModel()
    let formFill = FormFillModel()
    let annotate = AnnotateModel()
    var connected: [MCPConnect.App: Bool] = [:]
    var connectMessage: String?
    var showConnect = false

    /// The MCP helper inside the installed app.
    var helper: URL? {
        let u = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/opti-mcp")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    func refreshConnections() {
        Task {
            let states = await Task.detached { Dictionary(uniqueKeysWithValues: MCPConnect.App.allCases.map { ($0, MCPConnect.isConnected($0)) }) }.value
            connected = states
        }
    }

    func toggleConnection(_ app: MCPConnect.App) {
        guard let helper else { connectMessage = "Install Opti in your Applications folder first, then connect from there."; return }
        do {
            if connected[app] == true {
                try MCPConnect.disconnect(app)
                connectMessage = "Removed from \(app.rawValue)."
            } else {
                connectMessage = try MCPConnect.connect(app, helper: helper)
            }
        } catch {
            connectMessage = error.localizedDescription
        }
        refreshConnections()
    }

    var tools: [ToolSpec] {
        ToolCatalog.all.filter { t in
            (category == .all || t.category == category)
                && (search.isEmpty || t.title.localizedCaseInsensitiveContains(search)
                    || t.detail.localizedCaseInsensitiveContains(search))
        }
    }

    func state(for tool: ToolSpec) -> FileToolState {
        if let s = fileStates[tool.id] { return s }
        let s = FileToolState(tool: tool)
        fileStates[tool.id] = s
        return s
    }
}

struct ToolboxView: View {
    @Bindable var model: ToolboxModel

    var body: some View {
        if let id = model.openTool, let tool = ToolCatalog.all.first(where: { $0.id == id }) {
            VStack(spacing: 0) {
                HStack {
                    Button { model.openTool = nil } label: { Label("Toolbox", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.top, 14)
                toolHeader(tool)
                detail(for: tool)
            }
        } else {
            grid
        }
    }

    func toolHeader(_ tool: ToolSpec) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(tool.category.tint.gradient)
                Image(systemName: tool.symbol).font(.title2.weight(.semibold)).foregroundStyle(.white)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title).font(.title2.weight(.bold))
                Text(tool.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder func detail(for tool: ToolSpec) -> some View {
        switch tool.kind {
        case .files(let ft): FileToolView(state: model.state(for: tool), tool: ft)
        case .diskMap: DiskMapView(model: model.diskMap)
        case .duplicates: DuplicatesView(model: model.duplicates)
        case .organize: OrganizerView(model: model.organizer)
        case .keepAwake: KeepAwakeView(model: model.keepAwake)
        case .hiddenSettings: HiddenSettingsView(model: model.hidden)
        case .launcher: LauncherSettingsView(model: AppModels.shared.launcherSettings)
        case .captureText: CaptureTextView()
        case .colorPicker: ColorPickerToolView()
        case .recordScreen: RecordScreenView(model: model.recorder)
        case .pixelTest: PixelTestView()
        case .photos: PhotosSearchView(model: model.photos)
        case .fillForm: FormFillView(model: model.formFill)
        case .annotate: AnnotateView(model: model.annotate)
        }
    }

    var grid: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .toolbox, subtitle: "\(ToolCatalog.all.count) tools for files, media and your Mac") {
                TextField("Search tools", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            Picker("", selection: $model.category) {
                ForEach(ToolCategory.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 20).padding(.bottom, 12)

            ScrollView {
                connectCard
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                    ForEach(model.tools) { tool in
                        Button { model.openTool = tool.id } label: { ToolCard(tool: tool) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
                if model.tools.isEmpty {
                    Text("No tools match \"\(model.search)\".").foregroundStyle(.secondary).padding(40)
                }
            }
        }
    }
}

extension ToolboxView {
    var connectCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Section.toolbox.tint)
                Text("Use these tools from your AI apps").font(.headline)
                Spacer()
                Button(model.showConnect ? "Hide" : "Connect…") {
                    model.showConnect.toggle()
                    if model.showConnect { model.refreshConnections() }
                }
            }
            if model.showConnect {
                Text("Then ask Claude, ChatGPT or Cursor in plain words, like \"compress the video on my Desktop\". They run Opti's tools on this Mac through MCP. The tools only read, or make new files next to the originals; nothing is moved or deleted. Each app's settings file is backed up before it's changed.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(MCPConnect.App.allCases) { app in
                        let on = model.connected[app] == true
                        Button { model.toggleConnection(app) } label: {
                            Label(app.rawValue, systemImage: on ? "checkmark.circle.fill" : "plus.circle")
                        }
                        .tint(on ? .green : nil)
                        .disabled(!app.installed && !on)
                        .help(on ? "Connected. Click to remove." : app.installed ? "Add Opti to \(app.rawValue)" : "\(app.rawValue) isn't installed")
                    }
                }
                if let m = model.connectMessage { Text(m).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .padding(.horizontal, 20).padding(.bottom, 10)
    }
}

struct ToolCard: View {
    let tool: ToolSpec
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(tool.category.tint.opacity(0.16))
                Image(systemName: tool.symbol).font(.title3).foregroundStyle(tool.category.tint)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(tool.title).font(.headline)
                Text(tool.detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .contentShape(Rectangle())
    }
}
