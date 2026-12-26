import Foundation
import UniformTypeIdentifiers
import SwiftUI

enum ToolCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case chores = "Mac Chores"
    case media = "Video & Audio"
    case images = "Images"
    case pdf = "PDF"
    case ai = "AI"
    var id: String { rawValue }

    var tint: Color {
        switch self {
        case .all: .gray
        case .chores: .cyan
        case .media: .red
        case .images: .purple
        case .pdf: .orange
        case .ai: .indigo
        }
    }
}

/// An option a file tool shows above its Run button. Values are kept as strings.
enum ToolOption {
    case choice(id: String, label: String, options: [String], defaultValue: String)
    case number(id: String, label: String, defaultValue: Double, unit: String)
    case toggle(id: String, label: String, defaultValue: Bool)
    case text(id: String, label: String, placeholder: String, secure: Bool)

    var id: String {
        switch self {
        case .choice(let id, _, _, _), .number(let id, _, _, _), .toggle(let id, _, _), .text(let id, _, _, _): id
        }
    }
    var defaultString: String {
        switch self {
        case .choice(_, _, _, let d): d
        case .number(_, _, let d, _): String(d)
        case .toggle(_, _, let d): d ? "1" : "0"
        case .text: ""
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
    /// A result shown as text (a fingerprint, a word count) rather than a new file.
    case report(@Sendable (URL, ToolValues) async throws -> String)
}

struct FileTool {
    let accepts: [UTType]
    var multiple = true
    var ordered = false
    var options: [ToolOption] = []
    /// Tools like the QR code maker take no files.
    var noInput = false
    let run: ToolRun
}

struct ToolSpec: Identifiable {
    enum Kind {
        case files(FileTool)
        case diskMap, duplicates, organize, keepAwake, hiddenSettings, launcher
        case captureText, colorPicker, recordScreen, pixelTest, photos, fillForm, annotate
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
    static let docTypes: [UTType] = [.pdf, .image, .plainText, .rtf, .html, UTType("org.openxmlformats.wordprocessingml.document")!, UTType("com.microsoft.word.doc")!, UTType(filenameExtension: "md") ?? .plainText]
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
        ToolSpec(id: "launcher", title: "Launcher, Clipboard & Snippets", detail: "⌥ Space from any app: apps, sums, settings, windows, clipboard history and snippets.",
                 symbol: "command.square", category: .chores, kind: .launcher),
        ToolSpec(id: "hidden-settings", title: "Hidden Settings", detail: "Useful macOS settings that System Settings doesn't show.",
                 symbol: "slider.horizontal.3", category: .chores, kind: .hiddenSettings),

        // MARK: AI (on-device)
        ToolSpec(id: "summarize", title: "Summarize", detail: "Short summary of a document, PDF or scan, with Apple's on-device model.",
                 symbol: "text.append", category: .ai, kind: .files(FileTool(
                    accepts: docTypes,
                    options: [.choice(id: "len", label: "Length", options: ["short", "detailed"], defaultValue: "short")],
                    run: .each { url, v in [try await AITools.summarize(url, length: v.string("len"))] }))),
        ToolSpec(id: "translate", title: "Translate", detail: "Translate a document's text on this Mac, in the languages Apple has downloaded.",
                 symbol: "character.bubble", category: .ai, kind: .files(FileTool(
                    accepts: docTypes,
                    options: [.choice(id: "to", label: "Into", options: AITools.languages.map(\.name), defaultValue: "English")],
                    run: .each { url, v in
                        let code = AITools.languages.first { $0.name == v.string("to") }?.code ?? "en"
                        return [try await AITools.translate(url, to: code)]
                    }))),
        ToolSpec(id: "transcribe", title: "Transcribe", detail: "Write down what's said in a recording or video, on this Mac.",
                 symbol: "waveform.and.mic", category: .ai, kind: .files(FileTool(
                    accepts: [.audio, .movie, .video], run: .each { url, _ in [try await AITools.transcribe(url)] }))),
        ToolSpec(id: "speak", title: "Text to Speech", detail: "Have a document read aloud into an audio file you can keep.",
                 symbol: "speaker.wave.2.bubble", category: .ai, kind: .files(FileTool(
                    accepts: docTypes, run: .each { url, _ in [try await AITools.speak(url)] }))),
        ToolSpec(id: "extract-text", title: "Extract Text", detail: "Copy all the text out of a picture, screenshot or scanned PDF.",
                 symbol: "text.viewfinder", category: .ai, kind: .files(FileTool(
                    accepts: [.image, .pdf], run: .each { url, _ in [try AITools.extractText(url)] }))),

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

        // MARK: Screen and Photos
        ToolSpec(id: "capture-text", title: "Capture Text", detail: "Drag over any part of the screen; its words are copied.",
                 symbol: "text.viewfinder", category: .chores, kind: .captureText),
        ToolSpec(id: "color-picker", title: "Color Picker", detail: "Click any pixel on screen to copy its color code.",
                 symbol: "eyedropper", category: .images, kind: .colorPicker),
        ToolSpec(id: "record-screen", title: "Record Screen", detail: "A video of your screen, with sound from the microphone if you like.",
                 symbol: "record.circle", category: .media, kind: .recordScreen),
        ToolSpec(id: "pixel-test", title: "Dead Pixel Test", detail: "One color at a time across the screen, so stuck pixels show.",
                 symbol: "display", category: .chores, kind: .pixelTest),
        ToolSpec(id: "photos-search", title: "Search Photos", detail: "Find photos and videos in your Photos library by date, favorites or kind, and export them.",
                 symbol: "photo.on.rectangle", category: .images, kind: .photos),
        ToolSpec(id: "make-image", title: "Make an Image", detail: "Describe a picture and Apple's Image Playground makes it, on this Mac.",
                 symbol: "wand.and.stars", category: .ai, kind: .files(FileTool(
                    accepts: [], multiple: false,
                    options: [.text(id: "prompt", label: "Describe it", placeholder: "a cat in a space suit, waving", secure: false),
                              .choice(id: "style", label: "Style", options: ["Animation", "Illustration", "Sketch"], defaultValue: "Animation")],
                    noInput: true,
                    run: .all { _, v in [try await ImageMaker.make(v.string("prompt"), style: v.string("style"))] }))),
        ToolSpec(id: "redact-image", title: "Redact Image", detail: "Black out names, emails, phone and card numbers in a screenshot.",
                 symbol: "eye.slash.circle", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.text(id: "terms", label: "Words to remove", placeholder: "comma-separated, optional", secure: false),
                              .toggle(id: "auto", label: "Also emails, phone and card numbers", defaultValue: true)],
                    run: .each { url, v in [try ScreenTools.redactImage(url, terms: v.string("terms"), auto: v.bool("auto")).0] }))),

