import Foundation
import UIKit

/// The application's window, as far as plugins may draw over it (`window.decor`, `window.overlay.*`, `window.metrics`).
public protocol AyuPluginOverlayHost: AnyObject {
    /// The view above the application's screen that takes plugin overlays: the window showing the bound
    /// screen. Nil while no screen is visible (locked, in the background, another account).
    @MainActor func bridgeOverlayParent(pluginID: String) -> UIView?
}

/// The idle timer for windows with Android's `FLAG_KEEP_SCREEN_ON`: off while at least one holder exists,
/// and back to what the application had when the last one leaves.
@MainActor enum AyuBridgeScreenWake {
    struct Environment {
        var isDisabled: @MainActor () -> Bool
        var setDisabled: @MainActor (Bool) -> Void
    }

    static var environment = Environment(isDisabled: { UIApplication.shared.isIdleTimerDisabled },
                                         setDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 })
    private static var holders: Set<String> = []
    private static var applicationValue = false

    static func set(_ holder: String, _ on: Bool) {
        let wasHeld = !self.holders.isEmpty
        if on { self.holders.insert(holder) } else { self.holders.remove(holder) }
        let held = !self.holders.isEmpty
        guard held != wasHeld else { return }
        if held {
            self.applicationValue = self.environment.isDisabled()
            self.environment.setDisabled(true)
        } else {
            self.environment.setDisabled(self.applicationValue)
        }
    }

    static func release(prefix: String) {
        for holder in self.holders where holder.hasPrefix(prefix) { self.set(holder, false) }
    }

    static var isHeld: Bool { !self.holders.isEmpty }
}

/// The part of the screen the keyboard covers, followed from the first window operation on.
@MainActor final class AyuBridgeKeyboard {
    static let shared = AyuBridgeKeyboard()
    /// In screen coordinates; null while the keyboard is away.
    private(set) var frame = CGRect.null
    private var observers: [NSObjectProtocol] = []
    private var listeners: [ObjectIdentifier: () -> Void] = [:]

    func start() {
        guard self.observers.isEmpty else { return }
        let center = NotificationCenter.default
        self.observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .null
            MainActor.assumeIsolated { self?.update(frame) }
        })
        self.observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(.null) }
        })
    }

    func update(_ frame: CGRect) {
        self.frame = frame.isEmpty ? .null : frame
        for listener in self.listeners.values { listener() }
    }

    func observe(_ owner: AnyObject, _ listener: @escaping () -> Void) { self.listeners[ObjectIdentifier(owner)] = listener }
    func forget(_ owner: AnyObject) { self.listeners.removeValue(forKey: ObjectIdentifier(owner)) }

    /// How much of `view`'s bottom the keyboard covers.
    func overlap(in view: UIView) -> CGFloat {
        guard !self.frame.isNull, let window = view.window else { return 0 }
        let local = view.convert(window.convert(self.frame, from: window.screen.coordinateSpace), from: window)
        return max(0, min(view.bounds.height, view.bounds.maxY - local.minY))
    }
}

/// Where a window sits: Android's `WindowManager.LayoutParams` size, gravity and offset inside the area it may use.
struct AyuBridgeWindowPlacement: Equatable, Sendable {
    /// `MATCH_PARENT` (-1), `WRAP_CONTENT` (-2) or a size.
    var width: CGFloat = -1
    var height: CGFloat = -1
    var gravity: Int64 = 0
    var x: CGFloat = 0
    var y: CGFloat = 0
    /// Android moves a window back inside its area unless `FLAG_LAYOUT_NO_LIMITS`.
    var clamp = true

    private static let limit = 100_000.0

    init() {}

    init(_ fields: [String: AyuBridgeValue]) throws {
        func size(_ key: String) throws -> CGFloat {
            guard let value = fields[key]?.number, value == -1 || value == -2 || (0...Self.limit).contains(value) else {
                throw AyuBridgeFailure("invalid_arguments", "Invalid window " + key)
            }
            return CGFloat(value)
        }
        func offset(_ key: String) throws -> CGFloat {
            guard let value = fields[key]?.number, abs(value) <= Self.limit else { throw AyuBridgeFailure("invalid_arguments", "Invalid window " + key) }
            return CGFloat(value)
        }
        self.width = try size("width"); self.height = try size("height")
        self.x = try offset("x"); self.y = try offset("y")
        guard let gravity = fields["gravity"]?.integer, gravity >= 0, gravity <= 0x00FF_FFFF else { throw AyuBridgeFailure("invalid_arguments", "Invalid window gravity") }
        // START and END are left and right: Telegram's Android lays its screens out left to right.
        self.gravity = AyuBridgeLayoutParams.absoluteGravity(gravity, rightToLeft: false)
    }

