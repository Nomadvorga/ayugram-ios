/// Android PorterDuff.Mode. Pixels are premultiplied sRGB in 0...1 throughout a draw.
/// Convert to straight bytes only after both the color filter and the transfer mode.
enum AyuBridgePorterDuff: String, CaseIterable, Sendable {
    case clear = "CLEAR"
    case sourceOver = "SRC_OVER"
    case sourceIn = "SRC_IN"
    case destinationOut = "DST_OUT"
    case sourceAtop = "SRC_ATOP"
    case darken = "DARKEN"
    case multiply = "MULTIPLY"

    /// Declaration order in PorterDuff.java, including the gaps in the supported subset.
    var ordinal: Int {
        switch self {
        case .clear: return 0
        case .sourceOver: return 3
        case .sourceIn: return 5
        case .destinationOut: return 8
        case .sourceAtop: return 9
        case .darken: return 12
        case .multiply: return 14
        }
    }

    typealias Pixel = SIMD4<Double>

    /// ImageView already has premultiplied RGBA. Build the four byte tables once per tint.
    static func modulate(_ rgba: UnsafeMutableBufferPointer<UInt8>, color: UInt32) {
        let alpha = Int(color >> 24)
        let factors = [Int(color >> 16 & 255), Int(color >> 8 & 255), Int(color & 255), 255]
        let tables = factors.map { factor in
            (0...255).map { UInt8(($0 * factor * alpha + 32_512) / 65_025) }
        }
        for offset in stride(from: 0, to: rgba.count, by: 4) {
            for band in 0..<4 { rgba[offset + band] = tables[band][Int(rgba[offset + band])] }
        }
    }

    static func pixel(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) -> Pixel {
        Pixel(Double(red), Double(green), Double(blue), 255) * (Double(alpha) / (255 * 255))
    }

    static func pixel(argb: Int64) -> Pixel {
        let bits = UInt32(truncatingIfNeeded: argb)
        return self.pixel(red: UInt8(bits >> 16 & 255), green: UInt8(bits >> 8 & 255), blue: UInt8(bits & 255), alpha: UInt8(bits >> 24))
    }

    /// An opaque target discards output alpha and keeps the premultiplied channels, as RGB_565 does.
    static func bytes(_ pixel: Pixel, hasAlpha: Bool) -> SIMD4<UInt8> {
        let alpha = UInt8(clamping: Int((pixel.w * 255).rounded()))
        if alpha == 0 { return .zero }
        let scale = hasAlpha ? 255 / pixel.w : 255
        return SIMD4(UInt8(clamping: Int((pixel.x * scale).rounded())),
                     UInt8(clamping: Int((pixel.y * scale).rounded())),
                     UInt8(clamping: Int((pixel.z * scale).rounded())), alpha)
    }

    func blend(_ source: Pixel, _ destination: Pixel) -> Pixel {
        switch self {
        case .clear: return .zero
        case .sourceOver: return source + destination * (1 - source.w)
        case .sourceIn: return source * destination.w
        case .destinationOut: return destination * (1 - source.w)
        case .sourceAtop: return source * destination.w + destination * (1 - source.w)
        case .darken:
            let over = source + destination * (1 - source.w)
            let under = destination + source * (1 - destination.w)
            return Pixel(min(over.x, under.x), min(over.y, under.y), min(over.z, under.z), over.w)
        case .multiply:
            // PorterDuff.MULTIPLY is Skia's modulate, including the alpha channel.
            return source * destination
        }
    }

    struct Filter: Equatable, Sendable {
        let color: Int64
        let mode: AyuBridgePorterDuff

        /// A template supplies the destination alpha. With opaque ink SRC_ATOP also only needs that alpha.
        var usesTemplate: Bool { self.mode == .sourceIn || (self.mode == .sourceAtop && (self.color >> 24 & 255) == 255) }
    }

    struct Effects {
        let filter: (color: Pixel, mode: AyuBridgePorterDuff)?
        let transfer: AyuBridgePorterDuff

        init(filter: Filter?, transfer: AyuBridgePorterDuff?) {
            self.filter = filter.map { (AyuBridgePorterDuff.pixel(argb: $0.color), $0.mode) }
            self.transfer = transfer ?? .sourceOver
        }

        func filtered(_ source: Pixel) -> Pixel {
            guard let filter = self.filter else { return source }
            return filter.mode.blend(filter.color, source)
        }

        /// Coverage interpolates the completed operation. Even a transparent source can clear its footprint.
        func composite(_ filtered: Pixel, onto destination: Pixel, coverage: UInt8) -> Pixel {
            let result = self.transfer.blend(filtered, destination)
            if coverage == 255 { return result }
            return destination + (result - destination) * (Double(coverage) / 255)
        }

        func draw(_ filtered: Pixel, coverage: UInt8, into dst: UnsafeMutableBufferPointer<UInt8>, at index: Int, hasAlpha: Bool) {
            let destination = AyuBridgePorterDuff.pixel(red: dst[index], green: dst[index + 1], blue: dst[index + 2],
                                                       alpha: hasAlpha ? dst[index + 3] : 255)
            let result = self.composite(filtered, onto: destination, coverage: coverage)
            let bytes = AyuBridgePorterDuff.bytes(result, hasAlpha: hasAlpha)
            dst[index] = bytes.x
            dst[index + 1] = bytes.y
            dst[index + 2] = bytes.z
            if hasAlpha { dst[index + 3] = bytes.w }
        }
    }
}
