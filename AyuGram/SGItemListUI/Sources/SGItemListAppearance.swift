import UIKit
import TelegramPresentationData

/// Explicit presentation inputs for the opt-in renderer. No preferences are read here.
public struct SGExteraAppearance: Equatable {
    public enum ControlStyle: Int, Equatable {
        case classic = 0
        case material = 1
    }

    public enum SeparatorStyle: Equatable {
        case line
        case fullWidth
        case none
    }

    public var controlStyle: ControlStyle
    public var sectionRadius: CGFloat
    public var separateHeaders: Bool
    public var separatorStyle: SeparatorStyle

    public init(controlStyle: ControlStyle = .material, sectionRadius: CGFloat = 22.0, separateHeaders: Bool = true, separatorStyle: SeparatorStyle = .line) {
        self.controlStyle = controlStyle
        self.sectionRadius = sectionRadius
        self.separateHeaders = separateHeaders
        self.separatorStyle = separatorStyle
    }

    var radius: CGFloat { return self.sectionRadius.isFinite ? max(0.0, min(64.0, self.sectionRadius)) : 22.0 }
}

/// Keep a 44-point hit target around the native switch, including in split rows.
public final class SGExteraToggleControl: UIControl {
    private let control = UISwitch()
    private var accent: UIColor = .systemGreen
    public var onTintColor: UIColor? {
        didSet { self.control.onTintColor = self.onTintColor ?? self.accent }
    }
    public var valueUpdated: ((Bool) -> Void)?
    public var isOn: Bool { self.control.isOn }

    public override var isEnabled: Bool {
        didSet { self.control.isEnabled = self.isEnabled }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addSubview(self.control)
        self.control.isAccessibilityElement = false
        self.isAccessibilityElement = true
        self.control.addTarget(self, action: #selector(self.changed), for: .valueChanged)
        self.addTarget(self, action: #selector(self.activate), for: .touchUpInside)
    }

    public convenience init(value: Bool, theme: PresentationTheme, style: SGExteraAppearance.ControlStyle = .material) {
        self.init(frame: .zero)
        self.update(theme: theme, style: style)
        self.setOn(value, animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: 66, height: 44) }

    public override func layoutSubviews() {
        super.layoutSubviews()
        self.control.sizeToFit()
        self.control.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
    }

    public override func accessibilityActivate() -> Bool {
        guard self.isEnabled else { return false }
        self.activate()
        return true
    }

    public func update(theme: PresentationTheme, style: SGExteraAppearance.ControlStyle, animated: Bool = false) {
        self.overrideUserInterfaceStyle = theme.overallDarkAppearance ? .dark : .light
        self.accent = style == .classic ? .systemGreen : theme.list.itemAccentColor
        self.control.onTintColor = self.onTintColor ?? self.accent
    }

    public func setOn(_ value: Bool, animated: Bool) {
        if value != self.isOn {
            self.control.setOn(value, animated: animated && !UIAccessibility.isReduceMotionEnabled)
        }
        self.updateAccessibilityState()
    }

    private func updateAccessibilityState() {
        self.accessibilityValue = self.control.accessibilityValue
        self.accessibilityTraits = self.control.accessibilityTraits
    }

    @objc private func activate() {
        guard self.isEnabled else { return }
        self.setOn(!self.isOn, animated: true)
        self.changed()
    }

    @objc private func changed() {
        self.updateAccessibilityState()
        self.valueUpdated?(self.isOn)
        self.sendActions(for: .valueChanged)
    }
}

/// A raw integer scale. Labels are supplied by the host, including the unit's leading space.
public struct SGItemListRangeConfiguration: Equatable {
    public var value: Int32
    public var minimum: Int32
    public var maximum: Int32
    public var step: Int32
    public var title: String
    public var minimumLabel: String
    public var maximumLabel: String
    public var unitSuffix: String

    public init(value: Int32, minimum: Int32, maximum: Int32, step: Int32 = 1, title: String, minimumLabel: String, maximumLabel: String, unitSuffix: String = "") {
        self.value = value
        self.minimum = minimum
        self.maximum = maximum
        self.step = step
        self.title = title
        self.minimumLabel = minimumLabel
        self.maximumLabel = maximumLabel
        self.unitSuffix = unitSuffix
    }

    var lower: Int64 { return Int64(min(self.minimum, self.maximum)) }
    var upper: Int64 { return Int64(max(self.minimum, self.maximum)) }
    var stride: Int64 { return max(1, Int64(self.step)) }

    func normalized(_ value: Int64) -> Int32 {
        let clamped = max(self.lower, min(self.upper, value))
        if clamped == self.upper { return Int32(self.upper) }
        let steps = Int64((Double(clamped - self.lower) / Double(self.stride)).rounded())
        return Int32(min(self.upper, self.lower + steps * self.stride))
    }

    func fraction(value: Int32) -> CGFloat {
        guard self.upper > self.lower else { return 0.0 }
        let normalizedValue = self.normalized(Int64(value))
        return CGFloat(Int64(normalizedValue) - self.lower) / CGFloat(self.upper - self.lower)
    }

    func text(value: Int32) -> String { return String(value) + self.unitSuffix }
}

/// Shared host-level glass policy; virtualized rows never allocate blur views.
public struct SGItemListGlassConfiguration: Equatable {
    public enum Border: Equatable {
        case none
        case line
        case highlights
    }

    public var enabled: Bool
    public var forceBlur: Bool
    public var border: Border

    public init(enabled: Bool = false, forceBlur: Bool = false, border: Border = .none) {
        self.enabled = enabled
        self.forceBlur = forceBlur
        self.border = border
    }

    /// Reduce Transparency takes precedence over every visual preference.
    public func usesBlur(nativeAllowsBlur: Bool, themeAllowsBlur: Bool, effectsAllowed: Bool, reduceTransparency: Bool) -> Bool {
        return self.enabled && nativeAllowsBlur && effectsAllowed && (themeAllowsBlur || self.forceBlur) && !reduceTransparency
    }
}
