import SwiftUI
import AppKit
import Photos
#if canImport(ImagePlayground)
import ImagePlayground
#endif

// MARK: - Capture Text

struct CaptureTextView: View {
    private let text = State<String?>(initialValue: nil)
    private let error = State<String?>(initialValue: nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Click Capture, then drag over any part of the screen. The words in it are read with Live Text and copied, ready to paste.")
                .foregroundStyle(.secondary)
            Button("Capture Text", systemImage: "text.viewfinder") { capture() }.buttonStyle(.borderedProminent).controlSize(.large)
            if let e = error.wrappedValue { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let t = text.wrappedValue {
                Label("Copied \(t.split { $0.isWhitespace }.count) words.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                ScrollView { Text(t).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                    .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
            }
            Text("The first time, macOS asks to let Opti record the screen. That's only used for this capture; nothing is saved or sent.")
                .font(.caption).foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(20)
    }

    func capture() {
        error.wrappedValue = nil
        NSApp.hide(nil)
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            let result = await Task.detached { Result { try ScreenTools.captureText() } }.value
            NSApp.unhide(nil)
            switch result {
            case .success(let t?) where !t.isEmpty:
                text.wrappedValue = t
                ClipboardMonitor.shared.ignoreNext = false
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
            case .success(nil): break
            case .success: error.wrappedValue = "No text found in that area."
            case .failure(let e): error.wrappedValue = e.localizedDescription
            }
        }
    }
}

// MARK: - Color picker

struct ColorPickerToolView: View {
    private let picked = State<[NSColor]>(initialValue: [])

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Click Pick a Color, then click anywhere on screen. Its code is copied.").foregroundStyle(.secondary)
            Button("Pick a Color", systemImage: "eyedropper") {
                NSColorSampler().show { c in
                    guard let c = c?.usingColorSpace(.sRGB) else { return }
                    picked.wrappedValue.insert(c, at: 0)
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.hex(c), forType: .string)
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            ForEach(Array(picked.wrappedValue.prefix(10).enumerated()), id: \.offset) { _, c in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: c)).frame(width: 44, height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                    ForEach([Self.hex(c), Self.rgb(c), Self.hsl(c)], id: \.self) { v in
                        Button(v) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(v, forType: .string) }
                            .buttonStyle(.bordered).font(.callout.monospaced()).help("Copy")
                    }
                }
            }
            Spacer()
        }
        .padding(20)
    }

    static func hex(_ c: NSColor) -> String {
        String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
    static func rgb(_ c: NSColor) -> String {
        "rgb(\(Int(round(c.redComponent * 255))), \(Int(round(c.greenComponent * 255))), \(Int(round(c.blueComponent * 255))))"
    }
    static func hsl(_ c: NSColor) -> String {
        "hsl(\(Int(round(c.hueComponent * 360))), \(Int(round(c.saturationComponent * 100)))%, \(Int(round(c.brightnessComponent * 100)))%)"
    }
}

// MARK: - Screen recording

@MainActor @Observable
final class RecorderModel {
    var seconds = 30
    var withMic = false
    var recording = false
    var output: URL?
    var error: String?
    private var process: Process?

    func start() {
        let desktop = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let out = OutputNaming.url(named: "Opti Recording \(f.string(from: Date()))", ext: "mov", in: desktop)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-v", "-V", String(seconds), "-x"] + (withMic ? ["-g"] : []) + [out.path]
        p.terminationHandler = { _ in
            Task { @MainActor in
                self.recording = false
                if FileManager.default.fileExists(atPath: out.path) { self.output = out }
                else { self.error = "Nothing was recorded. Allow Opti under System Settings → Privacy & Security → Screen & System Audio Recording, then try again." }
            }
        }
        do {
            try p.run()
            process = p; recording = true; output = nil; error = nil
        } catch { self.error = error.localizedDescription }
    }

    /// screencapture finishes and saves the video when it's interrupted, like pressing Control-C.
    func stop() { process?.interrupt() }
}

