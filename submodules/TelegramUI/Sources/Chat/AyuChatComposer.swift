import Foundation
import LocalizedPeerData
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

    mutating func swap(current: ChatTextInputState, index: Int?) -> ChatTextInputState? {
        if let index, !drafts.indices.contains(index) { return nil }
        let selected = index.map { drafts.remove(at: $0) } ?? ChatTextInputState()
        if !current.isEmpty { drafts.insert(current, at: 0) }
        return selected
    }
}

enum AyuInputSuggestions {
    static func savedStickers<Item, ID: Hashable>(_ items: [Item], id: (Item) -> ID) -> [Item] {
        var seen = Set<ID>()
        var result: [Item] = []
        for item in items where seen.insert(id(item)).inserted {
            result.append(item)
            if result.count == 5 { break }
        }
        return result
    }

    static func canAttach(draftEmpty: Bool, forwarding: Bool, editing: Bool, recording: Bool) -> Bool {
        !draftEmpty && !forwarding && !editing && !recording
    }

    static func answers(_ entries: [String], text: String, contains: Bool, minimum: Int) -> [String] {
        guard text.count >= minimum, text.count <= 256 else { return [] }
        var seen: Set<String> = [text]
        var result: [String] = []
        let prefix = text.lowercased()
        for entry in entries where seen.insert(entry).inserted {
            if contains ? entry.localizedCaseInsensitiveContains(text) : entry.lowercased().hasPrefix(prefix) {
                result.append(entry)
                if result.count == 6 { break }
            }
        }
        return result
    }

    static func matchesSticker(_ word: String, text: String, sensitive: Bool) -> Bool {
        !text.isEmpty && (sensitive ? word == text : word.lowercased() == text.lowercased())
    }

    static func stickerFrame(_ index: Int, columns: Int, height: CGFloat) -> CGRect {
        CGRect(x: CGFloat(index % columns) * 56, y: height - CGFloat(index / columns + 1) * 56, width: 56, height: 56)
    }

    static func fileData(_ text: String) -> Data? {
        text.isEmpty ? nil : Data(text.utf8)
    }
}

extension ChatInputContent {
    var ayuIsPlainDraft: Bool {
        self.blocks.allSatisfy { block in
            guard case let .paragraph(paragraph) = block, paragraph.style == .body, paragraph.list == nil else { return false }
            return paragraph.runs.allSatisfy { $0.attributes == ChatInputInlineAttributes() }
        }
    }
}

