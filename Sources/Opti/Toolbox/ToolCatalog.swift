import Foundation
import UniformTypeIdentifiers
import SwiftUI

enum ToolCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case chores = "Mac Chores"
    case media = "Video & Audio"
    case images = "Images"
    case pdf = "PDF"
    var id: String { rawValue }

    var tint: Color {
        switch self {
        case .all: .gray
        case .chores: .cyan
        case .media: .red
        case .images: .purple
        case .pdf: .orange
        }
    }
}

/// An option a file tool shows above its Run button. Values are kept as strings.
enum ToolOption {
    case choice(id: String, label: String, options: [String], defaultValue: String)
    case number(id: String, label: String, defaultValue: Double, unit: String)
    case toggle(id: String, label: String, defaultValue: Bool)

    var id: String {
        switch self {
        case .choice(let id, _, _, _), .number(let id, _, _, _), .toggle(let id, _, _): id
        }
    }
    var defaultString: String {
        switch self {
        case .choice(_, _, _, let d): d
        case .number(_, _, let d, _): String(d)
        case .toggle(_, _, let d): d ? "1" : "0"
        }
    }
}

struct ToolValues {
    var raw: [String: String]
    func string(_ id: String) -> String { raw[id] ?? "" }
    func double(_ id: String) -> Double { Double(raw[id] ?? "") ?? 0 }
    func bool(_ id: String) -> Bool { raw[id] == "1" }
}

/// What a file tool does: once per file, or once for all files together (merging).
enum ToolRun {
    case each(@Sendable (URL, ToolValues) async throws -> [URL])
    case all(@Sendable ([URL], ToolValues) async throws -> [URL])
}

struct FileTool {
    let accepts: [UTType]
    var multiple = true
    var ordered = false
    var options: [ToolOption] = []
    let run: ToolRun
}

struct ToolSpec: Identifiable {
    enum Kind {
        case files(FileTool)
        case diskMap, duplicates, organize, keepAwake, hiddenSettings
    }
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let category: ToolCategory
    let kind: Kind
}

extension ToolValues: @unchecked Sendable {}

enum ToolCatalog {
    static let videoTypes: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
    static let audioVideoTypes: [UTType] = [.movie, .video, .audio]

