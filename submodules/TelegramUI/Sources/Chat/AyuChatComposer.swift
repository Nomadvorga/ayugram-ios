import Foundation
import UIKit
import AccountContext
import TelegramCore
import Postbox
import TextFormat
import ChatInterfaceState
import ChatPresentationInterfaceState
import SwiftSignalKit
import ChatControllerInteraction
import Display
import EmojiTextAttachmentView
import TelegramPresentationData

private struct AyuDraftShelf: Codable {
    var drafts: [ChatTextInputState]
}

private let ayuFormats = ["Без формата", "Спойлер", "Жирный", "Курсив", "Жирный курсив", "Моно", "Зачёркнутый", "Подчёркнутый", "Цитата"]
private let ayuLatinTable: [Character: Character] = {
    let source = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    let target = "abvgdeöžziĭklmnoprstufxcčšßъyíæüä"
    var table = Dictionary(uniqueKeysWithValues: zip(source, target))
    for (c, v) in zip(source.uppercased(), target.replacingOccurrences(of: "ß", with: "ẞ").uppercased()) { table[c] = v }
    return table
}()

func ayuCyrillicText(_ text: String) -> String {
    let inverse = Dictionary(uniqueKeysWithValues: ayuLatinTable.map { ($1, $0) })
    return String(text.map { inverse[$0] ?? $0 })
}

private func ayuStyleCharacter(_ c: Character, russian: Int, english: Int) -> String {
    guard c.unicodeScalars.count == 1, let scalar = c.unicodeScalars.first else { return String(c) }
    let code = Int(scalar.value)
    if russian != 0, (0x410...0x44f).contains(code) || code == 1025 || code == 1105 {
        if russian == 2 { return String(c) + "\u{0320}" }
        let lower = String(c).lowercased()
        let source = "етора нкхсвм"
        if let index = source.firstIndex(of: Character(lower)) { return String(Array("ᴇᴛᴏᴘᴀ ʜᴋxᴄʙᴍ")[source.distance(from: source.startIndex, to: index)]) }
        return lower
    }
    if english != 0, (65...90).contains(code) || (97...122).contains(code) {
        let base = [0, 0x1d670, 0x1d63c, 0x1d608, 0x1d5d4, 0x1d400][english]
        if let value = UnicodeScalar(base + (code >= 97 ? code - 97 + 26 : code - 65)) { return String(value) }
    }
    return String(c)
}

