import Testing
import Foundation
@testable import OptiCore

@Suite struct HealthTests {
    @Test func scoring() {
        #expect(HealthChecker.score([]) == 100)
        #expect(HealthChecker.score([HealthFinding(.storage, .warning, "a", "b"), HealthFinding(.backups, .critical, "c", "d")]) == 72)
        let r = HealthReport(findings: [HealthFinding(.storage, .good, "ok", ""), HealthFinding(.backups, .warning, "no backup", "")], fixes: [], full: false)
        #expect(r.state(of: .backups) == .warning)
        #expect(r.state(of: .storage) == .good)
        #expect(r.sentence == "1 thing to look at.")
    }

    @Test func quickCheckOnThisMac() {
        let r = HealthChecker.quick()
        print("health: score \(r.score) — \(r.sentence)")
        for f in r.findings { print("health:   [\(f.area.rawValue)] \(f.severity) \(f.title)") }
        #expect(!r.findings.isEmpty)
        #expect(Set(r.findings.map(\.area)).isSuperset(of: [.storage, .memory, .security, .backups, .stability, .startup]))
    }

    @Test func fixAndUndo() throws {
        let home = try FakeHome()
        let a = try home.file("Library/Caches/com.example.one/cache.db", bytes: 50_000)
        let b = try home.file("Downloads/Old.dmg", bytes: 80_000)
        let items = [FixItem(id: "1", title: "Caches", detail: "", size: 50_000, kind: .trash([a.deletingLastPathComponent()]), tickedByDefault: true, ownFiles: false),
                     FixItem(id: "2", title: "Installers", detail: "", size: 80_000, kind: .trash([b]), tickedByDefault: false, ownFiles: true)]
        let (summary, undo) = HealthChecker.fix(items, rules: SafetyRules(home: home.url.path))
        #expect(summary.count == 2)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(!FileManager.default.fileExists(atPath: b.path))
        _ = AgentExecutor.undo(undo) {}
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
    }
}