private func ayuShortcutToken(_ text: String, caret: Int) -> (String, NSRange)? {
    guard caret > 0, caret <= text.utf16.count,
          let prefix = Range(NSRange(location: 0, length: caret), in: text),
          prefix.upperBound == text.endIndex || text[prefix.upperBound].isWhitespace else { return nil }
    let before = text[prefix]
    let start = before.lastIndex(where: { $0.isWhitespace }).map { text.index(after: $0) } ?? text.startIndex
    let word = start ..< prefix.upperBound
    guard !word.isEmpty else { return nil }
    return (String(text[word]), NSRange(word, in: text))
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
    if (48...57).contains(code) {
        if russian == 2 { return String(c) + "\u{0320}" }
        let base: Int
        if russian == 1 || english == 1 { base = 0x1d7f6 }
        else if english == 4 { base = 0x1d7ec }
        else if english == 5 { base = 0x1d7ce }
        else { return String(c) }
        if let value = UnicodeScalar(base + code - 48) { return String(value) }
    }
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

private enum AyuComposerStyle {
    static func editable(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
        if let block = attrs[ChatTextInputAttributes.block] as? ChatTextInputTextQuoteAttribute, case .code = block.kind { return false }
        return [ChatTextInputAttributes.customEmoji, ChatTextInputAttributes.textMention, ChatTextInputAttributes.textUrl, ChatTextInputAttributes.date, ChatTextInputAttributes.monospace].allSatisfy { attrs[$0] == nil }
    }

    static func apply(_ input: NSAttributedString, latin: Bool, ru: Int, en: Int, replacementMode: Int, formatMode: Int, barcode: Bool = false, proxy: Int? = nil) -> NSAttributedString {
        guard input.length > 0, latin || ru != 0 || en != 0 || replacementMode != 0 || formatMode != 0 || barcode || proxy != nil else { return input }
        let result = NSMutableAttributedString(attributedString: input)
        if let proxy, AyuTextTools.previewHosts.indices.contains(proxy), let regex = AyuTextTools.tiktokPrefix {
            for match in regex.matches(in: input.string, range: NSRange(location: 0, length: input.length)).reversed() {
                var run = NSRange()
                let attrs = input.attributes(at: match.range.location, effectiveRange: &run)
                guard NSMaxRange(run) >= NSMaxRange(match.range), editable(attrs) else { continue }
                result.replaceCharacters(in: match.range, with: "https://" + AyuTextTools.previewHosts[proxy] + "/")
            }
        }
        if barcode || latin || ru != 0 || en != 0 {
            let input = NSAttributedString(attributedString: result)
            let tokens = try? NSRegularExpression(pattern: #"\S+"#)
            let original = input.string as NSString
            for token in (tokens?.matches(in: input.string, range: NSRange(location: 0, length: input.length)) ?? []).reversed() {
                let word = original.substring(with: token.range)
                let core = word.trimmingCharacters(in: .punctuationCharacters)
                if word.contains("@") || word.contains("://") || word.hasPrefix("#") || word.hasPrefix("/") || word.hasPrefix("$") || core.contains(".") && word.contains(where: { $0.isLetter }) || AyuTextTools.isBarcode(word) { continue }
                if barcode {
                    // Encode the whole word, retaining each character's style and UTF-16 boundaries.
                    let encoded = AyuTextTools.barcode(word, decode: false)
                    guard encoded != word else { continue }
                    let parts = encoded.components(separatedBy: "|")
                    guard parts.count == word.count else { continue }
                    let replacement = NSMutableAttributedString(string: "")
                    var offset = token.range.location
                    for (character, part) in zip(word, parts) {
                        var run = NSRange()
                        let attrs = input.attributes(at: offset, effectiveRange: &run)
                        offset += character.utf16.count
                        guard editable(attrs), NSMaxRange(run) >= offset else { break }
                        replacement.append(NSAttributedString(string: (replacement.length == 0 ? "" : "|") + part, attributes: attrs))
                    }
                    if replacement.string == encoded { result.replaceCharacters(in: token.range, with: replacement) }
                    continue
                }
                let wordRu = ru != 0 && word.unicodeScalars.contains(where: { (0x410...0x44f).contains($0.value) || $0.value == 1025 || $0.value == 1105 }) ? ru : 0
                let hasLatin = word.contains(where: { $0.isASCII && $0.isLetter })
                let wordEn = latin || hasLatin ? en : 0
                let styleDigits = wordRu != 0 || hasLatin
                input.enumerateAttributes(in: token.range, options: .reverse) { attrs, range, _ in
                    guard editable(attrs) else { return }
                    let value = original.substring(with: range).map { c in
                        if !styleDigits && c.isNumber { return String(c) }
                        return ayuStyleCharacter(latin ? (ayuLatinTable[c] ?? c) : c, russian: wordRu, english: wordEn)
                    }.joined()
                    result.replaceCharacters(in: range, with: NSAttributedString(string: value, attributes: attrs))
                }
            }
        }
        let modes = [[0, 2, 3, 5, 8, 1, 4][replacementMode], formatMode]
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
                result.enumerateAttribute(ChatTextInputAttributes.block, in: full, options: .reverse) { value, range, _ in
                    guard value == nil else { return }
                    result.addAttribute(ChatTextInputAttributes.block, value: ChatTextInputTextQuoteAttribute(kind: .quote, isCollapsed: false), range: range)
                }
                continue
            default: continue
            }
            result.enumerateAttributes(in: full, options: .reverse) { attrs, range, _ in
                if let block = attrs[ChatTextInputAttributes.block] as? ChatTextInputTextQuoteAttribute, case .code = block.kind { return }
                if attrs[ChatTextInputAttributes.monospace] != nil { return }
                if mode == 5, attrs[ChatTextInputAttributes.textUrl] != nil || attrs[ChatTextInputAttributes.textMention] != nil || attrs[ChatTextInputAttributes.date] != nil || attrs[ChatTextInputAttributes.customEmoji] != nil { return }
                for key in keys { result.addAttribute(key, value: true, range: range) }
            }
        }
        return result
    }
}

