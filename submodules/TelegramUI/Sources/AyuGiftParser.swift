import Foundation
import AccountContext
import SwiftSignalKit
import TelegramCore
import TextFormat

enum AyuGiftParser {
    private static let id = "gift_parser"
    private static let emojiIds: [String: Int64] = [
        "📥": 5443127283898405358, "⭐": 5463289097336405244, "🎁": 5203996991054432397,
        "💝": 5192879906295397710, "🧸": 5206502842478638898, "🌹": 5440911110838425969,
        "🎂": 5370999492914976897, "💐": 5190661263629243818, "🚀": 5445284980978621387,
        "🍾": 5370900768796711127, "🏆": 5409008750893734809, "💍": 5402100905883488232,
        "💎": 5471952986970267163
    ]

    static func matches(_ text: String) -> Bool {
        guard AyuChatOption.enabled(id) else { return false }
        let command = AyuChatOption.text(id + ".command", ".gift").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(command.isEmpty ? ".gift" : command) == .orderedSame
    }

    static func load(context: AccountContext, completion: @escaping (NSAttributedString?) -> Void) -> Disposable {
        let premium = context.isPremium
        let useEmoji = premium && AyuChatOption.flag(id + ".use_premium_emoji", true)
        let payments = context.engine.payments
        let request = MetaDisposable()
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak request] event in
            if event.object as? String == id { request?.dispose() }
        }
        // Refresh once. If the network is slow, use the last catalog kept by this account.
        let refresh = Signal<[StarGift]?, NoError> { subscriber in
            (payments.keepStarGiftsUpdated()
            |> timeout(6.0, queue: Queue.mainQueue(), alternate: .complete()))
            .start(completed: { subscriber.putCompletion() })
        }
        let catalog = refresh |> then(payments.cachedStarGifts() |> take(1))
        let emoji: Signal<[Int64: TelegramMediaFile], NoError>
        if useEmoji {
            emoji = context.engine.stickers.resolveInlineStickers(fileIds: Array(emojiIds.values))
            |> timeout(3.0, queue: Queue.mainQueue(), alternate: .single([:]))
        } else {
            emoji = .single([:])
        }
        request.set((combineLatest(catalog, emoji)
        |> take(1)
        |> deliverOnMainQueue
        |> afterDisposed { NotificationCenter.default.removeObserver(observer) }).start(next: { items, files in
            guard AyuChatOption.enabled(id) else { return }
            completion(items.map { format($0, premium: premium, files: files) })
        }))
        return request
    }

    private static func format(_ items: [StarGift], premium: Bool, files: [Int64: TelegramMediaFile]) -> NSAttributedString {
        var groups: [Int64: [String]] = [:]
        let now = Int64(Date().timeIntervalSince1970)
        for item in items {
            guard case let .generic(gift) = item, gift.soldOut == nil, !gift.flags.contains(.isAuction),
                  premium || !gift.flags.contains(.requiresPremium), (gift.availability?.remains ?? 1) > 0,
                  (gift.perUserLimit?.remains ?? 1) > 0, Int64(gift.lockedUntilDate ?? 0) <= now else { continue }
            var label = "🎁"
            for attribute in gift.file.attributes {
                switch attribute {
                case let .Sticker(text, _, _), let .CustomEmoji(_, _, text, _):
                    if !text.isEmpty { label = text }
                default: break
                }
            }
            groups[gift.price, default: []].append(label)
        }
        guard !groups.isEmpty else { return NSAttributedString(string: "Сейчас нет доступных подарков.") }

        let result = NSMutableAttributedString(string: "")
        func append(_ text: String, _ attributes: [NSAttributedString.Key: Any] = [:]) {
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        func emoji(_ text: String) {
            guard let fileId = emojiIds[text], let file = files[fileId] else { append(text); return }
            append(text, [ChatTextInputAttributes.customEmoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: fileId, file: file)])
        }
        emoji("📥")
        append(" Доступные подарки", [ChatTextInputAttributes.bold: true])
        for price in groups.keys.sorted() {
            append("\n")
            for label in groups[price] ?? [] { emoji(label); append(" ") }
            append("| ")
            append(String(price), [ChatTextInputAttributes.bold: true])
            append(" stars", [ChatTextInputAttributes.textUrl: ChatTextInputTextUrlAttribute(url: "tg://stars")])
            append(" ")
            emoji("⭐")
        }
        return result
    }
}
