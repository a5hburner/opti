import SwiftUI
import UserNotifications

/// Runs Care's checks every few hours while Opti is open (in its window or only in the menu bar).
@MainActor @Observable
final class CareMonitor: NSObject, UNUserNotificationCenterDelegate {
    var enabled = UserDefaults.standard.bool(forKey: "careEnabled")
    var state = Care.load()
    var recent: [CareAlert] = []
    var permissionDenied = false
    private var timer: Timer?

    var forecast: String {
        let disk = SystemStats.disk()
        if let d = Care.daysUntilFull(state.samples, floor: disk.total / 20) {
            return d <= 0 ? "Your disk is about to fill up." : "At the recent rate, your disk may be full in about \(d) day\(d == 1 ? "" : "s")."
        }
        return state.samples.count < 4 ? "Opti needs a few days of readings to forecast your storage." : "Free space isn't shrinking. No forecast needed."
    }

    func start() {
        UNUserNotificationCenter.current().delegate = self
        guard enabled else { return }
        schedule()
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "careEnabled")
        if on {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                Task { @MainActor in self.permissionDenied = !granted }
            }
            schedule()
            run()
        } else {
            timer?.invalidate(); timer = nil
        }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in Task { @MainActor in self?.run() } }
        // First check a little after launch, so it doesn't slow startup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.run() }
    }

    func run() {
        guard enabled else { return }
        var s = state
        Task {
            let (report, updates) = await Task.detached(priority: .utility) { (HealthChecker.quick(), UpdateChecker.macOSUpdates()) }.value
            var alerts = Care.check(&s, report: report, macOSUpdates: updates)
            if let weekly = Care.weekly(&s, report: report) { alerts.append(weekly) }
            state = s
            Care.save(s)
            recent = (alerts + recent).prefix(10).map { $0 }
            for a in alerts { notify(a) }
        }
    }

    private func notify(_ a: CareAlert) {
        let content = UNMutableNotificationContent()
        content.title = a.title
        content.body = a.body
        content.userInfo = ["section": a.section]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.key + UUID().uuidString, content: content, trigger: nil))
    }

    // Clicking a notification opens Opti on the right screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let section = response.notification.request.content.userInfo["section"] as? String ?? "Health"
        await MainActor.run {
            AppModels.shared.router.go(section)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

struct CareCard: View {
    @Bindable var care: CareMonitor

    var body: some View {
        Card(title: "Care") {
            Toggle("Watch my Mac", isOn: Binding(get: { care.enabled }, set: { care.setEnabled($0) })).toggleStyle(.switch)
        } content: {
            Text("Every few hours Opti checks storage, backups, updates, security and memory, and sends a notification early when something needs you, plus a short report each week. It changes nothing by itself. It runs while Opti is open, including when it's only in the menu bar; turn on \"Open Opti at login\" under Routines to keep it running.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if care.permissionDenied {
                Label("Notifications are off for Opti. Turn them on in System Settings → Notifications → Opti.", systemImage: "bell.slash")
                    .font(.callout).foregroundStyle(.orange)
            }
            if care.enabled {
                Label(care.forecast, systemImage: "chart.line.downtrend.xyaxis").font(.callout)
                if !care.state.weeklyReport.isEmpty {
                    Text("This week").font(.callout.weight(.semibold)).padding(.top, 4)
                    ForEach(care.state.weeklyReport, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                }
                if let last = care.state.lastCheck {
                    Text("Last checked \(last.relative).").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }
}