struct RecordScreenView: View {
    @Bindable var model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Records the whole screen to a video on your Desktop.").foregroundStyle(.secondary)
            Form {
                Picker("Record for", selection: $model.seconds) {
                    Text("10 seconds").tag(10); Text("30 seconds").tag(30); Text("1 minute").tag(60)
                    Text("5 minutes").tag(300); Text("15 minutes").tag(900)
                }
                Toggle("Include sound from the microphone", isOn: $model.withMic)
            }
            .formStyle(.grouped).frame(maxWidth: 460).disabled(model.recording)
            HStack {
                if model.recording {
                    ProgressView().controlSize(.small)
                    Text("Recording…").foregroundStyle(.red)
                    Button("Stop and Save") { model.stop() }.buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button("Start Recording", systemImage: "record.circle") { model.start() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            if let out = model.output {
                HStack {
                    Label("Saved \(out.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Show in Finder") { Finder.reveal(out) }
                    Button("Play") { NSWorkspace.shared.open(out) }
                }
            }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Text("The first time, macOS asks to let Opti record the screen (and the microphone, if you turned it on).")
                .font(.caption).foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(20)
    }
}

// MARK: - Dead pixel test

@MainActor
final class PixelTest {
    static let shared = PixelTest()
    private var window: NSWindow?
    private let colors: [NSColor] = [.white, .black, .red, .green, .blue, NSColor(white: 0.5, alpha: 1)]
    private var index = 0

    func start() {
        guard let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        w.level = .screenSaver
        w.backgroundColor = colors[0]
        w.isReleasedWhenClosed = false
        let view = ClickView { [weak self] esc in esc ? self?.stop() : self?.next() }
        w.contentView = view
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.hide()
        window = w; index = 0
    }

    func next() {
        index += 1
        if index >= colors.count { stop(); return }
        window?.backgroundColor = colors[index]
    }

    func stop() {
        window?.orderOut(nil); window = nil
        NSCursor.unhide()
    }

    final class ClickView: NSView {
        let handler: (Bool) -> Void
        init(_ handler: @escaping (Bool) -> Void) { self.handler = handler; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { handler(false) }
        override func keyDown(with event: NSEvent) { handler(event.keyCode == 53) }   // Esc stops
    }
}

struct PixelTestView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fills the screen with white, black, red, green, blue and gray in turn. A pixel that stays one color, or stays dark, is stuck or dead.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Click or press any key for the next color; Esc ends the test.").font(.callout)
            Button("Start Test", systemImage: "display") { PixelTest.shared.start() }.buttonStyle(.borderedProminent).controlSize(.large)
            Spacer()
        }
        .padding(20)
    }
}

// MARK: - Photos search

@MainActor @Observable
final class PhotosSearchModel {
    var query = ""
    var understood = ""
    var assets: [PHAsset] = []
    var thumbs: [String: NSImage] = [:]
    var selected: Set<String> = []
    var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    var message: String?
    var exporting = false

    func ask() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in Task { @MainActor in self.status = s; if s == .authorized || s == .limited { self.search() } } }
    }

    func search() {
        guard status == .authorized || status == .limited else { ask(); return }
        let t = query.lowercased()
        let parsed = HomeSearch.parse(query)
        var preds: [NSPredicate] = []
        var parts: [String] = []
        if let a = parsed.after { preds.append(NSPredicate(format: "creationDate >= %@", a as NSDate)) }
        if let b = parsed.before { preds.append(NSPredicate(format: "creationDate < %@", b as NSDate)) }
        if t.contains("video") { preds.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)); parts.append("Videos") }
        else if t.contains("photo") || t.contains("picture") { preds.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)); parts.append("Photos") }
        if t.contains("favorite") || t.contains("favourite") { preds.append(NSPredicate(format: "favorite == YES")); parts.append("favorites") }
        if t.contains("screenshot") { preds.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)); parts.append("screenshots") }
        if t.contains("live") { preds.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoLive.rawValue)); parts.append("Live Photos") }
        let opts = PHFetchOptions()
        opts.predicate = preds.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: preds)
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 300
        let result = PHAsset.fetchAssets(with: opts)
        var list: [PHAsset] = []
        result.enumerateObjects { a, _, _ in list.append(a) }
        assets = list
        selected = []
        understood = ([parts.isEmpty ? "Everything" : parts.joined(separator: " · ")] + [parsed.understoodAs.components(separatedBy: " · ").dropFirst().joined(separator: " · ")].filter { !$0.isEmpty })
            .joined(separator: " · ") + " — \(list.count) found"
        loadThumbs()
    }

    func loadThumbs() {
        let m = PHImageManager.default()
        let o = PHImageRequestOptions(); o.deliveryMode = .opportunistic; o.isNetworkAccessAllowed = false
        for a in assets.prefix(120) where thumbs[a.localIdentifier] == nil {
            m.requestImage(for: a, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill, options: o) { img, _ in
                Task { @MainActor in if let img { self.thumbs[a.localIdentifier] = img } }
            }
        }
    }

    /// Exports the chosen photos and videos (originals) into a folder on the Desktop.
    func export() {
        let chosen = assets.filter { selected.contains($0.localIdentifier) }
        guard !chosen.isEmpty else { return }
        exporting = true
        let folder = OutputNaming.unique(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop/Opti Photos Export"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task {
            var done = 0
            for a in chosen {
                guard let res = PHAssetResource.assetResources(for: a).first(where: { $0.type == .photo || $0.type == .video }) else { continue }
                let dest = OutputNaming.unique(folder.appendingPathComponent(res.originalFilename))
                let o = PHAssetResourceRequestOptions(); o.isNetworkAccessAllowed = true
                let ok: Bool = await withCheckedContinuation { c in
                    PHAssetResourceManager.default().writeData(for: res, toFile: dest, options: o) { err in c.resume(returning: err == nil) }
                }
                if ok { done += 1 }
            }
            exporting = false
            message = "Exported \(done) of \(chosen.count) to \(folder.lastPathComponent) on your Desktop."
            Finder.reveal(folder)
        }
    }
}

