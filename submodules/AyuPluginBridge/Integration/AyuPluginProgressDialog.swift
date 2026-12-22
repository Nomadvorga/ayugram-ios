import UIKit

/// AlertDialog.java measures the padded labels before choosing a horizontal or vertical row.
@MainActor final class AyuAlertActions {
    let row = UIStackView()
    private let spacer = UIView()

    init() {
        self.row.spacing = 8
        self.row.alignment = .center
        self.row.addArrangedSubview(self.spacer)
        self.row.setCustomSpacing(0, after: self.spacer)
    }

    func add(_ button: UIButton) {
        button.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .boldSystemFont(ofSize: 16))
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let minimum = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        minimum.priority = .defaultHigh
        minimum.isActive = true
        self.row.addArrangedSubview(button)
    }

    func fit(width: CGFloat) {
        let buttons = self.row.arrangedSubviews.compactMap { $0 as? UIButton }
        guard !buttons.isEmpty, width > 0 else { return }
        let required = buttons.reduce(CGFloat(0)) { $0 + max(64, ceil($1.intrinsicContentSize.width)) }
            + CGFloat(buttons.count - 1) * 8
        let vertical = required > width
        guard vertical != (self.row.axis == .vertical) else { return }
        self.spacer.isHidden = vertical
        self.row.axis = vertical ? .vertical : .horizontal
        self.row.alignment = vertical ? .fill : .center
        self.row.spacing = vertical ? 0 : 8
    }
}

/// Android's `AlertDialog` progress styles: `ALERT_TYPE_SPINNER` (a round 56 pt box with a
/// spinner, nothing else) and `ALERT_TYPE_LOADING` (title, message, line progress, percent, buttons).
@MainActor final class AyuPluginProgressDialogController: UIViewController, UIGestureRecognizerDelegate {
    struct Button {
        let title: String
        let action: @MainActor () -> Void
    }

    let isSpinner: Bool
    /// `android.app.ProgressDialog` in `STYLE_SPINNER`: a spinner beside the message, no progress line.
    let isIndeterminate: Bool
    /// Loading style only: whether a tap outside the box cancels the dialog.
    var cancelable: Bool
    /// Spinner: any touch (Android asks "Stop loading?"). Loading: a touch outside the box while cancelable.
    var onTouch: (@MainActor () -> Void)?
    private(set) var progress: Int
    let indicator = UIActivityIndicatorView(style: .medium)
    let bar = UIProgressView(progressViewStyle: .default)
    let percent = UILabel()
    let box = UIView()
    private var titleText: String?
    private var messageText: String?
    let titleLabel = UILabel()
    let messageLabel = UILabel()
    private let buttons: [Button]
    private let actions = AyuAlertActions()

