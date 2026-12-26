import Foundation
import AppKit
import CryptoKit

public struct Receipt: Hashable, Sendable {
    public let file: URL
    public let merchant: String
    public let date: Date?
    public let total: Double
    public let currency: String
}

public enum ExpenseReport {
    static let currencySymbols: [(String, String)] = [("GH₵", "GHS"), ("GHS", "GHS"), ("₵", "GHS"), ("₦", "NGN"), ("NGN", "NGN"), ("KSh", "KES"),
                                                      ("€", "EUR"), ("£", "GBP"), ("US$", "USD"), ("$", "USD"), ("USD", "USD"), ("EUR", "EUR"), ("GBP", "GBP"),
                                                      ("R ", "ZAR"), ("₹", "INR"), ("¥", "JPY")]

    /// Amounts like 1,234.56 or 1.234,56 on a line.
    static func amounts(in line: String) -> [Double] {
        let re = try! NSRegularExpression(pattern: #"(?<![\d.,])(\d{1,3}(?:[,.\s]\d{3})*(?:[.,]\d{2})|\d+[.,]\d{2})(?![\d])"#)
        return re.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: line) else { return nil }
            var s = String(line[r]).replacingOccurrences(of: " ", with: "")
            // Decide which mark is the decimal point: the last one followed by exactly two digits.
            if let last = s.lastIndex(where: { $0 == "," || $0 == "." }), s.distance(from: last, to: s.endIndex) == 3 {
                let dec = s[last]
                s = s.replacingOccurrences(of: dec == "," ? "." : ",", with: "")
                s = s.replacingOccurrences(of: ",", with: ".")
            } else {
                s = s.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: ".", with: "")
            }
            return Double(s)
        }
    }

    /// Reads the shop, date, total and currency from a receipt's text. nil if it doesn't look like a receipt.
    public static func parse(_ text: String, file: URL) -> Receipt? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let lower = lines.map { $0.lowercased() }

        // The total: a "total" line that isn't a subtotal; the amount on it or the next line. Otherwise the biggest amount near a total word.
        var total: Double?
        for (i, l) in lower.enumerated() where (l.contains("total") || l.contains("amount due") || l.contains("balance due") || l.contains("to pay"))
            && !l.contains("subtotal") && !l.contains("sub total") && !l.contains("total items") && !l.contains("total qty") {
            if let a = amounts(in: lines[i]).last { total = a }
            else if i + 1 < lines.count, let a = amounts(in: lines[i + 1]).last { total = a }
        }
        let all = lines.flatMap(amounts)
        let hasReceiptWords = lower.contains { $0.contains("receipt") || $0.contains("invoice") || $0.contains("total") || $0.contains("vat") || $0.contains("tax") || $0.contains("change") || $0.contains("cash") || $0.contains("card") }
        if total == nil, hasReceiptWords { total = all.max() }
        guard let total, total > 0, hasReceiptWords else { return nil }

        let joined = lines.joined(separator: "\n")
        let currency = currencySymbols.first { joined.contains($0.0) }?.1 ?? (Locale.current.currency?.identifier ?? "USD")

        var date: Date?
        if let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            date = det.matches(in: joined, range: NSRange(joined.startIndex..., in: joined)).compactMap(\.date)
                .first { $0 < Date().addingTimeInterval(86_400) && $0 > Date().addingTimeInterval(-5 * 365 * 86_400) }
        }
        // The shop: the first line with real letters that isn't a heading word.
        let skip = ["receipt", "invoice", "tax invoice", "welcome", "thank you", "sales receipt", "customer copy"]
        let merchant = lines.prefix(6).first { l in
            l.count >= 3 && l.rangeOfCharacter(from: .letters) != nil && !skip.contains(l.lowercased()) && amounts(in: l).isEmpty
        } ?? file.deletingPathExtension().lastPathComponent
        return Receipt(file: file, merchant: String(merchant.prefix(40)), date: date, total: total, currency: currency)
    }

    public struct Result: Sendable {
        public let receipts: [Receipt]
        public let skipped: [URL]          // not receipts
        public let duplicates: [URL]       // the same receipt twice
        public let pdf: URL
        public let csv: URL
        public var totals: [String: Double] {
            receipts.reduce(into: [:]) { $0[$1.currency, default: 0] += $1.total }
        }
    }

    /// Reads every file, keeps the receipts, and writes "Expense Report <date>.pdf" and .csv into `folder`.
    public static func make(from files: [URL], into folder: URL? = nil) throws -> Result {
        guard let first = files.first else { throw ToolError.failed("Add receipts first: photos, scans or PDFs.") }
        var seenHashes = Set<String>()
        var receipts: [Receipt] = [], skipped: [URL] = [], dupes: [URL] = []
        for f in files {
            guard let data = try? Data(contentsOf: f) else { skipped.append(f); continue }
            let hash = SHA256.hash(data: data).description
            if !seenHashes.insert(hash).inserted { dupes.append(f); continue }
            guard let text = try? AITools.text(from: f), let r = parse(text, file: f) else { skipped.append(f); continue }
            // A receipt photographed twice: same shop, same day, same total.
            if receipts.contains(where: { $0.total == r.total && $0.currency == r.currency && $0.merchant.lowercased() == r.merchant.lowercased()
                && ($0.date.map { d in r.date.map { Calendar.current.isDate(d, inSameDayAs: $0) } ?? false } ?? (r.date == nil)) }) {
                dupes.append(f); continue
            }
            receipts.append(r)
        }
        guard !receipts.isEmpty else { throw ToolError.failed("None of those files looked like receipts (no total found).") }
        receipts.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }

        let dir = folder ?? first.deletingLastPathComponent()
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let name = "Expense Report \(f.string(from: Date()))"
        let csv = OutputNaming.url(named: name, ext: "csv", in: dir)
        var rows = ["Date,Merchant,Amount,Currency,File"]
        for r in receipts {
            rows.append([r.date.map { f.string(from: $0) } ?? "", "\"\(r.merchant.replacingOccurrences(of: "\"", with: "'"))\"",
                         String(format: "%.2f", r.total), r.currency, "\"\(r.file.lastPathComponent)\""].joined(separator: ","))
        }
        try rows.joined(separator: "\n").write(to: csv, atomically: true, encoding: .utf8)

        let pdf = OutputNaming.url(named: name, ext: "pdf", in: dir)
        try drawPDF(receipts: receipts, skipped: skipped, duplicates: dupes, to: pdf)
        return Result(receipts: receipts, skipped: skipped, duplicates: dupes, pdf: pdf, csv: csv)
    }

    static func money(_ v: Double, _ c: String) -> String {
        let nf = NumberFormatter(); nf.numberStyle = .currency; nf.currencyCode = c
        return nf.string(from: NSNumber(value: v)) ?? String(format: "%.2f %@", v, c)
    }

    static func drawPDF(receipts: [Receipt], skipped: [URL], duplicates: [URL], to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ToolError.failed("Couldn't create the report.") }
        let df = DateFormatter(); df.dateStyle = .medium
        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .bold)]
        let head: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.darkGray]
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10)]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold)]
        var y: CGFloat = 0
        func newPage() {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            y = 740
        }
        func endPage() { ctx.endPDFPage() }
        NSGraphicsContext.saveGraphicsState()
        newPage()
        NSAttributedString(string: "Expense Report", attributes: title).draw(at: NSPoint(x: 54, y: y)); y -= 20
        NSAttributedString(string: "Made \(df.string(from: Date())) · \(receipts.count) receipt\(receipts.count == 1 ? "" : "s")", attributes: head).draw(at: NSPoint(x: 54, y: y)); y -= 30
        let cols: [CGFloat] = [54, 150, 380, 470]
        for (i, h) in ["Date", "Merchant", "Amount", "File"].enumerated() { NSAttributedString(string: h, attributes: head).draw(at: NSPoint(x: cols[i], y: y)) }
        y -= 6
        NSColor.lightGray.setStroke(); NSBezierPath.strokeLine(from: NSPoint(x: 54, y: y), to: NSPoint(x: 558, y: y)); y -= 16
        for r in receipts {
            if y < 80 { endPage(); newPage() }
            NSAttributedString(string: r.date.map { df.string(from: $0) } ?? "—", attributes: body).draw(at: NSPoint(x: cols[0], y: y))
            NSAttributedString(string: r.merchant, attributes: body).draw(in: NSRect(x: cols[1], y: y - 2, width: 220, height: 14))
            NSAttributedString(string: money(r.total, r.currency), attributes: body).draw(at: NSPoint(x: cols[2], y: y))
            NSAttributedString(string: r.file.lastPathComponent, attributes: body).draw(in: NSRect(x: cols[3], y: y - 2, width: 90, height: 14))
            y -= 18
        }
        y -= 4; NSBezierPath.strokeLine(from: NSPoint(x: 54, y: y), to: NSPoint(x: 558, y: y)); y -= 18
        let totals = receipts.reduce(into: [String: Double]()) { $0[$1.currency, default: 0] += $1.total }
        for (c, t) in totals.sorted(by: { $0.key < $1.key }) {
            NSAttributedString(string: "Total (\(c))", attributes: bold).draw(at: NSPoint(x: cols[1], y: y))
            NSAttributedString(string: money(t, c), attributes: bold).draw(at: NSPoint(x: cols[2], y: y)); y -= 18
        }
        y -= 10
        if !duplicates.isEmpty {
            NSAttributedString(string: "Counted once (the same receipt twice): " + duplicates.map(\.lastPathComponent).joined(separator: ", "), attributes: head)
                .draw(in: NSRect(x: 54, y: y - 24, width: 504, height: 30)); y -= 34
        }
        if !skipped.isEmpty {
            NSAttributedString(string: "Left out (not receipts): " + skipped.map(\.lastPathComponent).joined(separator: ", "), attributes: head)
                .draw(in: NSRect(x: 54, y: y - 24, width: 504, height: 30))
        }
        endPage()
        NSGraphicsContext.restoreGraphicsState()
        ctx.closePDF()
    }
}
