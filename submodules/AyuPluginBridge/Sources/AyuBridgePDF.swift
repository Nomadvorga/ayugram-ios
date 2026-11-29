import CoreGraphics
import CoreText
import Foundation

extension AyuBridgeImageFont {
    /// The system font the image renderer draws the text of an `android.graphics.Paint` with.
    static func paint(_ state: [String: AyuBridgeValue]) throws -> AyuBridgeImageFont {
        let size = state["text_size"]?.number ?? 12
        guard size >= 1, size <= 2_048 else { throw AyuBridgeFailure.unsupported("Paint text of a size outside 1...2048") }
        var kind: CTFontUIFontType = .system
        if let typeface = state["typeface"]?.object {
            if typeface["family"]?.string == "monospace" { kind = .userFixedPitch }
            else if (typeface["weight"]?.integer ?? 400) >= 600 { kind = .emphasizedSystem }
        }
        return .system(size: size, kind: kind)
    }

    var typographicLine: (String) -> CTLine {
        { text in CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: self.font] as CFDictionary)!) }
    }

    /// `Paint.measureText`: the advance of one line.
    func advance(_ text: String) -> Double { Double(CTLineGetTypographicBounds(self.typographicLine(text), nil, nil, nil)) }

    /// `Paint.breakText` measuring forwards: how many UTF-16 units fit in `maxWidth`, whole characters only.
    func breakText(_ text: String, maxWidth: Double) -> Int {
        let string = text as NSString
        guard string.length > 0 else { return 0 }
        let line = self.typographicLine(text)
        var index = 0
        while index < string.length {
            let end = NSMaxRange(string.rangeOfComposedCharacterSequence(at: index))
            guard Double(CTLineGetOffsetForStringIndex(line, end, nil)) <= maxWidth else { break }
            index = end
        }
        return index
    }
}

/// One `android.graphics.pdf.PdfDocument` being written: a CoreGraphics PDF context that takes
/// the commands of `image.draw` as vector drawing. Text stays text (selectable, fonts embedded).
final class AyuBridgePDFDocument {
    private let data = NSMutableData()
    private let context: CGContext
    private(set) var pages = 0
    private var pageOpen = false
    private var closed = false

    init() throws {
        guard let consumer = CGDataConsumer(data: self.data as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw AyuBridgeFailure("io_error", "Cannot create a PDF")
        }
        self.context = context
    }

    var bytes: Int { self.data.length }

    /// Ends the open page, if any, and begins one of `width` by `height` points (1/72 inch) with y growing downwards.
    func beginPage(width: Int, height: Int) {
        self.endPage()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
        self.context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
        self.context.translateBy(x: 0, y: CGFloat(height))
        self.context.scaleBy(x: 1, y: -1)
        self.pageOpen = true
        self.pages += 1
    }

    func endPage() {
        guard self.pageOpen else { return }
        self.context.endPDFPage()
        self.pageOpen = false
    }

    var hasOpenPage: Bool { self.pageOpen }

    func finish() -> Data {
        self.endPage()
        if !self.closed { self.context.closePDF(); self.closed = true }
        return self.data as Data
    }

    func draw(_ command: AyuBridgeImageRenderer.Command) {
        let context = self.context
        context.saveGState()
        defer { context.restoreGState() }
        for clip in command.clips {
            context.concatenate(clip.matrix)
            context.clip(to: clip.rect)
            context.concatenate(clip.matrix.inverted())
        }
        context.concatenate(command.matrix)
        if let bitmap = command.bitmap {
            context.setAlpha(bitmap.alpha)
            context.interpolationQuality = bitmap.filter ? .medium : .none
            context.translateBy(x: bitmap.destination.minX, y: bitmap.destination.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(bitmap.image, in: CGRect(x: 0, y: 0, width: bitmap.destination.width, height: bitmap.destination.height))
            return
        }
        func color(_ ink: AyuBridgeImageRenderer.Ink) -> CGColor {
            let bands = ink.bands.map { CGFloat($0) / 255 }
            return CGColor(srgbRed: bands[0], green: bands[1], blue: bands[2], alpha: CGFloat(ink.alpha) / 255)
        }
        if let text = command.text, let ink = command.fill, command.stroke == nil {
            context.setFillColor(color(ink))
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = text.origin
            CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text.text as CFString, [
                kCTFontAttributeName: text.font, kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
            ] as CFDictionary)!), context)
            return
        }
        guard !command.path.isEmpty else { return }
        if let stroke = command.stroke {
            context.setStrokeColor(color(stroke))
            context.setLineWidth(command.lineWidth)
            context.setLineCap(command.cap)
            context.setLineJoin(command.join)
            context.setMiterLimit(4)
        }
        if let fill = command.fill { context.setFillColor(color(fill)) }
        if command.strokeFills, let stroke = command.stroke {
            context.setFillColor(color(stroke))
            context.addPath(command.path)
            context.drawPath(using: .fillStroke)
            if let fill = command.fill {
                context.setFillColor(color(fill))
                context.addPath(command.path)
                context.fillPath(using: command.evenOdd ? .evenOdd : .winding)
            }
            return
        }
        if command.fill != nil {
            context.addPath(command.path)
            context.fillPath(using: command.evenOdd ? .evenOdd : .winding)
        }
        if command.stroke != nil {
            context.addPath(command.path)
            context.strokePath()
        }
    }
}