struct PhotosSearchView: View {
    @Bindable var model: PhotosSearchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Try “favorites from March”, “videos from last month”, “screenshots this week”", text: $model.query)
                    .textFieldStyle(.roundedBorder).onSubmit { model.search() }
                Button("Search") { model.search() }.buttonStyle(.borderedProminent)
            }
            switch model.status {
            case .notDetermined:
                Button("Allow Opti to Read Your Photos Library") { model.ask() }
            case .denied, .restricted:
                Text("Opti isn't allowed to read your Photos library. Allow it in System Settings → Privacy & Security → Photos.").foregroundStyle(.orange)
            default:
                if !model.understood.isEmpty { Text(model.understood).font(.callout).foregroundStyle(.secondary) }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                        ForEach(model.assets.prefix(120), id: \.localIdentifier) { a in
                            let on = model.selected.contains(a.localIdentifier)
                            ZStack(alignment: .topTrailing) {
                                Group {
                                    if let img = model.thumbs[a.localIdentifier] { Image(nsImage: img).resizable().scaledToFill() }
                                    else { Rectangle().fill(.quaternary) }
                                }
                                .frame(width: 110, height: 110).clipped().cornerRadius(6)
                                if a.mediaType == .video { Image(systemName: "video.fill").foregroundStyle(.white).padding(4).shadow(radius: 2) }
                                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .blue).font(.title3).padding(4) }
                            }
                            .onTapGesture { if on { model.selected.remove(a.localIdentifier) } else { model.selected.insert(a.localIdentifier) } }
                        }
                    }
                }
                HStack {
                    Text(model.selected.isEmpty ? "Click photos to choose them." : "\(model.selected.count) chosen").foregroundStyle(.secondary)
                    Spacer()
                    if model.exporting { ProgressView().controlSize(.small) }
                    Button("Export to Desktop") { model.export() }.disabled(model.selected.isEmpty || model.exporting)
                }
                if let m = model.message { Text(m).font(.callout) }
            }
        }
        .padding(20)
        .onAppear { if (model.status == .authorized || model.status == .limited) && model.assets.isEmpty { model.search() } }
    }
}

// MARK: - Make an Image (Image Playground)

enum ImageMaker {
    static func make(_ prompt: String, style: String) async throws -> URL {
        guard !prompt.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError.failed("Describe the picture you'd like.") }
        #if canImport(ImagePlayground)
        if #available(macOS 15.4, *) {
            let creator: ImageCreator
            do { creator = try await ImageCreator() } catch {
                throw ToolError.failed("Image Playground isn't available on this Mac. It needs Apple Intelligence turned on.")
            }
            let wanted: ImagePlaygroundStyle = style == "Sketch" ? .sketch : style == "Illustration" ? .illustration : .animation
            let chosen = creator.availableStyles.contains(wanted) ? wanted : (creator.availableStyles.first ?? .animation)
            do {
                for try await created in creator.images(for: [.text(prompt)], style: chosen, limit: 1) {
                    let desktop = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
                    let name = "Opti image – " + String(prompt.prefix(40)).replacingOccurrences(of: "/", with: "-")
                    let out = OutputNaming.url(named: name, ext: "png", in: desktop)
                    try ImageTools.writePNG(created.cgImage, to: out)
                    return out
                }
            } catch let e as ToolError {
                throw e
            } catch {
                let text = String(describing: error)
                if text.contains("notSupported") || text.contains("unavailable") {
                    throw ToolError.failed("Image Playground isn't available on this Mac right now. It needs Apple Intelligence turned on and its image models downloaded (System Settings → Apple Intelligence & Siri).")
                }
                if text.contains("conceptsRequirePersonIdentity") || text.contains("unsupportedLanguage") || text.contains("creationFailed") {
                    throw ToolError.failed("Image Playground couldn't make that picture. Try describing it differently, in English.")
                }
                throw ToolError.failed("Image Playground stopped: \(error.localizedDescription)")
            }
            throw ToolError.failed("No image came back. Try describing it differently.")
        }
        #endif
        throw ToolError.failed("Making images needs macOS 15.4 or later with Apple Intelligence.")
    }
}
