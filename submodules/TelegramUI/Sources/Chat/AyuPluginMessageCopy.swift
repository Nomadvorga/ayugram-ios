import AccountContext
import AyuPluginTelegramAdapter
import Foundation
import Pasteboard
import Postbox
import TelegramCore

/// The message menu's "Copy" for the text of one message. Plugins that hook Android's
/// `ChatActivity.getMessageContent` may replace the text first; without such a hook this is
/// `storeMessageTextInPasteboard`, called at once on the caller's thread.
func ayuPluginStoreCopiedMessageText(context: AccountContext, message: Message, text: String, entities: [MessageTextEntity]?) {
    AyuPluginTelegramAdapter.shared.applyMessageCopyHooks(account: context.account, message: message, text: text) { replaced in
        // A plugin's text is plain: the entities describe the text it replaced.
        storeMessageTextInPasteboard(replaced ?? text, entities: replaced == nil ? entities : nil)
    }
}