    /// `Gravity.apply` over `area`, then `Gravity.applyDisplay`. `measure` answers the content's size within a bound.
    func frame(in area: CGRect, measure: (CGSize) -> CGSize) -> CGRect {
        let horizontal = self.gravity & 0x07, vertical = self.gravity & 0x70
        var size = CGSize(width: self.width, height: self.height)
        if self.width < 0 || self.height < 0 {
            let bound = CGSize(width: self.width >= 0 ? min(self.width, area.width) : area.width, height: self.height >= 0 ? min(self.height, area.height) : area.height)
            let fit = (self.width == -2 || self.height == -2) ? measure(bound) : .zero
            if self.width == -1 { size.width = area.width } else if self.width == -2 { size.width = min(ceil(fit.width), area.width) }
            if self.height == -1 { size.height = area.height } else if self.height == -2 { size.height = min(ceil(fit.height), area.height) }
        }
        if horizontal == 0x07 { size.width = area.width }
        if vertical == 0x70 { size.height = area.height }
        var origin = CGPoint.zero
        switch horizontal {
        case 0x03: origin.x = area.minX + self.x
        case 0x05: origin.x = area.maxX - size.width - self.x
        case 0x07: origin.x = area.minX
        default: origin.x = area.minX + ((area.width - size.width) / 2).rounded(.down) + self.x
        }
        switch vertical {
        case 0x30: origin.y = area.minY + self.y
        case 0x50: origin.y = area.maxY - size.height - self.y
        case 0x70: origin.y = area.minY
        default: origin.y = area.minY + ((area.height - size.height) / 2).rounded(.down) + self.y
        }
        if self.clamp {
            size.width = min(size.width, area.width); size.height = min(size.height, area.height)
            origin.x = max(area.minX, min(origin.x, area.maxX - size.width))
            origin.y = max(area.minY, min(origin.y, area.maxY - size.height))
        }
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: ceil(size.width), height: ceil(size.height))
    }
}

/// The window of a `Dialog` as the SDK resolved its Android attributes (`ui.present` of kind `dialog`).
struct AyuBridgeWindowAttributes: Equatable, Sendable {
    enum Edge: String, Sendable { case safe, edge }
    enum SoftInput: String, Sendable { case auto, resize, pan, nothing }

    var placement = AyuBridgeWindowPlacement()
    /// The margin the theme's own background keeps around a floating window.
    var inset: CGFloat = 0
    /// The theme's window background as ARGB, drawn behind the decor view; nil once the plugin set its own.
    var background: Int64?
    var cornerRadius: CGFloat = 0
    var dim: CGFloat = 0
    var alpha: CGFloat = 1
    var statusBarHidden = false
    var navigationHidden = false
    /// Whether the window may use the status bar's area, the home indicator's and the sides of the safe area.
    var top = Edge.safe
    var bottom = Edge.safe
    var sides = Edge.safe
    /// ARGB of the strips the window leaves free at the top and the bottom; nil shows what is behind.
    var topBand: Int64?
    var bottomBand: Int64?
    var keepScreenOn = false
    var softInput = SoftInput.auto
    /// Android's `ActivityInfo.SCREEN_ORIENTATION_*` the plugin asked its activity for.
    var orientation: Int64 = -1

    static let keys: Set<String> = ["width", "height", "gravity", "x", "y", "inset", "background", "corner_radius", "dim", "alpha",
                                    "status_bar_hidden", "navigation_hidden", "top", "bottom", "sides", "top_band", "bottom_band",
                                    "keep_screen_on", "soft_input", "orientation"]

    init() {}

    init(_ value: AyuBridgeValue?) throws {
        guard let fields = value?.object, Set(fields.keys) == Self.keys else { throw AyuBridgeFailure("invalid_arguments", "Invalid window attributes") }
        func flag(_ key: String) throws -> Bool {
            guard case let .bool(flag)? = fields[key] else { throw AyuBridgeFailure("invalid_arguments", "Window " + key + " is a boolean") }
            return flag
        }
        func unit(_ key: String, _ range: ClosedRange<Double>) throws -> CGFloat {
            guard let number = fields[key]?.number, range.contains(number) else { throw AyuBridgeFailure("invalid_arguments", "Invalid window " + key) }
            return CGFloat(number)
        }
        func color(_ key: String) throws -> Int64? {
            guard let value = fields[key], value != .null else { return nil }
            guard let color = value.integer, Int32(exactly: color) != nil || UInt32(exactly: color) != nil else {
                throw AyuBridgeFailure("invalid_arguments", "Window " + key + " is a colour")
            }
            return Int64(UInt32(truncatingIfNeeded: color))
        }
        func edge(_ key: String) throws -> Edge {
            guard let edge = fields[key]?.string.flatMap(Edge.init(rawValue:)) else { throw AyuBridgeFailure("invalid_arguments", "Invalid window " + key) }
            return edge
        }
        self.placement = try AyuBridgeWindowPlacement(fields)
        self.inset = try unit("inset", 0...64)
        self.background = try color("background")
        self.cornerRadius = try unit("corner_radius", 0...64)
        self.dim = try unit("dim", 0...1)
        self.alpha = try unit("alpha", 0...1)
        self.statusBarHidden = try flag("status_bar_hidden")
        self.navigationHidden = try flag("navigation_hidden")
        self.top = try edge("top"); self.bottom = try edge("bottom"); self.sides = try edge("sides")
        self.topBand = try color("top_band"); self.bottomBand = try color("bottom_band")
        self.keepScreenOn = try flag("keep_screen_on")
        guard let softInput = fields["soft_input"]?.string.flatMap(SoftInput.init(rawValue:)) else { throw AyuBridgeFailure("invalid_arguments", "Invalid window soft_input") }
        self.softInput = softInput
        guard let orientation = fields["orientation"]?.integer, Self.orientations[orientation] != nil else { throw AyuBridgeFailure("invalid_arguments", "Invalid window orientation") }
        self.orientation = orientation
    }

