import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// Adds a sticker to the account's favourites or removes it, as the sticker menu's "Add to Favorites" does
/// (`TelegramEngine.Stickers.toggleStickerSaved`): the local list changes first (the oldest entry leaves when
/// the account's limit is reached) and the server follows through the saved-stickers synchronization.
/// Throws for a document that is not a sticker of this layer; started and not waited for.
public func ayuPluginFaveSticker(account: Account, document: Data, remove: Bool) throws {
    guard ayuPluginConstructorId(document) != nil, let parsed = Api.parse(Buffer(data: document)) as? Api.Document,
          let file = telegramMediaFileFromApiDocument(parsed, altDocuments: nil) else {
        throw AyuPluginCoreError.invalidArguments("document is not a document of layer \(ayuPluginApiLayer)")
    }
    guard file.isSticker || file.isAnimatedSticker || file.isVideoSticker else {
        throw AyuPluginCoreError.invalidArguments("document is not a sticker")
    }
    let _ = _internal_toggleStickerSaved(postbox: account.postbox, network: account.network, accountPeerId: account.peerId, file: file, saved: !remove).start()
}
