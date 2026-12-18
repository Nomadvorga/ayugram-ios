import CoreImage
import Foundation
import UIKit

/// A bridge-owned modal that can show a bulletin over itself (a bulletin of the screen below would be covered).
@MainActor protocol AyuBridgeModal: UIViewController {
    func showBulletin(text: String, style: String)
    /// On its way off the screen: still presented, no longer the place for a bulletin.
    var isLeaving: Bool { get }
    /// The plugin closed this dialog while another one is shown over it. Android removes it and leaves the upper
    /// one; UIKit would take the upper one along. So the dialog only disappears and reports that it is gone (its
    /// listeners, its content view free to be shown again), and stays in the chain as the invisible presenter of
    /// what is above until the host dismisses it.
    func closeUnderModal()
}

extension AyuBridgeDialogViewController: AyuBridgeModal {
    var isLeaving: Bool { self.closedUnderModal }
}

/// What `ui.present {kind: "sheet"}` describes: Telegram's `BottomSheet` as the SDK configured it.
struct AyuBridgeSheetConfiguration: Sendable, Equatable {
    /// `QRCodeBottomSheet`: the code of `link`, the help text and the share buttons.
    struct QRCode: Sendable, Equatable {
        let link: String
        let help: String
        let shareTitle: String
        /// Present for `includeShareLink`.
        let shareLinkTitle: String?
    }

    var title: String?
    var bigTitle = false
    /// `setItems`: a null entry is skipped and keeps its index.
    var items: [String?] = []
    var qr: QRCode?
    var applyTopPadding = true
    var applyBottomPadding = true
    var dimBehind = true
    /// `setDimBehindAlpha`, 0 to 255; Android's default is 51.
    var dimAlpha: Int64 = 51
    var dismissWithSwipe = true
    var dismissWithTouchOutside = true
    /// ARGB colours of the app theme, as the SDK read them; nil keeps the system colour.
    var background: Int64?
    var titleColor: Int64?
    var textColor: Int64?
    var secondaryTextColor: Int64?
    var accent: Int64?
    var accentText: Int64?

    static let keys: Set<String> = ["context", "view", "title", "big_title", "items", "on_item", "qr", "apply_top_padding", "apply_bottom_padding",
                                    "dim", "dim_alpha", "swipe_dismiss", "outside_dismiss", "on_dismiss", "background", "title_color", "text_color",
                                    "secondary_text_color", "accent", "accent_text"]
    static let maximumItems = 64

    init() {}

    init(_ config: [String: AyuBridgeValue]) throws {
        guard Set(config.keys).isSubset(of: Self.keys) else { throw AyuBridgeFailure.unsupported("sheet configuration") }
        func flag(_ key: String, _ fallback: Bool) throws -> Bool {
            guard let value = config[key] else { return fallback }
            guard let flag = value.bool else { throw AyuBridgeFailure("invalid_arguments", "Sheet " + key + " is a boolean") }
            return flag
        }
        func text(_ value: AyuBridgeValue?, _ limit: Int, _ what: String) throws -> String? {
            guard let value, value != .null else { return nil }
            guard let text = value.string, text.utf8.count <= limit else { throw AyuBridgeFailure("invalid_arguments", "Invalid sheet " + what) }
            return text
        }
        func color(_ key: String) throws -> Int64? {
            guard let value = config[key], value != .null else { return nil }
            guard let color = value.integer, Int32(exactly: color) != nil || UInt32(exactly: color) != nil else {
                throw AyuBridgeFailure("invalid_arguments", "Sheet " + key + " is a colour")
            }
            return Int64(UInt32(truncatingIfNeeded: color))
        }
        self.title = try text(config["title"], 1024, "title")
        self.bigTitle = try flag("big_title", false)
        if let items = config["items"], items != .null {
            guard let list = items.array, !list.isEmpty, list.count <= Self.maximumItems else { throw AyuBridgeFailure("invalid_arguments", "Invalid sheet items") }
            self.items = try list.map { try text($0, 1024, "item") }
        }
        if let qr = config["qr"], qr != .null {
            guard let fields = qr.object, Set(fields.keys).isSubset(of: ["link", "help", "share_title", "share_link_title"]),
                  let link = try text(fields["link"], 2048, "QR link"), !link.isEmpty,
                  let shareTitle = try text(fields["share_title"], 256, "QR button"), !shareTitle.isEmpty else {
                throw AyuBridgeFailure("invalid_arguments", "Invalid sheet QR code")
            }
            self.qr = QRCode(link: link, help: try text(fields["help"], 4096, "QR help") ?? "", shareTitle: shareTitle,
                             shareLinkTitle: try text(fields["share_link_title"], 256, "QR button"))
        }
        let contents = [config["view"].map { $0 != .null } ?? false, !self.items.isEmpty, self.qr != nil].filter { $0 }.count
        guard contents <= 1 else { throw AyuBridgeFailure("invalid_arguments", "A sheet shows a view, items or a QR code") }
        guard contents == 1 || self.title != nil else { throw AyuBridgeFailure("invalid_arguments", "A sheet needs a title or content") }
        guard config["on_item"] == nil || config["on_item"] == .null || !self.items.isEmpty else {
            throw AyuBridgeFailure("invalid_arguments", "Sheet on_item needs items")
        }
        self.applyTopPadding = try flag("apply_top_padding", true)
        self.applyBottomPadding = try flag("apply_bottom_padding", true)
        self.dimBehind = try flag("dim", true)
        if let alpha = config["dim_alpha"] {
            guard let value = alpha.integer, (0...255).contains(value) else { throw AyuBridgeFailure("invalid_arguments", "Sheet dim_alpha is 0 to 255") }
            self.dimAlpha = value
        }
        self.dismissWithSwipe = try flag("swipe_dismiss", true)
        self.dismissWithTouchOutside = try flag("outside_dismiss", true)
        self.background = try color("background")
        self.titleColor = try color("title_color")
        self.textColor = try color("text_color")
        self.secondaryTextColor = try color("secondary_text_color")
        self.accent = try color("accent")
        self.accentText = try color("accent_text")
    }
}

