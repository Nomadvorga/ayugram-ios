import UIKit

/// `android.widget.SeekBar`: a whole-number progress between a minimum and a maximum that the user drags.
/// The slider is the state. Not modelled: a secondary progress, a custom thumb or track drawable, tick marks,
/// the key increment and animated progress (`setProgress(value, true)` sets it at once).
enum AyuBridgeSeekBar {
    static let className = "android.widget.SeekBar"
    static let listenerName = "android.widget.SeekBar$OnSeekBarChangeListener"

    private static let arities: [String: ClosedRange<Int>] = [
        "setMax": 1...1, "getMax": 0...0, "setMin": 1...1, "getMin": 0...0, "setProgress": 1...2, "getProgress": 0...0,
        "incrementProgressBy": 1...1, "setOnSeekBarChangeListener": 1...1,
        "setProgressTintList": 1...1, "setProgressBackgroundTintList": 1...1, "setThumbTintList": 1...1,
    ]

    static func arity(of method: String) -> ClosedRange<Int>? { self.arities[method] }

    struct Call: Sendable {
        let method: String
        var value: Int = 0
        var color: Int64?
        var callbacks: [String: String] = [:]
    }

    /// `callback` answers the callback of one listener method, or nil when the listener has none;
    /// `color` the colour of a `ColorStateList`.
    static func prepare(method: String, args: [AyuBridgeValue], callback: (AyuBridgeValue, String) throws -> String?,
                        color: (AyuBridgeValue) throws -> Int64) throws -> Call {
        guard let arity = self.arities[method], arity.contains(args.count) else {
            throw AyuBridgeFailure("invalid_arguments", "Wrong argument count for SeekBar." + method)
        }
        switch method {
        case "setMax", "setMin", "setProgress", "incrementProgressBy":
            guard let value = args[0].integer, (Int64(Int32.min)...Int64(Int32.max)).contains(value) else {
                throw AyuBridgeFailure("invalid_arguments", "SeekBar." + method + " takes an int")
            }
            if args.count == 2, args[1].bool == nil { throw AyuBridgeFailure("invalid_arguments", "SeekBar.setProgress(int, boolean)") }
            return Call(method: method, value: Int(value))
        case "setOnSeekBarChangeListener":
            var call = Call(method: method)
            if args[0] != .null {
                for name in ["onProgressChanged", "onStartTrackingTouch", "onStopTrackingTouch"] {
                    call.callbacks[name] = try callback(args[0], name)
                }
            }
            return call
        case "setProgressTintList", "setProgressBackgroundTintList", "setThumbTintList":
            return Call(method: method, color: args[0] == .null ? nil : try color(args[0]))
        default:
            return Call(method: method)
        }
    }

    @MainActor static func perform(_ call: Call, on view: AyuBridgeView) throws -> AyuBridgeValue {
        guard let bar = view.seekBar else { throw AyuBridgeFailure.unsupported("SeekBar." + call.method) }
        switch call.method {
        case "setMax": bar.setLimits(minimum: bar.minimum, maximum: max(call.value, bar.minimum))
        case "setMin": bar.setLimits(minimum: min(call.value, bar.maximum), maximum: bar.maximum)
        case "setProgress": bar.setProgress(call.value, fromUser: false)
        case "incrementProgressBy": bar.setProgress(bar.progress &+ call.value, fromUser: false)
        case "getMax": return .integer(Int64(bar.maximum))
        case "getMin": return .integer(Int64(bar.minimum))
        case "getProgress": return .integer(Int64(bar.progress))
        case "setOnSeekBarChangeListener": bar.callbacks = call.callbacks
        case "setProgressTintList": bar.minimumTrackTintColor = call.color.map(self.color)
        case "setProgressBackgroundTintList": bar.maximumTrackTintColor = call.color.map(self.color)
        case "setThumbTintList": bar.thumbTintColor = call.color.map(self.color)
        default: throw AyuBridgeFailure.unsupported("SeekBar." + call.method)
        }
        return .null
    }

    private static func color(_ raw: Int64) -> UIColor {
        let bits = UInt32(truncatingIfNeeded: raw)
        return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
    }
}

final class AyuBridgeSeekBarView: UISlider {
    private(set) var minimum = 0
    private(set) var maximum = 100
    private(set) var progress = 0
    private(set) var dragging = false
    var callbacks: [String: String] = [:]
    /// Sends a callback of the owning view (the view reference is prepended by the owner).
    var send: ((String, [AyuBridgeValue]) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.minimumValue = 0
        self.maximumValue = 100
        self.addTarget(self, action: #selector(self.touched), for: .touchDown)
        self.addTarget(self, action: #selector(self.moved), for: .valueChanged)
        self.addTarget(self, action: #selector(self.released), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `ProgressBar.setMax`/`setMin`: a changed limit clamps the progress and reports it to the listener,
    /// moved or not, as Android refreshes the progress.
    func setLimits(minimum: Int, maximum: Int) {
        guard minimum != self.minimum || maximum != self.maximum else { return }
        self.minimum = minimum
        self.maximum = maximum
        self.minimumValue = Float(minimum)
        self.maximumValue = Float(maximum)
        self.progress = min(max(self.progress, minimum), maximum)
        self.value = Float(self.progress)
        self.report(fromUser: false)
    }

    /// The progress is clamped to the limits; the listener hears only a change.
    func setProgress(_ requested: Int, fromUser: Bool) {
        let progress = min(max(requested, self.minimum), self.maximum)
        self.value = Float(progress)
        guard progress != self.progress else { return }
        self.progress = progress
        self.report(fromUser: fromUser)
    }

    private func report(fromUser: Bool) {
        self.accessibilityValue = String(self.progress)
        if let callback = self.callbacks["onProgressChanged"] { self.send?(callback, [.integer(Int64(self.progress)), .bool(fromUser)]) }
    }

    func userBegan() {
        guard !self.dragging else { return }
        self.dragging = true
        if let callback = self.callbacks["onStartTrackingTouch"] { self.send?(callback, []) }
    }

    /// The thumb rests on whole steps, as Android's does.
    func userMoved(to value: Float) {
        self.userBegan()
        self.setProgress(Int(value.rounded()), fromUser: true)
    }

    func userEnded() {
        guard self.dragging else { return }
        self.dragging = false
        if let callback = self.callbacks["onStopTrackingTouch"] { self.send?(callback, []) }
    }

    @objc private func touched() { self.userBegan() }
    @objc private func moved() { self.userMoved(to: self.value) }
    @objc private func released() { self.userEnded() }
}
