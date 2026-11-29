import UIKit

/// How many lines an `EditText` edits. Android's is multi-line until an input type or
/// `setSingleLine(true)` says otherwise; the bridge shows a single-line `UITextField` until a
/// plugin asks for more than one line, and a text view from then on.
enum AyuBridgeInputLineMode: Equatable, Sendable {
    case unspecified
    case single
    case multiple

    static let multilineFlag: Int64 = 0x2_0000

    /// The mode `method` leaves an `EditText` of mode `current` in; nil when it does not change it.
    static func after(_ method: String, _ arguments: [AyuBridgeValue], current: AyuBridgeInputLineMode) -> AyuBridgeInputLineMode? {
        switch method {
        case "setInputType":
            guard let flags = arguments.first?.integer else { return nil }
            return flags & Self.multilineFlag != 0 ? .multiple : .single
        case "setSingleLine":
            guard let value = arguments.first else { return nil }
            if let single = value.bool { return single ? .single : .multiple }
            guard let number = value.number, number == 0 || number == 1 else { return nil }
            return number == 1 ? .single : .multiple
        case "setMinLines", "setMaxLines":
            // Only a field nobody made single-line: it then wraps as Android's default does.
            guard current == .unspecified, let lines = arguments.first?.number, lines > 1 else { return nil }
            return .multiple
        default:
            return nil
        }
    }
}

/// The editor of a multi-line `EditText`: wraps, grows with its text between the minimum and
/// maximum line counts and scrolls beyond the maximum.
@MainActor final class AyuBridgeMultilineInput: UITextView {
    private let placeholder = UILabel()
    /// The `EditTextBoldCursor` settings of this editor, when it is one.
    weak var caretSource: AyuBridgeBoldCursorField?

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        if AyuBridgeView.holdsMarkedText(markedText, in: self) { return }
        super.setMarkedText(markedText, selectedRange: selectedRange)
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        self.backgroundColor = .clear
        self.textContainerInset = .zero
        self.textContainer.lineFragmentPadding = 0
        self.autocorrectionType = .no
        self.autocapitalizationType = .none
        self.showsHorizontalScrollIndicator = false
        self.placeholder.numberOfLines = 0
        self.placeholder.isUserInteractionEnabled = false
        self.addSubview(self.placeholder)
    }

    required init?(coder: NSCoder) { nil }

    var lineHeight: CGFloat { (self.font ?? .systemFont(ofSize: 14)).lineHeight }

    override var text: String! { didSet { self.textChanged() } }
    override var font: UIFont? { didSet { self.placeholder.font = self.font } }
    override var textAlignment: NSTextAlignment { didSet { self.placeholder.textAlignment = self.textAlignment } }

    func setPlaceholder(_ text: String?, color: UIColor) {
        self.placeholder.text = text
        self.placeholder.textColor = color
        self.setNeedsLayout()
    }

    var placeholderText: String? { self.placeholder.text }

    /// After any change of the text, the user's included.
    func textChanged() {
        self.placeholder.isHidden = !(self.text ?? "").isEmpty
    }

    /// The height `width` points of text need, bounded by the line counts (`maximum` nil = unbounded).
    func fittingHeight(width: CGFloat, minimumLines: Int, maximumLines: Int?) -> CGFloat {
        let limit = CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)
        var height = (self.text ?? "").isEmpty ? self.lineHeight : self.sizeThatFits(limit).height
        if let maximumLines { height = min(height, CGFloat(maximumLines) * self.lineHeight) }
        return ceil(max(height, CGFloat(max(minimumLines, 1)) * self.lineHeight))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = self.placeholder.sizeThatFits(CGSize(width: self.bounds.width, height: .greatestFiniteMagnitude))
        self.placeholder.frame = CGRect(x: 0, y: 0, width: self.bounds.width, height: size.height)
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
        let rect = super.caretRect(for: position)
        guard let source = self.caretSource else { return rect }
        let top = (rect.midY).rounded(.down) - (source.cursorSize / 2).rounded(.down)
        return CGRect(x: rect.minX, y: top, width: source.cursorWidth, height: source.cursorSize)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { self.caretSource?.setLineActive(true, animated: self.window != nil) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { self.caretSource?.setLineActive(false, animated: self.window != nil) }
        return resigned
    }
}