enum AyuBridgeQRCode {
    /// White modules kept around the code. Android draws the code to the edge of a white rounded
    /// square; here the square's corners would cut the finder patterns and a dark sheet would touch them.
    static let quietZone: CGFloat = 2

    /// The QR code of `text` (error correction M, as Android asks ZXing) on white, about `side` pixels wide.
    static func image(_ text: String, side: CGFloat = 768) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        // CoreImage adds one module of quiet zone on every side.
        let modules = output.extent.insetBy(dx: 1, dy: 1)
        guard modules.width >= 21 else { return nil }
        let scale = max(1, floor(side / (modules.width + self.quietZone * 2)))
        let scaled = output.cropped(to: modules).samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // Let Core Image choose an available renderer, including on simulator runtimes
        // that cannot rasterize this generator with the software renderer.
        guard let code = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        let margin = self.quietZone * scale
        let canvas = CGSize(width: CGFloat(code.width) + margin * 2, height: CGFloat(code.height) + margin * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: canvas))
            context.cgContext.interpolationQuality = .none
            UIImage(cgImage: code).draw(in: CGRect(x: margin, y: margin, width: CGFloat(code.width), height: CGFloat(code.height)))
        }
    }
}

/// Telegram's `BottomSheet` on iOS: a card that rises from the bottom edge over a dimmed screen,
/// as tall as its content (title, then a plugin view, item rows or a QR code) and never taller
/// than the screen, where the content scrolls. A tap outside or a swipe down closes it unless
/// the plugin switched that off.
@MainActor final class AyuBridgeSheetViewController: UIViewController, AyuBridgeModal, UIGestureRecognizerDelegate, UIViewControllerTransitioningDelegate {
    let configuration: AyuBridgeSheetConfiguration
    private let content: AyuBridgeView?
    /// Runs once, when the sheet is gone for whatever reason.
    var onDismiss: (() -> Void)?
    /// Runs before `onDismiss` when a row closed the sheet.
    var onItem: ((Int) -> Void)?

    private let dimView = UIView()
    let card = UIView()
    private let grabber = UIView()
    private var titleLabel: UILabel?
    let scroll = UIScrollView()
    private var rows: [UIButton] = []
    private var qrViews: (image: UIImageView, help: UILabel?, share: UIButton, shareLink: UIButton?)?
    private var bulletin: UIView?
    private var closing = false
    private var finished = false
    /// The sheet this one was opened over (Android stacks dialogs), and whether this one already
    /// closed under a sheet opened over it: it then stays as that sheet's invisible presenter.
    private weak var sheetBelow: AyuBridgeSheetViewController?
    private var closedUnderSheet = false
    var isLeaving: Bool { self.closing }
    private var pendingItem: Int?
    private var appeared = false
    private var dragOffset: CGFloat = 0
    #if targetEnvironment(simulator)
    /// UIKit installs its coordinator as presentation begins, after `present` can return.
    private(set) var presentationTransitionDuration: TimeInterval?
    #endif

