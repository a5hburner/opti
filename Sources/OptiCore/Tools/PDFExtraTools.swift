import Foundation
import AppKit
import PDFKit
import Vision
import CoreText

public enum PDFExtraTools {
    // MARK: Helpers

    /// Draws each page of a PDF into a new PDF, letting `extra` add to a page.
    static func redraw(_ doc: PDFDocument, to out: URL, extra: (Int, CGContext, CGRect) -> Void = { _, _, _ in }) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw ToolError.failed("Couldn't create \(out.lastPathComponent).") }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var media = page.bounds(for: .mediaBox)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(info)
            // page.draw includes annotations and filled-in form fields, which flattens them into the page.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            page.draw(with: .mediaBox, to: ctx)
            extra(i, ctx, media)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func render(_ page: PDFPage, scale: CGFloat) -> CGImage? {
        let b = page.bounds(for: .mediaBox)
        let w = Int(b.width * scale), h = Int(b.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    // MARK: Make searchable

    /// Adds an invisible text layer from Live Text to scanned pages, so the PDF can be searched and copied from.
    public static func makeSearchable(_ url: URL) throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        let out = OutputNaming.url(for: url, suffix: "searchable")
        var added = 0
        try redraw(doc, to: out) { i, ctx, media in
            guard let page = doc.page(at: i) else { return }
            if (page.string?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) > 20 { return }   // already has text
            guard let img = render(page, scale: 2) else { return }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            try? VNImageRequestHandler(cgImage: img).perform([req])
            ctx.saveGState()
            ctx.setTextDrawingMode(.invisible)
            for obs in req.results ?? [] {
                guard let text = obs.topCandidates(1).first?.string, !text.isEmpty else { continue }
                let r = obs.boundingBox
                let box = CGRect(x: media.minX + r.minX * media.width, y: media.minY + r.minY * media.height,
                                 width: r.width * media.width, height: r.height * media.height)
                let font = CTFontCreateWithName("Helvetica" as CFString, max(box.height * 0.85, 1), nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                guard width > 0 else { continue }
                ctx.textMatrix = CGAffineTransform(scaleX: box.width / width, y: 1)
                ctx.textPosition = CGPoint(x: box.minX / (box.width / width), y: box.minY + box.height * 0.15)
                ctx.saveGState()
                ctx.scaleBy(x: box.width / width, y: 1)
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: box.minX / (box.width / width), y: box.minY + box.height * 0.15)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
                added += 1
            }
            ctx.restoreGState()
        }
        if added == 0 {
            try? FileManager.default.removeItem(at: out)
            throw ToolError.failed("\(url.lastPathComponent) already has searchable text, or no text could be read on its pages.")
        }
        return out
    }

    // MARK: PDF to Word

    /// The text of a PDF (scans read with Live Text) as a Word document. Layout isn't kept.
    public static func toWord(_ url: URL) throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        let result = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count < 20, let img = render(page, scale: 2) {
                let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate
                try? VNImageRequestHandler(cgImage: img).perform([req])
                text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
            result.append(NSAttributedString(string: text + (i < doc.pageCount - 1 ? "\n\u{0C}" : "\n"), attributes: body))
        }
        guard result.length > doc.pageCount + 5 else { throw ToolError.failed("No text found in \(url.lastPathComponent).") }
        let data = try result.data(from: NSRange(location: 0, length: result.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        let out = OutputNaming.url(for: url, suffix: "text", ext: "docx")
        try data.write(to: out)
        return out
    }

    // MARK: Flatten

    /// Bakes filled-in forms, comments and annotations into the pages so they can't be changed.
    public static func flatten(_ url: URL) throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        if doc.isLocked { throw ToolError.failed("\(url.lastPathComponent) is password-protected.") }
        let out = OutputNaming.url(for: url, suffix: "flattened")
        try redraw(doc, to: out)
        return out
    }

    // MARK: Redact

    public static let emailPattern = #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
    public static let phonePattern = #"\+?\d[\d\s().-]{7,}\d"#
    public static let cardPattern = #"\b(?:\d[ -]?){13,19}\b"#

    /// Words to black out: the typed terms plus, if asked, every email address, phone and card number.
    static func terms(in doc: PDFDocument, typed: String, auto: Bool) -> [String] {
        var terms = typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if auto {
            let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            for p in [emailPattern, phonePattern, cardPattern] {
                if let re = try? NSRegularExpression(pattern: p) {
                    for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                        if let r = Range(m.range, in: text) { terms.append(String(text[r]).trimmingCharacters(in: .whitespaces)) }
                    }
                }
            }
        }
        return Array(Set(terms)).sorted { $0.count > $1.count }
    }

    /// Truly removes words: each page with a match is redrawn as a picture with black boxes, so nothing is left
    /// underneath to copy. Pages without matches stay as they were. Hidden details (title, author) are removed too.
    public static func redact(_ url: URL, terms typed: String, auto: Bool) throws -> (URL, Int) {
        guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        let terms = terms(in: doc, typed: typed, auto: auto)
        guard !terms.isEmpty else { throw ToolError.failed("Type the words to remove, or tick \"emails, phones and card numbers\".") }
        var boxes: [Int: [CGRect]] = [:]
        var count = 0
        for t in terms {
            for sel in doc.findString(t, withOptions: [.caseInsensitive]) {
                for page in sel.pages {
                    let i = doc.index(for: page)
                    for line in sel.selectionsByLine() {
                        let r = line.bounds(for: page)
                        if r.width > 0 { boxes[i, default: []].append(r.insetBy(dx: -1.5, dy: -1.5)); count += 1 }
                    }
                }
            }
        }
        guard count > 0 else { throw ToolError.failed("None of those words were found in \(url.lastPathComponent).") }
        let out = OutputNaming.url(for: url, suffix: "redacted")
        let fresh = PDFDocument()
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            if let rects = boxes[i], let img = render(page, scale: 2.5) {
                let media = page.bounds(for: .mediaBox)
                let scale: CGFloat = 2.5
                guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                ctx.setFillColor(.black)
                for r in rects {
                    ctx.fill(CGRect(x: (r.minX - media.minX) * scale, y: (r.minY - media.minY) * scale, width: r.width * scale, height: r.height * scale))
                }
                guard let redacted = ctx.makeImage(), let newPage = PDFPage(image: NSImage(cgImage: redacted, size: media.size)) else { continue }
                fresh.insert(newPage, at: fresh.pageCount)
            } else if let copy = page.copy() as? PDFPage {
                fresh.insert(copy, at: fresh.pageCount)
            }
        }
        fresh.documentAttributes = [:]
        guard fresh.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return (out, count)
    }

    // MARK: Sign

    /// Adds a typed signature in a handwriting font, with today's date, to the first or last page.
    public static func sign(_ url: URL, name: String, page which: String, position: String) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError.failed("Type your name for the signature.") }
        guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        let target = which == "First page" ? 0 : doc.pageCount - 1
        let out = OutputNaming.url(for: url, suffix: "signed")
        let font = NSFont(name: "Snell Roundhand", size: 30) ?? NSFont(name: "Bradley Hand", size: 26) ?? NSFont.systemFont(ofSize: 24)
        try redraw(doc, to: out) { i, _, media in
            guard i == target else { return }
            let sig = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: NSColor(red: 0.08, green: 0.15, blue: 0.45, alpha: 1)])
            let date = NSAttributedString(string: Date().formatted(date: .long, time: .omitted),
                                          attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.darkGray])
            let size = sig.size()
            let x = position == "Bottom Left" ? media.minX + 54 : media.maxX - size.width - 54
            let y = media.minY + 64
            sig.draw(at: NSPoint(x: x, y: y))
            let line = NSBezierPath()
            line.move(to: NSPoint(x: x - 4, y: y - 2)); line.line(to: NSPoint(x: x + max(size.width, 140) + 4, y: y - 2))
            NSColor.gray.setStroke(); line.lineWidth = 0.5; line.stroke()
            date.draw(at: NSPoint(x: x, y: y - 16))
        }
        return out
    }
}

