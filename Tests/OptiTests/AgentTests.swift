import Testing
import Foundation
@testable import OptiCore

@Suite struct AgentRuleTests {
    @Test func splitsClauses() {
        #expect(AgentRules.clauses("Hide the Dock, mute the sound and keep my Mac awake for 2 hours.") ==
                ["Hide the Dock", "mute the sound", "keep my Mac awake for 2 hours"])
    }

    @Test func readsSettingsAndKeepAwake() {
        let a = AgentRules.parse("hide the dock, mute the sound and keep my mac awake for 2 hours")
        #expect(a == [.setting(.dockAutohide, value: "on"), .setting(.mute, value: "on"), .keepAwake(minutes: 120)])
        #expect(AgentRules.parse("turn off dark mode") == [.setting(.darkMode, value: "off")])
        #expect(AgentRules.parse("switch to light mode") == [.setting(.darkMode, value: "off")])
        #expect(AgentRules.parse("set the volume to 30%") == [.setting(.volume, value: "30")])
        #expect(AgentRules.parse("keep my mac awake for 45 minutes") == [.keepAwake(minutes: 45)])
        #expect(AgentRules.parse("tidy up my desktop") == [.tidy(place: .desktop)])
        #expect(AgentRules.parse("how much disk space do I have?") == [.info(.diskSpace)])
        #expect(AgentRules.parse("is dark mode on?") == [.info(.darkMode)])
        #expect(AgentRules.parse("open safari") == [.openApp("safari")])
    }

    @Test func leavesHarderRequestsToTheModel() {
        #expect(AgentRules.parse("zip the PDFs in Downloads and email them to sam@example.com") == nil)
        #expect(AgentRules.parse("move the screenshots on my desktop into a folder called Shots") == nil)
    }

    @Test func readsFactsFromWords() {
        let f = RequestFacts("Move the screenshots on my Desktop older than 2 weeks into a folder called Old shots")
        #expect(f.place == .desktop)
        #expect(f.kind == .screenshot)
        #expect(f.olderThanDays == 14)
        #expect(f.folderName == "Old shots")
        let g = RequestFacts("zip PDFs over 5 MB from last week in downloads and email them to Sam@Example.com")
        #expect(g.kind == .pdf && g.place == .downloads && g.minSizeMB == 5 && g.newerThanDays == 7)
        #expect(g.email == "Sam@Example.com")
    }

    @Test func validationDropsUnaskedSteps() {
        let raw = [AgentPlanner.RawStep(action: "find_files", place: "downloads", kind: "pdf"),
                   AgentPlanner.RawStep(action: "zip_files"),
                   AgentPlanner.RawStep(action: "draft_email", recipient: "accountant"),
                   AgentPlanner.RawStep(action: "tidy_folder", place: "downloads"),          // not asked for
                   AgentPlanner.RawStep(action: "trash_files", place: "downloads")]          // not asked for
        let a = AgentPlanner.validate(raw, request: "zip the PDFs in Downloads and email them to my accountant")
        #expect(a.count == 3)
        #expect(a[0] == .find(FileFilter(place: .downloads, kind: .pdf)))
        if case .email(let to, _, _) = a[2] { #expect(to == "accountant") } else { Issue.record("expected email") }
    }

    @Test func validationFixesWrongFolderAndKind() {
        let raw = [AgentPlanner.RawStep(action: "move_files", place: "documents", kind: "image", folderName: "screenshots")]
        let a = AgentPlanner.validate(raw, request: "move screenshots on my desktop into a folder called Screenshots")
        #expect(a == [.move(FileFilter(place: .desktop, kind: .screenshot), folderName: "Screenshots")])
    }
}