    static let cornerRadius: CGFloat = 14
    static let titleHeight: CGFloat = 48
    static let rowHeight: CGFloat = 48
    /// Tablets and landscape: Android keeps the sheet as wide as the shorter screen side.
    static let maximumWidth: CGFloat = 480

    init(configuration: AyuBridgeSheetConfiguration, content: AyuBridgeView?) {
        self.configuration = configuration
        self.content = content
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .overFullScreen
        self.transitioningDelegate = self
    }
    required init?(coder: NSCoder) { return nil }

    private static func color(_ argb: Int64?, _ fallback: UIColor) -> UIColor {
        guard let argb else { return fallback }
        let bits = UInt32(truncatingIfNeeded: argb)
        return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
    }

    /// Visible on the sheet's own colour: a theme may give a dark sheet in a light system appearance.
    private var grabberColor: UIColor {
        guard let argb = self.configuration.background else { return UIColor.label.withAlphaComponent(0.18) }
        let bits = UInt32(truncatingIfNeeded: argb)
        let luminance = (0.299 * Double((bits >> 16) & 255) + 0.587 * Double((bits >> 8) & 255) + 0.114 * Double(bits & 255)) / 255
        return luminance < 0.5 ? UIColor.white.withAlphaComponent(0.3) : UIColor.black.withAlphaComponent(0.18)
    }