extension ChatControllerImpl {
    func ayuStyledText(_ input: NSAttributedString) -> NSAttributedString {
        let latin = AyuChatOption.enabled("LatRussLang") && AyuChatOption.flag("LatRussLang.latin_rus_on", true)
        let replacement = AyuChatOption.enabled("TextReplacement")
        let format = AyuChatOption.enabled("formatsend")
        guard input.length > 0, latin || replacement || format else { return input }
        let result = NSMutableAttributedString(attributedString: input)
        let ru = replacement ? AyuChatOption.int("TextReplacement.russian_style", 0, 0...2) : 0
        let en = replacement ? AyuChatOption.int("TextReplacement.english_style", 0, 0...5) : 0
        if latin || ru != 0 || en != 0 {
            let tokens = try? NSRegularExpression(pattern: #"\S+"#)
            let original = input.string as NSString
            for token in (tokens?.matches(in: input.string, range: NSRange(location: 0, length: input.length)) ?? []).reversed() {
                let word = original.substring(with: token.range)
                if word.contains("@") || word.contains("://") || word.hasPrefix("#") || word.hasPrefix("/") || word.contains(".") && word.contains(where: { $0.isASCII && $0.isLetter }) { continue }
                input.enumerateAttributes(in: token.range, options: .reverse) { attrs, range, _ in
                    if attrs[ChatTextInputAttributes.customEmoji] != nil || attrs[ChatTextInputAttributes.textMention] != nil || attrs[ChatTextInputAttributes.textUrl] != nil || attrs[ChatTextInputAttributes.monospace] != nil { return }
                    let value = original.substring(with: range).map { c in
                        ayuStyleCharacter(latin ? (ayuLatinTable[c] ?? c) : c, russian: ru, english: en)
                    }.joined()
                    result.replaceCharacters(in: range, with: NSAttributedString(string: value, attributes: attrs))
                }
            }
        }
        var modes: [Int] = []
        if replacement { modes.append([0, 2, 3, 5, 8, 1, 4][AyuChatOption.int("TextReplacement.message_format", 0, 0...6)]) }
        if format {
            let override = UserDefaults.standard.object(forKey: "ayu.chat.format." + self.ayuScope) as? Int
            modes.append(override ?? AyuChatOption.int("formatsend.mode", 0, 0...8))
        }
        let full = NSRange(location: 0, length: result.length)
        for mode in modes {
            let keys: [NSAttributedString.Key]
            switch mode {
            case 1: keys = [ChatTextInputAttributes.spoiler]
            case 2: keys = [ChatTextInputAttributes.bold]
            case 3: keys = [ChatTextInputAttributes.italic]
            case 4: keys = [ChatTextInputAttributes.bold, ChatTextInputAttributes.italic]
            case 5: keys = [ChatTextInputAttributes.monospace]
            case 6: keys = [ChatTextInputAttributes.strikethrough]
            case 7: keys = [ChatTextInputAttributes.underline]
            case 8:
                result.addAttribute(ChatTextInputAttributes.block, value: ChatTextInputTextQuoteAttribute(kind: .quote, isCollapsed: false), range: full)
                continue
            default: continue
            }
            for key in keys { result.addAttribute(key, value: true, range: full) }
        }
        return result
    }

    func ayuComposerActions() -> [AyuChatAction] {
        guard canSendMessagesToChat(self.presentationInterfaceState), self.presentationInterfaceState.interfaceState.editMessage == nil else { return [] }
        var actions: [AyuChatAction] = [
            ("formatsend", "Формат отправки", "textformat", { chat in
                let key = "ayu.chat.format." + chat.ayuScope
                var rows: [(String, () -> Void)] = [("Как в настройках", { UserDefaults.standard.removeObject(forKey: key) })]
                for (index, name) in ayuFormats.enumerated() { rows.append((name, { UserDefaults.standard.set(index, forKey: key) })) }
                chat.ayuChoices("Формат для этого чата", rows: rows)
            }),
            ("draft_shelf", "Черновики", "doc.on.doc", { $0.ayuDraftMenu() }),
            ("quick_stickers", "Недавние стикеры", "face.smiling", { $0.ayuRecentStickerMenu() })
        ]
        if !self.presentationInterfaceState.interfaceState.composeInputState.isEmpty {
            actions.append(("send_file_text", "Отправить текст файлом", "doc.text", { chat in
                let text = chat.presentationInterfaceState.interfaceState.composeInputState.content.plainText
                guard !text.isEmpty else { return }
                chat.ayuSendFile(Data(text.utf8), name: "message.txt", mime: "text/plain", plugin: "send_file_text", confirm: true)
            }))
        }
        return actions
    }

    private func ayuDraftMenu() {
        guard let peer = self.chatLocation.peerId else { return }
        let scope = self.ayuScope
        let extras = self.ayuChatTools.extras
        if peer.namespace == Namespaces.Peer.SecretChat {
            self.ayuShowDrafts(extras.secretShelf[scope] ?? [], key: nil)
            return
        }
        let key = ValueBoxKey("ayu.chat.shelf.v1." + scope)
        extras.shelfLoad.set((self.context.account.postbox.transaction { transaction -> [ChatTextInputState]? in
            guard let entry = transaction.getPreferencesEntry(key: key) else { return [] }
            return entry.get(AyuDraftShelf.self)?.drafts
        } |> deliverOnMainQueue).start(next: { [weak self] drafts in
            guard let self, self.ayuScope == scope, AyuChatOption.enabled("draft_shelf"), self.viewIfLoaded?.window != nil else { return }
            guard let drafts else { self.ayuChoices("Не удалось прочитать черновики"); return }
            self.ayuShowDrafts(drafts, key: key)
        }))
    }

    private func ayuShowDrafts(_ drafts: [ChatTextInputState], key: ValueBoxKey?) {
        let scope = self.ayuScope
        let draft = self.presentationInterfaceState.interfaceState.composeInputState
        let choose: (Int?) -> Void = { [weak self] index in
            guard let self, self.ayuScope == scope, AyuChatOption.enabled("draft_shelf"), self.presentationInterfaceState.interfaceState.editMessage == nil, self.presentationInterfaceState.interfaceState.composeInputState == draft else { return }
            var updated = drafts
            let selected = index.map { updated.remove(at: $0) } ?? ChatTextInputState()
            if !draft.isEmpty { updated.insert(draft, at: 0) }
            guard let key else {
                self.ayuChatTools.extras.secretShelf[scope] = updated
                self.updateTextInputState(selected)
                return
            }
            let postbox = self.context.account.postbox
            let generation = self.ayuChatTools.extras.generation
            let replacement = updated
            let _ = (postbox.transaction { transaction -> Bool in
                if let entry = transaction.getPreferencesEntry(key: key) {
                    guard entry.get(AyuDraftShelf.self)?.drafts == drafts else { return false }
                } else if !drafts.isEmpty { return false }
                transaction.setPreferencesEntry(key: key, value: replacement.isEmpty ? nil : PreferencesEntry(AyuDraftShelf(drafts: replacement)))
                return true
            } |> deliverOnMainQueue).startStandalone(next: { [weak self] saved in
                guard saved else {
                    if let self, self.ayuScope == scope { self.ayuChoices("Черновики изменились. Откройте список ещё раз") }
                    return
                }
                guard let self, self.ayuScope == scope, self.ayuChatTools.extras.generation == generation, AyuChatOption.enabled("draft_shelf"), self.presentationInterfaceState.interfaceState.editMessage == nil, self.presentationInterfaceState.interfaceState.composeInputState == draft else {
                    // The composer changed during the write. Keep the picked draft available.
                    if !selected.isEmpty {
                        let _ = postbox.transaction { transaction in
                            var shelf = transaction.getPreferencesEntry(key: key)?.get(AyuDraftShelf.self) ?? AyuDraftShelf(drafts: [])
                            shelf.drafts.insert(selected, at: 0)
                            transaction.setPreferencesEntry(key: key, value: PreferencesEntry(shelf))
                        }.startStandalone()
                    }
                    return
                }
                self.updateTextInputState(selected)
            })
        }
        var rows: [(String, () -> Void)] = []
        if !draft.isEmpty {
            rows.append(("Отложить текущий", { choose(nil) }))
        }
        for (index, item) in drafts.enumerated() {
            rows.append(("\(index + 1). \(item.content.plainText.prefix(60))", { choose(index) }))
        }
        self.ayuChoices("Черновики этого чата", message: rows.isEmpty ? "Введите текст, чтобы отложить его" : (key == nil ? "Хранятся до закрытия чата" : nil), rows: rows)
    }

    func loadAyuStickers() {
        let extras = self.ayuChatTools.extras
        guard AyuChatOption.enabled("quick_stickers") || AyuChatOption.enabled("sticker_bar") else {
            extras.stickerLoad.set(nil)
            extras.recent = []
            extras.stickers = []
            return
        }
        let limit = AyuChatOption.int("quick_stickers.limit", 8, 2...20)
        let recentKey = PostboxViewKey.orderedItemList(id: Namespaces.OrderedItemList.CloudRecentStickers)
        let savedKey = PostboxViewKey.orderedItemList(id: Namespaces.OrderedItemList.CloudSavedStickers)
        extras.stickerLoad.set((self.context.account.postbox.combinedView(keys: [recentKey, savedKey])
        |> map { view -> ([TelegramMediaFile], [TelegramMediaFile]) in
            let recent = (view.views[recentKey] as? OrderedItemListView)?.items.prefix(limit).compactMap { $0.contents.get(RecentMediaItem.self)?.media._parse() } ?? []
            let saved = (view.views[savedKey] as? OrderedItemListView)?.items.prefix(5).compactMap { $0.contents.get(SavedStickerItem.self)?.file._parse() } ?? []
            return (recent, saved)
        } |> deliverOnMainQueue).start(next: { [weak self] recent, saved in
            guard let self else { return }
            self.ayuChatTools.extras.recent = recent
            self.ayuChatTools.extras.stickers = saved
            self.ayuChatTools.extras.barSignature = ""
            self.updateAyuInputAccessories(frame: self.chatDisplayNode.currentInputPanelFrame())
        }))
    }

    private func ayuRecentStickerMenu() {
        let files = self.ayuChatTools.extras.recent
        guard !files.isEmpty else {
            self.ayuChoices("Недавние стикеры", message: "Сначала отправьте стикер из клавиатуры")
            return
        }
        let scope = self.ayuScope
        let picker = UIViewController()
        picker.title = "Недавние стикеры"
        picker.view.backgroundColor = .systemBackground
        let scroll = UIScrollView(frame: picker.view.bounds)
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picker.view.addSubview(scroll)
        let rows = UIStackView()
        rows.axis = .vertical
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            rows.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            rows.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        for start in stride(from: 0, to: files.count, by: 4) {
            let row = UIStackView()
            row.distribution = .fillEqually
            rows.addArrangedSubview(row)
            row.heightAnchor.constraint(equalToConstant: 80).isActive = true
            for index in start ..< start + 4 {
                guard files.indices.contains(index) else { row.addArrangedSubview(UIView()); continue }
                let file = files[index]
                let item = AyuComposerButton(frame: .zero)
                item.showSticker(file, context: self.context, size: 68)
                item.performTap = { [weak self, weak picker] in
                    picker?.dismiss(animated: true) { [weak self] in
                        guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil else { return }
                        self.ayuSendSticker(file, plugin: "quick_stickers")
                    }
                }
                row.addArrangedSubview(item)
            }
        }
        let cancel = AyuComposerButton(frame: .zero)
        cancel.setTitle(self.presentationData.strings.Common_Cancel, for: .normal)
        cancel.setTitleColor(.systemBlue, for: .normal)
        cancel.sizeToFit()
        cancel.performTap = { [weak picker] in picker?.dismiss(animated: true) }
        picker.navigationItem.leftBarButtonItem = UIBarButtonItem(customView: cancel)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .formSheet
        navigation.preferredContentSize = CGSize(width: 360, height: 60 + CGFloat(rows.arrangedSubviews.count) * 80)
        self.viewIfLoaded?.window?.rootViewController?.present(navigation, animated: true)
    }

    private func ayuSendSticker(_ file: TelegramMediaFile, plugin: String) {
        guard AyuChatOption.enabled(plugin), canSendMessagesToChat(self.presentationInterfaceState), self.presentationInterfaceState.interfaceState.editMessage == nil, !self.context.isFrozen else { return }
        let _ = self.controllerInteraction?.sendSticker(.standalone(media: file), false, false, nil, plugin == "sticker_hints_ecubz", nil, nil, nil, [])
    }

    func updateAyuInputAccessories(frame: CGRect?) {
        let extras = self.ayuChatTools.extras
        let state = self.presentationInterfaceState
        if AyuChatOption.enabled("melodic_piano_typing") {
            extras.native.typing(state.interfaceState.composeInputState.content.length)
        }
        let plugins = ["floating_attach_button", "fast_answers", "sticker_bar", "sticker_hints_ecubz"]
        guard let frame, frame.minY > 44, plugins.contains(where: AyuChatOption.enabled), self.isNodeLoaded,
              self.chatDisplayNode.canShowAyuInputAccessories,
              state.interfaceState.editMessage == nil, state.interfaceState.selectionState == nil, state.search == nil,
              canSendMessagesToChat(state), state.inputTextPanelState.mediaRecordingState == nil else {
            extras.bar?.isHidden = true
            return
        }
        let draft = state.interfaceState.composeInputState
        let text = draft.content.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        let signature = self.ayuScope + "|" + draft.content.plainText
        let bar = extras.bar ?? UIScrollView()
        if extras.bar == nil {
            extras.bar = bar
            bar.showsHorizontalScrollIndicator = false
            self.chatDisplayNode.view.addSubview(bar)
        }
        if extras.barSignature != signature {
            extras.barSignature = signature
            bar.subviews.compactMap { $0 as? AyuComposerButton }.forEach { $0.removeFromSuperview() }
            var x: CGFloat = 0
            func button(_ title: String, sticker: TelegramMediaFile? = nil, action: @escaping () -> Void) {
                let item = AyuComposerButton(frame: .zero)
                item.performTap = action
                if let sticker {
                    item.showSticker(sticker, context: self.context, size: 30)
                } else {
                    item.setTitle(title, for: .normal)
                }
                item.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
                item.setTitleColor(state.theme.chat.inputPanel.panelControlAccentColor, for: .normal)
                item.backgroundColor = state.theme.chat.inputPanel.panelBackgroundColor
                item.layer.cornerRadius = 17
                item.frame = CGRect(x: x, y: 1, width: sticker == nil ? min(230, max(38, item.intrinsicContentSize.width + 24)) : 46, height: 34)
                x = item.frame.maxX + 5
                bar.addSubview(item)
            }
            if !draft.isEmpty, AyuChatOption.enabled("floating_attach_button") {
                button("＋ Вложение") { [weak self] in
                    guard AyuChatOption.enabled("floating_attach_button") else { return }
                    self?.presentAttachmentMenu(subject: .default)
                }
            }
            if AyuChatOption.enabled("fast_answers"), text.count >= AyuChatOption.int("fast_answers.min_len", 2, 1...20), text.count <= 256, draft.content.allMedia.isEmpty {
                let contains = AyuChatOption.enabled("fast_answers.text_search")
                let answers = AyuChatOption.lines("fast_answers.entries", "Привет!|Спасибо!|Хорошо|Напишу позже")
                for answer in answers.filter({ contains ? $0.localizedCaseInsensitiveContains(text) : $0.lowercased().hasPrefix(text.lowercased()) }).prefix(6) where answer != text {
                    button(answer) { [weak self] in
                        guard let self, AyuChatOption.enabled("fast_answers") else { return }
                        let current = self.presentationInterfaceState.interfaceState.composeInputState
                        guard current.content == draft.content else { return }
                        self.updateTextInputState(current.replacingFlatRange(NSRange(location: 0, length: current.content.length), with: answer))
                    }
                }
            }
            if AyuChatOption.enabled("sticker_hints_ecubz"), !text.isEmpty {
                let sensitive = AyuChatOption.enabled("sticker_hints_ecubz.case_sensitive")
                for (word, file) in extras.bindings where sensitive ? word == text : word.lowercased() == text.lowercased() {
                    button("", sticker: file) { [weak self] in self?.ayuSendSticker(file, plugin: "sticker_hints_ecubz") }
                }
            }
            if draft.isEmpty, AyuChatOption.enabled("sticker_bar"), AyuChatOption.flag("sticker_bar.panel_enabled", true) {
                for file in extras.stickers { button("", sticker: file) { [weak self] in self?.ayuSendSticker(file, plugin: "sticker_bar") } }
            }
            bar.contentSize = CGSize(width: x, height: 36)
            bar.contentOffset = .zero
        }
        bar.frame = CGRect(x: frame.minX + 10, y: frame.minY - 39, width: min(bar.contentSize.width, max(0, frame.width - 20)), height: 36)
        bar.isHidden = bar.contentSize.width == 0 || frame.minY >= self.chatDisplayNode.bounds.height
        if !bar.isHidden { bar.superview?.bringSubviewToFront(bar) }
    }
}

private func ayuStickerLabel(_ file: TelegramMediaFile) -> String {
    for attribute in file.attributes {
        if case let .Sticker(text, _, _) = attribute, !text.isEmpty { return text }
    }
    return file.fileName ?? "Стикер"
}

private final class AyuComposerButton: UIButton {
    var performTap: (() -> Void)?
    private var preview: InlineStickerItemLayer?

    func showSticker(_ file: TelegramMediaFile, context: AccountContext, size: CGFloat) {
        self.accessibilityLabel = ayuStickerLabel(file)
        let emoji = ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: file.fileId.id, file: file, custom: nil)
        let preview = InlineStickerItemLayer(context: context, userLocation: .other, attemptSynchronousLoad: false, emoji: emoji, file: file, cache: context.animationCache, renderer: context.animationRenderer, placeholderColor: UIColor.secondaryLabel.withAlphaComponent(0.2), pointSize: CGSize(width: size, height: size))
        preview.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        self.layer.addSublayer(preview)
        self.preview = preview
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.preview?.position = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addTarget(self, action: #selector(self.tapped), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { return nil }
    @objc private func tapped() { self.performTap?() }
}
