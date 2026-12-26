import Testing
import Foundation
@testable import OptiCore

@Suite struct HomeTests {
    @Test func parsesPlainWords() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!
        let a = HomeSearch.parse("PDFs from last week over 5 MB", now: now)
        #expect(a.kind == .pdf && a.minBytes == 5_000_000 && a.after != nil && a.words.isEmpty)
        let b = HomeSearch.parse("the contract I signed in March", now: now)
        #expect(b.words == ["contract", "signed"])
        #expect(Calendar.current.component(.month, from: b.after!) == 3 && Calendar.current.component(.year, from: b.after!) == 2026)
        #expect(b.understoodAs.contains("March 2026"))
        let c = HomeSearch.parse("photos from yesterday", now: now)
        #expect(c.kind == .image && c.after != nil)
        #expect(HomeSearch.query(c).contains("public.image"))
    }

    @Test func thisMac() {
        let start = Date()
        let s = HomeSearch.summary()
        print("home: summary in \(String(format: "%.1f", Date().timeIntervalSince(start)))s: " + s.map { "\($0.kind.rawValue) \($0.count) (\($0.size.bytesString))" }.joined(separator: ", "))
        for q in ["PDFs in downloads", "doughnuts guide", "screenshots", "images from this month"] {
            let (p, r) = HomeSearch.search(q)
            print("home: \"\(q)\" → \(p.understoodAs) → \(r.count) results")
        }
        let groups = HomeSearch.downloadedFrom()
        print("home: downloaded from: " + groups.prefix(5).map { "\($0.site) (\($0.files.count))" }.joined(separator: ", "))
        #expect(!s.isEmpty)
    }
}
