import Foundation
import UIKit
import AsyncDisplayKit
import AvatarNode
import Svg
import AccountContext
import TelegramCore
import TelegramPresentationData
import Postbox
import SwiftSignalKit
import ChatPresentationInterfaceState
import ChatInterfaceState
import ChatControllerInteraction
import TextFormat
import Display

private final class AyuReadingSheet: UIViewController {
    private var avatars: [AvatarNode] = []

    func configure(_ text: String, image: UIImage?, peers: [Peer], chat: ChatControllerImpl) {
        self.view.backgroundColor = .systemBackground
        let body = UITextView()
        body.font = .preferredFont(forTextStyle: .body)
        body.isEditable = false
        body.text = text
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(stack)
        let guide = self.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16), stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16), stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor)])
        if let image {
            let picture = UIImageView(image: image)
            picture.contentMode = .scaleAspectFit
            picture.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.55).isActive = true
            stack.addArrangedSubview(picture)
        }
        for peer in peers.prefix(4) {
            let avatar = AvatarNode(font: .systemFont(ofSize: 15))
            avatar.setPeer(context: chat.context, theme: chat.presentationData.theme, peer: EnginePeer(peer), displayDimensions: CGSize(width: 36, height: 36))
            avatars.append(avatar)
            let label = UILabel()
            label.text = peer.debugDisplayTitle
            let row = UIStackView(arrangedSubviews: [avatar.view, label])
            row.spacing = 10
            avatar.view.widthAnchor.constraint(equalToConstant: 36).isActive = true
            row.heightAnchor.constraint(equalToConstant: 36).isActive = true
            stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(body)
    }
}

extension ChatControllerImpl {
    func ayuShowText(_ title: String, _ text: String, image: UIImage? = nil, peers: [Peer] = []) {
        let sheet = AyuReadingSheet()
        sheet.title = title
        sheet.configure(text, image: image, peers: peers, chat: self)
        let nav = UINavigationController(rootViewController: sheet)
        sheet.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: sheet, action: #selector(AyuReadingSheet.closeSheet))
        self.view.window?.rootViewController?.present(nav, animated: true)
    }

    func ayuInsert(_ text: String, replacing: Bool = false) {
        let state = self.presentationInterfaceState
        guard !text.isEmpty, state.interfaceState.editMessage == nil, !state.isNotAccessible, !self.context.isFrozen, canSendMessagesToChat(state) else { return }
        let draft = state.interfaceState.composeInputState
        let range = replacing ? NSRange(location: 0, length: draft.content.length) : NSRange(location: draft.content.length, length: 0)
        self.updateTextInputState(draft.replacingFlatRange(range, with: !replacing && !draft.isEmpty ? "\n" + text : text))
    }