public enum ScreenTools {
    /// Blacks out words in a picture: typed terms, and optionally emails, phone and card numbers, found with Live Text.
    public static func redactImage(_ url: URL, terms typed: String, auto: Bool) throws -> (URL, Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ToolError.unreadable(url) }
        let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: img).perform([req])
        let terms = typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let patterns = auto ? [PDFExtraTools.emailPattern, PDFExtraTools.phonePattern, PDFExtraTools.cardPattern] : []
        guard !terms.isEmpty || auto else { throw ToolError.failed("Type the words to remove, or tick \"emails, phones and card numbers\".") }
        var boxes: [CGRect] = []
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            var ranges: [Range<String.Index>] = []
            for t in terms {
                var from = s.startIndex
                while let r = s.range(of: t, options: .caseInsensitive, range: from..<s.endIndex) { ranges.append(r); from = r.upperBound }
            }
            for p in patterns {
                if let re = try? NSRegularExpression(pattern: p) {
                    ranges += re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s) }
                }
            }
            for r in ranges {
                if let box = try? cand.boundingBox(for: r)?.boundingBox { boxes.append(box) }
            }
        }
        guard !boxes.isEmpty else { throw ToolError.failed("None of those were found in \(url.lastPathComponent).") }
        let w = CGFloat(img.width), h = CGFloat(img.height)
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ToolError.unreadable(url) }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(.black)
        for b in boxes { ctx.fill(CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h).insetBy(dx: -3, dy: -3)) }
        guard let out = ctx.makeImage() else { throw ToolError.failed("Couldn't draw the boxes.") }
        // Saved as PNG with no details carried over from the original.
        let dest = OutputNaming.url(for: url, suffix: "redacted", ext: "png")
        try ImageTools.writePNG(out, to: dest)
        return (dest, boxes.count)
    }

    /// Lets you drag over part of the screen, then reads the text in it. nil if you cancelled.
    public static func captureText() throws -> String? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("opti-capture-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        Shell.run("/usr/sbin/screencapture", ["-i", "-x", tmp.path])
        guard FileManager.default.fileExists(atPath: tmp.path) else { return nil }
        return try AITools.text(from: tmp).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import ImageIO