    /// `ActivityInfo.SCREEN_ORIENTATION_*` as the interface orientations the dialog is held to. Android's
    /// plain landscape is the one with the device's top to the left, iOS's `landscapeRight`.
    static let orientations: [Int64: UIInterfaceOrientationMask] = [
        -1: .allButUpsideDown, 2: .allButUpsideDown, 4: .allButUpsideDown, 10: .allButUpsideDown, 13: .allButUpsideDown,
        0: .landscapeRight, 8: .landscapeLeft, 6: .landscape, 11: .landscape,
        1: .portrait, 7: .portrait, 12: .portrait,
    ]

    static func color(_ argb: Int64) -> UIColor {
        let bits = UInt32(truncatingIfNeeded: argb)
        return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
    }

    /// The area of `bounds` the window may use: inside the safe area except where an edge is given to it,
    /// and above the keyboard when the window resizes for it.
    func area(bounds: CGRect, safe: UIEdgeInsets, keyboard: CGFloat) -> CGRect {
        var insets = UIEdgeInsets(top: self.top == .edge ? 0 : safe.top, left: self.sides == .edge ? 0 : safe.left,
                                  bottom: self.bottom == .edge ? 0 : safe.bottom, right: self.sides == .edge ? 0 : safe.right)
        insets.bottom = max(insets.bottom, keyboard)
        return bounds.inset(by: insets)
    }
}

/// A view that takes no touch itself: only what its subviews take.
class AyuBridgePassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Android's `Dialog` on iOS: the plugin's decor view in a frame placed by the window's attributes, over
/// a dimmed screen. Nothing here closes the dialog: a touch outside the frame and the back gesture (a
/// swipe from the left edge, or the accessibility escape) are reported and the plugin decides, as its
/// `Dialog` does on Android.
@MainActor final class AyuBridgeWindowDialogController: UIViewController, AyuBridgeModal, UIGestureRecognizerDelegate {
    private(set) var attributes: AyuBridgeWindowAttributes
    private let content: AyuBridgeView
    /// "back", "outside" and, once, "closed".
    var onEvent: ((String) -> Void)?

    let dimView = UIView()
    let topBand = UIView()
    let bottomBand = UIView()
    /// The window: clips the decor view to its frame.
    let frameView = UIView()
    private let backgroundView = UIView()
    private var bulletin: UIView?
    private var finished = false
    private var appeared = false
    private let wakeHolder = "dialog:" + UUID().uuidString
    private(set) var isLeaving = false

    init(attributes: AyuBridgeWindowAttributes, content: AyuBridgeView) {
        self.attributes = attributes
        self.content = content
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .overFullScreen
        self.modalTransitionStyle = .crossDissolve
        self.modalPresentationCapturesStatusBarAppearance = true
    }
    required init?(coder: NSCoder) { return nil }

