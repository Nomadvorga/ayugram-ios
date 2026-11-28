import UIKit

/// The unit model of the bridge, in one place ("Units" in `Python/protocol.md`).
///
/// Android code computes in pixels: `px = dp * density`, and view sizes, touch coordinates, layout
/// parameters, `COMPLEX_UNIT_PX` text sizes and `DisplayMetrics.widthPixels` are all pixels. The bridge
/// answers every one of them in UIKit points at a density of 1, so those identities hold with one
/// Android pixel being one point and `dp(x) == x`.
///
/// The physical scale of the screen (`UIScreen.scale`) is not part of the model: no length a plugin
/// reads or writes is multiplied or divided by it. Everything that states a density, a display size
/// or a text size to a plugin takes it from here, so the sources cannot disagree.
public enum AyuBridgeDisplayUnits {
    /// Android pixels per dp: `DisplayMetrics.density`, the factor of `AndroidUtilities.dp` and `dpf2`.
    public static let density: Double = 1
    /// Android pixels per inch, as `DisplayMetrics.xdpi`/`ydpi`/`densityDpi` state it: 160 dp are one inch.
    public static var dpi: Double { 160 * self.density }

    /// `AndroidUtilities.dp(float)`: `ceil(density * value)`.
    public static func dp(_ value: Double) -> Int64 { Int64((value * self.density).rounded(.up)) }
    /// `AndroidUtilities.dpf2(float)`: `density * value`.
    public static func dpf2(_ value: Double) -> Double { value * self.density }

    /// sp per dp (`Configuration.fontScale`; `DisplayMetrics.scaledDensity` is `density` times it): the
    /// factor Dynamic Type applies at the user's text size, 1 at the default size. `TextView.setTextSize`
    /// in sp multiplies by the same number, so `applyDimension(COMPLEX_UNIT_SP, v, metrics)` is the pixel
    /// size `setTextSize(v)` produces.
    @MainActor public static func fontScale(_ traits: UITraitCollection) -> Double {
        let scaled = Double(UIFontMetrics.default.scaledValue(for: 1000, compatibleWith: traits)) / 1000
        return scaled.isFinite && scaled > 0 ? scaled : 1
    }

    /// A text size in the unit `TextView.setTextSize(unit, size)` names.
    public enum TextSize: Equatable, Sendable {
        /// Pixels of the model, which are points.
        case pixels(Double)
        /// sp: pixels once multiplied by `density` and the font scale of the view.
        case scaled(Double)
    }

    /// `TypedValue.applyDimension` for a text size, short of the font scale only the main thread knows.
    /// Nil for a unit that is none of `COMPLEX_UNIT_PX|DIP|SP|PT|IN|MM` (0...5).
    public static func textSize(unit: Int64, value: Double) -> TextSize? {
        switch unit {
        case 0: return .pixels(value)
        case 1: return .pixels(value * self.density)
        case 2: return .scaled(value)
        case 3: return .pixels(value * self.dpi / 72)
        case 4: return .pixels(value * self.dpi)
        case 5: return .pixels(value * self.dpi / 25.4)
        default: return nil
        }
    }

    /// The pixel (point) size of a `TextSize` at a font scale.
    public static func pixels(_ size: TextSize, fontScale: Double) -> Double {
        switch size {
        case let .pixels(value): return value
        case let .scaled(value): return value * self.density * fontScale
        }
    }

    /// The application's window as plugins measure it: the answer of `window.metrics`, which every
    /// `DisplayMetrics`, `Display` and `AndroidUtilities.displaySize` of the SDK is filled from, and
    /// the numbers of `Configuration`.
    public struct Window: Equatable, Sendable {
        /// The whole window (`Display.getRealSize`).
        public var width: Int64
        public var height: Int64
        /// The safe area: left, top (Android's status bar), right, bottom (its navigation bar).
        public var insets: [Int64]
        /// Android's visible display frame: below the status bar, above the keyboard and the navigation bar.
        public var visible: [Int64]
        /// `Surface.ROTATION_*`.
        public var rotation: Int64
        public var refreshRate: Double
        public var fontScale: Double

        /// - Parameters:
        ///   - size: the window's bounds, in points.
        ///   - safeArea: its safe area insets.
        ///   - keyboard: how far the keyboard covers the window from the bottom.
        public init(size: CGSize, safeArea: UIEdgeInsets, keyboard: CGFloat, rotation: Int64, refreshRate: Double, fontScale: Double) {
            func whole(_ value: CGFloat) -> Int64 { Int64(value.rounded()) }
            self.width = whole(size.width)
            self.height = whole(size.height)
            self.insets = [whole(safeArea.left), whole(safeArea.top), whole(safeArea.right), whole(safeArea.bottom)]
            self.visible = [0, whole(safeArea.top), whole(size.width), whole(size.height - max(safeArea.bottom, keyboard))]
            self.rotation = rotation
            self.refreshRate = refreshRate
            self.fontScale = fontScale
        }

        /// What plugins see of `view`, the application's window or the view that stands for it.
        @MainActor public init(of view: UIView, keyboard: CGFloat = 0) {
            let window = (view as? UIWindow) ?? view.window
            let rotation: Int64
            switch window?.windowScene?.interfaceOrientation ?? .portrait {
            case .landscapeRight: rotation = 1
            case .portraitUpsideDown: rotation = 2
            case .landscapeLeft: rotation = 3
            default: rotation = 0
            }
            self.init(size: view.bounds.size, safeArea: view.safeAreaInsets, keyboard: keyboard, rotation: rotation,
                      refreshRate: Double(window?.screen.maximumFramesPerSecond ?? 60),
                      fontScale: AyuBridgeDisplayUnits.fontScale(view.traitCollection))
        }

        /// The result of `window.metrics`.
        public var wire: AyuBridgeValue {
            .object([
                "width": .integer(self.width), "height": .integer(self.height),
                "insets": .array(self.insets.map(AyuBridgeValue.integer)),
                "visible": .array(self.visible.map(AyuBridgeValue.integer)),
                "rotation": .integer(self.rotation),
                "refresh_rate": .number(self.refreshRate),
                "density": .number(AyuBridgeDisplayUnits.density),
                "font_scale": .number(self.fontScale),
            ])
        }

        /// `Configuration.screenWidthDp`: the width of the window in dp.
        public var screenWidthDp: Int64 { Int64((Double(self.width) / AyuBridgeDisplayUnits.density).rounded(.down)) }
        /// `Configuration.screenHeightDp`: the height the status and navigation bars leave, in dp.
        public var screenHeightDp: Int64 {
            Int64((Double(max(0, self.height - self.insets[1] - self.insets[3])) / AyuBridgeDisplayUnits.density).rounded(.down))
        }
        /// `Configuration.densityDpi`, which is `DisplayMetrics.densityDpi`.
        public var densityDpi: Int64 { Int64(AyuBridgeDisplayUnits.dpi.rounded()) }
    }
}