#if targetEnvironment(simulator)
func ayuEditorBehaviorProbe() -> [String: Bool] {
    let source = NSAttributedString(string: "Щука ёж @Юля #тег https://x.org/я")
    let latin = AyuComposerStyle.apply(source, latin: true, ru: 0, en: 0, replacementMode: 0, formatMode: 0)
    let replaced = AyuComposerStyle.apply(NSAttributedString(string: "A1 @name"), latin: false, ru: 0, en: 5, replacementMode: 1, formatMode: 0)
    let formatted = AyuComposerStyle.apply(source, latin: false, ru: 0, en: 0, replacementMode: 0, formatMode: 4)
    let first = ChatTextInputState(inputText: source, selectionRange: 0..<0)
    let other = ChatTextInputState(inputText: formatted, selectionRange: 1..<1)
    var shelf = AyuDraftShelf(drafts: [first])
    let selected = shelf.swap(current: other, index: 0)
    let token = ayuShortcutToken("👋 !hi next", caret: 6)
    let variables = AyuShortcuts.variables(title: "A {peer}", id: "42")
    let rule = AyuShortcuts.rules("!hi=one;!hi={chat} {cid}")[token?.0 ?? ""]
    var results: [String: Bool] = [:]
    results["LatRussLang"] = latin.string == "ẞuka öž @Юля #тег https://x.org/я" && ayuCyrillicText("ẞuka öž") == "Щука ёж"
    results["TextReplacement"] = replaced.string == "𝐀𝟏 @name" && replaced.attribute(ChatTextInputAttributes.bold, at: 0, effectiveRange: nil) != nil
    results["formatsend"] = formatted.string == source.string && formatted.attribute(ChatTextInputAttributes.bold, at: 0, effectiveRange: nil) != nil && formatted.attribute(ChatTextInputAttributes.italic, at: 0, effectiveRange: nil) != nil
    results["draft_shelf"] = selected == first && shelf.drafts == [other] && shelf.swap(current: first, index: 1) == nil && shelf.drafts == [other]
    results["EasyShortcuts"] = token?.1 == NSRange(location: 3, length: 3) && ayuShortcutToken("👋 !hi next", caret: 5) == nil && AyuShortcuts.expand(rule ?? "", variables: variables) == "A {peer} 42"
    return results
}

func ayuComposerProbe() -> [String: Bool] {
    let rules = AyuShortcuts.rules("!hi=old;!hi={chat} = {time} 👋\r\n!key={peer}=1;=no;!hi=")
    let values = ["{chat}": "Team {time}", "{time}": "10:59", "{peer}": "42"]
    let shortcuts = AyuShortcuts.expand(rules["!hi"] ?? "", variables: values) == "Team {time} = 10:59 👋"
        && AyuShortcuts.expand(rules["!key"] ?? "", variables: values) == "42=1"
    let source = NSMutableAttributedString(string: "A 👋 Link\nlet x = 2")
    let url = "https://example.org/test"
    source.addAttribute(ChatTextInputAttributes.textUrl, value: ChatTextInputTextUrlAttribute(url: url), range: NSRange(location: 5, length: 4))
    source.addAttribute(ChatTextInputAttributes.block, value: ChatTextInputTextQuoteAttribute(kind: .code(language: "swift"), isCollapsed: false), range: NSRange(location: 10, length: 9))
    let styled = AyuComposerStyle.apply(source, latin: false, ru: 0, en: 5, replacementMode: 1, formatMode: 8)
    let pieces = chatComposerTextMessages(effectiveInputText: styled).pieces
    let encoded = AyuComposerStyle.apply(source, latin: false, ru: 0, en: 0, replacementMode: 0, formatMode: 0, barcode: true)
    let links = NSMutableAttributedString(string: "👋 https://vm.tiktok.com/A https://tiktok.com/B https://not.tiktok.com/C")
    links.addAttribute(ChatTextInputAttributes.monospace, value: true, range: (links.string as NSString).range(of: "https://tiktok.com/B"))
    let preview = AyuComposerStyle.apply(links, latin: false, ru: 0, en: 0, replacementMode: 0, formatMode: 0, proxy: 1)
    var checks = ["shortcuts": shortcuts, "link": false, "code": false, "quote": false, "bold": false,
                  "barcode": encoded.string == "Illll 👋 Link\nlet x = 2",
                  "preview": preview.string == "👋 https://tnktok.com/A https://tiktok.com/B https://not.tiktok.com/C",
                  "remap": ayuPluginProbeEntityRemapping(),
                  "disabled": AyuComposerStyle.apply(source, latin: false, ru: 0, en: 0, replacementMode: 0, formatMode: 0) === source]
    guard pieces.count == 1, let piece = pieces.first, piece.text.string == "𝐀 👋 Link\nlet x = 2" else { return checks }
    for entity in piece.entities {
        switch entity.type {
        case let .TextUrl(value) where value == url && entity.range == 6..<10: checks["link"] = true
        case let .Pre(language) where language == "swift" && entity.range == 11..<20: checks["code"] = true
        case .BlockQuote where entity.range.contains(0) && entity.range.upperBound <= 11: checks["quote"] = true
        case .Bold where entity.range.contains(0) && entity.range.upperBound <= 11: checks["bold"] = true
        default: break
        }
    }
    return checks
}
#endif

