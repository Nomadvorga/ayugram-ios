import Foundation
import UIKit

/// The length limit of a plugin's `EditText` settings row, as Android's cell enforces it
/// (`PluginEditTextCell`: an `InputFilter.LengthFilter` while typing and `substring(0, maxLength)`
/// when the value is saved). Lengths are UTF-16 units, as in Java.
enum AyuPluginSettingsTextLimit {
    /// The limit of `row`, nil when it has none: only an `EditText` row carries `max_length`, and
    /// zero or less means no limit, as on Android.
    static func limit(_ row: AyuPluginSetting) -> Int? {
        guard row.type == "Input", let limit = row.descriptor["max_length"].integer, limit > 0 else { return nil }
        return Int(clamping: limit)
    }

    /// `InputFilter.LengthFilter.filter`: what of `replacement` may replace `range` of `current`.
    /// The whole replacement when it fits; otherwise its longest prefix that fits, never ending
    /// in the first half of a surrogate pair; an empty string when nothing fits.
    static func accepted(_ replacement: String, replacing range: NSRange, in current: String, limit: Int?) -> String {
        guard let limit else { return replacement }
        let text = current as NSString, incoming = replacement as NSString
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location else { return "" }
        var keep = limit - (text.length - range.length)
        if keep <= 0 { return "" }
        if keep >= incoming.length { return replacement }
        if UTF16.isLeadSurrogate(incoming.character(at: keep - 1)) {
            keep -= 1
            if keep == 0 { return "" }
        }
        return incoming.substring(to: keep)
    }

    /// The value Android stores: at most `limit` units of `text` (never half a surrogate pair).
    static func stored(_ text: String, limit: Int?) -> String {
        accepted(text, replacing: NSRange(location: 0, length: 0), in: "", limit: limit)
    }

    /// The counter under a limited field: units used and allowed.
    static func counter(_ text: String, limit: Int) -> String {
        "\((text as NSString).length) / \(limit)"
    }
}

/// The delegate of the alert's one-line field of a limited `EditText` row.
@MainActor final class AyuPluginSettingsLengthFilter: NSObject, UITextFieldDelegate {
    let limit: Int?
    init(limit: Int?) { self.limit = limit }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        // An input method composes in place; its text is cut when it commits (`editingChanged`).
        guard self.limit != nil, textField.markedTextRange == nil else { return true }
        let current = textField.text ?? ""
        let accepted = AyuPluginSettingsTextLimit.accepted(string, replacing: range, in: current, limit: self.limit)
        if accepted == string { return true }
        guard !accepted.isEmpty, let start = textField.position(from: textField.beginningOfDocument, offset: range.location),
              let end = textField.position(from: start, offset: range.length), let replaced = textField.textRange(from: start, to: end) else { return false }
        textField.replace(replaced, withText: accepted)
        return false
    }

    @objc func editingChanged(_ textField: UITextField) {
        guard self.limit != nil, textField.markedTextRange == nil, let text = textField.text else { return }
        let stored = AyuPluginSettingsTextLimit.stored(text, limit: self.limit)
        if stored != text { textField.text = stored }
    }
}

/// The editor page of a multi-line `EditText` settings row: Android edits such a row in place, in a
/// field that grows with its lines. Save stores the text and returns to the settings page.
@MainActor final class AyuPluginSettingsTextEditorViewController: UIViewController, UITextViewDelegate {
    let textView = UITextView()
    let placeholder = UILabel()
    let counter = UILabel()
    private let limit: Int?
    private let save: (String, @escaping (Bool) -> Void) -> Void

