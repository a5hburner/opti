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
