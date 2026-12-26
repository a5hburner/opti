import Foundation
import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

// MARK: - Files

public enum FileTools {
    public struct Rename: Hashable, Sendable { public let from: URL; public let to: URL }

    /// New names for files, in order. `pattern` may use {name}, {n} (1, 2, 3…), {nn} (01, 02…), {date} (file date) and {ext}.
    public static func renamePlan(_ files: [URL], pattern: String, find: String = "", replace: String = "", start: Int = 1) -> [Rename] {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let width = max(2, String(files.count + start - 1).count)
        var taken = Set<String>()
        return files.enumerated().map { i, url in
            let base = url.deletingPathExtension().lastPathComponent
            var name = pattern.isEmpty ? base : pattern
            let n = i + start
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            name = name.replacingOccurrences(of: "{name}", with: base)
                .replacingOccurrences(of: "{nn}", with: String(format: "%0\(width)d", n))
                .replacingOccurrences(of: "{n}", with: String(n))
                .replacingOccurrences(of: "{date}", with: f.string(from: date))
                .replacingOccurrences(of: "{ext}", with: url.pathExtension)
            if !find.isEmpty { name = name.replacingOccurrences(of: find, with: replace) }
            name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = base }
            var dest = url.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(url.pathExtension)
            var k = 2
            while (FileManager.default.fileExists(atPath: dest.path) && dest != url) || taken.contains(dest.path.lowercased()) {
                dest = url.deletingLastPathComponent().appendingPathComponent("\(name) \(k)").appendingPathExtension(url.pathExtension); k += 1
            }
            taken.insert(dest.path.lowercased())
            return Rename(from: url, to: dest)
        }
    }

    /// Renames, and returns Undo steps.
    public static func rename(_ plan: [Rename]) -> [UndoOp] {
        var undo: [UndoOp] = []
        // Two passes through temporary names, so swaps like a→b, b→a work.
        var temps: [(URL, URL, URL)] = []
        for r in plan where r.from != r.to {
            let tmp = r.from.deletingLastPathComponent().appendingPathComponent(".opti-rename-\(UUID().uuidString)")
            if (try? FileManager.default.moveItem(at: r.from, to: tmp)) != nil { temps.append((r.from, tmp, r.to)) }
        }
        for (from, tmp, to) in temps {
            if (try? FileManager.default.moveItem(at: tmp, to: to)) != nil { undo.append(.moved(from: from, to: to)) }
            else { try? FileManager.default.moveItem(at: tmp, to: from) }
        }
        return undo
    }

    public static func zip(_ files: [URL], name: String = "Archive") throws -> URL {
        guard let first = files.first else { throw ToolError.failed("Add some files first.") }
        let steps = AgentExecutor.prepare([.zip(nil, name: name)], startingFiles: files)
        guard case .zip(let fs, let out) = steps.first else { throw ToolError.failed("Couldn't zip those files.") }
        let (r, _) = AgentExecutor.execute([.zip(fs, output: out)]) { _ in true }
        guard r.first?.ok == true else { throw ToolError.failed(r.first?.summary ?? "Couldn't zip.") }
        _ = first
        return out
    }

    public static func fingerprint(_ url: URL) throws -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw ToolError.unreadable(url) }
        defer { try? h.close() }
        var sha256 = SHA256(), sha1 = Insecure.SHA1(), md5 = Insecure.MD5()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty {
            sha256.update(data: chunk); sha1.update(data: chunk); md5.update(data: chunk)
        }
        func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }
        return "SHA-256: \(hex(sha256.finalize()))\nSHA-1: \(hex(sha1.finalize()))\nMD5: \(hex(md5.finalize()))"
    }

    public static func wordCount(_ url: URL) throws -> String {
        let text = try AITools.text(from: url)
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        let sentences = text.split { ".!?".contains($0) }.filter { $0.trimmingCharacters(in: .whitespaces).count > 2 }.count
        let paragraphs = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let minutes = max(1, Int((Double(words) / 230).rounded()))
        return "\(words.formatted()) words · \(text.count.formatted()) characters · \(sentences.formatted()) sentences · \(paragraphs.formatted()) paragraphs · about \(minutes) min to read"
    }

    /// A QR code PNG on the Desktop for a link, text, Wi-Fi network ("WIFI:S:name;T:WPA;P:password;;") or contact.
    public static func qrCode(_ text: String, name: String = "QR Code", folder: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")) throws -> URL {
        guard !text.isEmpty else { throw ToolError.failed("Type what the QR code should hold.") }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let small = filter.outputImage else { throw ToolError.failed("Couldn't make the QR code.") }
        let scaled = small.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { throw ToolError.failed("Couldn't draw the QR code.") }
        let out = OutputNaming.url(named: name, ext: "png", in: folder)
        try ImageTools.writePNG(cg, to: out)
        // Check it scans.
        let req = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: cg).perform([req])
        guard req.results?.first?.payloadStringValue == text else { throw ToolError.failed("The QR code didn't scan back correctly.") }
        return out
    }
}

