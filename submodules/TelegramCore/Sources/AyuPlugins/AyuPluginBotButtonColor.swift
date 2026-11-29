import Foundation
import SwiftSignalKit

private let ayuPluginBotButtonColorsDisabled = Atomic<(() -> Bool)?>(value: nil)

/// Sets what tells whether a plugin switched off the colours of the buttons bots send under messages
/// (Android: a hook that makes `BotInlineKeyboard.ButtonBot.getColor` answer `NONE`); nil when the
/// plugin bridge is not bound. The source is read where a button is laid out and must be cheap.
public func ayuPluginSetBotButtonColorsDisabled(_ source: (() -> Bool)?) {
    let _ = ayuPluginBotButtonColorsDisabled.swap(source)
}

/// The colour a button under a message is drawn with: its style's, or none for a bot's button while a
/// plugin holds the override. A button the app makes itself (`isBotButton` false) keeps its colour, as
/// Android's hook is on the bot's buttons only.
public func ayuPluginBotButtonColor(_ button: ReplyMarkupButton, isBotButton: Bool) -> ReplyMarkupButton.Style.Color? {
    guard let color = button.style?.color else {
        return nil
    }
    if isBotButton, let disabled = ayuPluginBotButtonColorsDisabled.with({ $0 }), disabled() {
        return nil
    }
    return color
}
