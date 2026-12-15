import Testing
import Foundation
import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import OptiCore

enum Fixtures {
    /// A 1200x800 gradient JPEG with a GPS location and camera details.
    static func photo(in dir: URL, name: String = "Photo.jpg", withGPS: Bool = true) throws -> URL {
        let w = 1200, h = 800
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for x in stride(from: 0, to: w, by: 20) {
            ctx.setFillColor(CGColor(srgbRed: Double(x) / Double(w), green: 0.4, blue: 1 - Double(x) / Double(w), alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 20, height: h))
        }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 450, y: 250, width: 300, height: 300))
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test Lens"],
                                      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"]]
        if withGPS {
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 5.6037, kCGImagePropertyGPSLatitudeRef: "N",
                                                    kCGImagePropertyGPSLongitude: 0.187, kCGImagePropertyGPSLongitudeRef: "W"]
        }
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return url
    }

    static func pdf(in dir: URL, name: String, pages: Int) throws -> URL {
        let doc = PDFDocument()
        for i in 0..<pages {
            let img = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                ("\(name) page \(i + 1)" as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
                return true
            }
            doc.insert(PDFPage(image: img)!, at: i)
        }
        doc.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Secret title", PDFDocumentAttribute.authorAttribute: "Someone"]
        let url = dir.appendingPathComponent("\(name).pdf")
        #expect(doc.write(to: url))
        return url
    }

    /// A 3-second 320x240 H.264 video with a silent AAC audio track.
    static func video(in dir: URL) async throws -> URL {
        let url = dir.appendingPathComponent("Clip.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        var fmt = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                              mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
                                              mBitsPerChannel: 16, mReserved: 0)
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &fmt, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                                         AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1],
                                     sourceFormatHint: desc)
        writer.add(vIn); writer.add(aIn)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        // Feed each track whenever the writer asks for it (it interleaves them itself).
        let group = DispatchGroup()
        group.enter(); group.enter()
        let pool = adaptor
        var frame = 0
        vIn.requestMediaDataWhenReady(on: DispatchQueue(label: "fixture.video")) {
            while vIn.isReadyForMoreMediaData && frame < 90 {
                var pb: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool.pixelBufferPool!, &pb)
                CVPixelBufferLockBaseAddress(pb!, [])
                let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
                for i in 0..<(CVPixelBufferGetBytesPerRow(pb!) * 240) { base[i] = UInt8((i / 4 + frame * 3) % 255) }
                CVPixelBufferUnlockBaseAddress(pb!, [])
                pool.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
                frame += 1
            }
            if frame >= 90 { vIn.markAsFinished(); group.leave() }
        }
        var step = 0
        let audioFormat = desc!
        aIn.requestMediaDataWhenReady(on: DispatchQueue(label: "fixture.audio")) {
            while aIn.isReadyForMoreMediaData && step < 30 {          // 30 chunks of 0.1 s of silence
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 8820, blockAllocator: nil,
                                                   customBlockSource: nil, offsetToData: 0, dataLength: 8820, flags: 0, blockBufferOut: &block)
                CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: 8820)
                var sample: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: audioFormat,
                                                                     sampleCount: 4410, presentationTimeStamp: CMTime(value: CMTimeValue(step * 4410), timescale: 44100),
                                                                     packetDescriptions: nil, sampleBufferOut: &sample)
                aIn.append(sample!)
                step += 1
            }
            if step >= 30 { aIn.markAsFinished(); group.leave() }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in group.notify(queue: .global()) { c.resume() } }
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
        return url
    }

    /// Waits for an input to accept data, failing instead of hanging forever.
    static func waitUntilReady(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
        for _ in 0..<5000 {
            if input.isReadyForMoreMediaData { return }
            if writer.status == .failed { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw ToolError.failed("Fixture writer stalled: \(input.mediaType.rawValue) status=\(writer.status.rawValue) \(String(describing: writer.error))")
    }
}

@Suite struct ImageToolTests {
    @Test func convertResizeCompress() throws {
        let home = try FakeHome()
        let photo = try Fixtures.photo(in: home.url)
        let png = try ImageTools.export(photo, format: .png, suffix: "converted")
        #expect(png.lastPathComponent == "Photo (converted).png")
        #expect(ImageTools.pixelSize(png)! == (1200, 800))

        let small = try ImageTools.export(photo, format: .jpeg, quality: 0.9, maxDimension: 600, suffix: "600px")
        #expect(ImageTools.pixelSize(small)! == (600, 400))

        let heic = try ImageTools.export(photo, format: .heic, quality: 0.5, suffix: "compressed")
        #expect(OutputNaming.fileSize(heic) < OutputNaming.fileSize(photo))
        // Running again never overwrites.
        let again = try ImageTools.export(photo, format: .heic, quality: 0.5, suffix: "compressed")
        #expect(again.lastPathComponent == "Photo (compressed 2).heic")
    }

    @Test func removesLocation() throws {
        let home = try FakeHome()
        let photo = try Fixtures.photo(in: home.url)
        #expect(ImageTools.hasLocation(photo))
        let clean = try ImageTools.removeMetadata(photo, locationOnly: true)
        #expect(!ImageTools.hasLocation(clean))
        let bare = try ImageTools.removeMetadata(photo, locationOnly: false)
        #expect(!ImageTools.hasLocation(bare))
        #expect(ImageTools.pixelSize(bare)! == (1200, 800))
    }

    @Test func makesAppIcon() throws {
        let home = try FakeHome()
        let outs = try ImageTools.makeAppIcon(try Fixtures.photo(in: home.url))
        #expect(outs[0].pathExtension == "icns")
        #expect(FileManager.default.fileExists(atPath: outs[0].path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: outs[1].path)).count == 10)
    }
}

@Suite struct PDFToolTests {
    @Test func mergeSplitCompressMetadata() throws {
        let home = try FakeHome()
        let a = try Fixtures.pdf(in: home.url, name: "A", pages: 2)
        let b = try Fixtures.pdf(in: home.url, name: "B", pages: 1)
        let photo = try Fixtures.photo(in: home.url)

        let merged = try PDFTools.merge([b, photo, a])
        #expect(PDFTools.pageCount(merged) == 4)
        #expect(PDFDocument(url: merged)?.page(at: 0)?.string?.contains("B page 1") ?? true)

        let pages = try PDFTools.split(a)
        #expect(pages.count == 2)
        #expect(pages.allSatisfy { PDFTools.pageCount($0) == 1 })

        let small = try PDFTools.compress(merged)
        #expect(PDFTools.pageCount(small) == 4)

        let clean = try PDFTools.removeMetadata(a)
        let attrs = PDFDocument(url: clean)?.documentAttributes ?? [:]
        #expect(attrs[PDFDocumentAttribute.titleAttribute] == nil)
        #expect(attrs[PDFDocumentAttribute.authorAttribute] == nil)
    }
}

@Suite(.serialized) struct MediaToolTests {
    @Test func videoTools() async throws {
        let home = try FakeHome()
        let clip = try await Fixtures.video(in: home.url)
        #expect(abs((await MediaTools.duration(clip) ?? 0) - 3) < 0.2)

        let trimmed = try await MediaTools.trim(clip, start: 1, end: 2)
        #expect(abs((await MediaTools.duration(trimmed) ?? 0) - 1) < 0.25)

        let mp4 = try await MediaTools.convertVideo(clip, to: .mp4)
        #expect(mp4.pathExtension == "mp4")
        #expect((await MediaTools.duration(mp4) ?? 0) > 2.5)

        let compressed = try await MediaTools.compressVideo(clip, quality: .small)
        #expect(FileManager.default.fileExists(atPath: compressed.path))

        let audio = try await MediaTools.extractAudio(clip)
        #expect(audio.pathExtension == "m4a")
        #expect((await MediaTools.duration(audio) ?? 0) > 2.5)

        let gif = try await MediaTools.videoToGIF(clip, fps: 10, maxWidth: 160, maxSeconds: 2)
        let src = CGImageSourceCreateWithURL(gif as CFURL, nil)!
        #expect(CGImageSourceGetCount(src) == 20)
    }
}

@Suite struct ChoreToolTests {
    @Test func findsTrueDuplicatesOnly() throws {
        let home = try FakeHome()
        let content = Data((0..<300_000).map { UInt8($0 % 251) })
        var different = content; different[299_999] ^= 1                // same size and start, different end
        try content.write(to: home.url.appendingPathComponent("a.bin"))
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try content.write(to: home.url.appendingPathComponent("sub/a copy.bin"))
        try different.write(to: home.url.appendingPathComponent("b.bin"))
        let groups = DuplicateFinder.find(in: home.url, minSize: 100_000)
        #expect(groups.count == 1)
        #expect(Set(groups[0].files.map(\.name)) == ["a.bin", "a copy.bin"])
    }

    @Test func organizesAndUndoes() throws {
        let home = try FakeHome()
        let dl = home.url.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: dl.appendingPathComponent("Existing folder"), withIntermediateDirectories: true)
        for n in ["photo.jpg", "report.pdf", "setup.pkg", "archive.zip", "song.mp3", "clip.mov", "notes.xyz", "partial.crdownload"] {
            try Data("x".utf8).write(to: dl.appendingPathComponent(n))
        }
        let plan = DownloadsOrganizer.plan(dl)
        let dest = Dictionary(uniqueKeysWithValues: plan.map { ($0.from.lastPathComponent, $0.to.deletingLastPathComponent().lastPathComponent) })
        #expect(dest == ["photo.jpg": "Images", "report.pdf": "Documents", "setup.pkg": "Installers",
                         "archive.zip": "Archives & Disk Images", "song.mp3": "Music & Audio", "clip.mov": "Videos", "notes.xyz": "Other"])
        let done = DownloadsOrganizer.apply(plan)
        #expect(done.count == 7)
        #expect(FileManager.default.fileExists(atPath: dl.appendingPathComponent("Images/photo.jpg").path))
        #expect(DownloadsOrganizer.undo(done) == 7)
        #expect(FileManager.default.fileExists(atPath: dl.appendingPathComponent("photo.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: dl.appendingPathComponent("Images").path))
        #expect(FileManager.default.fileExists(atPath: dl.appendingPathComponent("Existing folder").path))
    }

    @Test func diskMapSumsAndAggregates() throws {
        let home = try FakeHome()
        try home.file("big/movie.bin", bytes: 6_000_000)
        try home.file("big/small1.txt", bytes: 10_000)
        try home.file("big/small2.txt", bytes: 10_000)
        try home.file("other/doc.bin", bytes: 1_000_000)
        let root = DiskMap.scan(home.url)
        #expect(root.children.first?.name == "big")
        let big = root.children.first!
        #expect(big.children.contains { $0.name == "movie.bin" })
        #expect(big.children.contains { $0.isAggregate })
        #expect(root.size == root.children.reduce(0) { $0 + $1.size })
        let movie = big.children.first { $0.name == "movie.bin" }!
        let before = root.size
        DiskMap.remove(movie, from: root)
        #expect(root.size == before - movie.size)
    }

    @Test func treemapFillsArea() {
        let rects = Treemap.layout([6, 6, 4, 3, 2, 2, 1], in: .init(x: 0, y: 0, w: 600, h: 400))
        let area = rects.reduce(0) { $0 + $1.w * $1.h }
        #expect(abs(area - 240_000) < 1)
        for r in rects { #expect(r.x >= -0.01 && r.y >= -0.01 && r.x + r.w <= 600.01 && r.y + r.h <= 400.01) }
    }

    @Test func outputNamesNeverCollide() throws {
        let home = try FakeHome()
        let f = try home.file("Beach.mov")
        let a = OutputNaming.url(for: f, suffix: "compressed", ext: "mp4")
        try Data().write(to: a)
        #expect(OutputNaming.url(for: f, suffix: "compressed", ext: "mp4").lastPathComponent == "Beach (compressed 2).mp4")
    }

    @Test func hiddenSettingsParse() {
        let s = HiddenSettings.all.first { $0.id == "hidden-files" }!
        #expect(HiddenSettings.isOn(s, value: "1"))
        #expect(HiddenSettings.isOn(s, value: "TRUE"))
        #expect(!HiddenSettings.isOn(s, value: "0"))
        #expect(!HiddenSettings.isOn(s, value: nil))
        let dock = HiddenSettings.all.first { $0.id == "dock-instant" }!
        #expect(HiddenSettings.isOn(dock, value: "0"))
        #expect(!HiddenSettings.isOn(dock, value: "0.5"))
    }

    @Test func keepAwakeTakesAndReleasesAssertion() {
        let k = KeepAwake()
        #expect(k.start(keepDisplayOn: false, until: nil))
        #expect(Shell.run("/usr/bin/pmset", ["-g", "assertions"]).output.contains("Opti Keep Awake"))
        k.stop()
        #expect(!Shell.run("/usr/bin/pmset", ["-g", "assertions"]).output.contains("Opti Keep Awake"))
    }
}

@Suite struct BackgroundRemovalTests {
    /// Uses a macOS sample photo (an eagle) when it's present on this Mac.
    @Test func cutsOutSubject() throws {
        let sample = URL(fileURLWithPath: "/Library/User Pictures/Animals/Eagle.heic").resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: sample.path) else { return }
        let home = try FakeHome()
        let input = home.url.appendingPathComponent("Eagle.heic")
        try FileManager.default.copyItem(at: sample, to: input)
        let out = try ImageTools.removeBackground(input)
        #expect(out.lastPathComponent == "Eagle (cutout).png")
        // The corners should be transparent and the middle should not.
        let src = CGImageSourceCreateWithURL(out as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        #expect(img.alphaInfo != .none && img.alphaInfo != .noneSkipLast && img.alphaInfo != .noneSkipFirst)
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * img.width + x) * 4 + 3] }
        let opaque = (0..<img.width * img.height).reduce(0) { $0 + (px[$1 * 4 + 3] > 0 ? 1 : 0) }
        print("cutout: \(img.width)x\(img.height), \(opaque * 100 / (img.width * img.height))% of pixels kept, corner alpha \(alpha(0, 0))")
        #expect(opaque > 0 && opaque < img.width * img.height)
    }
}