    init(spinner: Bool, indeterminate: Bool = false, title: String?, message: String?, progress: Int, cancelable: Bool, buttons: [Button]) {
        self.isSpinner = spinner; self.isIndeterminate = indeterminate; self.titleText = title; self.messageText = message
        self.progress = progress; self.cancelable = cancelable; self.buttons = buttons
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .overFullScreen
        self.modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { nil }

    func setMessage(_ text: String?) {
        self.messageText = text
        self.messageLabel.text = text
        // Android's loading dialog hides an absent message; `ProgressDialog` keeps its row.
        if !self.isIndeterminate { self.messageLabel.isHidden = text?.isEmpty != false }
    }

    /// Android's `AlertDialog.setTitle` on a dialog that is on screen.
    func setTitle(_ text: String?) {
        self.titleText = text
        self.titleLabel.text = text
        self.titleLabel.isHidden = text == nil
    }

    func setProgress(_ value: Int) {
        self.progress = value
        // Android: LineProgressView.setProgress(progress / 100f) and the text "%d%%".
        self.bar.setProgress(min(max(Float(value) / 100, 0), 1), animated: self.viewIfLoaded?.window != nil)
        self.percent.text = "\(value)%"
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Android dims behind the loading dialog only; the spinner floats over the screen.
        self.view.accessibilityViewIsModal = true
        self.view.backgroundColor = self.isSpinner ? .clear : UIColor(white: 0, alpha: 0.5)
        let tap = UITapGestureRecognizer(target: self, action: #selector(self.tapped(_:)))
        tap.delegate = self
        self.view.addGestureRecognizer(tap)
        self.box.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.box)
        let safe = self.view.safeAreaLayoutGuide
        var constraints = [self.box.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                           self.box.centerYAnchor.constraint(equalTo: safe.centerYAnchor)]
        if self.isSpinner {
            self.box.backgroundColor = .secondarySystemBackground
            self.box.layer.cornerRadius = 28
            self.indicator.style = .large
            self.indicator.translatesAutoresizingMaskIntoConstraints = false
            self.indicator.startAnimating()
            self.box.addSubview(self.indicator)
            self.box.isAccessibilityElement = true
            self.box.accessibilityLabel = "Загрузка"
            constraints += [self.box.widthAnchor.constraint(equalToConstant: 56), self.box.heightAnchor.constraint(equalToConstant: 56),
                            self.indicator.centerXAnchor.constraint(equalTo: self.box.centerXAnchor),
                            self.indicator.centerYAnchor.constraint(equalTo: self.box.centerYAnchor)]
        } else {
            self.box.backgroundColor = .systemBackground
            self.box.layer.cornerRadius = 14
            let stack = UIStackView()
            stack.axis = .vertical; stack.spacing = 12; stack.alignment = .fill
            stack.translatesAutoresizingMaskIntoConstraints = false
            self.titleLabel.text = self.titleText; self.titleLabel.isHidden = self.titleText == nil
            self.titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .boldSystemFont(ofSize: 20))
            self.titleLabel.adjustsFontForContentSizeCategory = true
            self.titleLabel.accessibilityTraits.insert(.header)
            self.titleLabel.numberOfLines = 0; self.titleLabel.textColor = .label
            stack.addArrangedSubview(self.titleLabel)
            self.messageLabel.text = self.messageText
            self.messageLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16))
            self.messageLabel.adjustsFontForContentSizeCategory = true
            self.messageLabel.numberOfLines = 0; self.messageLabel.textColor = .label
            if self.isIndeterminate {
                let row = UIStackView(arrangedSubviews: [self.indicator, self.messageLabel])
                row.axis = .horizontal; row.spacing = 16; row.alignment = .center
                self.indicator.setContentHuggingPriority(.required, for: .horizontal)
                self.indicator.startAnimating()
                stack.addArrangedSubview(row)
            } else {
                self.messageLabel.isHidden = self.messageText?.isEmpty != false
                stack.addArrangedSubview(self.messageLabel)
                stack.setCustomSpacing(20, after: self.messageLabel)
                self.percent.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .boldSystemFont(ofSize: 14))
                self.percent.adjustsFontForContentSizeCategory = true
                self.percent.textColor = .secondaryLabel
                self.bar.isAccessibilityElement = false // The percent label reads the same value.
                self.percent.accessibilityTraits.insert(.updatesFrequently)
                stack.addArrangedSubview(self.bar); stack.addArrangedSubview(self.percent)
                stack.setCustomSpacing(4, after: self.bar)
            }
            if !self.buttons.isEmpty {
                for (index, button) in self.buttons.enumerated() {
                    let control = UIButton(type: .system)
                    control.setTitle(button.title, for: .normal)
                    control.tag = index
                    control.addTarget(self, action: #selector(self.pressed(_:)), for: .touchUpInside)
                    self.actions.add(control)
                }
                stack.addArrangedSubview(self.actions.row)
            }
            let scroll = UIScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            self.box.clipsToBounds = true
            self.box.addSubview(scroll)
            scroll.addSubview(stack)
            let width = self.box.widthAnchor.constraint(equalToConstant: AyuBridgeDialogViewController.maximumWidth)
            width.priority = UILayoutPriority(999)
            let height = scroll.frameLayoutGuide.heightAnchor.constraint(equalTo: scroll.contentLayoutGuide.heightAnchor)
            height.priority = .defaultLow
            constraints += [width, height,
                            self.box.widthAnchor.constraint(lessThanOrEqualToConstant: AyuBridgeDialogViewController.maximumWidth),
                            self.box.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -AyuBridgeDialogViewController.screenMargin),
                            self.box.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -48),
                            scroll.leadingAnchor.constraint(equalTo: self.box.leadingAnchor),
                            scroll.trailingAnchor.constraint(equalTo: self.box.trailingAnchor),
                            scroll.topAnchor.constraint(equalTo: self.box.topAnchor),
                            scroll.bottomAnchor.constraint(equalTo: self.box.bottomAnchor),
                            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
                            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
                            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
                            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
                            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16)]
        }
        NSLayoutConstraint.activate(constraints)
        self.setProgress(self.progress)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = self.view.safeAreaLayoutGuide.layoutFrame.width - AyuBridgeDialogViewController.screenMargin
        self.actions.fit(width: min(width, AyuBridgeDialogViewController.maximumWidth) - 48)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        self.isSpinner || !self.box.frame.contains(touch.location(in: self.view))
    }

    override func accessibilityPerformEscape() -> Bool {
        guard !self.isSpinner, self.cancelable, let onTouch = self.onTouch,
              !self.isBeingDismissed, self.presentedViewController == nil else { return false }
        onTouch()
        return true
    }

    @objc func pressed(_ sender: UIButton) {
        guard self.buttons.indices.contains(sender.tag) else { return }
        self.buttons[sender.tag].action()
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        self.touched(inside: self.box.frame.contains(recognizer.location(in: self.view)))
    }

    func touched(inside: Bool) {
        if self.isSpinner || (!inside && self.cancelable) { self.onTouch?() }
    }
}