// MARK: - Images

public enum MoreImageTools {
    static func load(_ url: URL) throws -> CIImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: max(ImageTools.pixelSize(url).map { max($0.0, $0.1) } ?? 4096, 1)] as CFDictionary)
        else { throw ToolError.unreadable(url) }
        return CIImage(cgImage: cg)
    }

    static func save(_ image: CIImage, like input: URL, suffix: String, forcePNG: Bool = false) throws -> URL {
        guard let cg = CIContext().createCGImage(image, from: image.extent) else { throw ToolError.failed("Couldn't make the picture.") }
        let format: ImageFormat = forcePNG ? .png : .matching(input)
        let out = OutputNaming.url(for: input, suffix: suffix, ext: format.ext)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, format.type.identifier as CFString, 1, nil) else { throw ToolError.failed("Can't save that format.") }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    public static func rotate(_ url: URL, how: String) throws -> URL {
        let img = try load(url)
        let t: CGAffineTransform
        switch how {
        case "Rotate Left": t = CGAffineTransform(rotationAngle: .pi / 2)
        case "Rotate Right": t = CGAffineTransform(rotationAngle: -.pi / 2)
        case "Turn Upside Down": t = CGAffineTransform(rotationAngle: .pi)
        case "Flip Horizontally": t = CGAffineTransform(scaleX: -1, y: 1)
        default: t = CGAffineTransform(scaleX: 1, y: -1)
        }
        let out = img.transformed(by: t)
        return try save(out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY)), like: url, suffix: how.lowercased())
    }

    public static func watermark(_ url: URL, text: String, position: String) throws -> URL {
        guard !text.isEmpty else { throw ToolError.failed("Type the watermark text.") }
        let base = try load(url)
        let w = base.extent.width, h = base.extent.height
        let fontSize = max(14, min(w, h) * 0.045)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                                                    .foregroundColor: NSColor.white.withAlphaComponent(0.75),
                                                    .strokeColor: NSColor.black.withAlphaComponent(0.35), .strokeWidth: -2]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let margin = fontSize
        let origin: CGPoint = switch position {
        case "Center": CGPoint(x: (w - size.width) / 2, y: (h - size.height) / 2)
        case "Top Left": CGPoint(x: margin, y: h - size.height - margin)
        case "Bottom Left": CGPoint(x: margin, y: margin)
        case "Top Right": CGPoint(x: w - size.width - margin, y: h - size.height - margin)
        default: CGPoint(x: w - size.width - margin, y: margin)
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        str.draw(at: origin)
        NSGraphicsContext.restoreGraphicsState()
        guard let overlay = CIImage(bitmapImageRep: rep) else { throw ToolError.failed("Couldn't draw the watermark.") }
        return try save(overlay.composited(over: base), like: url, suffix: "watermarked")
    }

    public static func blurFaces(_ url: URL) throws -> URL {
        let base = try load(url)
        guard let cg = CIContext().createCGImage(base, from: base.extent) else { throw ToolError.unreadable(url) }
        let req = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: cg).perform([req])
        let faces = req.results ?? []
        guard !faces.isEmpty else { throw ToolError.failed("No faces found in \(url.lastPathComponent).") }
        let w = base.extent.width, h = base.extent.height
        let blurred = base.clampedToExtent().applyingGaussianBlur(sigma: min(w, h) * 0.03).cropped(to: base.extent)
        var mask = CIImage(color: .black).cropped(to: base.extent)
        for f in faces {
            let r = f.boundingBox
            let box = CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h).insetBy(dx: -r.width * w * 0.15, dy: -r.height * h * 0.2)
            let radial = CIFilter.radialGradient()
            radial.center = CGPoint(x: box.midX, y: box.midY)
            radial.radius0 = Float(max(box.width, box.height) * 0.45)
            radial.radius1 = Float(max(box.width, box.height) * 0.6)
            radial.color0 = .white; radial.color1 = .black
            if let spot = radial.outputImage?.cropped(to: base.extent) {
                mask = spot.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            }
        }
        let out = blurred.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: base, kCIInputMaskImageKey: mask])
        return try save(out, like: url, suffix: "faces blurred")
    }

    /// Puts a screenshot on a soft gradient with padding, rounded corners and a shadow.
    public static func frameScreenshot(_ url: URL, style: String) throws -> URL {
        guard let img = NSImage(contentsOf: url), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ToolError.unreadable(url) }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let pad = max(w, h) * 0.08, radius = max(w, h) * 0.015
        let W = Int(w + pad * 2), H = Int(h + pad * 2)
        let colors: [NSColor] = switch style {
        case "Sunset": [NSColor(red: 1, green: 0.55, blue: 0.4, alpha: 1), NSColor(red: 0.85, green: 0.3, blue: 0.6, alpha: 1)]
        case "Mint": [NSColor(red: 0.5, green: 0.9, blue: 0.75, alpha: 1), NSColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1)]
        case "Graphite": [NSColor(white: 0.35, alpha: 1), NSColor(white: 0.12, alpha: 1)]
        default: [NSColor(red: 0.45, green: 0.6, blue: 1, alpha: 1), NSColor(red: 0.6, green: 0.4, blue: 0.95, alpha: 1)]
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(colors: colors)!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -45)
        let rect = NSRect(x: pad, y: pad, width: w, height: h)
        let shadow = NSShadow(); shadow.shadowBlurRadius = pad * 0.4; shadow.shadowOffset = NSSize(width: 0, height: -pad * 0.1)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.set()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSShadow().set()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        NSImage(cgImage: cg, size: rect.size).draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        guard let out = rep.cgImage else { throw ToolError.failed("Couldn't draw the frame.") }
        let dest = OutputNaming.url(for: url, suffix: "framed", ext: "png")
        try ImageTools.writePNG(out, to: dest)
        return dest
    }
}