    override var prefersStatusBarHidden: Bool { self.attributes.statusBarHidden }
    override var prefersHomeIndicatorAutoHidden: Bool { self.attributes.navigationHidden }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        AyuBridgeWindowAttributes.orientations[self.attributes.orientation] ?? .allButUpsideDown
    }
    override var shouldAutorotate: Bool { true }
    /// A dialog held to one orientation appears in it, as an Android activity turns for `setRequestedOrientation`.
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        switch self.supportedInterfaceOrientations {
        case .landscapeRight, .landscape: return .landscapeRight
        case .landscapeLeft: return .landscapeLeft
        case .portrait: return .portrait
        default: return super.preferredInterfaceOrientationForPresentation
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .clear
        self.dimView.backgroundColor = .black
        self.dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.outsideTapped)))
        self.view.addSubview(self.dimView)
        self.topBand.isUserInteractionEnabled = false
        self.bottomBand.isUserInteractionEnabled = false
        self.view.addSubview(self.topBand)
        self.view.addSubview(self.bottomBand)
        self.frameView.clipsToBounds = true
        self.view.addSubview(self.frameView)
        self.backgroundView.isUserInteractionEnabled = false
        self.frameView.addSubview(self.backgroundView)
        self.content.translatesAutoresizingMaskIntoConstraints = true
        self.content.autoresizingMask = []
        self.frameView.addSubview(self.content)
        self.content.onRootLayoutInvalidated = { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
        let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(self.backSwiped(_:)))
        back.edges = .left
        back.delegate = self
        self.view.addGestureRecognizer(back)
        AyuBridgeKeyboard.shared.start()
        AyuBridgeKeyboard.shared.observe(self) { [weak self] in
            guard let self, let view = self.viewIfLoaded else { return }
            view.setNeedsLayout()
            UIView.animate(withDuration: 0.25) { view.layoutIfNeeded() }
        }
        self.applyAppearance()
    }

    /// A change of the window's attributes while it is on screen.
    func update(_ attributes: AyuBridgeWindowAttributes) {
        let previous = self.attributes
        self.attributes = attributes
        guard self.isViewLoaded else { return }
        self.applyAppearance()
        if previous.statusBarHidden != attributes.statusBarHidden { self.setNeedsStatusBarAppearanceUpdate() }
        if previous.navigationHidden != attributes.navigationHidden { self.setNeedsUpdateOfHomeIndicatorAutoHidden() }
        if previous.orientation != attributes.orientation, #available(iOS 16.0, *) { self.setNeedsUpdateOfSupportedInterfaceOrientations() }
        if self.appeared { AyuBridgeScreenWake.set(self.wakeHolder, attributes.keepScreenOn) }
        self.view.setNeedsLayout()
    }

    private func applyAppearance() {
        self.dimView.alpha = self.attributes.dim
        self.frameView.alpha = self.attributes.alpha
        self.backgroundView.isHidden = self.attributes.background == nil
        self.backgroundView.backgroundColor = self.attributes.background.map(AyuBridgeWindowAttributes.color)
        self.backgroundView.layer.cornerRadius = self.attributes.cornerRadius
        self.topBand.isHidden = self.attributes.topBand == nil
        self.topBand.backgroundColor = self.attributes.topBand.map(AyuBridgeWindowAttributes.color)
        self.bottomBand.isHidden = self.attributes.bottomBand == nil
        self.bottomBand.backgroundColor = self.attributes.bottomBand.map(AyuBridgeWindowAttributes.color)
    }

    /// Android pans a window without a scrolling container and resizes one with it.
    private var resizesForKeyboard: Bool {
        switch self.attributes.softInput {
        case .resize: return true
        case .pan, .nothing: return false
        case .auto: return Self.hasScrollContainer(self.content)
        }
    }

    private static func hasScrollContainer(_ view: UIView) -> Bool {
        view is UIScrollView || view.subviews.contains(where: Self.hasScrollContainer)
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for subview in view.subviews { if let found = self.firstResponder(in: subview) { return found } }
        return nil
    }

    /// The window's frame in `bounds`.
    func windowFrame(bounds: CGRect, safe: UIEdgeInsets, keyboard: CGFloat) -> CGRect {
        let area = self.attributes.area(bounds: bounds, safe: safe, keyboard: self.resizesForKeyboard ? keyboard : 0)
            .insetBy(dx: self.attributes.inset, dy: self.attributes.inset)
        guard area.width > 0, area.height > 0 else { return .zero }
        return self.attributes.placement.frame(in: area) { bound in self.content.sizeThatFits(bound) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = self.view.bounds, safe = self.view.safeAreaInsets
        let keyboard = AyuBridgeKeyboard.shared.overlap(in: self.view)
        self.dimView.frame = bounds
        let area = self.attributes.area(bounds: bounds, safe: safe, keyboard: 0)
        self.topBand.frame = CGRect(x: 0, y: 0, width: bounds.width, height: area.minY)
        self.bottomBand.frame = CGRect(x: 0, y: area.maxY, width: bounds.width, height: bounds.height - area.maxY)
        var frame = self.windowFrame(bounds: bounds, safe: safe, keyboard: keyboard)
        if keyboard > 0, !self.resizesForKeyboard, self.attributes.softInput != .nothing {
            // ADJUST_PAN: the window moves up as far as the focused field needs to clear the keyboard.
            let focus = Self.firstResponder(in: self.content).map { $0.convert($0.bounds, to: self.frameView).maxY + frame.minY } ?? frame.maxY
            let covered = min(focus, frame.maxY) + 8 - (bounds.height - keyboard)
            if covered > 0 { frame.origin.y -= min(covered, max(0, frame.minY - area.minY)) }
        }
        if self.frameView.frame != frame { self.frameView.frame = frame }
        let inner = CGRect(origin: .zero, size: frame.size)
        self.backgroundView.frame = inner
        if self.content.frame != inner { self.content.frame = inner }
        // A measured size can change the content's own layout once (text wrapping); settle it now.
        self.content.layoutIfNeeded()
        if let bulletin = self.bulletin { self.layoutBulletin(bulletin) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.appeared = true
        AyuBridgeScreenWake.set(self.wakeHolder, self.attributes.keepScreenOn)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covered by a presentation of its own is not gone.
        if self.isBeingDismissed || self.presentingViewController == nil { self.finish() }
    }

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        self.isLeaving = true
        super.dismiss(animated: flag, completion: completion)
        // The host removes a dialog without animation: nothing reports its disappearance to a view that never appeared.
        if !flag || self.viewIfLoaded?.window == nil { self.finish() }
    }

    /// Closed by the plugin under another dialog (`AyuBridgeModal`): invisible from now on, reported as closed.
    func closeUnderModal() {
        self.isLeaving = true
        self.viewIfLoaded?.isHidden = true
        self.finish()
    }

    /// Once, when the dialog is gone for whatever reason.
    func finish() {
        guard !self.finished else { return }
        self.finished = true
        self.isLeaving = true
        AyuBridgeScreenWake.set(self.wakeHolder, false)
        AyuBridgeKeyboard.shared.forget(self)
        // The plugin may show the same decor view again.
        self.content.onRootLayoutInvalidated = nil
        if self.content.superview === self.frameView { self.content.removeFromSuperview() }
        self.onEvent?("closed")
        self.onEvent = nil
    }

    @objc private func outsideTapped() {
        guard !self.isLeaving else { return }
        self.onEvent?("outside")
    }

    @objc private func backSwiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .ended, !self.isLeaving else { return }
        let translation = recognizer.translation(in: self.view)
        guard translation.x > 60, abs(translation.x) > abs(translation.y) else { return }
        self.onEvent?("back")
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func accessibilityPerformEscape() -> Bool {
        guard !self.isLeaving else { return false }
        self.onEvent?("back")
        return true
    }

    private func layoutBulletin(_ bulletin: UIView) {
        let safe = self.view.safeAreaInsets, width = self.view.bounds.width - safe.left - safe.right - 32
        let fit = bulletin.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude))
        let height = ceil(fit.height) + 20
        bulletin.frame = CGRect(x: safe.left + 16, y: self.view.bounds.height - safe.bottom - 16 - height, width: width, height: height)
    }

    func showBulletin(text: String, style: String) {
        self.bulletin?.removeFromSuperview()
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textAlignment = .center
        label.backgroundColor = style == "error" ? .systemRed : style == "success" ? .systemGreen : .darkGray
        label.layer.cornerRadius = 10
        label.clipsToBounds = true
        self.view.addSubview(label)
        self.bulletin = label
        self.layoutBulletin(label)
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak label] in
            label?.removeFromSuperview()
            if let self, self.bulletin === label { self.bulletin = nil }
        }
    }
}