    private var textColor: UIColor { Self.color(self.configuration.textColor, .label) }
    private var secondaryTextColor: UIColor { Self.color(self.configuration.secondaryTextColor, .secondaryLabel) }
    private var accent: UIColor { Self.color(self.configuration.accent, .systemBlue) }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .clear
        self.dimView.backgroundColor = UIColor.black.withAlphaComponent(self.configuration.dimBehind ? CGFloat(self.configuration.dimAlpha) / 255 : 0)
        self.view.addSubview(self.dimView)
        if self.configuration.dismissWithTouchOutside {
            self.dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.outsideTapped)))
        }
        self.dimView.isAccessibilityElement = self.configuration.dismissWithTouchOutside
        self.dimView.accessibilityTraits = .button
        self.dimView.accessibilityLabel = Bundle(for: UIViewController.self).localizedString(forKey: "Close", value: "Close", table: nil)

        self.card.backgroundColor = Self.color(self.configuration.background, .systemBackground)
        self.card.layer.cornerRadius = Self.cornerRadius
        self.card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        self.card.clipsToBounds = true
        self.view.addSubview(self.card)

        if let title = self.configuration.title {
            let label = UILabel()
            label.text = title
            // Android: 20sp bold in the text colour for a big title, else 16sp in the gray one.
            label.font = self.configuration.bigTitle ? .systemFont(ofSize: 20, weight: .semibold) : .systemFont(ofSize: 16)
            label.textColor = Self.color(self.configuration.titleColor, self.configuration.bigTitle ? .label : .secondaryLabel)
            label.lineBreakMode = .byTruncatingMiddle
            label.accessibilityTraits = .header
            self.card.addSubview(label)
            self.titleLabel = label
        }

        self.scroll.alwaysBounceVertical = false
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.card.addSubview(self.scroll)
        if let content = self.content {
            content.translatesAutoresizingMaskIntoConstraints = true
            content.autoresizingMask = []
            self.scroll.addSubview(content)
            content.onRootLayoutInvalidated = { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
        }
        for (index, item) in self.configuration.items.enumerated() {
            guard let item else { continue }
            let row = UIButton(type: .system)
            row.setTitle(item, for: .normal)
            row.setTitleColor(self.textColor, for: .normal)
            row.titleLabel?.font = .systemFont(ofSize: 16)
            row.titleLabel?.lineBreakMode = .byTruncatingTail
            row.contentHorizontalAlignment = .leading
            row.tag = index
            row.addAction(UIAction { [weak self] _ in self?.close(item: index) }, for: .touchUpInside)
            self.scroll.addSubview(row)
            self.rows.append(row)
        }
        if let qr = self.configuration.qr { self.buildQRCode(qr) }

        if self.configuration.dismissWithSwipe {
            self.grabber.backgroundColor = self.grabberColor
            self.grabber.layer.cornerRadius = 2.5
            self.grabber.isUserInteractionEnabled = false
            self.card.addSubview(self.grabber)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(self.dragged(_:)))
            pan.delegate = self
            self.card.addGestureRecognizer(pan)
        }
    }

    private func buildQRCode(_ qr: AyuBridgeSheetConfiguration.QRCode) {
        let image = UIImageView(image: AyuBridgeQRCode.image(qr.link))
        image.backgroundColor = .white
        image.layer.cornerRadius = 12
        image.clipsToBounds = true
        image.layer.magnificationFilter = .nearest
        image.isAccessibilityElement = true
        image.accessibilityLabel = qr.link
        self.scroll.addSubview(image)
        var help: UILabel?
        if !qr.help.isEmpty {
            let label = UILabel()
            label.text = qr.help
            label.font = .systemFont(ofSize: 14)
            label.textColor = self.secondaryTextColor
            label.textAlignment = .center
            label.numberOfLines = 0
            self.scroll.addSubview(label)
            help = label
        }
        let share = UIButton(type: .system)
        share.setTitle(qr.shareTitle, for: .normal)
        share.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        share.setTitleColor(Self.color(self.configuration.accentText, .white), for: .normal)
        share.backgroundColor = self.accent
        share.layer.cornerRadius = 24
        share.addAction(UIAction { [weak self, weak share] _ in
            guard let self, let picture = image.image else { return }
            self.share([picture], from: share)
        }, for: .touchUpInside)
        self.scroll.addSubview(share)
        var shareLink: UIButton?
        if let title = qr.shareLinkTitle {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 14)
            button.setTitleColor(self.accent, for: .normal)
            button.addAction(UIAction { [weak self, weak button] _ in self?.share([qr.link], from: button) }, for: .touchUpInside)
            self.scroll.addSubview(button)
            shareLink = button
        }
        self.qrViews = (image, help, share, shareLink)
    }

    private func share(_ items: [Any], from source: UIView?) {
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = source ?? self.card
        if let source { activity.popoverPresentationController?.sourceRect = source.bounds }
        self.present(activity, animated: true)
    }

    // MARK: Layout

    /// Height of the content at `width`, laying it out inside the scroll view.
    private func layoutContent(width: CGFloat) -> CGFloat {
        if let content = self.content {
            // Android adds the custom view MATCH_PARENT by WRAP_CONTENT.
            let size = AyuBridgeDialogViewController.contentSize(of: content, width: width)
            if content.frame != CGRect(origin: .zero, size: size) { content.frame = CGRect(origin: .zero, size: size) }
            return size.height
        }
        if !self.rows.isEmpty {
            for (position, row) in self.rows.enumerated() {
                row.frame = CGRect(x: 0, y: CGFloat(position) * Self.rowHeight, width: width, height: Self.rowHeight)
                var insets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
                if self.configuration.bigTitle { insets.left = 21; insets.right = 21 }
                (row as AyuBridgeSheetRowInsets).setSheetInsets(insets)
            }
            return CGFloat(self.rows.count) * Self.rowHeight
        }
        if let qr = self.qrViews {
            // `QRCodeBottomSheet`: 16 above a 220dp code, the help text, a 48dp button and the optional link button.
            var y: CGFloat = 16
            let side = min(220, width - 60)
            qr.image.frame = CGRect(x: (width - side) / 2, y: y, width: side, height: side)
            y += side
            if let help = qr.help {
                let fit = help.sizeThatFits(CGSize(width: width - 80, height: .greatestFiniteMagnitude))
                help.frame = CGRect(x: 40, y: y + 8, width: width - 80, height: ceil(fit.height))
                y += 8 + ceil(fit.height) + 8
            }
            qr.share.frame = CGRect(x: 16, y: y + 15, width: width - 32, height: 48)
            y += 15 + 48 + 3
            if let link = qr.shareLink {
                link.frame = CGRect(x: 16, y: y + 3, width: width - 32, height: 48)
                y += 3 + 48 + 16
            }
            return y
        }
        return 0
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = self.view.bounds, safe = self.view.safeAreaInsets
        self.dimView.frame = bounds
        let width = min(bounds.width - safe.left - safe.right, Self.maximumWidth)
        let top: CGFloat = self.configuration.applyTopPadding ? 8 : 0
        let bottom: CGFloat = (self.configuration.applyBottomPadding ? 8 : 0) + safe.bottom
        let titleHeight: CGFloat = self.titleLabel == nil ? 0 : Self.titleHeight
        let contentHeight = self.layoutContent(width: width)
        let chrome = top + titleHeight + bottom
        // The sheet stays below the status bar; taller content scrolls.
        let available = max(0, bounds.height - safe.top - 8 - chrome)
        let visible = min(contentHeight, available)
        let height = chrome + visible
        let transform = self.card.transform
        self.card.transform = .identity
        self.card.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - height, width: width, height: height)
        self.card.transform = transform
        let inset: CGFloat = self.configuration.bigTitle ? 21 : 16
        self.titleLabel?.frame = CGRect(x: inset, y: top, width: max(0, width - inset * 2), height: Self.titleHeight)
        self.scroll.frame = CGRect(x: 0, y: top + titleHeight, width: width, height: visible)
        let contentSize = CGSize(width: width, height: contentHeight)
        if self.scroll.contentSize != contentSize { self.scroll.contentSize = contentSize }
        self.scroll.isScrollEnabled = contentHeight > visible + 0.5
        self.grabber.frame = CGRect(x: (width - 36) / 2, y: 5, width: 36, height: 5)
        self.card.bringSubviewToFront(self.grabber)
        // A measured height can change the content's own layout once (text wrapping); settle it now.
        self.content?.layoutIfNeeded()
        if let bulletin = self.bulletin { self.layoutBulletin(bulletin) }
    }

    // MARK: Appearing and closing

    /// Own the duration rather than inheriting UIKit's runtime-dependent modal fade.
    /// Dimming and the complete card share one transition, including its cancellation.
    @MainActor private final class PresentationAnimator: NSObject, UIViewControllerAnimatedTransitioning {
        func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
            transitionContext?.isAnimated == false ? 0 : 0.35
        }

        func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
            guard let sheet = transitionContext.viewController(forKey: .to) as? AyuBridgeSheetViewController,
                  let view = transitionContext.view(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            view.frame = transitionContext.finalFrame(for: sheet)
            transitionContext.containerView.addSubview(view)
            view.layoutIfNeeded()
            view.alpha = 0
            sheet.card.transform = CGAffineTransform(translationX: 0, y: sheet.card.bounds.height)
            UIView.animate(withDuration: self.transitionDuration(using: transitionContext), delay: 0, options: [.curveEaseInOut], animations: {
                view.alpha = 1
                sheet.card.transform = .identity
            }, completion: { _ in
                let completed = !transitionContext.transitionWasCancelled
                view.alpha = 1
                sheet.card.transform = .identity
                if !completed { view.removeFromSuperview() }
                transitionContext.completeTransition(completed)
            })
        }
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        PresentationAnimator()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !self.appeared else { return }
        #if targetEnvironment(simulator)
        self.presentationTransitionDuration = self.transitionCoordinator?.transitionDuration
        #endif
        self.appeared = true
        self.sheetBelow = self.presentingViewController as? AyuBridgeSheetViewController
        self.view.layoutIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covered by a full-screen presentation of its own is not gone.
        if self.closing || self.isBeingDismissed || self.presentingViewController == nil { self.finish() }
    }

    /// The host removes a dialog with `dismiss(animated: false)`; the card still leaves downwards.
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if let upper = self.presentedViewController as? AyuBridgeSheetViewController, !upper.isLeaving, !self.closing {
            // Android closes a dialog under another one and leaves the upper one. UIKit would take
            // the upper sheet along, so this one only disappears and waits for it (`sheetAboveFinished`).
            self.closeUnderModal()
            completion?()
            return
        }
        if self.presentedViewController != nil, !self.closing {
            // Something of its own is on top (the share sheet): that goes first, then the sheet.
            super.dismiss(animated: false) { [weak self] in self?.dismiss(animated: flag, completion: completion) }
            return
        }
        guard !self.closing else { super.dismiss(animated: flag, completion: completion); return }
        self.closing = true
        self.slideOut { self.leave(completion) }
    }

    func closeUnderModal() {
        guard !self.closing else { return }
        self.closing = true
        self.closedUnderSheet = true
        UIView.animate(withDuration: 0.2, animations: { self.card.alpha = 0; self.dimView.alpha = 0 }, completion: { _ in
            // Nothing of it is left to see or to touch while it waits for what is above it.
            if self.closedUnderSheet { self.viewIfLoaded?.isHidden = true }
        })
        self.finish()
    }

    private func leave(_ completion: (() -> Void)?) {
        super.dismiss(animated: false, completion: completion)
        self.finish()
        let below = self.sheetBelow
        DispatchQueue.main.async { below?.sheetAboveFinished() }
    }

    private func sheetAboveFinished() {
        guard self.closedUnderSheet, self.presentedViewController == nil || self.presentedViewController?.isBeingDismissed == true else { return }
        self.closedUnderSheet = false
        super.dismiss(animated: false, completion: nil)
    }

    /// A bulletin shown over the sheet outlives it: it moves to the screen below, where the screen's own bulletins sit.
    private func handOverBulletin() {
        guard let bulletin = self.bulletin, let below = self.presentingViewController?.view, below.window != nil else {
            self.bulletin?.alpha = 0
            return
        }
        self.bulletin = nil
        let frame = self.view.convert(bulletin.frame, to: below)
        below.addSubview(bulletin)
        bulletin.frame = frame
        bulletin.frame.origin.y = below.bounds.height - below.safeAreaInsets.bottom - 12 - frame.height
    }

    private func slideOut(_ completion: @escaping () -> Void) {
        guard self.viewIfLoaded?.window != nil else { completion(); return }
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
            self.card.transform = CGAffineTransform(translationX: 0, y: self.card.bounds.height)
            self.dimView.alpha = 0
            self.handOverBulletin()
        }, completion: { _ in completion() })
    }

    /// The user closed the sheet: outside tap, swipe, or the row `item`.
    func close(item: Int? = nil) {
        guard !self.closing else { return }
        self.closing = true
        self.pendingItem = item
        self.slideOut { self.leave(nil) }
    }

    private func finish() {
        guard !self.finished else { return }
        self.finished = true
        // The plugin may show the same view again.
        self.content?.onRootLayoutInvalidated = nil
        self.content?.removeFromSuperview()
        if let item = self.pendingItem { self.onItem?(item) }
        self.onDismiss?()
        self.onItem = nil
        self.onDismiss = nil
    }

    @objc private func outsideTapped() { self.close() }

    @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
        let offset = max(0, recognizer.translation(in: self.view).y)
        switch recognizer.state {
        case .changed:
            self.dragOffset = offset
            self.card.transform = CGAffineTransform(translationX: 0, y: offset)
        case .ended, .cancelled:
            let velocity = recognizer.velocity(in: self.view).y
            if recognizer.state == .ended, offset > min(120, self.card.bounds.height / 3) || velocity > 900 {
                self.close()
            } else {
                UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.beginFromCurrentState]) {
                    self.card.transform = .identity
                }
            }
            self.dragOffset = 0
        default: break
        }
    }

    /// A swipe closes the sheet only where nothing else scrolls: wheels, scroll views and sliders keep their touches.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== self.card {
            if current is UIPickerView || current is UIControl || current is UITextView { return false }
            if let scrolling = current as? UIScrollView, scrolling.isScrollEnabled, scrolling.contentSize.height > scrolling.bounds.height + 0.5 || scrolling.contentSize.width > scrolling.bounds.width + 0.5 { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self.view)
        return velocity.y > abs(velocity.x)
    }

    override func accessibilityPerformEscape() -> Bool {
        guard self.configuration.dismissWithTouchOutside || self.configuration.dismissWithSwipe else { return false }
        self.close()
        return true
    }

    // MARK: Bulletin

    private func layoutBulletin(_ bulletin: UIView) {
        let width = self.card.frame.width - 32
        let fit = bulletin.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude))
        let height = ceil(fit.height) + 20
        // Android shows a sheet's bulletins just above the sheet.
        let y = max(self.view.safeAreaInsets.top + 8, self.card.frame.minY - height - 8)
        bulletin.frame = CGRect(x: self.card.frame.minX + 16, y: y, width: width, height: height)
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

/// `UIButton.contentEdgeInsets` without its deprecation warning (the bridge supports iOS 15).
private protocol AyuBridgeSheetRowInsets {
    func setSheetInsets(_ insets: UIEdgeInsets)
}

extension UIButton: AyuBridgeSheetRowInsets {
    @available(iOS, deprecated: 15.0)
    fileprivate func setSheetInsets(_ insets: UIEdgeInsets) { self.contentEdgeInsets = insets }
}

extension AyuBridgeUI {
    /// The sheet for a configuration and, when it shows one, the unparented view `handle`.
    @MainActor func makeSheet(owner: String, generation: UUID, handle: String?, configuration: AyuBridgeSheetConfiguration) throws -> AyuBridgeSheetViewController {
        var content: AyuBridgeView?
        if let handle {
            let view = try self.currentView(owner: owner, handle: handle, generation: generation)
            guard view.superview == nil else { throw AyuBridgeFailure("invalid_state", "Sheet content must not have a parent") }
            content = view
        }
        return AyuBridgeSheetViewController(configuration: configuration, content: content)
    }
}
