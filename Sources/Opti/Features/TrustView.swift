import SwiftUI
import AppKit

@MainActor @Observable
final class TrustModel {
    enum Tab: String, CaseIterable, Identifiable { case apps = "Apps", startup = "Startup Items", extensions = "Browser Extensions"; var id: String { rawValue } }
    var tab: Tab = .apps
    var apps: [AppTrust] = []
    var startup: [StartupTrust] = []
    var extensions: [BrowserExtension] = []
    var loading = false
    var loaded = false
    var message: String?

    var needsLook: Int { apps.filter { !$0.status.checkedByApple }.count + startup.filter(\.appGone).count + extensions.filter { !$0.fromStore }.count }

    func load() {
        loading = true
        Task {
            let (a, s, e) = await Task.detached(priority: .userInitiated) { (TrustCheck.apps(), TrustCheck.startup(), TrustCheck.extensions()) }.value
            apps = a; startup = s; extensions = e
            loading = false; loaded = true
        }
    }

    /// Turns off a startup item, with Undo in the Agent's history.
    func turnOff(_ s: StartupTrust) {
        Task {
            let result: Result<URL, Error> = await Task.detached {
                do { return .success(try LoginItems.setEnabled(s.agent, false)) } catch { return .failure(error) }
            }.value
            switch result {
            case .success(let dest):
                let record = AgentRecord(request: "Trust Check: turn off \(s.friendlyName)", date: Date(), summary: ["Turned off \(s.friendlyName)."],
                                         undo: [.moved(from: s.agent.url, to: dest)])
                var records = AgentJournal.load(); records.append(record); AgentJournal.save(records)
                AppModels.shared.agent.records = records
                message = "Turned off \(s.friendlyName). Undo it from Agent → History."
            case .failure(let e):
                if case LoginItems.ToggleError.cancelled = e { return }
                message = "Couldn't turn off \(s.friendlyName): \(e.localizedDescription)"
            }
            startup = await Task.detached { TrustCheck.startup() }.value
        }
    }
}

struct TrustView: View {
    @Bindable var model: TrustModel

    var body: some View {
        VStack(spacing: 0) {
            FeatureHeader(section: .trust, subtitle: subtitle) {
                Picker("", selection: $model.tab) { ForEach(TrustModel.Tab.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 380)
            }
            if let m = model.message {
                HStack { Label(m, systemImage: "info.circle"); Spacer(); Button("Dismiss") { model.message = nil }.buttonStyle(.borderless) }
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            if !model.loaded {
                ScanningView(text: "Checking who made each app…")
            } else {
                switch model.tab {
                case .apps: appsList
                case .startup: startupList
                case .extensions: extensionsList
                }
            }
            Text("Trust Check isn't an antivirus: macOS blocks known malware by itself. It shows who made what's on your Mac, so you can remove what you don't recognize. Nothing leaves your Mac.")
                .font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if !model.loaded && !model.loading { model.load() } }
    }

    var subtitle: String {
        guard model.loaded else { return "Who made each app, and did Apple check it?" }
        return model.needsLook == 0 ? "Everything checks out." : "\(model.needsLook) item\(model.needsLook == 1 ? "" : "s") worth a look"
    }

    func badge(_ text: String, good: Bool) -> some View {
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill((good ? Color.green : Color.orange).opacity(0.15)))
            .foregroundStyle(good ? Color.green : Color.orange)
    }

    var appsList: some View {
        List(model.apps) { a in
            HStack(spacing: 12) {
                FileIcon(url: a.url, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.name).font(.headline)
                    Text([a.maker.map { "By \($0)" }, a.source].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    if !a.status.checkedByApple {
                        Text(a.status.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                badge(a.status.label, good: a.status.checkedByApple)
                Menu {
                    Button("Show in Finder") { Finder.reveal(a.url) }
                    if a.status != .apple && a.status != .webApp {
                        Button("Uninstall…") {
                            AppModels.shared.apps.load()
                            AppModels.shared.apps.select(a.url)
                            AppModels.shared.router.section = .uninstaller
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30)
            }
            .padding(.vertical, 3)
        }
    }

    var startupList: some View {
        List {
            if model.startup.isEmpty { Text("No startup items from other apps.").foregroundStyle(.secondary) }
            ForEach(model.startup) { s in
                HStack(spacing: 12) {
                    Image(systemName: s.agent.scope == .systemDaemon ? "gearshape.2" : "gearshape").font(.title3).frame(width: 28).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.friendlyName).font(.headline)
                        Text(s.appGone ? "Its app is gone. Left behind, and safe to turn off."
                                       : [s.maker.map { "By \($0)" }, s.agent.enabled ? nil : "Turned off"].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(s.agent.label).font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if s.appGone { badge("App is gone", good: false) }
                    else if let st = s.status { badge(st.label, good: st.checkedByApple) }
                    if s.agent.enabled {
                        Button("Turn Off") { model.turnOff(s) }
                            .help(s.agent.scope.needsAdmin ? "Asks for your password. Undo from Agent → History." : "Undo from Agent → History.")
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }

    var extensionsList: some View {
        List {
            if model.extensions.isEmpty {
                Text("No browser extensions found in Safari, Chrome, Edge or Brave.").foregroundStyle(.secondary)
            }
            ForEach(model.extensions) { e in
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension").font(.title3).frame(width: 28).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.name).font(.headline)
                        Text("\(e.browser)\(e.version.isEmpty ? "" : " · version \(e.version)")").font(.caption).foregroundStyle(.secondary)
                        if !e.fromStore {
                            Text("Not from the \(e.browser) store. If you don't remember adding it, remove it in \(e.browser)'s Extensions settings.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    badge(e.fromStore ? "From the store" : "Not from the store", good: e.fromStore)
                    if let f = e.folder { Button { Finder.reveal(f) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless) }
                }
                .padding(.vertical, 3)
            }
        }
    }
}
