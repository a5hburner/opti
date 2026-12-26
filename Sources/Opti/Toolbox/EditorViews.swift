import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Fill PDF forms

/// Opens a PDF with its form fields editable. Saves a filled copy (optionally flattened) next to the original.
@MainActor @Observable
final class FormFillModel {
    var url: URL?
    var document: PDFDocument?
    var fieldCount = 0
    var saved: URL?
    var error: String?
    var flatten = true

    func open() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.pdf]
        guard p.runModal() == .OK, let u = p.url else { return }
        load(u)
    }

    func load(_ u: URL) {
        guard let d = PDFDocument(url: u) else { error = "Couldn't open \(u.lastPathComponent)."; return }
        url = u; document = d; saved = nil; error = nil
        fieldCount = (0..<d.pageCount).reduce(0) { n, i in
            n + (d.page(at: i)?.annotations.filter { $0.type == "Widget" }.count ?? 0)
        }
    }

    func save() {
        guard let d = document, let u = url else { return }
        let filled = OutputNaming.url(for: u, suffix: "filled")
        guard d.write(to: filled) else { error = "Couldn't save the filled copy."; return }
        if flatten, let flat = try? PDFExtraTools.flatten(filled) {
            try? FileManager.default.removeItem(at: filled)
            let final = OutputNaming.url(for: u, suffix: "filled")
            try? FileManager.default.moveItem(at: flat, to: final)
            saved = final
        } else {
            saved = filled
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.document = document
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}

struct FormFillView: View {
    @Bindable var model: FormFillModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(model.document == nil ? "Open a PDF Form…" : "Open Another…") { model.open() }
                if let u = model.url {
                    Text(u.lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Text(model.fieldCount == 0 ? "No fillable fields: type on it with Annotate instead, or use Sign PDF."
                                               : "\(model.fieldCount) field\(model.fieldCount == 1 ? "" : "s") to fill").foregroundStyle(.secondary)
                }
                Spacer()
                if model.document != nil {
                    Toggle("Flatten so answers can't be changed", isOn: $model.flatten)
                    Button("Save Filled Copy") { model.save() }.buttonStyle(.borderedProminent)
                }
            }
            if let s = model.saved {
                HStack {
                    Label("Saved \(s.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Show in Finder") { Finder.reveal(s) }
                    Button("Open") { NSWorkspace.shared.open(s) }
                }
            }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let d = model.document {
                PDFKitView(document: d)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            } else {
                Text("Click a field to type in it. Checkboxes and menus work too. Flattening bakes your answers in, so they show the same in every app.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
    }
}

// MARK: - Annotate

struct Mark: Identifiable {
    enum Kind: String, CaseIterable, Identifiable { case arrow = "Arrow", box = "Box", highlight = "Highlight", pen = "Pen", text = "Text"; var id: String { rawValue } }
    let id = UUID()
    var kind: Kind
    var points: [CGPoint]           // in image pixel coordinates, origin top-left
    var color: NSColor
    var text: String = ""
}

@MainActor @Observable
final class AnnotateModel {
    var url: URL?
    var image: NSImage?
    var pixelSize = CGSize(width: 1, height: 1)
    var marks: [Mark] = []
    var tool: Mark.Kind = .arrow
    var color: Color = .red
    var pendingText = "Note"
    var saved: URL?

    func open() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
        guard p.runModal() == .OK, let u = p.url, let img = NSImage(contentsOf: u),
              let rep = img.representations.first else { return }
        url = u; image = img; marks = []; saved = nil
        pixelSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    func undo() { if !marks.isEmpty { marks.removeLast() } }

    /// Draws the picture and every mark into a new PNG next to the original.
    func save() {
        guard let u = url, let img = image else { return }
        let w = Int(pixelSize.width), h = Int(pixelSize.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        guard let base = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.current = base
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        // Marks use top-left coordinates, like the on-screen canvas: flip, and tell AppKit so text isn't drawn upside down.
        let cg = base.cgContext
        cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        for m in marks { AnnotateModel.draw(m, scale: max(CGFloat(w), CGFloat(h)) / 1000) }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage else { return }
        let out = OutputNaming.url(for: u, suffix: "annotated", ext: "png")
        try? ImageTools.writePNG(cg, to: out)
        saved = out
    }

    /// Shared by the on-screen canvas and the saved file (coordinates top-left, already flipped).
    static func draw(_ m: Mark, scale: CGFloat) {
        let lw = max(2, 4 * scale)
        m.color.setStroke(); m.color.setFill()
        guard let first = m.points.first else { return }
        let last = m.points.last ?? first
        switch m.kind {
        case .pen:
            let p = NSBezierPath(); p.lineWidth = lw; p.lineCapStyle = .round; p.lineJoinStyle = .round
            p.move(to: first); m.points.dropFirst().forEach { p.line(to: $0) }; p.stroke()
        case .box:
            let p = NSBezierPath(rect: rect(first, last)); p.lineWidth = lw; p.stroke()
        case .highlight:
            m.color.withAlphaComponent(0.35).setFill(); NSBezierPath(rect: rect(first, last)).fill()
        case .arrow:
            let p = NSBezierPath(); p.lineWidth = lw; p.lineCapStyle = .round
            p.move(to: first); p.line(to: last); p.stroke()
            let angle = atan2(last.y - first.y, last.x - first.x), head = lw * 5
            let head1 = CGPoint(x: last.x - head * cos(angle - .pi / 7), y: last.y - head * sin(angle - .pi / 7))
            let head2 = CGPoint(x: last.x - head * cos(angle + .pi / 7), y: last.y - head * sin(angle + .pi / 7))
            let h = NSBezierPath(); h.move(to: last); h.line(to: head1); h.line(to: head2); h.close(); h.fill()
        case .text:
            let size = max(14, 28 * scale)
            NSAttributedString(string: m.text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: m.color])
                .draw(at: NSPoint(x: first.x, y: first.y - size))
        }
    }

    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

/// An AppKit canvas so dragging and drawing match the saved picture exactly.
final class AnnotateCanvas: NSView {
    var model: AnnotateModel?
    private var current: Mark?
    override var isFlipped: Bool { true }

    private var scale: CGFloat {
        guard let m = model else { return 1 }
        return min(bounds.width / m.pixelSize.width, bounds.height / m.pixelSize.height)
    }
    private var offset: CGPoint {
        guard let m = model else { return .zero }
        return CGPoint(x: (bounds.width - m.pixelSize.width * scale) / 2, y: (bounds.height - m.pixelSize.height * scale) / 2)
    }
    private func toImage(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale) }

    override func draw(_ dirtyRect: NSRect) {
        guard let m = model, let img = m.image else { return }
        let r = NSRect(x: offset.x, y: offset.y, width: m.pixelSize.width * scale, height: m.pixelSize.height * scale)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform(); t.translateX(by: offset.x, yBy: offset.y); t.scale(by: scale); t.concat()
        for mark in m.marks + (current.map { [$0] } ?? []) { AnnotateModel.draw(mark, scale: max(m.pixelSize.width, m.pixelSize.height) / 1000) }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with e: NSEvent) {
        guard let m = model, m.image != nil else { return }
        let p = toImage(convert(e.locationInWindow, from: nil))
        current = Mark(kind: m.tool, points: [p], color: NSColor(m.color), text: m.pendingText)
        if m.tool == .text { m.marks.append(current!); current = nil }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard current != nil else { return }
        let p = toImage(convert(e.locationInWindow, from: nil))
        if current!.kind == .pen { current!.points.append(p) } else { current!.points = [current!.points[0], p] }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if let c = current, c.points.count > 1 { model?.marks.append(c) }
        current = nil
        needsDisplay = true
    }
}

struct AnnotateCanvasView: NSViewRepresentable {
    let model: AnnotateModel
    let version: Int
    func makeNSView(context: Context) -> AnnotateCanvas { let v = AnnotateCanvas(); v.model = model; return v }
    func updateNSView(_ v: AnnotateCanvas, context: Context) { v.model = model; v.needsDisplay = true }
}

struct AnnotateView: View {
    @Bindable var model: AnnotateModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(model.image == nil ? "Open a Picture…" : "Open Another…") { model.open() }
                if model.image != nil {
                    Picker("", selection: $model.tool) { ForEach(Mark.Kind.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 330)
                    ColorPicker("", selection: $model.color).labelsHidden()
                    if model.tool == .text { TextField("Text", text: $model.pendingText).frame(width: 120).textFieldStyle(.roundedBorder) }
                    Spacer()
                    Button("Undo") { model.undo() }.disabled(model.marks.isEmpty)
                    Button("Save Copy") { model.save() }.buttonStyle(.borderedProminent)
                }
            }
            if let s = model.saved {
                HStack {
                    Label("Saved \(s.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Show in Finder") { Finder.reveal(s) }
                }
            }
            if model.image != nil {
                AnnotateCanvasView(model: model, version: model.marks.count)
                    .background(Color.black.opacity(0.05)).clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Draw arrows, boxes, highlights and notes on a picture or screenshot, then save a copy.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
    }
}
