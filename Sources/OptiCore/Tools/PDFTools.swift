import Foundation
import PDFKit
import AppKit
import UniformTypeIdentifiers

public enum PDFTools {
    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Joins PDFs and pictures, in the order given, into one PDF next to the first file.
    public static func merge(_ inputs: [URL], name: String = "Merged") throws -> URL {
        guard let first = inputs.first else { throw ToolError.failed("Add some files first.") }
        let doc = PDFDocument()
        for url in inputs {
            if isImage(url) {
                guard let img = NSImage(contentsOf: url), let page = PDFPage(image: img) else { throw ToolError.unreadable(url) }
                doc.insert(page, at: doc.pageCount)
            } else {
                guard let src = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
                if src.isLocked { throw ToolError.failed("\(url.lastPathComponent) is password-protected.") }
                for i in 0..<src.pageCount {
                    if let p = src.page(at: i)?.copy() as? PDFPage { doc.insert(p, at: doc.pageCount) }
                }
            }
        }
        let out = OutputNaming.url(named: name, ext: "pdf", in: first.deletingLastPathComponent())
        guard doc.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    /// Saves each page as its own PDF in a new folder.
    public static func split(_ input: URL) throws -> [URL] {
        guard let doc = PDFDocument(url: input) else { throw ToolError.unreadable(input) }
        if doc.isLocked { throw ToolError.failed("\(input.lastPathComponent) is password-protected.") }
        let base = input.deletingPathExtension().lastPathComponent
        let folder = OutputNaming.unique(input.deletingLastPathComponent().appendingPathComponent("\(base) pages"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var outs: [URL] = []
        for i in 0..<doc.pageCount {
            let single = PDFDocument()
            if let p = doc.page(at: i)?.copy() as? PDFPage { single.insert(p, at: 0) }
            let url = folder.appendingPathComponent("\(base) - page \(i + 1).pdf")
            guard single.write(to: url) else { throw ToolError.failed("Couldn't save page \(i + 1).") }
            outs.append(url)
        }
        return outs
    }

    /// Re-saves with pictures as JPEG and sized for screens. Best for scans and photo-heavy PDFs.
    public static func compress(_ input: URL) throws -> URL {
        guard let doc = PDFDocument(url: input) else { throw ToolError.unreadable(input) }
        if doc.isLocked { throw ToolError.failed("\(input.lastPathComponent) is password-protected.") }
        let out = OutputNaming.url(for: input, suffix: "compressed")
        let ok = doc.write(to: out, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
        guard ok else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    /// Removes the title, author, creator app, keywords and dates.
    public static func removeMetadata(_ input: URL) throws -> URL {
        guard let doc = PDFDocument(url: input) else { throw ToolError.unreadable(input) }
        if doc.isLocked { throw ToolError.failed("\(input.lastPathComponent) is password-protected.") }
        doc.documentAttributes = [:]
        let out = OutputNaming.url(for: input, suffix: "no metadata")
        guard doc.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    public static func pageCount(_ url: URL) -> Int { PDFDocument(url: url)?.pageCount ?? 0 }
}
