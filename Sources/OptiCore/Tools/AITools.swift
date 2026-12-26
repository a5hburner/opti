import Foundation
import AVFoundation
import Vision
import PDFKit
import AppKit
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif
#if canImport(Translation)
import Translation
#endif
import Speech

/// On-device AI tools. Nothing is uploaded: they use Apple's models built into macOS.
public enum AITools {
    // MARK: Reading text out of files

    /// Text from a document, PDF or picture (pictures and scanned pages are read with Live Text).
    public static func text(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { throw ToolError.unreadable(url) }
            var pages: [String] = []
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let s = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                pages.append(s.count > 20 ? s : (try? ocr(page.thumbnail(of: NSSize(width: 1600, height: 2200), for: .mediaBox))) ?? "")
            }
            return pages.joined(separator: "\n\n")
        }
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
            guard let img = NSImage(contentsOf: url) else { throw ToolError.unreadable(url) }
            return try ocr(img)
        }
        if ["txt", "md", "markdown", "csv", "json", "log", "srt", "vtt"].contains(ext) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        // Word, RTF, HTML, OpenDocument.
        let attr = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
        return attr.string
    }

    static func ocr(_ image: NSImage) throws -> String {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: cg).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    static func save(_ text: String, for input: URL, suffix: String) throws -> URL {
        let out = OutputNaming.url(for: input, suffix: suffix, ext: "txt")
        try text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    /// Extract Text: everything readable in a picture, scan or PDF, as a .txt file.
    public static func extractText(_ url: URL) throws -> URL {
        let t = try text(from: url).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw ToolError.failed("No text found in \(url.lastPathComponent).") }
        return try save(t, for: url, suffix: "text")
    }

    // MARK: Summarize

    public static var canSummarize: Bool { AgentPlanner.modelAvailable }

    /// A short summary, saved as a .txt next to the file.
    public static func summarize(_ url: URL, length: String = "short") async throws -> URL {
        let full = try text(from: url).trimmingCharacters(in: .whitespacesAndNewlines)
        guard full.count > 40 else { throw ToolError.failed("There isn't enough text in \(url.lastPathComponent) to summarize.") }
        let summary = try await summarize(text: full, length: length)
        return try save(summary, for: url, suffix: "summary")
    }

    public static func summarize(text: String, length: String = "short") async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), canSummarize {
            let style = length == "detailed" ? "in a few short paragraphs covering every main point" : "in 3 to 5 short bullet points"
            // The on-device model reads a few thousand words at a time: summarize long texts in parts, then combine.
            let chunks = split(text, size: 6000)
            var parts: [String] = []
            for chunk in chunks {
                let s = LanguageModelSession(instructions: "Summarize the user's text \(style). Use only facts from the text. Write in the text's language.")
                parts.append(try await s.respond(to: chunk).content)
            }
            if parts.count == 1 { return parts[0] }
            let s = LanguageModelSession(instructions: "Combine these partial summaries of one document into one summary \(style). Don't repeat points.")
            return try await s.respond(to: parts.joined(separator: "\n\n")).content
        }
        #endif
        throw ToolError.failed("Summarize needs Apple Intelligence, which isn't available on this Mac.")
    }

    static func split(_ text: String, size: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for para in text.components(separatedBy: "\n") {
            if current.count + para.count > size, !current.isEmpty { chunks.append(current); current = "" }
            current += (current.isEmpty ? "" : "\n") + (para.count > size ? String(para.prefix(size)) : para)
        }
        if !current.isEmpty { chunks.append(current) }
        return Array(chunks.prefix(12))
    }

    // MARK: Translate

    public static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("fr", "French"), ("es", "Spanish"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"),
        ("nl", "Dutch"), ("zh", "Chinese"), ("ja", "Japanese"), ("ko", "Korean"), ("ar", "Arabic"), ("ru", "Russian"),
        ("hi", "Hindi"), ("tr", "Turkish"), ("pl", "Polish"), ("uk", "Ukrainian"),
    ]

    public static func detectLanguage(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(String(text.prefix(2000)))
        return r.dominantLanguage?.rawValue
    }

    /// Translates a document's text, paragraph by paragraph, on this Mac.
    public static func translate(_ url: URL, to target: String) async throws -> URL {
        let full = try text(from: url)
        guard let source = detectLanguage(full) else { throw ToolError.failed("Couldn't tell what language \(url.lastPathComponent) is in.") }
        guard source.prefix(2) != target.prefix(2) else { throw ToolError.failed("\(url.lastPathComponent) is already in that language.") }
        #if canImport(Translation)
        if #available(macOS 26, *) {
            let session = TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
            var out: [String] = []
            do {
                for para in full.components(separatedBy: "\n") {
                    let p = para.trimmingCharacters(in: .whitespaces)
                    out.append(p.isEmpty ? "" : try await session.translate(p).targetText)
                }
            } catch {
                let name = { (c: String) in Locale.current.localizedString(forLanguageCode: c) ?? c }
                throw ToolError.failed("Translating from \(name(source)) to \(name(target)) needs both languages downloaded on this Mac: System Settings → General → Language & Region → Translation Languages.")
            }
            let name = Locale(identifier: "en").localizedString(forLanguageCode: target) ?? target
            return try save(out.joined(separator: "\n"), for: url, suffix: name)
        }
        #endif
        throw ToolError.failed("Translate needs macOS 26 or later.")
    }

    // MARK: Transcribe

    /// Writes what's said in an audio or video file as text, on this Mac.
    public static func transcribe(_ url: URL, language: String = Locale.current.identifier) async throws -> URL {
        if #available(macOS 26, *) {
            var audioURL = url
            var temp: URL?
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true {
                // Pull the sound out of the video first, into a temporary file.
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opti-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let copy = dir.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                audioURL = try await MediaTools.extractAudio(copy)
                temp = dir
            }
            defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) ?? Locale(identifier: "en-US")
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()   // the speech model for this language, once
            }
            let audio = try AVAudioFile(forReading: audioURL)
            async let text: String = transcriber.results.reduce("") { $0 + String($1.text.characters) }
            let analyzer = try await SpeechAnalyzer(inputAudioFile: audio, modules: [transcriber], finishAfterFile: true)
            _ = analyzer
            let result = try await text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !result.isEmpty else { throw ToolError.failed("No speech found in \(url.lastPathComponent).") }
            return try save(result, for: url, suffix: "transcript")
        }
        throw ToolError.failed("Transcribe needs macOS 26 or later.")
    }

    // MARK: Text to speech

    /// Reads a document aloud into an M4A audio file, with a voice for its language.
    public static func speak(_ url: URL) async throws -> URL {
        let body = try text(from: url).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw ToolError.failed("No text in \(url.lastPathComponent) to read.") }
        let lang = detectLanguage(body) ?? "en"
        let utterance = AVSpeechUtterance(string: String(body.prefix(100_000)))
        utterance.voice = AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(lang) && $0.quality != .default }
            ?? AVSpeechSynthesisVoice(language: lang) ?? AVSpeechSynthesisVoice(language: "en-US")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opti-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let caf = dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".caf")
        let synth = AVSpeechSynthesizer()
        var file: AVAudioFile?
        var failure: Error?
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            synth.write(utterance) { buffer in
                guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { finished = true; done.resume(); return }
                do {
                    if file == nil {
                        file = try AVAudioFile(forWriting: caf, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                } catch { failure = error }
            }
        }
        file = nil
        if let failure { throw failure }
        let m4a = try await MediaTools.convertAudio(caf)
        let out = OutputNaming.url(for: url, suffix: "spoken", ext: "m4a")
        try FileManager.default.moveItem(at: m4a, to: out)
        return out
    }
}

import UniformTypeIdentifiers
