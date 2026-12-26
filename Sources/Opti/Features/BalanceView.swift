import SwiftUI
import AppKit

/// Remembers when each app was last in front, so Balance the Load can suggest quitting apps you've left alone.
@MainActor
final class AppActivity {
    static let shared = AppActivity()
    private(set) var lastActive: [pid_t: Date] = [:]
    let started = Date()

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { AppActivity.shared.lastActive[app.processIdentifier] = Date() }
        }
        if let front = NSWorkspace.shared.frontmostApplication { lastActive[front.processIdentifier] = Date() }
    }

    /// Apps not used for `minutes` (or ever, since Opti started that long ago) that hold a lot of memory.
    func idleApps(minutes: Double = 60, minMemory: UInt64 = 300_000_000) -> [(NSRunningApplication, UInt64)] {
        let samples = Dictionary(uniqueKeysWithValues: ProcessList().sample().map { ($0.pid, $0.memory) })
        let cutoff = Date().addingTimeInterval(-minutes * 60)
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isActive, app.processIdentifier != getpid(),
                  app.bundleIdentifier != "com.apple.finder" else { return nil }
            let last = lastActive[app.processIdentifier] ?? (started < cutoff ? .distantPast : Date())
            guard last < cutoff, let mem = samples[app.processIdentifier], mem >= minMemory else { return nil }
            return (app, mem)
        }
        .sorted { $0.1 > $1.1 }
    }
}

@MainActor @Observable
final class BalanceModel {
    var working = false
    var moved: [LoadBalancer.Busy] = []
    var idle: [(name: String, pid: pid_t, memory: UInt64)] = []
    var ran = false
    var message: String?

    func balance() {
        working = true
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            let busy = await Task.detached { LoadBalancer.heavyBackground(frontmost: front) }.value
            moved = busy.filter { LoadBalancer.setBackground($0.pid, true) }
            idle = AppActivity.shared.idleApps().map { ($0.0.localizedName ?? "App", $0.0.processIdentifier, $0.1) }
            working = false
            ran = true
        }
    }

    func restore(_ b: LoadBalancer.Busy) {
        LoadBalancer.setBackground(b.pid, false)
        moved.removeAll { $0.pid == b.pid }
    }

    func restoreAll() {
        for b in moved { LoadBalancer.setBackground(b.pid, false) }
        moved = []
        message = "Everything is back to normal priority."
    }

    func quit(_ pid: pid_t, name: String) {
        // A polite quit: the app can ask you to save first.
        NSRunningApplication(processIdentifier: pid)?.terminate()
        idle.removeAll { $0.pid == pid }
        message = "Asked \(name) to quit. If it has unsaved work, it will ask you first."
    }
}

struct BalanceCard: View {
    @Bindable var model: BalanceModel

    var body: some View {
        Card(title: "Balance the Load") {
            Button(model.working ? "Balancing…" : "Balance Now") { model.balance() }
                .buttonStyle(.borderedProminent).tint(.indigo).disabled(model.working)
        } content: {
            Text("Moves heavy background work to the low-power cores so the app you're using stays smooth, and suggests apps to quit that you haven't used in an hour.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.ran {
                if model.moved.isEmpty {
                    Label("Nothing in the background is working hard right now.", systemImage: "checkmark.circle").font(.callout)
                } else {
                    HStack {
                        Text("Moved to the low-power cores:").font(.callout.weight(.semibold))
                        Spacer()
                        Button("Put All Back") { model.restoreAll() }.buttonStyle(.borderless)
                    }
                    ForEach(model.moved) { b in
                        HStack {
                            Text(b.name)
                            Text("\(Int(b.cpu * 100))% of a core").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Put Back") { model.restore(b) }.buttonStyle(.borderless)
                        }
                    }
                }
                if !model.idle.isEmpty {
                    Text("Apps you haven't used in an hour:").font(.callout.weight(.semibold)).padding(.top, 4)
                    ForEach(model.idle, id: \.pid) { app in
                        HStack {
                            Text(app.name)
                            Text(app.memory.bytesString).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Quit") { model.quit(app.pid, name: app.name) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            if let m = model.message { Text(m).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