// MARK: - Video

public enum MoreVideoTools {
    static func export(_ composition: AVAsset, to out: URL, preset: String = AVAssetExportPresetHighestQuality,
                       videoComposition: AVVideoComposition? = nil, metadata: [AVMetadataItem]? = nil) async throws {
        guard let s = AVAssetExportSession(asset: composition, presetName: preset) else { throw ToolError.failed("Can't process this video.") }
        s.outputURL = out
        s.outputFileType = out.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        s.videoComposition = videoComposition
        if let metadata { s.metadata = metadata }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            s.exportAsynchronously {
                if s.status == .completed { c.resume() } else { c.resume(throwing: s.error ?? ToolError.failed("Export failed.")) }
            }
        }
    }

    static func ext(_ url: URL) -> String { url.pathExtension.lowercased() == "mp4" ? "mp4" : "mov" }

    public static func mute(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let comp = AVMutableComposition()
        let duration = try await asset.load(.duration)
        for track in try await asset.loadTracks(withMediaType: .video) {
            let t = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            try t?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
            t?.preferredTransform = try await track.load(.preferredTransform)
        }
        let out = OutputNaming.url(for: url, suffix: "muted", ext: ext(url))
        try await export(comp, to: out, preset: AVAssetExportPresetPassthrough)
        return out
    }

    public static func changeSpeed(_ url: URL, factor: Double) async throws -> URL {
        guard factor > 0 else { throw ToolError.failed("Choose a speed.") }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let comp = AVMutableComposition()
        let full = CMTimeRange(start: .zero, duration: duration)
        for type in [AVMediaType.video, .audio] {
            for track in try await asset.loadTracks(withMediaType: type) {
                let t = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                try t?.insertTimeRange(full, of: track, at: .zero)
                if type == .video { t?.preferredTransform = try await track.load(.preferredTransform) }
            }
        }
        comp.scaleTimeRange(full, toDuration: CMTimeMultiplyByFloat64(duration, multiplier: 1 / factor))
        let out = OutputNaming.url(for: url, suffix: "\(Calculator.format(factor))x", ext: ext(url))
        try await export(comp, to: out)
        return out
    }

    public static func merge(_ urls: [URL]) async throws -> URL {
        guard let first = urls.first else { throw ToolError.failed("Add some videos first.") }
        let comp = AVMutableComposition()
        let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var at = CMTime.zero
        for (i, u) in urls.enumerated() {
            let asset = AVURLAsset(url: u)
            let d = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: d)
            if let vt = try await asset.loadTracks(withMediaType: .video).first {
                try v?.insertTimeRange(range, of: vt, at: at)
                if i == 0 { v?.preferredTransform = try await vt.load(.preferredTransform) }
            }
            if let at2 = try await asset.loadTracks(withMediaType: .audio).first { try a?.insertTimeRange(range, of: at2, at: at) }
            at = CMTimeAdd(at, d)
        }
        let out = OutputNaming.url(named: "Merged video", ext: "mov", in: first.deletingLastPathComponent())
        try await export(comp, to: out)
        return out
    }

    public static func extractFrames(_ url: URL, every seconds: Double) async throws -> [URL] {
        let asset = AVURLAsset(url: url)
        let d = try await asset.load(.duration).seconds
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        let folder = OutputNaming.unique(url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + " frames"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var outs: [URL] = []
        var t = 0.0, n = 1
        while t < d && n <= 500 {
            let (img, _) = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600))
            let f = folder.appendingPathComponent(String(format: "Frame %03d.png", n))
            try ImageTools.writePNG(img, to: f)
            outs.append(f); t += max(seconds, 0.1); n += 1
        }
        return outs
    }

    public static func removeMetadata(_ url: URL) async throws -> URL {
        let out = OutputNaming.url(for: url, suffix: "no details", ext: ext(url))
        try await export(AVURLAsset(url: url), to: out, preset: AVAssetExportPresetPassthrough, metadata: [])
        return out
    }
}

