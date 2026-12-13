import UIKit

/// Color exchange for the appearance inspector. Android themes store alpha first.
public enum AyuColorInspector {
    /// Accepts RGB shorthand, RRGGBB, AARRGGBB and decimal theme values.
    public static func parse(_ input: String) -> UIColor? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "")
        let value: UInt32
        if text.hasPrefix("-") || (text.count > 8 && text.allSatisfy({ $0.isNumber })) {
            guard let number = Int64(text), number >= Int64(Int32.min), number <= Int64(UInt32.max) else { return nil }
            value = UInt32(truncatingIfNeeded: number)
        } else {
            if text.hasPrefix("#") {
                text.removeFirst()
            } else if text.lowercased().hasPrefix("0x") {
                text.removeFirst(2)
            }
            guard [3, 6, 8].contains(text.count), text.allSatisfy({ $0.isHexDigit }) else { return nil }
            if text.count == 3 { text = text.map { String(repeating: String($0), count: 2) }.joined() }
            guard let rgb = UInt32(text, radix: 16) else { return nil }
            value = text.count == 6 ? 0xff000000 | rgb : rgb
        }
        return UIColor(red: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: CGFloat(value >> 24) / 255)
    }

    /// Serializes the resolved color as #AARRGGBB.
    public static func hex(_ color: UIColor?, traits: UITraitCollection) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard let color, color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        func byte(_ component: CGFloat) -> Int { Int((max(0, min(1, component)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", byte(a), byte(r), byte(g), byte(b))
    }

    /// Draws the pressed point into a single sRGB pixel. No screen image is retained.
    public static func sample(_ view: UIView, at point: CGPoint) -> UIColor? {
        guard view.bounds.contains(point), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.translateBy(x: 0.5 - point.x, y: 0.5 - point.y)
            view.layer.render(in: context)
            return true
        }
        guard drawn, pixel[3] > 0 else { return nil }
        let alpha = CGFloat(pixel[3])
        return UIColor(red: CGFloat(pixel[0]) / alpha, green: CGFloat(pixel[1]) / alpha, blue: CGFloat(pixel[2]) / alpha, alpha: alpha / 255)
    }
}
