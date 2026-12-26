import Testing
import Foundation
@testable import OptiCore

@Suite struct RoutineTests {
    @Test func readsTriggers() {
        #expect(Routines.looksLikeRoutine("Every weekday at 9, tidy my desktop"))
        #expect(Routines.looksLikeRoutine("When a PDF lands in Downloads, file it into Finance"))
        #expect(!Routines.looksLikeRoutine("tidy my desktop"))

        let (t1, r1) = Routines.parseTrigger("Every weekday at 9, tidy my Desktop")!
        #expect(t1 == .schedule(weekdays: [2, 3, 4, 5, 6], hour: 9, minute: 0))
        #expect(r1 == "tidy my Desktop")
        #expect(Routines.parseTrigger("every friday at 5, zip the PDFs")!.0 == .schedule(weekdays: [6], hour: 17, minute: 0))
        #expect(Routines.parseTrigger("every day at 18:30 hide the dock")!.0 == .schedule(weekdays: [], hour: 18, minute: 30))
        #expect(Routines.parseTrigger("Every Monday at 8am, tidy my downloads")!.0 == .schedule(weekdays: [2], hour: 8, minute: 0))
        #expect(Routines.parseTrigger("every hour, tidy my desktop")!.0 == .hourly)
        let (t2, r2) = Routines.parseTrigger("When a PDF lands in Downloads, move it into a folder called Finance")!
        #expect(t2 == .fileLands(place: .downloads, kind: .pdf))
        #expect(r2 == "move it into a folder called Finance")
    }

    @Test func refusesUnsafeActions() {
        #expect(throws: RoutineError.self) { try Routines.check([.trash(FileFilter(place: .desktop))]) }
        #expect(throws: RoutineError.self) { try Routines.check([.email(to: "a@b.c", subject: nil, body: nil)]) }
        #expect(throws: Never.self) { try Routines.check([.tidy(place: .desktop), .setting(.mute, value: "on")]) }
    }

    @Test func catchesUpOnce() {
        let cal = Calendar.current
        let friday5 = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 17))!     // a Friday
        let t = RoutineTrigger.schedule(weekdays: [6], hour: 17, minute: 0)
        let monday = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10))!
        #expect(t.lastDue(before: monday) == friday5)       // the missed Friday run is due once
        #expect(t.lastDue(before: friday5.addingTimeInterval(-60)) == cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 17)))
    }

    @Test func folderRoutineMovesOnlyNewArrivals() throws {
        let home = try FakeHome()
        let dl = home.url.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dl.appendingPathComponent("old.pdf"))
        var r = Routine(sentence: "When a PDF lands in Downloads, move it into a folder called Finance by month",
                        trigger: .fileLands(place: .downloads, kind: .pdf),
                        actions: [.move(FileFilter(place: .downloads, kind: .pdf), folderName: "Finance")])
        r.seen = Routines.snapshot(.downloads, home: home.url)
        try Data("new".utf8).write(to: dl.appendingPathComponent("invoice.pdf"))
        try Data("x".utf8).write(to: dl.appendingPathComponent("photo.jpg"))
        let later = Date().addingTimeInterval(30)
        let arrived = Routines.arrivals(r, home: home.url, now: later)
        #expect(arrived.map(\.lastPathComponent) == ["invoice.pdf"])

        // The move step acts on the new file only, into Finance/<year-month>.
        let actions = Routines.forNewFiles(Routines.expandFolderName(r.actions, sentence: r.sentence), place: .downloads)
        let steps = AgentExecutor.prepare(actions, home: home.url, startingFiles: arrived)
        guard case .moves(let moves, _) = steps.first else { Issue.record("expected moves, got \(steps)"); return }
        #expect(moves.count == 1)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"
        #expect(moves[0].to.path.hasSuffix("Downloads/Finance/\(f.string(from: Date()))/invoice.pdf"))
        let (_, undo) = AgentExecutor.execute(steps, rules: SafetyRules(home: home.url.path)) { _ in true }
        #expect(FileManager.default.fileExists(atPath: dl.appendingPathComponent("old.pdf").path))
        #expect(!FileManager.default.fileExists(atPath: dl.appendingPathComponent("invoice.pdf").path))
        _ = AgentExecutor.undo(undo) {}
        #expect(FileManager.default.fileExists(atPath: dl.appendingPathComponent("invoice.pdf").path))
    }
}

@Suite struct FolderNameTests {
    @Test func safeNames() {
        #expect(AgentExecutor.sanitize("Finance/2026-12") == "Finance/2026-12")
        #expect(AgentExecutor.sanitize("../../etc") == "etc")
        #expect(AgentExecutor.sanitize("/Users/x/y/z") == "Users/x")
        #expect(AgentExecutor.sanitize("   ") == "New Folder")
        #expect(AgentExecutor.sanitize("a:b") == "a-b")
    }
}