/// An overlay view of the window service: `WindowManager.LayoutParams` of a view over the application's screen.
struct AyuBridgeOverlayParameters: Equatable, Sendable {
    var placement = AyuBridgeWindowPlacement()
    var alpha: CGFloat = 1
    /// `FLAG_NOT_TOUCHABLE` cleared.
    var touchable = true
    /// A focusable window without `FLAG_NOT_TOUCH_MODAL`: touches outside it do not reach what is behind.
    var modal = false
    /// Placed in the whole window rather than inside the status bar and the home indicator.
    var inScreen = false
    var keepScreenOn = false

    static let keys: Set<String> = ["width", "height", "gravity", "x", "y", "alpha", "touchable", "modal", "in_screen", "clamp", "keep_screen_on"]

    init() {}

    init(_ value: AyuBridgeValue?) throws {
        guard let fields = value?.object, Set(fields.keys) == Self.keys else { throw AyuBridgeFailure("invalid_arguments", "Invalid overlay parameters") }
        func flag(_ key: String) throws -> Bool {
            guard case let .bool(flag)? = fields[key] else { throw AyuBridgeFailure("invalid_arguments", "Overlay " + key + " is a boolean") }
            return flag
        }
        self.placement = try AyuBridgeWindowPlacement(fields)
        guard let alpha = fields["alpha"]?.number, (0...1).contains(alpha) else { throw AyuBridgeFailure("invalid_arguments", "Invalid overlay alpha") }
        self.alpha = CGFloat(alpha)
        self.touchable = try flag("touchable")
        self.modal = try flag("modal")
        self.inScreen = try flag("in_screen")
        self.placement.clamp = try flag("clamp")
        self.keepScreenOn = try flag("keep_screen_on")
    }
}

/// The layer over the application's screen that holds what plugins put there: each plugin's decor root
/// (the place of `Activity.getWindow().getDecorView().addView`) and, above them, the window service's
/// overlay views. It takes no touch itself, so the application stays usable around the plugins' views.
@MainActor final class AyuBridgeOverlayContainer: AyuBridgePassthroughView {
    /// One overlay window: its view inside a frame placed by its parameters.
    final class OverlayWindow: AyuBridgePassthroughView {
        let generation: UUID
        let handle: String
        let content: AyuBridgeView
        var parameters: AyuBridgeOverlayParameters
        fileprivate let wakeHolder: String