extension ChatControllerImpl {
    func ayuStyledText(_ input: NSAttributedString) -> NSAttributedString {
        let latin = AyuChatOption.enabled("LatRussLang") && AyuChatOption.flag("LatRussLang.latin_rus_on", true)
        let replacement = AyuChatOption.enabled("TextReplacement")
        let format = AyuChatOption.enabled("formatsend")
        let barcode = AyuChatOption.enabled("BarcodeLang")
        let preview = AyuChatOption.enabled("itt")
        guard input.length > 0, latin || replacement || format || barcode || preview else { return input }
        let override = format ? UserDefaults.standard.object(forKey: "ayu.chat.format." + self.ayuScope) as? Int : nil
        return AyuComposerStyle.apply(input, latin: latin,
            ru: replacement ? AyuChatOption.int("TextReplacement.russian_style", 0, 0...2) : 0,
            en: replacement ? AyuChatOption.int("TextReplacement.english_style", 0, 0...5) : 0,
            replacementMode: replacement ? AyuChatOption.int("TextReplacement.message_format", 0, 0...6) : 0,
            formatMode: format ? (override ?? AyuChatOption.int("formatsend.mode", 0, 0...8)) : 0,
            barcode: barcode,
            proxy: preview ? AyuChatOption.int("itt.proxy", 0, 0...2) : nil)
    }

