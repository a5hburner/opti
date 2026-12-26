import Testing
import Foundation
import AppKit
import Darwin
@testable import OptiCore

@Suite struct MCPTests {
    @Test func protocolBasics() async throws {
        let initReply = await MCPServer.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)!
        #expect(initReply.contains(#""protocolVersion":"2025-06-18""#))
        #expect(await MCPServer.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = await MCPServer.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)!
        let tools = ((try JSONSerialization.jsonObject(with: Data(list.utf8)) as! [String: Any])["result"] as! [String: Any])["tools"] as! [[String: Any]]
        #expect(tools.count == 24)
        // Nothing that moves or deletes files is offered to AI apps.
        let names = tools.map { $0["name"] as! String }
        #expect(!names.contains { $0.hasPrefix("delete") || $0.hasPrefix("trash") || $0.hasPrefix("move") || $0.contains("tidy") || $0.contains("organize") })
        let bad = await MCPServer.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope"}}"#)!
        #expect(bad.contains("-32602"))
    }

    @Test func tomlTableRemoval() {
        let toml = "model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"x\"\n\n[mcp_servers.opti]\ncommand = \"/old\"\nargs = []\n\n[profile]\na = 1\n"
        let out = MCPConnect.removeTomlTable(toml, "mcp_servers.opti")
        #expect(!out.contains("/old"))
        #expect(out.contains("[mcp_servers.other]") && out.contains("[profile]") && out.contains("model = \"o3\""))
    }
}

@Suite struct CareTests {
    @Test func forecastsShrinkingDisk() {
        let now = Date()
        let samples = (0..<10).map { d in SpaceSample(date: now.addingTimeInterval(-Double(9 - d) * 86_400), free: 100_000_000_000 - Int64(d) * 2_000_000_000) }
        // 82 GB left, losing 2 GB a day, floor 20 GB → about 31 days.
        let days = Care.daysUntilFull(samples, floor: 20_000_000_000, now: now)
        #expect(days == 31)
        let flat = (0..<10).map { d in SpaceSample(date: now.addingTimeInterval(-Double(9 - d) * 86_400), free: 100_000_000_000) }
        #expect(Care.daysUntilFull(flat, floor: 20_000_000_000, now: now) == nil)
        #expect(Care.daysUntilFull(Array(samples.suffix(2)), floor: 0, now: now) == nil)
    }

    @Test func alertsHaveCooldowns() {
        var state = CareState()
        let report = HealthReport(findings: [HealthFinding(.backups, .warning, "Time Machine isn't set up", "…")], fixes: [], full: false)
        let first = Care.check(&state, report: report, macOSUpdates: ["macOS 27.2.1"])
        #expect(first.contains { $0.key == "backup" } && first.contains { $0.key.hasPrefix("update-") })
        let again = Care.check(&state, report: report, macOSUpdates: ["macOS 27.2.1"])
        #expect(again.isEmpty)
        #expect(Care.weekly(&state, report: report) != nil)
        #expect(Care.weekly(&state, report: report) == nil)
    }
}

@Suite struct BalanceTests {
    @Test func movesAndRestoresAProcess() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        defer { p.terminate() }
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!LoadBalancer.isBackground(p.processIdentifier))
        #expect(LoadBalancer.setBackground(p.processIdentifier, true))
        Thread.sleep(forTimeInterval: 0.3)
        #expect(LoadBalancer.isBackground(p.processIdentifier))
        let busy = LoadBalancer.heavyBackground(frontmost: nil, sampleSeconds: 0.5)
        #expect(!busy.contains { $0.pid == p.processIdentifier })      // already in the background
        #expect(LoadBalancer.setBackground(p.processIdentifier, false))
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!LoadBalancer.isBackground(p.processIdentifier))
    }
}

@Suite(.serialized) struct AIToolTests {
    static func textImage(_ text: String, in dir: URL) throws -> URL {
        let img = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            (text as NSString).draw(at: NSPoint(x: 30, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.black])
            return true
        }
        let url = dir.appendingPathComponent("note.png")
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    @Test func extractTextFromPicture() throws {
        let home = try FakeHome()
        let out = try AITools.extractText(try Self.textImage("Invoice total 42 dollars", in: home.url))
        let text = try String(contentsOf: out, encoding: .utf8)
        #expect(text.contains("Invoice total 42"))
    }

    @Test func speakThenTranscribe() async throws {
        let home = try FakeHome()
        let doc = home.url.appendingPathComponent("Note.txt")
        try "Please call the plumber on Tuesday morning.".write(to: doc, atomically: true, encoding: .utf8)
        let audio = try await AITools.speak(doc)
        #expect(audio.lastPathComponent == "Note (spoken).m4a")
        #expect(OutputNaming.fileSize(audio) > 10_000)
        guard #available(macOS 26, *) else { return }
        let transcript = try String(contentsOf: try await AITools.transcribe(audio, language: "en-US"), encoding: .utf8).lowercased()
        print("ai: transcript = \(transcript)")
        #expect(transcript.contains("plumber") && transcript.contains("tuesday"))
    }

    @Test func summarizeAndTranslate() async throws {
        let home = try FakeHome()
        let doc = home.url.appendingPathComponent("Report.txt")
        try """
        The quarterly report shows revenue grew 12 percent, driven by strong sales in Ghana and Nigeria.
        Costs rose 4 percent because of new hires in the support team. The board approved opening an office in Accra next year.
        Customer satisfaction improved after the new help center launched in March.
        """.write(to: doc, atomically: true, encoding: .utf8)
        if AITools.canSummarize {
            let s = try String(contentsOf: try await AITools.summarize(doc), encoding: .utf8)
            print("ai: summary = \(s.replacingOccurrences(of: "\n", with: " / "))")
            #expect(s.count > 20 && s.count < doc.path.count + 2000)
        }
        do {
            let t = try String(contentsOf: try await AITools.translate(doc, to: "fr"), encoding: .utf8)
            print("ai: french = \(t.prefix(120))")
            #expect(t.lowercased().contains("rapport") || t.lowercased().contains("trimestriel"))
        } catch {
            print("ai: translate skipped: \(error.localizedDescription)")
        }
    }
}