@Suite struct AgentExecutorTests {
    @Test func tidyMoveZipTrashAndUndo() throws {
        let home = try FakeHome()
        let desk = home.url.appendingPathComponent("Desktop")
        try FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        for n in ["Screenshot 2026-12-01 at 10.00.00.png", "Screenshot 2026-12-02 at 11.00.00.png", "invoice.pdf", "photo.jpg", "notes.txt"] {
            try Data(repeating: 1, count: 2000).write(to: desk.appendingPathComponent(n))
        }
        // Move screenshots into a named folder, then undo.
        let move = AgentExecutor.prepare([.move(FileFilter(place: .desktop, kind: .screenshot), folderName: "Shots")], home: home.url)
        guard case .moves(let moves, _) = move[0] else { Issue.record("expected moves"); return }
        #expect(moves.count == 2 && move[0].needsConfirmation)
        let (r1, undo1) = AgentExecutor.execute(move, rules: SafetyRules(home: home.url.path)) { _ in true }
        #expect(r1[0].ok)
        #expect(FileManager.default.fileExists(atPath: desk.appendingPathComponent("Shots/Screenshot 2026-12-01 at 10.00.00.png").path))
        _ = AgentExecutor.undo(undo1) {}
        #expect(FileManager.default.fileExists(atPath: desk.appendingPathComponent("Screenshot 2026-12-01 at 10.00.00.png").path))
        #expect(!FileManager.default.fileExists(atPath: desk.appendingPathComponent("Shots").path))

        // Tidy: screenshots get their own folder.
        let tidy = AgentExecutor.prepare([.tidy(place: .desktop)], home: home.url)
        guard case .moves(let tm, _) = tidy[0] else { Issue.record("expected tidy moves"); return }
        let dests = Set(tm.map { $0.to.deletingLastPathComponent().lastPathComponent })
        #expect(dests == ["Screenshots", "Documents", "Images"])
        let (_, undo2) = AgentExecutor.execute(tidy, rules: SafetyRules(home: home.url.path)) { _ in true }
        _ = AgentExecutor.undo(undo2) {}
        #expect((try FileManager.default.contentsOfDirectory(atPath: desk.path)).filter { !$0.hasPrefix(".") }.count == 5)

        // Find PDFs, zip them, and undo removes the zip.
        let zip = AgentExecutor.prepare([.find(FileFilter(place: .desktop, kind: .pdf)), .zip(nil, name: "Invoices")], home: home.url)
        let (r3, undo3) = AgentExecutor.execute(zip, rules: SafetyRules(home: home.url.path)) { _ in true }
        #expect(r3[1].ok)
        let zipURL = desk.appendingPathComponent("Invoices.zip")
        #expect(FileManager.default.fileExists(atPath: zipURL.path))
        let listing = Shell.run("/usr/bin/unzip", ["-l", zipURL.path]).output
        #expect(listing.contains("Invoices/invoice.pdf"))
        _ = AgentExecutor.undo(undo3) {}
        #expect(!FileManager.default.fileExists(atPath: zipURL.path))
    }

    @Test func emailWithoutAddressAsks() throws {
        let home = try FakeHome()
        let steps = AgentExecutor.prepare([.email(to: "my dentist", subject: nil, body: nil)], home: home.url)
        #expect(steps == [.question("What is my dentist's email address?")])
    }
}

@Suite struct AgentModelTests {
    /// Plans real requests with Apple's on-device model when this Mac has it. Plans only; runs nothing.
    @Test func plansWithModel() async throws {
        guard AgentPlanner.modelAvailable else { print("agent: model not available, skipped"); return }
        let requests = [
            "move the screenshots on my desktop into a folder called Screenshots",
            "zip the PDFs in Downloads and email them to sam@example.com",
            "delete the installers in my downloads older than a month",
            "find videos bigger than 100 MB in my documents",
            "what's the weather in Accra?",
        ]
        for r in requests {
            let start = Date()
            let plan = try await AgentPlanner.plan(r)
            print("agent: \"\(r)\" [\(plan.source.rawValue), \(String(format: "%.1f", Date().timeIntervalSince(start)))s]")
            for a in plan.actions { print("agent:    • \(a.understoodAs)") }
        }
    }
}

