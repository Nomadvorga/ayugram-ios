import UIKit
import TelegramCore
import ChatInterfaceState
import ChatPresentationInterfaceState

enum AyuQuotifyPlus {
    private static let id = "quotify_plus"

    private static func splitInput(_ input: String, separator: String) -> (String, String) {
        guard !separator.isEmpty, let split = input.range(of: separator, options: .backwards) else {
            return (input.trimmingCharacters(in: .whitespacesAndNewlines), "")
        }
        return (input[..<split.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines),
                input[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func fragments(_ text: String) -> [String] {
        var seen = Set<String>()
        var lines: [String] = []
        for part in text.split(whereSeparator: { $0.isNewline }) {
            let line = part.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty, seen.insert(line).inserted { lines.append(line) }
            if lines.count == 12 { break }
        }
        return lines
    }

    static func fromMenu(_ message: EngineMessage, parent: ChatControllerImpl) {
        let scope = parent.ayuScope
        let select: (String?) -> Void = { [weak parent] fragment in
            guard let parent, parent.ayuScope == scope, parent.viewIfLoaded?.window != nil,
                  AyuChatOption.flag(id + ".show_quote_context_menu", true),
                  let current = parent.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id),
                  current.text == message.text else { return }
            _ = handle(".q", argument: "", parent: parent, selectedMessage: current, fragment: fragment)
        }
        guard parent.ayuMayCopy(message._asMessage()) else { return }
        let lines = fragments(message.text)
        guard lines.count > 1 else { select(nil); return }
        var rows: [(String, () -> Void)] = [("Всё сообщение", { select(nil) })]
        for (index, line) in lines.enumerated() {
            rows.append(("\(index + 1). " + String(line.prefix(64)), { select(line) }))
        }
        parent.ayuChoices("Создать цитату", rows: rows)
    }

    static func handle(_ command: String, argument: String, parent: ChatControllerImpl, selectedMessage: EngineMessage? = nil, fragment: String? = nil) -> Bool {
        guard command == ".q" || command == ".fq", AyuChatOption.enabled(id) else { return false }
        func explain(_ message: String) -> Bool {
            let alert = UIAlertController(title: "Quotify+", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            parent.present(alert, animated: true)
            return true
        }

        let state = parent.presentationInterfaceState
        let subject = state.interfaceState.replyMessageSubject
        let reply = selectedMessage ?? state.replyMessage.map(EngineMessage.init).flatMap { $0.id == subject?.messageId ? $0 : nil }
        var source: EngineMessage?
        let text: String
        let author: String
        if command == ".q" {
            guard let reply else { return explain("Ответьте на сообщение командой .q или .q Имя автора.") }
            guard parent.ayuMayCopy(reply._asMessage()) else { return explain("Копирование этого сообщения недоступно.") }
            source = reply
            if let fragment, selectedMessage != nil {
                guard fragments(reply.text).contains(fragment) else { return explain("Выбранная строка недоступна.") }
                text = fragment
            } else if selectedMessage == nil, let quote = subject?.quote {
                guard quote.richText == nil, !quote.text.isEmpty, reply.text.contains(quote.text) else {
                    return explain("Выбранный фрагмент недоступен. Выберите текст заново или ответьте на всё сообщение.")
                }
                text = quote.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty else { return explain("Выберите сообщение с текстом или подписью к медиа.") }
            author = argument.isEmpty ? (reply.author?.debugDisplayTitle ?? "") : argument
        } else {
            let separator = AyuChatOption.text(id + ".fake_name_separator", "|")
            let (body, name) = splitInput(argument, separator: separator)
            guard !body.isEmpty else {
                return explain(separator.isEmpty ? "Введите .fq текст" : "Введите .fq текст \(separator) автор. Имя можно пропустить.")
            }
            text = body
            if name.isEmpty, let reply, parent.ayuMayCopy(reply._asMessage()) {
                source = reply
                author = reply.author?.debugDisplayTitle ?? ""
            } else {
                author = name
            }
        }

        guard let image = render(text: text, author: author) else {
            return explain("Цитата слишком длинная. Сократите текст или имя, уберите лишние переносы или уменьшите шрифт.")
        }
        let preview = AyuQuotePreview()
        let scope = parent.ayuScope
        preview.canShare = { [weak parent, source] in
            guard let parent, parent.ayuScope == scope else { return false }
            guard let source else { return true }
            if selectedMessage != nil {
                guard let current = parent.chatDisplayNode.historyNode.messageInCurrentHistoryView(source.id),
                      current.text == source.text else { return false }
                return parent.ayuMayCopy(current._asMessage())
            }
            return parent.ayuMayCopy(source._asMessage())
        }
        preview.imageView.image = image
        preview.imageView.accessibilityLabel = [text, author].filter { !$0.isEmpty }.joined(separator: ", ")
        preview.title = command == ".fq" ? "Своя цитата" : "Цитата"
        parent.present(UINavigationController(rootViewController: preview), animated: true)
        return true
    }

    #if targetEnvironment(simulator)
    @MainActor static func behaviorProbe() -> Bool {
        let (body, author) = splitInput(" a :: b :: Iris ", separator: "::")
        guard body == "a :: b", author == "Iris", fragments(" a \n\nb\na") == ["a", "b"],
              render(text: String(repeating: "🙂", count: 2049), author: author) == nil,
              let portrait = render(text: body, author: author, vertical: true),
              let landscape = render(text: body, author: author, vertical: false) else { return false }
        return portrait.cgImage?.width == 800 && portrait.size.height >= 960 && landscape.cgImage?.width == 1080 && landscape.size.height >= 480
    }
    #endif

    private static func render(text: String, author: String, vertical: Bool = AyuChatOption.int("quotify_plus.layout", 1, 0...1) == 1) -> UIImage? {
        guard text.utf16.count <= 4096, author.utf16.count <= 256 else { return nil }
        let size = CGFloat(AyuChatOption.int(id + ".quote_font_size", 40, 28...64))
        let font: UIFont
        switch AyuChatOption.int(id + ".font", 1, 0...2) {
        case 0: font = .systemFont(ofSize: size, weight: .medium)
        case 2: font = UIFont(name: "Menlo-Regular", size: size) ?? .systemFont(ofSize: size)
        default: font = UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        }
        let background: UIColor
        let ink: UIColor
        let accent: UIColor
        switch AyuChatOption.int(id + ".theme", 0, 0...2) {
        case 1:
            background = UIColor(red: 0.99, green: 0.96, blue: 0.89, alpha: 1)
            ink = UIColor(white: 0.15, alpha: 1)
            accent = UIColor(red: 0.61, green: 0.24, blue: 0.12, alpha: 1)
        case 2:
            background = UIColor(red: 0.04, green: 0.24, blue: 0.29, alpha: 1)
            ink = .white
            accent = UIColor(red: 0.59, green: 0.95, blue: 0.82, alpha: 1)
        default:
            background = UIColor(red: 0.10, green: 0.12, blue: 0.17, alpha: 1)
            ink = .white
            accent = UIColor(red: 0.98, green: 0.79, blue: 0.48, alpha: 1)
        }

        let width: CGFloat = vertical ? 800 : 1080
        let column = width - (vertical ? 128 : 232)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = vertical ? .center : .natural
        paragraph.lineSpacing = 6
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        func line(_ string: String, _ face: UIFont, _ color: UIColor) -> (NSAttributedString, CGFloat) {
            let value = NSAttributedString(string: string, attributes: [.font: face, .foregroundColor: color, .paragraphStyle: paragraph])
            let bounds = value.boundingRect(with: CGSize(width: column, height: .greatestFiniteMagnitude), options: options, context: nil)
            return (value, ceil(bounds.height))
        }
        let (body, bodyHeight) = line(text, font, ink)
        let (signature, nameHeight) = line(author, .systemFont(ofSize: 32, weight: .semibold), accent)
        let blockHeight = bodyHeight + (author.isEmpty ? 0 : nameHeight + 42)
        let height = max(vertical ? 960 : 480, blockHeight + (vertical ? 264 : 144))
        guard height <= 3072 else { return nil }
        let canvas = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            background.setFill()
            context.fill(CGRect(origin: .zero, size: canvas))
            let x: CGFloat = vertical ? 64 : 168
            let y = floor((height - blockHeight) / 2) + (vertical ? 60 : 0)
            let mark = NSAttributedString(string: "“", attributes: [.font: UIFont.boldSystemFont(ofSize: 152), .foregroundColor: accent])
            mark.draw(at: CGPoint(x: vertical ? (width - mark.size().width) / 2 : 52, y: vertical ? y - 136 : y - 28))
            body.draw(with: CGRect(x: x, y: y, width: column, height: bodyHeight), options: options, context: nil)
            if !author.isEmpty {
                signature.draw(with: CGRect(x: x, y: y + bodyHeight + 42, width: column, height: nameHeight), options: options, context: nil)
            }
        }
    }
}

private final class AyuQuotePreview: UIViewController {
    let imageView = UIImageView()
    var canShare: () -> Bool = { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(closePreview))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareImage))
    }

    @objc private func closePreview() {
        dismiss(animated: true)
    }

    @objc private func shareImage() {
        guard let image = imageView.image, AyuChatOption.enabled("quotify_plus"), self.canShare() else { return }
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(sheet, animated: true)
    }
}