        init(generation: UUID, handle: String, content: AyuBridgeView, parameters: AyuBridgeOverlayParameters) {
            self.generation = generation; self.handle = handle; self.content = content; self.parameters = parameters
            self.wakeHolder = generation.uuidString + ":overlay:" + handle
            super.init(frame: .zero)
            self.addSubview(content)
        }
        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if self.content.frame != self.bounds { self.content.frame = self.bounds }
        }
    }

    private var decorRoots: [UUID: AyuBridgeView] = [:]
    private(set) var overlays: [OverlayWindow] = []

    /// The container of `parent`, made on first use.
    static func of(_ parent: UIView) -> AyuBridgeOverlayContainer {
        if let existing = parent.subviews.last(where: { $0 is AyuBridgeOverlayContainer }) as? AyuBridgeOverlayContainer { return existing }
        let container = AyuBridgeOverlayContainer(frame: parent.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addSubview(container)
        AyuBridgeKeyboard.shared.start()
        return container
    }

    static func existing(in parent: UIView?) -> AyuBridgeOverlayContainer? {
        parent?.subviews.last(where: { $0 is AyuBridgeOverlayContainer }) as? AyuBridgeOverlayContainer
    }

    var isEmpty: Bool { self.decorRoots.isEmpty && self.overlays.isEmpty }

    func decorRoot(_ generation: UUID) -> AyuBridgeView? { self.decorRoots[generation] }

    func setDecorRoot(_ view: AyuBridgeView, generation: UUID) {
        guard self.decorRoots[generation] !== view || view.superview !== self else {
            return
        }
        self.decorRoots[generation]?.removeFromSuperview()
        self.decorRoots[generation] = view
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.frame = self.bounds
        // Decor roots stay below every overlay window.
        if let first = self.overlays.first { self.insertSubview(view, belowSubview: first) } else { self.addSubview(view) }
        view.setNeedsLayout()
    }

    func overlay(_ handle: String, generation: UUID) -> OverlayWindow? {
        self.overlays.first { $0.handle == handle && $0.generation == generation }
    }

    func addOverlay(_ content: AyuBridgeView, handle: String, generation: UUID, parameters: AyuBridgeOverlayParameters) {
        let window = OverlayWindow(generation: generation, handle: handle, content: content, parameters: parameters)
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        content.onRootLayoutInvalidated = { [weak self] in self?.setNeedsLayout() }
        self.overlays.append(window)
        self.addSubview(window)
        self.apply(window)
    }

    func updateOverlay(_ window: OverlayWindow, parameters: AyuBridgeOverlayParameters) {
        window.parameters = parameters
        self.apply(window)
    }

    func removeOverlay(_ window: OverlayWindow) {
        self.overlays.removeAll { $0 === window }
        AyuBridgeScreenWake.set(window.wakeHolder, false)
        window.content.onRootLayoutInvalidated = nil
        if window.content.superview === window { window.content.removeFromSuperview() }
        window.removeFromSuperview()
    }

    private func apply(_ window: OverlayWindow) {
        window.alpha = window.parameters.alpha
        window.isUserInteractionEnabled = window.parameters.touchable
        AyuBridgeScreenWake.set(window.wakeHolder, window.parameters.keepScreenOn)
        self.place(window)
    }

    private func place(_ window: OverlayWindow) {
        let area = window.parameters.inScreen ? self.bounds : self.bounds.inset(by: self.safeAreaInsets)
        guard area.width > 0, area.height > 0 else { return }
        let frame = window.parameters.placement.frame(in: area) { bound in window.content.sizeThatFits(bound) }
        if window.frame != frame { window.frame = frame }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for root in self.decorRoots.values where root.frame != self.bounds { root.frame = self.bounds }
        for window in self.overlays { self.place(window) }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        self.setNeedsLayout()
    }

    /// Everything of one plugin generation leaves; the container goes with the last view.
    func remove(generation: UUID) {
        for window in self.overlays where window.generation == generation { self.removeOverlay(window) }
        self.decorRoots.removeValue(forKey: generation)?.removeFromSuperview()
        if self.isEmpty { self.removeFromSuperview() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let hit = super.hitTest(point, with: event) { return hit }
        // A touch-modal overlay keeps touches from what is behind it, as a focusable Android window does.
        return self.overlays.contains(where: { $0.parameters.modal && $0.parameters.touchable }) && self.bounds.contains(point) ? self : nil
    }
}

/// What plugins have on screen through the window operations, by plugin generation. Main only.
@MainActor enum AyuBridgeWindows {
    final class State {
        var decorHandle: String?
        weak var container: AyuBridgeOverlayContainer?
        var dialogs: [String: WeakDialog] = [:]
        /// When this generation asked for its last window snapshots (`AyuBridgeWindowSnapshot.perSecond`).
        var snapshots: [CFTimeInterval] = []
    }
    struct WeakDialog { weak var controller: AyuBridgeWindowDialogController? }

    private static var states: [UUID: State] = [:]

    static func state(_ generation: UUID) -> State {
        if let state = self.states[generation] { return state }
        let state = State()
        self.states[generation] = state
        return state
    }

    static func dialog(_ generation: UUID, token: String) -> AyuBridgeWindowDialogController? {
        self.states[generation]?.dialogs[token]?.controller
    }

    /// The plugin generation ended: its overlays and decor root leave the screen and the idle timer is released.
    static func tearDown(generation: UUID) {
        guard let state = self.states.removeValue(forKey: generation) else { return }
        state.container?.remove(generation: generation)
        for dialog in state.dialogs.values { dialog.controller?.finish() }
        AyuBridgeScreenWake.release(prefix: generation.uuidString)
    }
}

/// What the window operations take from the host's own state. Its closures run on the host worker.
struct AyuBridgeWindowAccess {
    let owner: String
    let generation: UUID
    let ui: AyuBridgeUI
    let provider: AyuPluginHostProvider
    /// The sender of a `$callback` argument.
    let callback: (AyuBridgeValue) throws -> AyuBridgeNativeCallback
    /// The handle of an owned view and whether it has a parent or is a root already.
    let view: (AyuBridgeValue) throws -> (handle: String, parented: Bool)
    /// Marks a view as a root the host placed (it then takes no other parent), or frees it.
    let setRoot: (String, Bool) -> Void
    /// A new `FrameLayout` of the plugin that is such a root: its handle.
    let makeFrame: () throws -> String
    /// The reference of an owned view, nil once the plugin released it.
    let viewReference: (String) -> AyuBridgeValue?
    /// The dialog reference for a presentation token, and back.
    let makeDialog: (String) throws -> AyuBridgeValue
    let dialogToken: (AyuBridgeValue) throws -> String
    /// The views a presentation shows, by its token: the host keeps them while it is on screen, whoever
    /// else holds them. `dismissed` may be called from any thread.
    let presented: (String, [String]) -> Void
    let dismissed: @Sendable (String) -> Void
}

enum AyuBridgeWindowOperations {
    static let operations = ["window.decor", "window.metrics", "window.keep_screen_on", "window.overlay.add", "window.overlay.update",
                             "window.overlay.remove", "window.dialog.update", "window.keyboard.hide"]

    /// `InputMethodManager.hideSoftInputFromWindow`: the keyboard is up exactly while a text input of the
    /// window is first responder, so hiding it is that input resigning. False when no keyboard was up.
    @MainActor static func hideKeyboard(in window: UIWindow?) -> Bool {
        func focused(_ view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            for child in view.subviews { if let found = focused(child) { return found } }
            return nil
        }
        guard let window, let input = focused(window), input is UIKeyInput else { return false }
        return input.resignFirstResponder()
    }

    private static func keys(_ arguments: [String: AyuBridgeValue], _ expected: Set<String>) throws {
        guard Set(arguments.keys) == expected else { throw AyuBridgeFailure("invalid_arguments", "Unexpected window operation arguments") }
    }

    /// The application's window for overlays; `screen_unavailable` while no screen is visible.
    @MainActor private static func parent(_ access: AyuBridgeWindowAccess) throws -> UIView {
        guard let host = access.provider as? AyuPluginOverlayHost else { throw AyuBridgeFailure.unsupported("overlay host") }
        guard let parent = host.bridgeOverlayParent(pluginID: access.owner) else {
            throw AyuBridgeFailure("screen_unavailable", "No visible application window")
        }
        return parent
    }

    static func perform(_ operation: String, _ arguments: [String: AyuBridgeValue], access: AyuBridgeWindowAccess) throws -> AyuBridgeValue {
        let generation = access.generation, owner = access.owner
        switch operation {
        case "window.decor":
            try self.keys(arguments, [])
            var handle = DispatchQueue.main.sync { AyuBridgeWindows.state(generation).decorHandle }
            if handle == nil || access.viewReference(handle!) == nil {
                let made = try access.makeFrame()
                handle = made
                DispatchQueue.main.sync { AyuBridgeWindows.state(generation).decorHandle = made }
            }
            guard let handle, let reference = access.viewReference(handle) else { throw AyuBridgeFailure("invalid_state", "The decor view is unavailable") }
            try DispatchQueue.main.sync {
                let container = AyuBridgeOverlayContainer.of(try self.parent(access))
                let view = try access.ui.currentView(owner: owner, handle: handle, generation: generation)
                container.setDecorRoot(view, generation: generation)
                AyuBridgeWindows.state(generation).container = container
            }
            return reference
        case "window.metrics":
            try self.keys(arguments, [])
            return try DispatchQueue.main.sync {
                let parent = try self.parent(access)
                AyuBridgeKeyboard.shared.start()
                // One unit model for every length a plugin sees: `AyuBridgeDisplayUnits`.
                return AyuBridgeDisplayUnits.Window(of: parent, keyboard: AyuBridgeKeyboard.shared.overlap(in: parent)).wire
            }
        case "window.keyboard.hide":
            try self.keys(arguments, ["view"])
            let target = try access.view(arguments["view"] ?? .null)
            return try DispatchQueue.main.sync {
                .bool(self.hideKeyboard(in: try access.ui.currentView(owner: owner, handle: target.handle, generation: generation).window))
            }
        case "window.keep_screen_on":
            try self.keys(arguments, ["on"])
            guard case let .bool(on)? = arguments["on"] else { throw AyuBridgeFailure("invalid_arguments", "window.keep_screen_on takes a boolean") }
            DispatchQueue.main.sync {
                _ = AyuBridgeWindows.state(generation)
                AyuBridgeScreenWake.set(generation.uuidString + ":activity", on)
            }
            return .null
        case "window.overlay.add":
            try self.keys(arguments, ["view", "params"])
            let parameters = try AyuBridgeOverlayParameters(arguments["params"])
            let target = try access.view(arguments["view"] ?? .null)
            guard !target.parented else { throw AyuBridgeFailure("invalid_state", "An overlay view must have no parent") }
            try DispatchQueue.main.sync {
                let container = AyuBridgeOverlayContainer.of(try self.parent(access))
                let view = try access.ui.currentView(owner: owner, handle: target.handle, generation: generation)
                guard view.superview == nil else { throw AyuBridgeFailure("invalid_state", "An overlay view must have no parent") }
                guard container.overlays.filter({ $0.generation == generation }).count < 32 else {
                    throw AyuBridgeFailure("resource_limit", "Too many overlay views")
                }
                container.addOverlay(view, handle: target.handle, generation: generation, parameters: parameters)
                AyuBridgeWindows.state(generation).container = container
            }
            access.setRoot(target.handle, true)
            return .null
        case "window.overlay.update", "window.overlay.remove":
            let removing = operation == "window.overlay.remove"
            try self.keys(arguments, removing ? ["view"] : ["view", "params"])
            let parameters = removing ? nil : try AyuBridgeOverlayParameters(arguments["params"])
            let target = try access.view(arguments["view"] ?? .null)
            try DispatchQueue.main.sync {
                access.ui.flush()
                guard let container = AyuBridgeWindows.state(generation).container, let window = container.overlay(target.handle, generation: generation) else {
                    throw AyuBridgeFailure("invalid_state", "The view is not an overlay")
                }
                if let parameters { container.updateOverlay(window, parameters: parameters) } else {
                    container.removeOverlay(window)
                    if container.isEmpty { container.removeFromSuperview() }
                }
            }
            if removing { access.setRoot(target.handle, false) }
            return .null
        case "window.dialog.update":
            try self.keys(arguments, ["dialog", "window"])
            let attributes = try AyuBridgeWindowAttributes(arguments["window"])
            let token = try access.dialogToken(arguments["dialog"] ?? .null)
            DispatchQueue.main.sync {
                access.ui.flush()
                // A dialog that already left the screen has nothing to update.
                AyuBridgeWindows.dialog(generation, token: token)?.update(attributes)
            }
            return .null
        default: throw AyuBridgeFailure.unsupported(operation)
        }
    }

    /// `ui.present` of kind `dialog`: Android's `Dialog` with its decor view and window attributes.
    static func presentDialog(_ config: [String: AyuBridgeValue], access: AyuBridgeWindowAccess) throws -> AyuBridgeValue {
        guard Set(config.keys) == ["context", "view", "window", "on_event"] else { throw AyuBridgeFailure.unsupported("dialog configuration") }
        let attributes = try AyuBridgeWindowAttributes(config["window"])
        let target = try access.view(config["view"] ?? .null)
        guard !target.parented else { throw AyuBridgeFailure("invalid_state", "Dialog content must be an unparented view") }
        let events = try access.callback(config["on_event"] ?? .null)
        guard let dialogHost = access.provider as? AyuPluginDialogHost else { throw AyuBridgeFailure.unsupported("dialog host") }
        let token = UUID().uuidString
        try dialogHost.reserveDialogToken(token, pluginID: access.owner)
        let owner = access.owner, generation = access.generation, ui = access.ui, dismissed = access.dismissed
        do {
            let reference = try access.makeDialog(token)
            access.presented(token, [target.handle])
            try DispatchQueue.main.sync {
                let view = try ui.currentView(owner: owner, handle: target.handle, generation: generation)
                guard view.superview == nil else { throw AyuBridgeFailure("invalid_state", "Dialog content must not have a parent") }
                let controller = AyuBridgeWindowDialogController(attributes: attributes, content: view)
                controller.onEvent = { [weak dialogHost] event in
                    events.send([.string(event)])
                    guard event == "closed" else { return }
                    events.release()
                    dismissed(token)
                    dialogHost?.dismissBridgeDialog(token: token, pluginID: owner)
                    AyuBridgeWindows.state(generation).dialogs.removeValue(forKey: token)
                }
                AyuBridgeWindows.state(generation).dialogs[token] = AyuBridgeWindows.WeakDialog(controller: controller)
                ui.trackCustomDialog(owner: owner, controller: controller)
                do {
                    try dialogHost.presentBridgeDialog(controller, token: token, pluginID: owner)
                } catch {
                    controller.onEvent = nil
                    AyuBridgeWindows.state(generation).dialogs.removeValue(forKey: token)
                    throw error
                }
            }
            return reference
        } catch {
            events.release()
            dismissed(token)
            dialogHost.dismissBridgeDialog(token: token, pluginID: access.owner)
            throw error
        }
    }
}