        ToolSpec(id: "expense-report", title: "Expense Report", detail: "Turn receipt photos and PDFs into a report and a spreadsheet, with the total.",
                 symbol: "list.bullet.clipboard", category: .ai, kind: .files(FileTool(
                    accepts: [.image, .pdf],
                    run: .all { urls, _ in let r = try ExpenseReport.make(from: urls); return [r.pdf, r.csv] }))),
        ToolSpec(id: "annotate", title: "Annotate", detail: "Draw arrows, boxes, highlights and notes on a picture.",
                 symbol: "pencil.tip.crop.circle", category: .images, kind: .annotate),
        ToolSpec(id: "fill-form", title: "Fill PDF Form", detail: "Type into a PDF's form fields and save a filled copy.",
                 symbol: "list.bullet.rectangle.portrait", category: .pdf, kind: .fillForm),

        // MARK: PDF extras
        ToolSpec(id: "pdf-searchable", title: "Make PDF Searchable", detail: "Read scanned pages and add text you can search and copy.",
                 symbol: "doc.text.magnifyingglass", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in [try PDFExtraTools.makeSearchable(url)] }))),
        ToolSpec(id: "pdf-word", title: "PDF to Word", detail: "The text of a PDF as a Word document (layout isn't kept).",
                 symbol: "doc.richtext", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in [try PDFExtraTools.toWord(url)] }))),
        ToolSpec(id: "pdf-flatten", title: "Flatten PDF", detail: "Bake filled-in forms and comments into the pages.",
                 symbol: "square.stack.3d.down.forward", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], run: .each { url, _ in [try PDFExtraTools.flatten(url)] }))),
        ToolSpec(id: "pdf-redact", title: "Redact PDF", detail: "Remove words for good, not just cover them, plus hidden details.",
                 symbol: "rectangle.fill.on.rectangle.fill", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf],
                    options: [.text(id: "terms", label: "Words to remove", placeholder: "comma-separated, optional", secure: false),
                              .toggle(id: "auto", label: "Also emails, phone and card numbers", defaultValue: true)],
                    run: .each { url, v in [try PDFExtraTools.redact(url, terms: v.string("terms"), auto: v.bool("auto")).0] }))),
        ToolSpec(id: "pdf-sign", title: "Sign PDF", detail: "Add a handwritten-style signature and the date.",
                 symbol: "signature", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], multiple: false,
                    options: [.text(id: "name", label: "Your name", placeholder: "As you sign it", secure: false),
                              .choice(id: "page", label: "Page", options: ["Last page", "First page"], defaultValue: "Last page"),
                              .choice(id: "pos", label: "Where", options: ["Bottom Right", "Bottom Left"], defaultValue: "Bottom Right")],
                    run: .each { url, v in [try PDFExtraTools.sign(url, name: v.string("name"), page: v.string("page"), position: v.string("pos"))] }))),

        // MARK: More file tools
        ToolSpec(id: "batch-rename", title: "Batch Rename", detail: "Rename many files at once. Undo from Agent → History.",
                 symbol: "character.cursor.ibeam", category: .chores, kind: .files(FileTool(
                    accepts: [.item], ordered: true,
                    options: [.text(id: "pattern", label: "New name", placeholder: "{name}, or e.g. Holiday {nn}", secure: false),
                              .text(id: "find", label: "Find", placeholder: "optional", secure: false),
                              .text(id: "replace", label: "Replace with", placeholder: "optional", secure: false)],
                    run: .all { urls, v in
                        let plan = FileTools.renamePlan(urls, pattern: v.string("pattern").isEmpty ? "{name}" : v.string("pattern"),
                                                        find: v.string("find"), replace: v.string("replace"))
                        let undo = FileTools.rename(plan)
                        await MainActor.run {
                            var records = AgentJournal.load()
                            records.append(AgentRecord(request: "Batch Rename: \(undo.count) files", date: Date(), summary: ["Renamed \(undo.count) files."], undo: undo))
                            AgentJournal.save(records)
                            AppModels.shared.agent.records = records
                        }
                        return plan.map(\.to)
                    }))),
        ToolSpec(id: "zip", title: "Zip Files", detail: "Put files into one .zip to send.",
                 symbol: "doc.zipper", category: .chores, kind: .files(FileTool(
                    accepts: [.item], options: [.text(id: "name", label: "Zip name", placeholder: "Archive", secure: false)],
                    run: .all { urls, v in [try FileTools.zip(urls, name: v.string("name").isEmpty ? "Archive" : v.string("name"))] }))),
        ToolSpec(id: "fingerprint", title: "File Fingerprint", detail: "SHA-256, SHA-1 and MD5, to check a download is genuine.",
                 symbol: "number.square", category: .chores, kind: .files(FileTool(
                    accepts: [.item], run: .report { url, _ in try FileTools.fingerprint(url) }))),
        ToolSpec(id: "word-count", title: "Word Count", detail: "Words, characters and reading time for a document or PDF.",
                 symbol: "textformat.123", category: .chores, kind: .files(FileTool(
                    accepts: docTypes, run: .report { url, _ in try FileTools.wordCount(url) }))),
        ToolSpec(id: "qr", title: "QR Code", detail: "A QR code for a link, text or Wi-Fi network, checked to make sure it scans.",
                 symbol: "qrcode", category: .chores, kind: .files(FileTool(
                    accepts: [], multiple: false,
                    options: [.text(id: "text", label: "Link or text", placeholder: "https://… (for Wi-Fi: WIFI:S:name;T:WPA;P:password;;)", secure: false)],
                    noInput: true,
                    run: .all { _, v in [try FileTools.qrCode(v.string("text"))] }))),

        // MARK: More image tools
        ToolSpec(id: "rotate-image", title: "Rotate & Flip", detail: "Turn or mirror pictures, at full quality.",
                 symbol: "rotate.right", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.choice(id: "how", label: "Action", options: ["Rotate Right", "Rotate Left", "Turn Upside Down", "Flip Horizontally", "Flip Vertically"], defaultValue: "Rotate Right")],
                    run: .each { url, v in [try MoreImageTools.rotate(url, how: v.string("how"))] }))),
        ToolSpec(id: "watermark", title: "Watermark", detail: "Add your name or a note to pictures.",
                 symbol: "signature", category: .images, kind: .files(FileTool(
                    accepts: [.image],
                    options: [.text(id: "text", label: "Text", placeholder: "© Your Name", secure: false),
                              .choice(id: "pos", label: "Where", options: ["Bottom Right", "Bottom Left", "Top Right", "Top Left", "Center"], defaultValue: "Bottom Right")],
                    run: .each { url, v in [try MoreImageTools.watermark(url, text: v.string("text"), position: v.string("pos"))] }))),
        ToolSpec(id: "blur-faces", title: "Blur Faces", detail: "Find faces in a photo and blur them before you share it.",
                 symbol: "person.crop.circle.badge.xmark", category: .images, kind: .files(FileTool(
                    accepts: [.image], run: .each { url, _ in [try MoreImageTools.blurFaces(url)] }))),
        ToolSpec(id: "frame-screenshot", title: "Screenshot Frame", detail: "A screenshot on a soft background with rounded corners and a shadow.",
                 symbol: "photo.artframe", category: .images, kind: .files(FileTool(
                    accepts: [.image], options: [.choice(id: "style", label: "Background", options: ["Ocean", "Sunset", "Mint", "Graphite"], defaultValue: "Ocean")],
                    run: .each { url, v in [try MoreImageTools.frameScreenshot(url, style: v.string("style"))] }))),

        // MARK: More video tools
        ToolSpec(id: "mute-video", title: "Mute Video", detail: "Remove the sound from a video, without re-encoding.",
                 symbol: "speaker.slash", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, run: .each { url, _ in [try await MoreVideoTools.mute(url)] }))),
        ToolSpec(id: "video-speed", title: "Change Speed", detail: "Speed a video up or slow it down.",
                 symbol: "gauge.with.needle", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, options: [.choice(id: "x", label: "Speed", options: ["0.5", "0.75", "1.5", "2", "4"], defaultValue: "2")],
                    run: .each { url, v in [try await MoreVideoTools.changeSpeed(url, factor: v.double("x"))] }))),
        ToolSpec(id: "merge-videos", title: "Merge Videos", detail: "Join clips into one video, in your order.",
                 symbol: "rectangle.stack.badge.plus", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, ordered: true, run: .all { urls, _ in [try await MoreVideoTools.merge(urls)] }))),
        ToolSpec(id: "extract-frames", title: "Extract Frames", detail: "Save stills from a video as pictures.",
                 symbol: "film.stack", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, multiple: false, options: [.number(id: "every", label: "One every", defaultValue: 1, unit: "seconds")],
                    run: .each { url, v in try await MoreVideoTools.extractFrames(url, every: v.double("every")) }))),
        ToolSpec(id: "video-metadata", title: "Remove Video Details", detail: "Remove location, camera and date details from a video.",
                 symbol: "location.slash.circle", category: .media, kind: .files(FileTool(
                    accepts: videoTypes, run: .each { url, _ in [try await MoreVideoTools.removeMetadata(url)] }))),

        // MARK: More PDF tools
        ToolSpec(id: "pdf-images", title: "PDF to Images", detail: "Save every page as a picture.",
                 symbol: "photo.on.rectangle.angled", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], options: [.choice(id: "f", label: "Format", options: ["PNG", "JPEG"], defaultValue: "PNG")],
                    run: .each { url, v in try MorePDFTools.toImages(url, format: v.string("f") == "JPEG" ? .jpeg : .png) }))),
        ToolSpec(id: "rotate-pdf", title: "Rotate PDF Pages", detail: "Turn every page of a PDF.",
                 symbol: "rotate.right.fill", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], options: [.choice(id: "deg", label: "Turn", options: ["90", "180", "270"], defaultValue: "90")],
                    run: .each { url, v in [try MorePDFTools.rotate(url, degrees: Int(v.double("deg")))] }))),
        ToolSpec(id: "page-numbers", title: "Add Page Numbers", detail: "Number the pages of a PDF.",
                 symbol: "number", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], options: [.choice(id: "pos", label: "Where", options: ["Bottom Center", "Bottom Right", "Bottom Left"], defaultValue: "Bottom Center")],
                    run: .each { url, v in [try MorePDFTools.addPageNumbers(url, position: v.string("pos"))] }))),
        ToolSpec(id: "protect-pdf", title: "Password-Protect PDF", detail: "A copy that needs a password to open.",
                 symbol: "lock.doc", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], options: [.text(id: "pw", label: "Password", placeholder: "At least 4 characters", secure: true)],
                    run: .each { url, v in [try MorePDFTools.protect(url, password: v.string("pw"))] }))),
        ToolSpec(id: "unlock-pdf", title: "Remove PDF Password", detail: "An unlocked copy of a PDF you have the password for.",
                 symbol: "lock.open", category: .pdf, kind: .files(FileTool(
                    accepts: [.pdf], options: [.text(id: "pw", label: "Password", placeholder: "The PDF's password", secure: true)],
                    run: .each { url, v in [try MorePDFTools.removePassword(url, password: v.string("pw"))] }))),
    ]
}

extension ImageTools {
    /// Compression only helps for lossy formats; PNG and TIFF photos become JPEG.
    static func formatForCompression(_ url: URL) -> ImageFormat {
        ImageFormat.matching(url) == .heic ? .heic : .jpeg
    }
}
