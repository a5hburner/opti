import Testing
import Foundation
import AppKit
import AVFoundation
import PDFKit
import ImageIO
@testable import OptiCore

@Suite struct LauncherTests {
    @Test func appMatching() {
        #expect(AppSearch.score("saf", "Safari") != nil)
        #expect(AppSearch.score("saffari", "Safari") != nil)          // one typo
        #expect(AppSearch.score("vsc", "Visual Studio Code") != nil)  // initials
        #expect(AppSearch.score("studio", "Visual Studio Code") != nil)
        #expect(AppSearch.score("xyz", "Safari") == nil)
        let apps = [LaunchApp(name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")),
                    LaunchApp(name: "Slack", url: URL(fileURLWithPath: "/Applications/Slack.app"))]
        #expect(AppSearch.search("s", in: apps, learned: ["s": "/Applications/Slack.app"]).first?.name == "Slack")
    }

    @Test func calculator() {
        #expect(Calculator.evaluate("17 × 72.6 + 20%")! - 1481.04 < 0.001)
        #expect(Calculator.evaluate("20% of 150") == 30)
        #expect(Calculator.evaluate("(3+4)*2") == 14)
        #expect(Calculator.evaluate("7/2") == 3.5)
        #expect(Calculator.evaluate("1/0") == nil)
        #expect(Calculator.evaluate("safari") == nil)
        #expect(Calculator.evaluate("2024") == nil)       // a bare number isn't a sum
        #expect(Calculator.evaluate("rm -rf /") == nil)
    }

    @Test func units() {
        let km = Calculator.convert("5 km in miles")!
        #expect(abs(km.value - 3.10686) < 0.001 && km.unit == "miles")
        #expect(abs(Calculator.convert("100 f to c")!.value - 37.7778) < 0.001)
        #expect(Calculator.convert("2 gb in mb")!.value == 2000)
        #expect(Calculator.convert("5 km in kg") == nil)   // different kinds of unit
    }

    @Test func settingsAndWindows() {
        #expect(SettingsPanes.search("bluetooth").first?.title == "Bluetooth")
        #expect(SettingsPanes.search("login items").first?.title == "Login Items")
        #expect(WindowSnap.search("left half").contains(.leftHalf))
        let v = CGRect(x: 0, y: 25, width: 1600, height: 900)
        #expect(WindowSnap.leftHalf.frame(in: v, current: .zero) == CGRect(x: 0, y: 25, width: 800, height: 900))
        #expect(abs(WindowSnap.rightThird.frame(in: v, current: .zero).minX - 1600.0 * 2 / 3) < 0.01)
    }

    @Test func snippetsAndClipboard() {
        let s = Snippet(name: "Sign-off", keyword: ";so", text: "Thanks,\n{cursor}\nSent {weekday}")
        let (text, cursor) = s.expanded(clipboard: "x", now: Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17))!)
        #expect(text == "Thanks,\n\nSent Thursday")
        #expect(cursor == "\nSent Thursday".count)
        let old = ClipEntry(text: "old", kind: "text", app: nil, date: Date().addingTimeInterval(-40 * 86_400))
        var pinned = ClipEntry(text: "keep", kind: "text", app: nil, date: Date().addingTimeInterval(-400 * 86_400)); pinned.pinned = true
        let fresh = ClipEntry(text: "new", kind: "text", app: nil, date: Date())
        #expect(ClipboardStore.prune([old, pinned, fresh], days: 30).map(\.text) == ["keep", "new"])
        // Secret clipboard contents are never kept.
        let pb = NSPasteboard(name: NSPasteboard.Name("opti-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString("hunter2", forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        #expect(ClipboardStore.capture(pb, app: nil) == nil)
        pb.clearContents(); pb.setString("https://example.com", forType: .string)
        #expect(ClipboardStore.capture(pb, app: nil)?.kind == "link")
    }
}

@Suite(.serialized) struct HoldingTests {
    @Test func holdPutBackExpire() throws {
        let home = try FakeHome()
        Holding.rootOverride = home.url.appendingPathComponent("Held")
        defer { Holding.rootOverride = nil }
        let prefs = try home.file("Library/Preferences/com.example.app.plist")
        let data = try home.file("Library/Application Support/Example/data.db")
        #expect(Holding.shouldHold(prefs) && Holding.shouldHold(data))
        #expect(!Holding.shouldHold(home.url.appendingPathComponent("Library/Caches/com.example.app")))
        let batch = Holding.hold([prefs, data.deletingLastPathComponent()], label: "Example", rules: SafetyRules(home: home.url.path))!
        #expect(batch.items.count == 2 && !FileManager.default.fileExists(atPath: prefs.path))
        #expect(Holding.list().count == 1)
        #expect(Holding.putBack(batch) == 2)
        #expect(FileManager.default.fileExists(atPath: data.path))
        _ = Holding.hold([prefs], label: "Old", rules: SafetyRules(home: home.url.path), now: Date().addingTimeInterval(-31 * 86_400))
        #expect(Holding.expire() == 1)
        #expect(Holding.list().isEmpty)
    }
}

@Suite struct FileToolTests {
    @Test func renameZipFingerprintCountQR() throws {
        let home = try FakeHome()
        let a = try home.file("IMG_2210.jpg"), b = try home.file("IMG_2222.jpg")
        let plan = FileTools.renamePlan([a, b], pattern: "Goa {n}")
        #expect(plan.map(\.to.lastPathComponent) == ["Goa 1.jpg", "Goa 2.jpg"])
        let undo = FileTools.rename(plan)
        #expect(FileManager.default.fileExists(atPath: home.url.appendingPathComponent("Goa 2.jpg").path))
        _ = AgentExecutor.undo(undo) {}
        #expect(FileManager.default.fileExists(atPath: b.path))
        // A swap works.
        let swap = [FileTools.Rename(from: a, to: b), FileTools.Rename(from: b, to: a)]
        #expect(FileTools.rename(swap).count == 2)

        let txt = home.url.appendingPathComponent("abc.txt")
        try "abc".write(to: txt, atomically: true, encoding: .utf8)
        #expect(try FileTools.fingerprint(txt).contains("SHA-256: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #expect(try FileTools.wordCount(txt).hasPrefix("1 words"))
        let zip = try FileTools.zip([a, b], name: "Photos")
        #expect(zip.lastPathComponent == "Photos.zip")
        let qr = try FileTools.qrCode("https://brello.ai", folder: home.url)
        #expect(FileManager.default.fileExists(atPath: qr.path))
    }
}

@Suite(.serialized) struct MoreMediaTests {
    @Test func imagesVideosPDFs() async throws {
        let home = try FakeHome()
        let photo = try Fixtures.photo(in: home.url)
        let rotated = try MoreImageTools.rotate(photo, how: "Rotate Right")
        #expect(ImageTools.pixelSize(rotated)! == (800, 1200))
        #expect(FileManager.default.fileExists(atPath: try MoreImageTools.watermark(photo, text: "© Opti", position: "Bottom Right").path))
        #expect(ImageTools.pixelSize(try MoreImageTools.frameScreenshot(photo, style: "Ocean"))!.0 > 1200)
        #expect(throws: ToolError.self) { try MoreImageTools.blurFaces(photo) }   // no faces in a gradient

        let clip = try await Fixtures.video(in: home.url)
        let muted = try await MoreVideoTools.mute(clip)
        #expect(try await AVURLAsset(url: muted).loadTracks(withMediaType: .audio).isEmpty)
        let fast = try await MoreVideoTools.changeSpeed(clip, factor: 2)
        #expect(abs((await MediaTools.duration(fast) ?? 0) - 1.5) < 0.2)
        let merged = try await MoreVideoTools.merge([clip, clip])
        #expect(abs((await MediaTools.duration(merged) ?? 0) - 6) < 0.3)
        #expect(try await MoreVideoTools.extractFrames(clip, every: 1).count == 3)
        #expect(FileManager.default.fileExists(atPath: try await MoreVideoTools.removeMetadata(clip).path))

        let pdf = try Fixtures.pdf(in: home.url, name: "Doc", pages: 3)
        #expect(try MorePDFTools.toImages(pdf).count == 3)
        #expect(PDFDocument(url: try MorePDFTools.rotate(pdf, degrees: 90))?.page(at: 0)?.rotation == 90)
        let numbered = try MorePDFTools.addPageNumbers(pdf, position: "Bottom Center")
        #expect(PDFDocument(url: numbered)?.page(at: 2)?.annotations.first?.contents == "3")
        let locked = try MorePDFTools.protect(pdf, password: "s3cret")
        #expect(PDFDocument(url: locked)?.isLocked == true)
        #expect(throws: ToolError.self) { try MorePDFTools.removePassword(locked, password: "wrong") }
        let unlocked = try MorePDFTools.removePassword(locked, password: "s3cret")
        #expect(PDFDocument(url: unlocked)?.isLocked == false && PDFDocument(url: unlocked)?.pageCount == 3)
    }
}
