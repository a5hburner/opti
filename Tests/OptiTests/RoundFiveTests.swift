import Testing
import Foundation
import AppKit
import PDFKit
@testable import OptiCore

enum TextPDF {
    /// A one-page PDF with real (selectable) text.
    static func make(_ lines: [String], in dir: URL, name: String = "Letter") -> URL {
        let url = dir.appendingPathComponent("\(name).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: NSPoint(x: 72, y: 700 - i * 28), withAttributes: [.font: NSFont.systemFont(ofSize: 16)])
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        return url
    }
}

@Suite(.serialized) struct PDFExtraTests {
    @Test func searchableWordFlattenRedactSign() throws {
        let home = try FakeHome()
        // A "scanned" PDF: pages are pictures of text, with no text layer.
        let scan = try Fixtures.pdf(in: home.url, name: "Scan", pages: 1)
        #expect((PDFDocument(url: scan)?.page(at: 0)?.string ?? "").isEmpty)
        let searchable = try PDFExtraTools.makeSearchable(scan)
        let found = PDFDocument(url: searchable)?.findString("Scan", withOptions: .caseInsensitive) ?? []
        print("pdf: searchable text = \(PDFDocument(url: searchable)?.page(at: 0)?.string?.prefix(60) ?? "")")
        #expect(!found.isEmpty)

        let word = try PDFExtraTools.toWord(scan)
        let back = try NSAttributedString(url: word, options: [:], documentAttributes: nil).string
        #expect(word.pathExtension == "docx" && back.contains("Scan page 1"))

        let letter = TextPDF.make(["Dear Sam,", "Write to me at sam.doe@example.com", "or call +233 24 555 0199.", "Regards"], in: home.url)
        #expect(FileManager.default.fileExists(atPath: try PDFExtraTools.flatten(letter).path))
        let (redacted, count) = try PDFExtraTools.redact(letter, terms: "Sam", auto: true)
        #expect(count >= 3)
        let text = PDFDocument(url: redacted)?.page(at: 0)?.string ?? ""
        #expect(!text.contains("example.com") && !text.contains("555") && !text.lowercased().contains("sam"))
        #expect(PDFDocument(url: redacted)?.documentAttributes?[PDFDocumentAttribute.authorAttribute] == nil)

        let signed = try PDFExtraTools.sign(letter, name: "Jane Doe", page: "Last page", position: "Bottom Right")
        #expect(PDFDocument(url: signed)?.page(at: 0)?.string?.contains("Jane Doe") == true)
    }

    @Test func redactImageAndQRStillWorks() throws {
        let home = try FakeHome()
        let img = NSImage(size: NSSize(width: 1000, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("Contact: jane@example.com today" as NSString).draw(at: NSPoint(x: 30, y: 80), withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
            return true
        }
        let url = home.url.appendingPathComponent("shot.png")
        try NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: url)
        let (out, n) = try ScreenTools.redactImage(url, terms: "", auto: true)
        #expect(n >= 1)
        let after = try AITools.text(from: out)
        #expect(after.contains("Contact") && !after.contains("example.com"))
    }
}
