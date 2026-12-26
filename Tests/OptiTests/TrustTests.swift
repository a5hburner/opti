import Testing
import Foundation
@testable import OptiCore

@Suite struct TrustTests {
    @Test func makerNames() {
        #expect(TrustCheck.makerName("Developer ID Application: Google LLC (EQHXZ8M8AV)") == "Google LLC")
        #expect(TrustCheck.makerName("Developer ID Application: Yuji Adachi (39C7Z58M6Y)") == "Yuji Adachi")
    }

    @Test func friendlyNames() {
        let a = LaunchAgent(url: URL(fileURLWithPath: "/x.plist"), label: "com.microsoft.update.agent", program: nil, enabled: true, scope: .systemAgent)
        #expect(TrustCheck.friendlyName(a) == "Microsoft Update Agent")
        let b = LaunchAgent(url: URL(fileURLWithPath: "/y.plist"), label: "us.zoom.ZoomDaemon", program: nil, enabled: true, scope: .systemDaemon)
        #expect(TrustCheck.friendlyName(b) == "Zoom Daemon")
    }

    @Test func unsignedFileIsUnsigned() throws {
        let home = try FakeHome()
        let f = try home.file("script.sh")
        #expect(TrustCheck.signature(f).0 == .unsigned)
        #expect(TrustCheck.signature(URL(fileURLWithPath: "/System/Applications/Calculator.app")).0 == .apple)
    }

    @Test func thisMac() {
        let start = Date()
        let apps = TrustCheck.apps()
        print("trust: \(apps.count) apps in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        for a in apps { print("trust:   \(a.name) — \(a.status.label) — \(a.maker ?? "?") — \(a.source ?? "")") }
        for s in TrustCheck.startup() { print("trust: startup \(s.friendlyName)\(s.appGone ? " [app gone]" : "") — \(s.status?.label ?? "-") — \(s.maker ?? "")") }
        for e in TrustCheck.extensions() { print("trust: ext \(e.browser): \(e.name) \(e.version) \(e.fromStore ? "store" : "NOT FROM STORE")") }
        #expect(!apps.isEmpty)
    }
}
