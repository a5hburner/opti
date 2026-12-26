import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreImage
import Vision
import AppKit

public enum ImageFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg = "JPEG", png = "PNG", heic = "HEIC", tiff = "TIFF"
    public var id: String { rawValue }
    public var type: UTType {
        switch self { case .jpeg: .jpeg; case .png: .png; case .heic: .heic; case .tiff: .tiff }
    }
    public var ext: String {
        switch self { case .jpeg: "jpg"; case .png: "png"; case .heic: "heic"; case .tiff: "tiff" }
    }
    /// Keeps the input's format when it's one we can write; otherwise JPEG.
    public static func matching(_ url: URL) -> ImageFormat {
        switch url.pathExtension.lowercased() {
        case "png": .png
        case "heic", "heif": .heic
        case "tif", "tiff": .tiff
        default: .jpeg
        }
    }
}

public enum ImageTools {
    /// Re-encodes an image: convert format, resize to fit `maxDimension`, set lossy quality, optionally drop metadata.
    public static func export(_ input: URL, format: ImageFormat, quality: Double = 0.85, maxDimension: Int? = nil,
                              stripMetadata: Bool = false, suffix: String) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil) else { throw ToolError.unreadable(input) }
        var opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true]
        if let maxDimension {
            opts[kCGImageSourceThumbnailMaxPixelSize] = maxDimension
        } else {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
            opts[kCGImageSourceThumbnailMaxPixelSize] = max(w, h, 1)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { throw ToolError.unreadable(input) }

        var props: [CFString: Any] = stripMetadata ? [:] : (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:])
        props[kCGImagePropertyOrientation] = 1                       // rotation is already applied to the pixels
        props.removeValue(forKey: kCGImagePropertyPixelWidth)
        props.removeValue(forKey: kCGImagePropertyPixelHeight)
        if format == .jpeg || format == .heic { props[kCGImageDestinationLossyCompressionQuality] = quality }

        let out = OutputNaming.url(for: input, suffix: suffix, ext: format.ext)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw ToolError.failed("Can't write \(format.rawValue) files.")
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't save \(out.lastPathComponent).") }
        return out
    }

    /// Copies an image without its location (GPS), or without any metadata, keeping the pixels untouched.
    public static func removeMetadata(_ input: URL, locationOnly: Bool) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil), let type = CGImageSourceGetType(src) else {
            throw ToolError.unreadable(input)
        }
        let out = OutputNaming.url(for: input, suffix: locationOnly ? "no location" : "no metadata")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { throw ToolError.failed("Can't write this format.") }
        var opts: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if !locationOnly {
            opts[kCGImageDestinationMetadata] = CGImageMetadataCreateMutable()
            opts[kCGImageDestinationMergeMetadata] = false
            opts[kCGImageMetadataShouldExcludeXMP] = true
        }
        var error: Unmanaged<CFError>?
        if !CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, &error) {
            // Some formats can't be copied losslessly; fall back to re-encoding at high quality.
            try? FileManager.default.removeItem(at: out)
            return try export(input, format: .matching(input), quality: 0.95, stripMetadata: true,
                              suffix: locationOnly ? "no location" : "no metadata")
        }
        return out
    }

    public static func hasLocation(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return false }
        return props[kCGImagePropertyGPSDictionary] != nil
    }

    /// Cuts out the main subject (people, pets, objects) and saves it as a transparent PNG.
    public static func removeBackground(_ input: URL) throws -> URL {
        // Decode with ImageIO (which handles HEIC and rotation) rather than letting Vision open the file:
        // Vision's own loader reports HEIC files as 0×0.
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(ImageTools.pixelSize(input).map { max($0.0, $0.1) } ?? 4096, 1),
              ] as CFDictionary) else { throw ToolError.unreadable(input) }
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw ToolError.failed("Couldn't find a clear subject in \(input.lastPathComponent).")
        }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { throw ToolError.failed("Couldn't make the cutout.") }
        let out = OutputNaming.url(for: input, suffix: "cutout", ext: "png")
        try writePNG(cg, to: out)
        return out
    }

    /// Makes a macOS app icon (.icns) and the matching iconset folder from one picture.
    public static func makeAppIcon(_ input: URL) throws -> [URL] {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let full = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ToolError.unreadable(input) }
        // Center-crop to a square.
        let side = min(full.width, full.height)
        guard let square = full.cropping(to: CGRect(x: (full.width - side) / 2, y: (full.height - side) / 2, width: side, height: side)) else {
            throw ToolError.unreadable(input)
        }
        let base = input.deletingPathExtension().lastPathComponent
        let iconset = OutputNaming.url(named: "\(base) icon", ext: "iconset", in: input.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = size * scale
                guard let scaled = resize(square, to: px) else { continue }
                let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
                try writePNG(scaled, to: iconset.appendingPathComponent(name))
            }
        }
        let icns = OutputNaming.url(named: "\(base) icon", ext: "icns", in: input.deletingLastPathComponent())
        let r = Shell.run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", icns.path])
        guard r.status == 0 else { throw ToolError.failed("iconutil failed: \(r.output)") }
        return [icns, iconset]
    }

    static func resize(_ image: CGImage, to px: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
        return ctx.makeImage()
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ToolError.failed("Couldn't save \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't save \(url.lastPathComponent).") }
    }

    public static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
}