    func ayuNativeTextItems(_ message: Message) -> [AyuChatAction] {
        guard self.ayuReusable(message) else { return [] }
        let text = message.text
        var actions: [AyuChatAction] = []
        if let author = message.author as? TelegramUser {
            actions.append(("scam_base_writer", "Проверить ID в @GID_ScamBase", "exclamationmark.shield", { chat in
                let query = String(author.id.id._internalGetInt64Value())
                let scope = chat.ayuScope
                let signal = chat.context.engine.peers.resolvePeerByName(name: "GID_ScamBase", referrer: nil, ageLimit: 60)
                chat.ayuChatTools.extras.native.request.set((signal |> deliverOnMainQueue).start(next: { [weak chat] result in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("scam_base_writer"), case let .result(peer) = result else { return }
                    guard let peer else { chat.ayuChoices("Канал недоступен"); return }
                    let location = SearchMessagesLocation.peer(peerId: peer.id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
                    let search = chat.context.engine.messages.searchMessages(location: location, query: query, state: nil, limit: 20)
                    chat.ayuChatTools.extras.native.request.set((search |> deliverOnMainQueue).start(next: { [weak chat] hits, _ in
                        guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("scam_base_writer") else { return }
                        let matches = hits.messages.filter { $0.text.split(whereSeparator: { !$0.isNumber }).contains(Substring(query)) }
                        chat.ayuChoices("Упоминаний ID \(query) в выдаче: \(matches.count)", message: "Проверьте контекст в @GID_ScamBase. Совпадение не доказывает мошенничество.", rows: [("Открыть канал", { [weak chat] in chat?.interfaceInteraction?.navigateToChat(peer.id) })])
                    }))
                }))
            }))
        }
        guard !text.isEmpty else { return actions }
        actions.append(("translatica", "Перевести через Telegram", "globe", { chat in
            let language = AyuChatOption.text("translatica.lang", "ru")
            let scope = chat.ayuScope
            chat.ayuChatTools.extras.native.request.set((chat.context.engine.messages.translate(text: text, toLang: language) |> deliverOnMainQueue).start(next: { [weak chat] result in
                guard let chat, chat.ayuScope == scope, chat.ayuReusable(message), AyuChatOption.enabled("translatica") else { return }
                chat.ayuShowText(language, result?.0 ?? "Нет перевода")
            }, error: { [weak chat] _ in chat?.ayuChoices("Перевод недоступен") }))
        }))
        if text.contains("|") { actions.append(("BarcodeLang", "Расшифровать штрихкод", "barcode", { $0.ayuShowText("Barcode", AyuTextTools.barcode(text, decode: true)) })) }
        if text.contains("$$") { actions.append(("latex_plugin", "Показать формулы", "function", { $0.ayuShowText("LaTeX", AyuTextTools.formula(text)) })) }
        if let start = text.range(of: "<svg"), let end = text.range(of: "</svg>", range: start.upperBound..<text.endIndex) {
            let svg = String(text[start.lowerBound..<end.upperBound])
            actions.append(("svg_inline", "Посмотреть SVG", "photo", { chat in
                guard svg.utf8.count <= 16384, !svg.lowercased().contains("href"), !svg.contains("<!"), let image = drawSvgImage(data: Data(svg.utf8), size: CGSize(width: 320, height: 320), backgroundColor: nil, foregroundColor: nil, scale: 2, opaque: false) else { chat.ayuChoices("SVG не поддерживается"); return }
                chat.ayuShowText("SVG", svg, image: image)
            }))
        }
        if AyuChatOption.enabled("mention_avatars"), let entities = message.textEntitiesAttribute?.entities {
            var people: [PeerId: Peer] = [:]
            for entity in entities {
                switch entity.type {
                case let .TextMention(id): people[id] = message.peers[id]
                case .Mention:
                    let range = NSRange(location: entity.range.lowerBound, length: entity.range.count)
                    guard let r = Range(range, in: text) else { continue }
                    let name = text[r].dropFirst().lowercased()
                    for m in self.ayuCloudWindow {
                        if let user = m.author as? TelegramUser, user.addressName?.lowercased() == name { people[user.id] = user }
                    }
                default: break
                }
            }
            if !people.isEmpty { actions.append(("mention_avatars", "Аватары упоминаний", "person.2", { $0.ayuShowText("Упоминания", text, peers: Array(people.values)) })) }
        }
        if let route = ["augh", "komaru", "lobster", "pipe", "relax", "saul", "xiaomi"].first(where: { text.lowercased().contains("/" + $0) }) {
            actions.append(("ayu_rofls", "Эффект /\(route)", "sparkles", { chat in
                let symbol = UILabel()
                symbol.font = .systemFont(ofSize: 80)
                symbol.text = ["augh":"😵", "komaru":"🐱", "lobster":"🦞", "pipe":"🛠", "relax":"🌴", "saul":"⚖️", "xiaomi":"📱"][route]
                symbol.sizeToFit(); symbol.center = CGPoint(x: chat.view.bounds.midX, y: chat.view.bounds.midY)
                symbol.isUserInteractionEnabled = false
                chat.view.addSubview(symbol)
                UIView.animate(withDuration: 1.3, animations: {
                    symbol.alpha = 0
                    if !UIAccessibility.isReduceMotionEnabled { symbol.transform = CGAffineTransform(scaleX: 3, y: 3) }
                }, completion: { _ in symbol.removeFromSuperview() })
            }))
        }
        return actions
    }
}

private extension AyuReadingSheet {
    @objc func closeSheet() { self.dismiss(animated: true) }
}