    func ayuComposerActions() -> [AyuChatAction] {
        guard canSendMessagesToChat(self.presentationInterfaceState), self.presentationInterfaceState.interfaceState.editMessage == nil else { return [] }
        var actions: [AyuChatAction] = [
            ("formatsend", "Формат отправки", "textformat", { chat in
                let scope = chat.ayuScope
                let key = "ayu.chat.format." + scope
                let select: (Int?) -> Void = { [weak chat] mode in
                    guard chat?.ayuScope == scope, AyuChatOption.enabled("formatsend") else { return }
                    UserDefaults.standard.set(mode, forKey: key)
                }
                var rows: [(String, () -> Void)] = [("Как в настройках", { select(nil) })]
                for (index, name) in ayuFormats.enumerated() { rows.append((name, { select(index) })) }
                chat.ayuChoices("Формат для этого чата", rows: rows)
            }),
            ("draft_shelf", "Черновики", "doc.on.doc", { $0.ayuDraftMenu() }),
            ("quick_stickers", "Недавние стикеры", "face.smiling", { $0.ayuRecentStickerMenu() })
        ]
        let input = self.presentationInterfaceState.interfaceState
        if AyuChatOption.enabled("send_file_text"), self.presentationInterfaceState.subject == nil, !input.composeInputState.isEmpty, input.composeInputState.content.isEntityExpressible(options: []), input.forwardMessageIds == nil, input.editMessage == nil, input.mediaDraftState == nil {
            let options = AyuTextFileOptions.current
            let scope = self.ayuScope
            actions.append(("send_file_text", "Отправить текст файлом", "doc.text", { chat in
                let text = input.composeInputState.content.plainText
                guard let data = AyuInputSuggestions.fileData(text) else { return }
                let title = chat.presentationInterfaceState.renderedPeer?.chatMainPeer.flatMap(EnginePeer.init)?.compactDisplayTitle ?? ""
                let file = options.render(text: text, title: title)
                chat.ayuSendFile(data, name: file.name, mime: "text/plain", plugin: "send_file_text", confirm: true, caption: file.caption) { controller in
                    let current = controller.presentationInterfaceState.interfaceState
                    return controller.ayuScope == scope && controller.viewIfLoaded?.window != nil && controller.presentationInterfaceState.subject == nil &&
                        current.composeInputState == input.composeInputState && current.replyMessageSubject == input.replyMessageSubject &&
                        current.editMessage == nil && current.forwardMessageIds == nil && current.mediaDraftState == nil &&
                        !options.generation.isEmpty && options == AyuTextFileOptions.current
                }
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
            var shelf = AyuDraftShelf(drafts: drafts)
            guard let selected = shelf.swap(current: draft, index: index) else { return }
            let updated = shelf.drafts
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
            let saved = (view.views[savedKey] as? OrderedItemListView)?.items.prefix(10).compactMap { $0.contents.get(SavedStickerItem.self)?.file._parse() } ?? []
            return (recent, AyuInputSuggestions.savedStickers(saved, id: { $0.fileId }))
        } |> deliverOnMainQueue).start(next: { [weak self] recent, saved in
            guard let self else { return }
            self.ayuChatTools.extras.recent = recent
            self.ayuChatTools.extras.stickers = saved
            self.ayuChatTools.extras.barSignature = ""
            self.updateAyuInputAccessories(frame: self.chatDisplayNode.currentInputPanelFrame())
        }))
    }

    private func ayuRecentStickerMenu() {
        guard self.ayuCanPickSticker, AyuChatOption.enabled("quick_stickers") else { return }
        let input = self.presentationInterfaceState.interfaceState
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
                        guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil,
                              self.presentationInterfaceState.interfaceState.composeInputState == input.composeInputState,
                              self.presentationInterfaceState.interfaceState.replyMessageSubject == input.replyMessageSubject else { return }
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

    private var ayuCanPickSticker: Bool {
        let state = self.presentationInterfaceState
        guard state.subject == nil, !self.context.isFrozen, canSendMessagesToChat(state), !state.isNotAccessible, !state.isPremiumRequiredForMessaging,
              state.interfaceState.editMessage == nil, state.interfaceState.forwardMessageIds == nil,
              state.interfaceState.selectionState == nil, state.interfaceState.mediaDraftState == nil,
              state.inputTextPanelState.mediaRecordingState == nil, state.search == nil,
              let peer = state.renderedPeer?.peer else { return false }
        if let channel = peer as? TelegramChannel, channel.hasBannedPermission(.banSendStickers, ignoreDefault: canBypassRestrictions(chatPresentationInterfaceState: state)) != nil { return false }
        if let group = peer as? TelegramGroup, group.hasBannedPermission(.banSendStickers) { return false }
        return true
    }

    func beginAyuQuickStickerSelection() -> ((UILongPressGestureRecognizer) -> Void)? {
        guard AyuChatOption.enabled("quick_stickers"), self.ayuCanPickSticker,
              let frame = self.chatDisplayNode.currentInputPanelFrame(), self.viewIfLoaded?.window != nil else { return nil }
        let host: UIView = self.chatDisplayNode.view
        let files = self.ayuChatTools.extras.recent
        let columns = min(files.count, 5, Int((host.bounds.width - 24) / 56))
        guard columns > 0 else { self.ayuRecentStickerMenu(); return nil }
        let rows = (files.count + columns - 1) / columns
        let width = CGFloat(columns) * 56
        let height = CGFloat(rows) * 56
        guard frame.minY - height > host.safeAreaInsets.top + 12 else { self.ayuRecentStickerMenu(); return nil }
        let grid = UIView(frame: CGRect(x: host.bounds.midX - width / 2, y: frame.minY - height - 8, width: width, height: height))
        grid.isUserInteractionEnabled = false
        grid.backgroundColor = self.presentationInterfaceState.theme.chat.inputPanel.panelBackgroundColor
        grid.layer.cornerRadius = 14
        let cells = files.enumerated().map { index, file -> AyuComposerButton in
            let cell = AyuComposerButton(frame: AyuInputSuggestions.stickerFrame(index, columns: columns, height: height))
            cell.layer.cornerRadius = 14
            cell.showSticker(file, context: self.context, size: 46)
            grid.addSubview(cell)
            return cell
        }
        host.addSubview(grid)
        let scope = self.ayuScope
        let input = self.presentationInterfaceState.interfaceState
        let feedback = UISelectionFeedbackGenerator()
        var selected: Int?
        return { [weak self] gesture in
            guard let self, self.ayuScope == scope, grid.window != nil, grid.superview === self.chatDisplayNode.view,
                  self.chatDisplayNode.currentInputPanelFrame() == frame, self.ayuCanPickSticker, AyuChatOption.enabled("quick_stickers"),
                  self.presentationInterfaceState.interfaceState.composeInputState == input.composeInputState,
                  self.presentationInterfaceState.interfaceState.replyMessageSubject == input.replyMessageSubject else {
                grid.removeFromSuperview()
                return
            }
            let point = gesture.location(in: grid)
            let index = cells.firstIndex { $0.frame.contains(point) }
            if gesture.state == .changed {
                if selected != index {
                    if let selected { cells[selected].backgroundColor = nil }
                    if let index {
                        cells[index].backgroundColor = self.presentationInterfaceState.theme.chat.inputPanel.panelControlAccentColor.withAlphaComponent(0.25)
                        feedback.selectionChanged()
                    }
                    selected = index
                }
            } else if gesture.state != .began {
                grid.removeFromSuperview()
                if gesture.state == .ended, let index, selected == index {
                    self.ayuSendSticker(files[index], plugin: "quick_stickers")
                }
            }
        }
    }

    private func ayuSendSticker(_ file: TelegramMediaFile, plugin: String) {
        guard AyuChatOption.enabled(plugin), self.ayuCanPickSticker else { return }
        let _ = self.controllerInteraction?.sendSticker(.standalone(media: file), false, false, nil, plugin == "sticker_hints_ecubz", nil, nil, nil, [])
    }

    private func ayuShortcutSuggestion(_ draft: ChatTextInputState) -> (String, NSRange)? {
        guard draft.selectionRange.isEmpty, draft.content.ayuIsPlainDraft,
              let (word, range) = ayuShortcutToken(draft.content.plainText, caret: draft.selectionRange.lowerBound) else { return nil }
        guard let template = AyuShortcuts.rules(AyuChatOption.text("EasyShortcuts.rules"))[word] else { return nil }
        let peer = self.presentationInterfaceState.renderedPeer?.chatMainPeer.flatMap(EnginePeer.init)
        let id = peer.map { String($0.id.id._internalGetInt64Value()) } ?? ""
        let variables = AyuShortcuts.variables(title: peer?.compactDisplayTitle ?? "", id: id)
        let result = AyuShortcuts.expand(template, variables: variables)
        return result.isEmpty || result == word ? nil : (result, range)
    }

    func updateAyuInputAccessories(frame: CGRect?) {
        let extras = self.ayuChatTools.extras
        let state = self.presentationInterfaceState
        if AyuChatOption.enabled("melodic_piano_typing") {
            extras.native.typing(state.interfaceState.composeInputState.content.length)
        }
        let plugins = ["floating_attach_button", "fast_answers", "sticker_bar", "sticker_hints_ecubz", "draft_shelf", "formatsend", "send_file_text", "smart_sender", "EasyShortcuts"]
        guard let frame, frame.minY > 44, state.subject == nil, plugins.contains(where: AyuChatOption.enabled), self.isNodeLoaded,
              self.chatDisplayNode.canShowAyuInputAccessories,
              state.interfaceState.editMessage == nil, state.interfaceState.selectionState == nil, state.search == nil,
              canSendMessagesToChat(state), state.inputTextPanelState.mediaRecordingState == nil, state.interfaceState.mediaDraftState == nil else {
            extras.bar?.isHidden = true
            return
        }
        let draft = state.interfaceState.composeInputState
        let text = draft.content.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = self.ayuScope
        let plain = draft.content.ayuIsPlainDraft
        let signature = "\(scope)|\(plain)|\(draft.selectionRange)|\(state.interfaceState.forwardMessageIds != nil)|\(draft.content.isEntityExpressible(options: []))|\(draft.content.plainText)"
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
            if AyuChatOption.enabled("EasyShortcuts"), let (expansion, range) = self.ayuShortcutSuggestion(draft) {
                button(expansion) { [weak self] in
                    guard let self, self.ayuScope == scope, AyuChatOption.enabled("EasyShortcuts"),
                          self.presentationInterfaceState.interfaceState.editMessage == nil,
                          self.presentationInterfaceState.interfaceState.composeInputState == draft else { return }
                    self.updateTextInputState(draft.replacingFlatRange(range, with: expansion))
                }
            }
            if AyuChatOption.enabled("floating_attach_button"), AyuInputSuggestions.canAttach(draftEmpty: draft.isEmpty, forwarding: state.interfaceState.forwardMessageIds != nil, editing: false, recording: false) {
                button("＋ Вложение") { [weak self] in
                    guard let self, self.ayuScope == scope, self.chatDisplayNode.canShowAyuInputAccessories,
                          AyuChatOption.enabled("floating_attach_button") else { return }
                    let current = self.presentationInterfaceState
                    guard current.interfaceState.composeInputState == draft,
                          AyuInputSuggestions.canAttach(draftEmpty: draft.isEmpty, forwarding: current.interfaceState.forwardMessageIds != nil, editing: current.interfaceState.editMessage != nil, recording: current.inputTextPanelState.mediaRecordingState != nil || current.interfaceState.mediaDraftState != nil) else { return }
                    self.presentAttachmentMenu(subject: .default)
                }
            }
            if plain, AyuChatOption.enabled("fast_answers"), !text.isEmpty {
                let contains = AyuChatOption.enabled("fast_answers.text_search")
                let answers = AyuChatOption.lines("fast_answers.entries", "Привет!|Спасибо!|Хорошо|Напишу позже")
                for answer in AyuInputSuggestions.answers(answers, text: text, contains: contains, minimum: AyuChatOption.int("fast_answers.min_len", 2, 1...20)) {
                    button(answer) { [weak self] in
                        guard let self, self.ayuScope == scope, AyuChatOption.enabled("fast_answers"), self.presentationInterfaceState.interfaceState.editMessage == nil else { return }
                        let current = self.presentationInterfaceState.interfaceState.composeInputState
                        guard current.content == draft.content else { return }
                        self.updateTextInputState(current.replacingFlatRange(NSRange(location: 0, length: current.content.length), with: answer))
                    }
                }
            }
            if plain, AyuChatOption.enabled("sticker_hints_ecubz"), !text.isEmpty {
                let sensitive = AyuChatOption.enabled("sticker_hints_ecubz.case_sensitive")
                for (word, file) in extras.bindings where AyuInputSuggestions.matchesSticker(word, text: text, sensitive: sensitive) {
                    button("", sticker: file) { [weak self] in
                        guard let self, self.ayuScope == scope, self.presentationInterfaceState.interfaceState.composeInputState == draft,
                              self.ayuChatTools.extras.bindings[word]?.fileId == file.fileId else { return }
                        self.ayuSendSticker(file, plugin: "sticker_hints_ecubz")
                    }
                }
            }
            if draft.isEmpty, AyuChatOption.enabled("sticker_bar"), AyuChatOption.flag("sticker_bar.panel_enabled", true) {
                for file in extras.stickers {
                    button("", sticker: file) { [weak self] in
                        guard let self, self.ayuScope == scope, self.presentationInterfaceState.interfaceState.composeInputState.isEmpty,
                              AyuChatOption.flag("sticker_bar.panel_enabled", true) else { return }
                        self.ayuSendSticker(file, plugin: "sticker_bar")
                    }
                }
            }
            if AyuChatOption.enabled("draft_shelf") || AyuChatOption.enabled("formatsend") || AyuChatOption.enabled("send_file_text") || AyuChatOption.enabled("smart_sender") {
                var actions = self.ayuComposerActions()
                if !draft.isEmpty, state.interfaceState.forwardMessageIds == nil, self.chatLocation.peerId?.namespace == Namespaces.Peer.CloudUser, AyuChatOption.enabled("smart_sender") {
                    actions.append(contentsOf: self.ayuVisualActions().filter { $0.0 == "smart_sender" })
                }
                for (id, title, _, _) in actions where id != "quick_stickers" && AyuChatOption.enabled(id) {
                    button(id == "smart_sender" ? "После прочтения" : title) { [weak self] in
                        guard let self, self.ayuScope == scope, AyuChatOption.enabled(id), self.chatDisplayNode.canShowAyuInputAccessories,
                              self.presentationInterfaceState.interfaceState.composeInputState == draft,
                              self.presentationInterfaceState.interfaceState.editMessage == nil else { return }
                        let choices = id == "smart_sender" ? self.ayuVisualActions() : self.ayuComposerActions()
                        guard let choice = choices.first(where: { $0.0 == id }) else { return }
                        if id == "smart_sender", self.ayuChatTools.extras.native.waiting != nil {
                            self.ayuChoices("После прочтения", rows: [(choice.1, { [weak self] in
                                guard let self, self.ayuScope == scope, self.ayuChatTools.extras.native.waiting != nil else { return }
                                self.ayuChatTools.extras.native.waiting = nil
                            })])
                        } else {
                            choice.3(self)
                        }
                    }
                }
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