    static let all: [ToolSpec] = [
        // MARK: Mac chores
        ToolSpec(id: "disk-map", title: "Disk Map", detail: "See what fills your disk, folder by folder.",
                 symbol: "square.grid.3x3.square", category: .chores, kind: .diskMap),
        ToolSpec(id: "duplicates", title: "Find Duplicates", detail: "Find identical files and remove the extra copies.",
                 symbol: "plus.square.on.square", category: .chores, kind: .duplicates),
        ToolSpec(id: "organize", title: "Organize Downloads", detail: "Sort loose downloads into folders by kind. Undo anytime.",
                 symbol: "tray.full", category: .chores, kind: .organize),
        ToolSpec(id: "keep-awake", title: "Keep Awake", detail: "Stop your Mac sleeping during a long download or export.",
                 symbol: "cup.and.saucer", category: .chores, kind: .keepAwake),
        ToolSpec(id: "hidden-settings", title: "Hidden Settings", detail: "Useful macOS settings that System Settings doesn't show.",
                 symbol: "slider.horizontal.3", category: .chores, kind: .hiddenSettings),

        // MARK: Video & audio
        ToolSpec(id: "compress-video", title: "Compress Video", detail: "Make videos small enough to send.",
                 symbol: "film.stack", category: .media, kind: .files(FileTool(
                    accepts: videoTypes,
                    options: [.choice(id: "q", label: "Quality", options: VideoQuality.allCases.map(\.rawValue), defaultValue: "Medium")],
                    run: .each { url, v in
                        [try await MediaTools.compressVideo(url, quality: VideoQuality(rawValue: v.string("q")) ?? .medium)]
                    }))),
        ToolSpec(id: "convert-video", title: "Convert Video", detail: "Save videos as MP4 or MOV.",
                 symbol: "arrow.triangle.2.circlepath", category: .media, kind: .files(FileTool(
                    accepts: videoTypes,
                    options: [.choice(id: "f", label: "Format", options: VideoContainer.allCases.map(\.rawValue), defaultValue: "MP4")],
                    run: .each { url, v in
                        [try await MediaTools.convertVideo(url, to: VideoContainer(rawValue: v.string("f")) ?? .mp4)]
                    }))),
        ToolSpec(id: "trim-video", title: "Trim Video", detail: "Keep just the part you want, at full quality.",
                 symbol: "scissors", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, multiple: false,
                    options: [.number(id: "start", label: "Start", defaultValue: 0, unit: "seconds"),
                              .number(id: "end", label: "End", defaultValue: 10, unit: "seconds")],
                    run: .each { url, v in [try await MediaTools.trim(url, start: v.double("start"), end: v.double("end"))] }))),
        ToolSpec(id: "video-gif", title: "Video to GIF", detail: "Turn a short clip into a looping GIF.",
                 symbol: "photo.stack", category: .media, kind: .files(FileTool(
                    accepts: videoTypes,
                    options: [.choice(id: "w", label: "Width", options: ["320", "480", "640"], defaultValue: "480"),
                              .choice(id: "fps", label: "Frames per second", options: ["10", "15", "20"], defaultValue: "10"),
                              .number(id: "max", label: "Use the first", defaultValue: 10, unit: "seconds")],
                    run: .each { url, v in
                        [try await MediaTools.videoToGIF(url, fps: v.double("fps"), maxWidth: Int(v.double("w")),
                                                         maxSeconds: max(1, v.double("max")))]
                    }))),
        ToolSpec(id: "extract-audio", title: "Extract Audio", detail: "Save the sound from a video as an M4A file.",
                 symbol: "waveform", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, run: .each { url, _ in [try await MediaTools.extractAudio(url)] }))),
        ToolSpec(id: "convert-audio", title: "Convert Audio", detail: "Convert WAV, AIFF, MP3 and more to M4A.",
                 symbol: "music.note", category: .media, kind: .files(FileTool(
                    accepts: [.audio], run: .each { url, _ in [try await MediaTools.convertAudio(url)] }))),

        // MARK: Images
        ToolSpec(id: "convert-images", title: "Convert Images", detail: "Turn HEIC, PNG, TIFF and more into the format you need.",
                 symbol: "photo.on.rectangle.angled", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.choice(id: "f", label: "Format", options: ImageFormat.allCases.map(\.rawValue), defaultValue: "JPEG")],
                    run: .each { url, v in
                        [try ImageTools.export(url, format: ImageFormat(rawValue: v.string("f")) ?? .jpeg, quality: 0.9, suffix: "converted")]
                    }))),
        ToolSpec(id: "compress-images", title: "Compress Images", detail: "Smaller photos, same size on screen.",
                 symbol: "arrow.down.right.and.arrow.up.left", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.choice(id: "q", label: "Quality", options: ["High", "Medium", "Low"], defaultValue: "Medium")],
                    run: .each { url, v in
                        let q = ["High": 0.8, "Medium": 0.6, "Low": 0.4][v.string("q")] ?? 0.6
                        let f = ImageTools.formatForCompression(url)
                        return [try ImageTools.export(url, format: f, quality: q, suffix: "compressed")]
                    }))),
        ToolSpec(id: "resize-images", title: "Resize Images", detail: "Shrink pictures to fit a size, keeping their shape.",
                 symbol: "aspectratio", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.choice(id: "px", label: "Longest side", options: ["640", "1024", "1600", "2048", "3000"], defaultValue: "1600")],
                    run: .each { url, v in
                        [try ImageTools.export(url, format: .matching(url), quality: 0.9, maxDimension: Int(v.double("px")),
                                               suffix: "\(Int(v.double("px")))px")]
                    }))),
        ToolSpec(id: "remove-location", title: "Remove Photo Location", detail: "Take the GPS location, or all details, out of photos before sharing.",
                 symbol: "location.slash", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.toggle(id: "all", label: "Also remove camera and date details", defaultValue: false)],
                    run: .each { url, v in [try ImageTools.removeMetadata(url, locationOnly: !v.bool("all"))] }))),
        ToolSpec(id: "remove-background", title: "Remove Background", detail: "Keep the person, pet or object. Saved as a transparent PNG.",
                 symbol: "person.crop.rectangle", category: .images, kind: .files(FileTool(
                    accepts: [.image], run: .each { url, _ in [try ImageTools.removeBackground(url)] }))),
        ToolSpec(id: "app-icon", title: "Make App Icon", detail: "Every icon size macOS needs, from one picture.",
                 symbol: "app.dashed", category: .images, kind: .files(FileTool(
                    accepts: [.image], multiple: false, run: .each { url, _ in try ImageTools.makeAppIcon(url) }))),

        // MARK: PDF
        ToolSpec(id: "merge-pdf", title: "Merge PDFs", detail: "Join PDFs and pictures into one PDF, in the order you choose.",
                 symbol: "doc.on.doc", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf, .image], ordered: true,
                    run: .all { urls, _ in [try PDFTools.merge(urls)] }))),
        ToolSpec(id: "images-pdf", title: "Images to PDF", detail: "One page per picture, in your order.",
                 symbol: "photo.on.rectangle", category: .pdf, kind: .files(FileTool(
                    accepts: [.image], ordered: true,
                    run: .all { urls, _ in [try PDFTools.merge(urls, name: "Images")] }))),
        ToolSpec(id: "split-pdf", title: "Split PDF", detail: "Save every page as its own PDF.",
                 symbol: "rectangle.split.3x1", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in try PDFTools.split(url) }))),
        ToolSpec(id: "compress-pdf", title: "Compress PDF", detail: "Shrink scans and photo-heavy PDFs.",
                 symbol: "arrow.down.doc", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in [try PDFTools.compress(url)] }))),
        ToolSpec(id: "pdf-metadata", title: "Remove PDF Details", detail: "Remove the hidden title, author, app and dates.",
                 symbol: "eye.slash", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in [try PDFTools.removeMetadata(url)] }))),
    ]
}

extension ImageTools {
    /// Compression only helps for lossy formats; PNG and TIFF photos become JPEG.
    static func formatForCompression(_ url: URL) -> ImageFormat {
        ImageFormat.matching(url) == .heic ? .heic : .jpeg
    }
}
