import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

public enum VideoQuality: String, CaseIterable, Identifiable, Sendable {
    case high = "High", medium = "Medium", small = "Small"
    public var id: String { rawValue }
    var preset: String {
        switch self {
        case .high: AVAssetExportPresetHEVCHighestQuality
        case .medium: AVAssetExportPresetHEVC1920x1080
        case .small: AVAssetExportPreset1280x720
        }
    }
    public var detail: String {
        switch self {
        case .high: "Best quality, modest savings (HEVC)"
        case .medium: "Up to 1080p, good balance (HEVC)"
        case .small: "720p, smallest file, plays everywhere (H.264)"
        }
    }
}

public enum VideoContainer: String, CaseIterable, Identifiable, Sendable {
    case mp4 = "MP4", mov = "MOV"
    public var id: String { rawValue }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    var ext: String { self == .mp4 ? "mp4" : "mov" }
}

public enum MediaTools {
    public static func compressVideo(_ input: URL, quality: VideoQuality) async throws -> URL {
        let out = OutputNaming.url(for: input, suffix: "compressed", ext: "mp4")
        try await export(input, preset: quality.preset, to: out, fileType: .mp4)
        return out
    }

    /// Changes the container without re-encoding when possible (fast, lossless); otherwise re-encodes.
    public static func convertVideo(_ input: URL, to container: VideoContainer) async throws -> URL {
        let out = OutputNaming.url(for: input, suffix: "converted", ext: container.ext)
        do {
            try await export(input, preset: AVAssetExportPresetPassthrough, to: out, fileType: container.fileType)
        } catch {
            try? FileManager.default.removeItem(at: out)
            try await export(input, preset: AVAssetExportPresetHighestQuality, to: out, fileType: container.fileType)
        }
        return out
    }

    /// Keeps the part between `start` and `end` (seconds) without re-encoding.
    public static func trim(_ input: URL, start: Double, end: Double) async throws -> URL {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration).seconds
        let s = max(0, min(start, duration)), e = min(max(end, s), duration)
        guard e - s > 0.05 else { throw ToolError.failed("The end has to be after the start.") }
        let ext = input.pathExtension.lowercased() == "mp4" ? "mp4" : "mov"
        let out = OutputNaming.url(for: input, suffix: "trimmed", ext: ext)
        let range = CMTimeRange(start: CMTime(seconds: s, preferredTimescale: 600), end: CMTime(seconds: e, preferredTimescale: 600))
        try await export(input, preset: AVAssetExportPresetPassthrough, to: out, fileType: ext == "mp4" ? .mp4 : .mov, range: range)
        return out
    }

    public static func extractAudio(_ input: URL) async throws -> URL {
        let asset = AVURLAsset(url: input)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
            throw ToolError.failed("\(input.lastPathComponent) has no sound.")
        }
        let out = OutputNaming.url(for: input, suffix: "audio", ext: "m4a")
        try await export(input, preset: AVAssetExportPresetAppleM4A, to: out, fileType: .m4a)
        return out
    }

    /// Converts audio files to M4A (AAC) or re-saves as M4A from video.
    public static func convertAudio(_ input: URL) async throws -> URL {
        let out = OutputNaming.url(for: input, suffix: "converted", ext: "m4a")
        try await export(input, preset: AVAssetExportPresetAppleM4A, to: out, fileType: .m4a)
        return out
    }

    /// Makes a looping GIF from the first `maxSeconds` of a video.
    public static func videoToGIF(_ input: URL, fps: Double = 10, maxWidth: Int = 480, maxSeconds: Double = 15) async throws -> URL {
        let asset = AVURLAsset(url: input)
        let duration = min(try await asset.load(.duration).seconds, maxSeconds)
        guard duration > 0 else { throw ToolError.unreadable(input) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth * 4)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)

        let frames = max(1, Int(duration * fps))
        let out = OutputNaming.url(for: input, suffix: "GIF", ext: "gif")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frames, nil) else {
            throw ToolError.failed("Couldn't create the GIF.")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / fps]] as CFDictionary
        for i in 0..<frames {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            let (image, _) = try await generator.image(at: time)
            CGImageDestinationAddImage(dest, image, frameProps)
        }
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't save the GIF.") }
        return out
    }

    public static func duration(_ url: URL) async -> Double? {
        try? await AVURLAsset(url: url).load(.duration).seconds
    }

    static func export(_ input: URL, preset: String, to out: URL, fileType: AVFileType, range: CMTimeRange? = nil) async throws {
        let asset = AVURLAsset(url: input)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ToolError.failed("This video can't be processed with that setting.")
        }
        guard session.supportedFileTypes.contains(fileType) else {
            throw ToolError.failed("Can't save this file as \(out.pathExtension.uppercased()) without re-encoding.")
        }
        session.outputURL = out
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        if let range { session.timeRange = range }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch session.status {
                    case .completed: cont.resume()
                    case .cancelled: cont.resume(throwing: CancellationError())
                    default: cont.resume(throwing: session.error ?? ToolError.failed("Export failed."))
                    }
                }
            }
        } onCancel: {
            session.cancelExport()
        }
    }
}
