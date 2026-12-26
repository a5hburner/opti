import Testing
import Foundation
import AppKit
@testable import OptiCore

@Suite struct ExpenseTests {
    @Test func readsReceiptText() {
        let f = URL(fileURLWithPath: "/tmp/r.jpg")
        let r = ExpenseReport.parse("KOFI'S CAFE\nAccra Mall\n12/11/2026\nLatte 25.00\nCroissant 18.50\nSubtotal 43.50\nVAT 6.52\nTOTAL GH₵ 50.02\nCard", file: f)!
        #expect(r.merchant == "KOFI'S CAFE" && r.total == 50.02 && r.currency == "GHS")
        #expect(r.date != nil)
        let eu = ExpenseReport.parse("Boulangerie Paul\nTotal: 1.234,50 €\nMerci", file: f)!
        #expect(eu.total == 1234.5 && eu.currency == "EUR")
        #expect(ExpenseReport.parse("Team agenda\n9:00 Standup\n10:30 Review", file: f) == nil)
    }

    static func receipt(_ lines: [String], _ name: String, in dir: URL) throws -> URL {
        let img = NSImage(size: NSSize(width: 700, height: 120 + lines.count * 50), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            for (i, l) in lines.enumerated() {
                (l as NSString).draw(at: NSPoint(x: 40, y: 40 + i * 50), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 30, weight: .regular), .foregroundColor: NSColor.black])
            }
            return true
        }
        let url = dir.appendingPathComponent(name)
        try NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    @Test func makesReportFromPhotos() throws {
        let home = try FakeHome()
        let a = try Self.receipt(["MAX MART", "03/12/2026", "Milk 12.00", "TOTAL $ 12.00"], "a.png", in: home.url)
        let b = try Self.receipt(["SHELL STATION", "05/12/2026", "Fuel 60.00", "TOTAL $ 60.00"], "b.png", in: home.url)
        let bAgain = try Self.receipt(["SHELL STATION", "05/12/2026", "Fuel 60.00", "TOTAL $ 60.00", " "], "b-again.png", in: home.url)
        let agenda = try Self.receipt(["Team agenda", "9:00 Standup"], "agenda.png", in: home.url)
        let r = try ExpenseReport.make(from: [a, b, bAgain, agenda])
        print("expense: \(r.receipts.map { "\($0.merchant) \($0.total)" }), dupes \(r.duplicates.map(\.lastPathComponent)), skipped \(r.skipped.map(\.lastPathComponent))")
        #expect(r.receipts.count == 2)
        #expect(r.totals["USD"] == 72)
        #expect(r.duplicates.map(\.lastPathComponent) == ["b-again.png"])
        #expect(r.skipped.map(\.lastPathComponent) == ["agenda.png"])
        #expect(FileManager.default.fileExists(atPath: r.pdf.path))
        #expect(try String(contentsOf: r.csv, encoding: .utf8).contains("SHELL STATION"))
    }

    @Test func agentReadsExpenseRequests() async throws {
        let plan = try await AgentPlanner.plan("make an expense report from my Receipts folder and email it to sam@example.com")
        #expect(plan.source == .rules)
        guard case .expenseReport(let f) = plan.actions.first else { Issue.record("expected report, got \(plan.actions)"); return }
        #expect(f.nameContains == "folder:receipts")
        #expect(plan.actions.contains { if case .email(let to, _, _) = $0 { to == "sam@example.com" } else { false } })
    }
}

@Suite struct HealthExtraTests {
    @Test func wakeReasons() {
        let sample = """
        Listed by owning process:
           pid 70645(SoftwareUpdateNotificationManag): [0x000a] 00:25:25 PreventUserIdleSystemSleep named: "com.apple.SoftwareUpdate.Restart"
           pid 77529(Claude): [0x000b] 00:01:24 NoIdleSleepAssertion named: "Electron"
           pid 537(powerd): [0x000c] 00:51:49 PreventUserIdleSystemSleep named: "Powerd - Prevent sleep while display is on"
           pid 593(WindowServer): [0x000d] 00:00:00 UserIsActive named: "tickle"
        """
        let w = WakeReasons.parse(sample)
        #expect(w.map(\.app) == ["SoftwareUpdateNotificationManag", "Claude"])
        #expect(w[1].what == "keeping your Mac awake" && w[1].duration == "00:01:24")
    }

    @Test func agentsGroupChildren() {
        func p(_ pid: pid_t, _ path: String, parent: pid_t, cpu: Double, mem: UInt64) -> ProcessSample {
            var s = ProcessSample(pid: pid, name: (path as NSString).lastPathComponent, memory: mem, cpu: cpu, isMine: true)
            s.path = path; s.parent = parent; return s
        }
        let samples = [p(10, "/Applications/Claude.app/Contents/MacOS/Claude", parent: 1, cpu: 0.1, mem: 300),
                       p(11, "/Applications/Claude.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", parent: 10, cpu: 0.2, mem: 200),
                       p(20, "/Users/x/.local/bin/claude", parent: 5, cpu: 0.05, mem: 100),
                       p(21, "/usr/local/bin/node", parent: 20, cpu: 0.3, mem: 400),
                       p(30, "/Applications/Safari.app/Contents/MacOS/Safari", parent: 1, cpu: 0.5, mem: 900)]
        let u = AIAgents.usage(samples)
        #expect(u.map(\.name).sorted() == ["Claude", "Claude Code"])
        let code = u.first { $0.name == "Claude Code" }!
        #expect(code.memory == 500 && code.pids == [20, 21] && code.appPath == nil)
        #expect(u.first { $0.name == "Claude" }!.appPath == "/Applications/Claude.app")
    }

    @Test func historySeries() {
        let now = Date()
        let s = (0..<120).map { i in HistorySample(t: now.addingTimeInterval(-Double(i) * 60), cpu: i <= 60 ? 0.5 : 0.1, mem: 0.6, pressure: 0, freeGB: 100, thermal: 0) }
        let hour = HealthHistory.series(s, span: 3600, buckets: 6, now: now) { $0.cpu }
        #expect(hour.count == 6 && hour.allSatisfy { abs($0.1 - 0.5) < 0.001 })
        #expect(HealthHistory.trim(s + [HistorySample(t: now.addingTimeInterval(-8 * 86_400), cpu: 0, mem: 0, pressure: 0, freeGB: 0, thermal: 0)], now: now).count == 120)
    }
}