@Suite struct AgentReconcileTests {
    @Test func verbsInOrder() {
        let v = AgentRules.verbPlan("zip the PDFs in Downloads and email them to my accountant")
        #expect(v == [.find(FileFilter(place: .downloads, kind: .pdf)), .zip(nil, name: nil), .email(to: "your accountant", subject: nil, body: nil)])
        #expect(AgentRules.verbPlan("move screenshots on my desktop into a folder called Shots") ==
                [.move(FileFilter(place: .desktop, kind: .screenshot), folderName: "Shots")])
    }

    @Test func verbsOverrideWrongModelChoice() {
        let model: [AgentAction] = [.tidy(place: .desktop)]
        let fixed = AgentPlanner.reconcile(model, with: AgentRules.verbPlan("move the screenshots on my desktop into a folder called Screenshots"))
        #expect(fixed == [.move(FileFilter(place: .desktop, kind: .screenshot), folderName: "Screenshots")])
    }

    @Test func keepsModelEmailWording() {
        let model: [AgentAction] = [.find(FileFilter(place: .downloads, kind: .pdf)), .zip(nil, name: nil),
                                    .email(to: nil, subject: "Invoices", body: "Hi, here are the invoices.")]
        let fixed = AgentPlanner.reconcile(model, with: AgentRules.verbPlan("zip the PDFs in Downloads and email them to sam@example.com"))
        #expect(fixed == model.dropLast() + [.email(to: "sam@example.com", subject: "Invoices", body: "Hi, here are the invoices.")]
                || fixed.last == .email(to: "sam@example.com", subject: "Invoices", body: "Hi, here are the invoices."))
    }
}

@Suite struct AgentNameFilterTests {
    @Test func ignoresInventedNames() {
        #expect(AgentPlanner.acceptedName("PDF", request: "zip the PDFs in Downloads") == nil)
        #expect(AgentPlanner.acceptedName("big", request: "find videos bigger than 100 MB") == nil)
        #expect(AgentPlanner.acceptedName("receipt", request: "zip the invoices in Downloads") == nil)
        #expect(AgentPlanner.acceptedName("invoices", request: "zip the invoices in Downloads") == "invoice")
    }
}

@Suite(.serialized) struct AgentMemoryTests {
    init() {
        AgentMemory.fileOverride = FileManager.default.temporaryDirectory.appendingPathComponent("opti-memory-\(UUID().uuidString).json")
    }

    @Test func remembersAndUsesContacts() throws {
        #expect(AgentRules.parse("remember my accountant is sam@example.com") == [.remember("my accountant", value: "sam@example.com")])
        #expect(AgentRules.parse("my accountant's email is sam@example.com") == [.remember("my accountant", value: "sam@example.com")])
        #expect(AgentRules.parse("forget my accountant") == [.forget("my accountant")])
        #expect(AgentRules.parse("what do you remember?") == [.recall])
        #expect(AgentRules.parse("undo that") == [.undoLast])

        let steps = AgentExecutor.prepare([.remember("my accountant", value: "sam@example.com")])
        _ = AgentExecutor.execute(steps) { _ in true }
        #expect(AgentMemory.email(for: "your accountant") == "sam@example.com")
        #expect(AgentMemory.email(for: "My Accountant's email") == "sam@example.com")

        // Email to "your accountant" now needs no question.
        let home = try FakeHome()
        let e = AgentExecutor.prepare([.email(to: "your accountant", subject: nil, body: nil)], home: home.url)
        if case .email(let to, _, _, _) = e[0] { #expect(to == "sam@example.com") } else { Issue.record("expected email, got \(e)") }

        #expect(AgentMemory.forget("my accountant"))
        #expect(AgentMemory.email(for: "accountant") == nil)
    }

    @Test func followUpsUseTheLastFiles() throws {
        #expect(AgentPlanner.isFollowUp("zip them"))
        #expect(AgentPlanner.isFollowUp("move those into a folder called Old"))
        #expect(!AgentPlanner.isFollowUp("zip the PDFs in Downloads"))

        let home = try FakeHome()
        let a = try home.file("Desktop/a.pdf"), b = try home.file("Desktop/b.pdf")
        // "zip them" after a find: the zip contains exactly the earlier files.
        let steps = AgentExecutor.prepare(AgentRules.verbPlan("zip them"), home: home.url, startingFiles: [a, b])
        guard case .zip(let files, _) = steps.last else { Issue.record("expected zip, got \(steps)"); return }
        #expect(Set(files) == [a, b])
        // "delete them" with nothing earlier asks instead of guessing.
        let noContext = AgentExecutor.prepare(AgentRules.verbPlan("delete them"), home: home.url)
        if case .question = noContext.first {} else { Issue.record("expected a question, got \(noContext)") }
    }
}