    /// `save(text, done)` stores the text and calls `done(stored)` on main.
    init(title: String, hint: String, text: String, limit: Int?, isSecret: Bool = false, save: @escaping (String, @escaping (Bool) -> Void) -> Void) {
        self.limit = limit.flatMap { $0 > 0 ? $0 : nil }
        self.save = save
        super.init(nibName: nil, bundle: nil)
        self.title = title
        self.textView.isSecureTextEntry = isSecret
        self.textView.text = AyuPluginSettingsTextLimit.stored(text, limit: self.limit)
        self.placeholder.text = hint
    }
    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .systemGroupedBackground
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Сохранить", style: .done, target: self, action: #selector(self.savePressed))
        self.textView.delegate = self
        self.textView.font = .preferredFont(forTextStyle: .body)
        self.textView.adjustsFontForContentSizeCategory = true
        self.textView.backgroundColor = .secondarySystemGroupedBackground
        self.textView.layer.cornerRadius = 10
        self.textView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        self.textView.autocorrectionType = .no
        self.textView.autocapitalizationType = .none
        self.textView.accessibilityLabel = self.placeholder.text?.isEmpty == false ? self.placeholder.text : self.title
        self.placeholder.font = self.textView.font
        self.placeholder.adjustsFontForContentSizeCategory = true
        self.placeholder.textColor = .placeholderText
        self.placeholder.numberOfLines = 0
        self.placeholder.lineBreakMode = .byTruncatingTail
        self.placeholder.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        self.placeholder.isAccessibilityElement = false
        self.counter.font = .preferredFont(forTextStyle: .footnote)
        self.counter.adjustsFontForContentSizeCategory = true
        self.counter.textColor = .secondaryLabel
        self.counter.textAlignment = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .left : .right
        self.counter.setContentCompressionResistancePriority(.required, for: .vertical)
        for view in [self.textView, self.placeholder, self.counter] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        let guide = self.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            self.textView.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
            self.textView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            self.textView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            self.counter.topAnchor.constraint(equalTo: self.textView.bottomAnchor, constant: 6),
            self.counter.leadingAnchor.constraint(equalTo: self.textView.leadingAnchor),
            self.counter.trailingAnchor.constraint(equalTo: self.textView.trailingAnchor),
            self.counter.bottomAnchor.constraint(equalTo: self.view.keyboardLayoutGuide.topAnchor, constant: -12),
            self.placeholder.topAnchor.constraint(equalTo: self.textView.topAnchor, constant: 12),
            self.placeholder.leadingAnchor.constraint(equalTo: self.textView.leadingAnchor, constant: 13),
            self.placeholder.trailingAnchor.constraint(lessThanOrEqualTo: self.textView.trailingAnchor, constant: -13),
            self.placeholder.bottomAnchor.constraint(lessThanOrEqualTo: self.textView.bottomAnchor, constant: -12),
        ])
        self.refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.textView.becomeFirstResponder()
    }

    private func refresh() {
        self.placeholder.isHidden = !self.textView.text.isEmpty
        self.counter.isHidden = self.limit == nil
        if let limit = self.limit {
            self.counter.text = AyuPluginSettingsTextLimit.counter(self.textView.text, limit: limit)
            let remaining = limit - self.textView.text.utf16.count
            let threshold = limit / min(limit, 4)
            self.counter.textColor = remaining <= 0 ? .systemRed : (remaining <= threshold ? .systemBlue : .secondaryLabel)
        }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // An input method composes in place; its text is cut when it commits (`textViewDidChange`).
        guard self.limit != nil, textView.markedTextRange == nil else { return true }
        let accepted = AyuPluginSettingsTextLimit.accepted(text, replacing: range, in: textView.text, limit: self.limit)
        if accepted == text { return true }
        guard !accepted.isEmpty, let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length), let replaced = textView.textRange(from: start, to: end) else { return false }
        textView.replace(replaced, withText: accepted)
        self.refresh()
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        if self.limit != nil, textView.markedTextRange == nil {
            let stored = AyuPluginSettingsTextLimit.stored(textView.text, limit: self.limit)
            if stored != textView.text { textView.text = stored }
        }
        self.refresh()
    }

    @objc private func savePressed() {
        guard self.textView.isEditable else { return }
        self.textView.unmarkText()
        self.navigationItem.rightBarButtonItem?.isEnabled = false
        self.textView.isEditable = false
        self.save(AyuPluginSettingsTextLimit.stored(self.textView.text, limit: self.limit)) { [weak self] stored in
            guard let self else { return }
            guard stored else {
                self.navigationItem.rightBarButtonItem?.isEnabled = true
                self.textView.isEditable = true
                return
            }
            guard self.navigationController?.topViewController === self else { return }
            self.navigationController?.popViewController(animated: true)
        }
    }
}
