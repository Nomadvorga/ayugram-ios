import Foundation
import Postbox
import SwiftSignalKit

/// Android's `MessagesController.deleteMessages(..., cacheOnly = true)`: the stored cloud messages `ids` of a
/// dialog leave this device's database, and with it every list that shows them. Nothing is sent: the caller
/// has deleted them on the server already, or wants them gone here only. This is the removal the account
/// state applies for `updateDeleteMessages`. An id that is not stored changes nothing.
public func ayuPluginDeleteMessagesLocally(account: Account, dialogId: Int64, ids: [Int32]) -> Signal<Never, AyuPluginCoreError> {
    return account.postbox.transaction { transaction -> Bool in
        guard let peerId = ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId)?.id else {
            return false
        }
        let messageIds = ids.map { MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0) }
        _internal_deleteMessages(transaction: transaction, mediaBox: account.postbox.mediaBox, ids: messageIds)
        return true
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { known -> Signal<Never, AyuPluginCoreError> in
        return known ? .complete() : .fail(.invalidArguments("dialog_id is not known to the account"))
    }
}