// MARK: - PDF

public enum MorePDFTools {
    static func open(_ url: URL, password: String? = nil) throws -> PDFDocument {
        guard let d = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
        if d.isLocked {
            guard let password, d.unlock(withPassword: password) else { throw ToolError.failed("\(url.lastPathComponent) is password-protected. Type its password.") }
        }
        return d
    }

    public static func toImages(_ url: URL, format: ImageFormat = .png) throws -> [URL] {
        let doc = try open(url)
        let folder = OutputNaming.unique(url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + " pages"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var outs: [URL] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2   // 144 dpi
            let img = page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let f = folder.appendingPathComponent("Page \(i + 1).\(format.ext)")
            guard let dest = CGImageDestinationCreateWithURL(f as CFURL, format.type.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            if CGImageDestinationFinalize(dest) { outs.append(f) }
        }
        return outs
    }

    public static func rotate(_ url: URL, degrees: Int) throws -> URL {
        let doc = try open(url)
        for i in 0..<doc.pageCount { doc.page(at: i).map { $0.rotation = ($0.rotation + degrees + 360) % 360 } }
        let out = OutputNaming.url(for: url, suffix: "rotated")
        guard doc.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    public static func addPageNumbers(_ url: URL, position: String) throws -> URL {
        let doc = try open(url)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let b = page.bounds(for: .cropBox)
            let label = "\(i + 1)"
            let w: CGFloat = 60, h: CGFloat = 18
            let x: CGFloat = position == "Bottom Right" ? b.maxX - w - 24 : position == "Bottom Left" ? b.minX + 24 : b.midX - w / 2
            let a = PDFAnnotation(bounds: CGRect(x: x, y: b.minY + 16, width: w, height: h), forType: .freeText, withProperties: nil)
            a.contents = label
            a.font = NSFont.systemFont(ofSize: 10)
            a.fontColor = .darkGray
            a.color = .clear
            a.alignment = position == "Bottom Right" ? .right : position == "Bottom Left" ? .left : .center
            a.border = PDFBorder(); a.border?.lineWidth = 0
            page.addAnnotation(a)
        }
        let out = OutputNaming.url(for: url, suffix: "numbered")
        guard doc.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    public static func protect(_ url: URL, password: String) throws -> URL {
        guard password.count >= 4 else { throw ToolError.failed("Use a password of at least 4 characters.") }
        let doc = try open(url)
        let out = OutputNaming.url(for: url, suffix: "protected")
        guard doc.write(to: out, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password]) else {
            throw ToolError.failed("Couldn't save \(out.lastPathComponent).")
        }
        return out
    }

    public static func removePassword(_ url: URL, password: String) throws -> URL {
        let doc = try open(url, password: password)
        let out = OutputNaming.url(for: url, suffix: "unlocked")
        // Re-create the document from its pages so no encryption carries over.
        let fresh = PDFDocument()
        for i in 0..<doc.pageCount { if let p = doc.page(at: i)?.copy() as? PDFPage { fresh.insert(p, at: fresh.pageCount) } }
        guard fresh.write(to: out) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }
}
