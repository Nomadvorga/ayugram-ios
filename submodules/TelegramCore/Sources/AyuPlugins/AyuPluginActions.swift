import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import SGSimpleSettings

/// State changes a plugin may ask for (`telegram.action.*`). Each one goes through the call the
/// app itself makes for the same user action, so the app's own rules (ghost mode, what a
/// deletion removes for whom, the min/access-hash rules of cached peers) apply unchanged.

private func ayuPluginUnknownDialog<T>() -> Signal<T, AyuPluginCoreError> {
    return .fail(.invalidArguments("dialog_id is not known to the account"))
}

/// Deletes stored cloud messages of a dialog the way the chat screen does. `forEveryone` is
/// Android's `forAll`; a channel has one copy of each message, so there it is always true.
/// Completes once the deletion is recorded locally and queued for the server.
///
/// `dialogId` 0 is Android's `deleteMessages(..., dialogId = 0, ...)`: `ids` are the account-wide ids of
/// messages outside channels (private chats, basic groups, Saved Messages), which Android deletes with
/// `messages.deleteMessages`, a request that names no chat. A stored message is removed from its own chat.
/// An id that is not stored still reaches the server, as on Android: its removal is queued with the
/// account's own chat, whose queue sends the same chat-less request.
public func ayuPluginDeleteMessages(account: Account, dialogId: Int64, ids: [Int32], forEveryone: Bool) -> Signal<Never, AyuPluginCoreError> {
    if dialogId == 0 {
        let ownPeerId = account.peerId
        return account.postbox.transaction { transaction -> [MessageId] in
            let stored = transaction.messageIdsForGlobalIds(ids)
            let known = Set(stored.map { $0.id })
            return stored + ids.filter { !known.contains($0) }.map { MessageId(peerId: ownPeerId, namespace: Namespaces.Message.Cloud, id: $0) }
        }
        |> castError(AyuPluginCoreError.self)
        |> mapToSignal { messageIds -> Signal<Never, AyuPluginCoreError> in
            return TelegramEngine(account: account).messages.deleteMessagesInteractively(messageIds: messageIds, type: forEveryone ? .forEveryone : .forLocalPeer)
            |> castError(AyuPluginCoreError.self)
            |> ignoreValues
        }
    }
    return account.postbox.transaction { transaction -> PeerId? in
        return ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId)?.id
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { peerId -> Signal<Never, AyuPluginCoreError> in
        guard let peerId else {
            return ayuPluginUnknownDialog()
        }
        let messageIds = ids.map { MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: $0) }
        let type: InteractiveMessagesDeletionType = forEveryone || peerId.namespace == Namespaces.Peer.CloudChannel ? .forEveryone : .forLocalPeer
        return TelegramEngine(account: account).messages.deleteMessagesInteractively(messageIds: messageIds, type: type)
        |> castError(AyuPluginCoreError.self)
        |> ignoreValues
    }
}

/// Marks the incoming messages of a dialog up to the stored message `maxId` as read, as
/// scrolling to that message does.
///
/// A plugin's update hook runs before the update it is shown is applied, so a plugin that reads a message
/// "as it arrives" (Android's `markDialogAsRead` takes any id) names one that is not stored yet. An id above
/// the newest stored message of the dialog is therefore accepted, and the read is applied once the message
/// is stored, looked for over the next few seconds and then given up (logged). An id that is not stored and
/// not newer is refused as before.
public func ayuPluginReadDialog(account: Account, dialogId: Int64, maxId: Int32) -> Signal<Never, AyuPluginCoreError> {
    let postbox: Postbox = account.postbox
    let stateManager: AccountStateManager = account.stateManager
    return postbox.transaction { transaction -> (AyuPluginCoreError?, PeerId?) in
        guard let peer = ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId) else {
            return (.invalidArguments("dialog_id is not known to the account"), nil)
        }
        guard let message = transaction.getMessage(MessageId(peerId: peer.id, namespace: Namespaces.Message.Cloud, id: maxId)) else {
            if let top = transaction.getTopPeerMessageIndex(peerId: peer.id, namespace: Namespaces.Message.Cloud), top.id.id >= maxId {
                return (.invalidArguments("max_id is not a stored message of the dialog"), nil)
            }
            return (nil, peer.id)
        }
        _internal_applyMaxReadIndexInteractively(transaction: transaction, stateManager: stateManager, index: message.index)
        return (nil, nil)
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { error, awaited -> Signal<Never, AyuPluginCoreError> in
        if let error {
            return .fail(error)
        }
        if let awaited {
            let _ = ayuPluginReadDialogWhenStored(postbox: postbox, stateManager: stateManager, peerId: awaited, maxId: maxId, delays: [0.2, 0.5, 1.0, 2.0]).start()
        }
        return .complete()
    }
}

private func ayuPluginReadDialogWhenStored(postbox: Postbox, stateManager: AccountStateManager, peerId: PeerId, maxId: Int32, delays: [Double]) -> Signal<Never, NoError> {
    guard let first = delays.first else {
        NSLog("AyuPluginBridge: telegram.action.read_dialog gave up on a message that was never stored")
        return .complete()
    }
    return Signal<Void, NoError>.single(Void())
    |> delay(first, queue: Queue.concurrentDefaultQueue())
    |> mapToSignal { _ -> Signal<Bool, NoError> in
        return postbox.transaction { transaction -> Bool in
            guard let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: maxId)) else {
                return false
            }
            _internal_applyMaxReadIndexInteractively(transaction: transaction, stateManager: stateManager, index: message.index)
            return true
        }
    }
    |> mapToSignal { applied -> Signal<Never, NoError> in
        if applied {
            return .complete()
        }
        return ayuPluginReadDialogWhenStored(postbox: postbox, stateManager: stateManager, peerId: peerId, maxId: maxId, delays: Array(delays.dropFirst()))
    }
}

/// Marks every dialog with unread messages as read, each the way the chat list's "Mark as Read"
/// does (the topics of a forum included): the main list (`folderId` 0), the archive (1) or,
/// with a negative `folderId`, both. A dialog with no unread message that is only marked unread
/// by hand keeps its mark: Android reads the dialogs whose `unread_count` is above zero.
public func ayuPluginReadAllDialogs(account: Account, folderId: Int32) -> Signal<Never, AyuPluginCoreError> {
    let network: Network = account.network
    let viewTracker: AccountViewTracker = account.viewTracker
    let groups: [PeerGroupId]
    if folderId < 0 {
        groups = [.root, Namespaces.PeerGroup.archive]
    } else if folderId == 0 {
        groups = [.root]
    } else if folderId == Namespaces.PeerGroup.archive.rawValue {
        groups = [Namespaces.PeerGroup.archive]
    } else {
        groups = []
    }
    return account.postbox.transaction { transaction -> Void in
        for groupId in groups {
            for peerId in transaction.getUnreadChatListPeerIds(groupId: groupId, filterPredicate: nil, additionalFilter: nil, stopOnFirstMatch: false) {
                if let state = transaction.getCombinedPeerReadState(peerId), state.count == 0, state.markedUnread {
                    continue
                }
                _internal_togglePeerUnreadMarkInteractively(transaction: transaction, network: network, viewTracker: viewTracker, peerId: peerId, setToValue: false)
            }
        }
    }
    |> castError(AyuPluginCoreError.self)
    |> ignoreValues
}

/// Moves dialogs into the main list (`folderId` 0) or the archive (1) the way the chat list's
/// "Archive" and "Unarchive" do, which also unpins them. As on Android, a dialog that is not in
/// the chat list is skipped, and Saved Messages, the service notifications chat and a promoted
/// chat never go to the archive. The value is Android's result: 0 when no dialog was accepted,
/// 2 when the archive held no chat before, otherwise 1.
public func ayuPluginAddDialogsToFolder(account: Account, dialogIds: [Int64], folderId: Int32) -> Signal<Int32, AyuPluginCoreError> {
    let groupId: PeerGroupId
    if folderId == 0 {
        groupId = .root
    } else if folderId == Namespaces.PeerGroup.archive.rawValue {
        groupId = Namespaces.PeerGroup.archive
    } else {
        return .fail(.invalidArguments("folder_id must be 0 or 1"))
    }
    let accountPeerId = account.peerId
    return account.postbox.transaction { transaction -> Int32 in
        let toArchive = groupId != .root
        let createsArchive = toArchive && transaction.getTopChatListEntries(groupId: groupId, count: 1).isEmpty
        let promoted = Set(transaction.getAdditionalChatListItems().map { $0.peerId })
        var added = false
        for dialogId in dialogIds {
            guard let peerId = ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId)?.id else {
                continue
            }
            if toArchive && (peerId == accountPeerId || dialogId == 777000 || promoted.contains(peerId)) {
                continue
            }
            guard transaction.getPeerChatListIndex(peerId) != nil else {
                continue
            }
            added = true
            _internal_updatePeerGroupIdInteractively(transaction: transaction, peerId: peerId, groupId: groupId)
        }
        return !added ? 0 : (createsArchive ? 2 : 1)
    }
    |> castError(AyuPluginCoreError.self)
}

/// Hands a boxed `Updates` to the account's state manager, as a caller of `Network.request`
/// does with a response. It passes the update hooks like a container the server pushed.
public func ayuPluginProcessUpdates(account: Account, updates: Data) throws {
    guard let parsed = Api.parse(Buffer(data: updates)) as? Api.Updates else {
        throw AyuPluginCoreError.invalidArguments("updates is not an Updates object of layer \(ayuPluginApiLayer)")
    }
    account.stateManager.addUpdates(parsed)
}

/// Merges boxed `User` and `Chat` objects into the peer cache exactly as the users and chats
/// of a response are merged (a `min` object never replaces a full one, an access hash is kept).
public func ayuPluginStorePeers(account: Account, users: [Data], chats: [Data]) -> Signal<Never, AyuPluginCoreError> {
    var parsedUsers: [Api.User] = []
    for data in users {
        guard let user = Api.parse(Buffer(data: data)) as? Api.User else {
            return .fail(.invalidArguments("users must hold User objects of layer \(ayuPluginApiLayer)"))
        }
        parsedUsers.append(user)
    }
    var parsedChats: [Api.Chat] = []
    for data in chats {
        guard let chat = Api.parse(Buffer(data: data)) as? Api.Chat else {
            return .fail(.invalidArguments("chats must hold Chat objects of layer \(ayuPluginApiLayer)"))
        }
        parsedChats.append(chat)
    }
    let accountPeerId = account.peerId
    return account.postbox.transaction { transaction -> Void in
        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: AccumulatedPeers(transaction: transaction, chats: parsedChats, users: parsedUsers))
    }
    |> castError(AyuPluginCoreError.self)
    |> ignoreValues
}

/// Starts the request that refreshes the cached full info of a user (`isUser`), or of a group
/// or channel, and completes once it is started; the result arrives in the cache.
public func ayuPluginLoadFullPeer(account: Account, isUser: Bool, id: Int64) -> Signal<Never, AyuPluginCoreError> {
    let accountPeerId = account.peerId
    let network = account.network
    let postbox = account.postbox
    return postbox.transaction { transaction -> PeerId? in
        return ayuPluginCachedPeer(transaction: transaction, dialogId: isUser ? id : -id)?.id
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { peerId -> Signal<Never, AyuPluginCoreError> in
        guard let peerId else {
            return .fail(.invalidArguments("id is not known to the account"))
        }
        let _ = _internal_fetchAndUpdateCachedPeerData(accountPeerId: accountPeerId, peerId: peerId, network: network, postbox: postbox).start()
        return .complete()
    }
}

/// Brings the account's installed sticker sets of one kind (Android's `TYPE_IMAGE` 0,
/// `TYPE_MASK` 1 or `TYPE_EMOJIPACKS` 5) up to date with the server: the synchronization the
/// app queues when the server says the sets changed. It compares hashes, so it changes nothing
/// when the stored sets are current. Completes once the synchronization is queued.
public func ayuPluginSynchronizeStickerSets(account: Account, type: Int32) -> Signal<Never, AyuPluginCoreError> {
    let namespace: SynchronizeInstalledStickerPacksOperationNamespace
    switch type {
    case 0: namespace = .stickers
    case 1: namespace = .masks
    case 5: namespace = .emoji
    default: return .fail(.invalidArguments("type must be 0, 1 or 5"))
    }
    return account.postbox.transaction { transaction -> Void in
        addSynchronizeInstalledStickerPacksOperation(transaction: transaction, namespace: namespace, content: .sync, noDelay: false)
    }
    |> castError(AyuPluginCoreError.self)
    |> ignoreValues
}

/// Whether the shared media player plays the file as music; the rule of its playlist item
/// (`MessageMediaPlaylistItem.playbackData`): the first audio or video attribute decides, then
/// an `audio/` MIME type, then a `.wav` or `.opus` name.
private func ayuPluginPlaysAsMusic(_ file: TelegramMediaFile) -> Bool {
    for attribute in file.attributes {
        switch attribute {
        case let .Audio(isVoice, _, _, _, _):
            return !isVoice
        case .Video:
            return false
        default:
            break
        }
    }
    if file.mimeType.hasPrefix("audio/") {
        return true
    }
    if let fileName = file.fileName {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ext == "wav" || ext == "opus"
    }
    return false
}

/// The messages of a plugin's playlist as the shared media player takes them, in the order
/// given. Each is a boxed cloud `Message` whose file the player plays as music; it is rendered
/// from the object itself (a search result need not be stored), with the peers the account has
/// cached.
public func ayuPluginPlaylistMessages(account: Account, messages: [Data]) -> Signal<[Message], AyuPluginCoreError> {
    var parsed: [(MessageId, StoreMessage)] = []
    for data in messages {
        guard ayuPluginConstructorId(data) != nil, let object = Api.parse(Buffer(data: data)) as? Api.Message,
              let message = StoreMessage(apiMessage: object, accountPeerId: account.peerId, peerIsForum: false),
              case let .Id(id) = message.id, id.namespace == Namespaces.Message.Cloud else {
            return .fail(.invalidArguments("messages must hold Message objects of layer \(ayuPluginApiLayer)"))
        }
        guard let file = message.media.first(where: { $0 is TelegramMediaFile }) as? TelegramMediaFile, ayuPluginPlaysAsMusic(file) else {
            return .fail(.invalidArguments("messages must hold music messages"))
        }
        parsed.append((id, message))
    }
    guard Set(parsed.map { $0.0 }).count == parsed.count else {
        return .fail(.invalidArguments("messages must not repeat a message"))
    }
    return account.postbox.transaction { transaction -> [Message] in
        var peers: [PeerId: Peer] = [:]
        for (id, message) in parsed {
            for peerId in [id.peerId, message.authorId].compactMap({ $0 }) where peers[peerId] == nil {
                peers[peerId] = transaction.getPeer(peerId)
            }
        }
        return parsed.compactMap { locallyRenderedMessage(message: $0.1, peers: peers) }
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { rendered -> Signal<[Message], AyuPluginCoreError> in
        guard rendered.count == parsed.count else {
            return .fail(.invalidArguments("messages could not be read"))
        }
        return .single(rendered)
    }
}

/// Android's `MessagesController.markReactionsAsRead(dialogId, 0)` (`messageId` 0): the reactions of the
/// whole dialog become seen and `messages.readReactions` is queued, which is the reaction half of the
/// app's "mark all reactions as read" (`AccountViewTracker.updateMarkAllReactionsAndPollVotesSeen`); poll
/// votes are left alone, as Android has a separate call for them.
///
/// Android's `MessagesStorage.markMessageReactionsAsRead(dialogId, 0, messageId)` (`messageId` above 0):
/// the reactions of that one stored message become seen and the dialog's counter drops by one. Nothing is
/// sent, as on Android, so the server's count returns with the next refresh of the dialog.
public func ayuPluginReadReactions(account: Account, dialogId: Int64, messageId: Int32) -> Signal<Never, AyuPluginCoreError> {
    return account.postbox.transaction { transaction -> AyuPluginCoreError? in
        guard let peer = ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId) else {
            return .invalidArguments("dialog_id is not known to the account")
        }
        let peerId = peer.id
        let ids: [MessageId]
        if messageId > 0 {
            let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: messageId)
            guard let message = transaction.getMessage(id), message.tags.contains(.unseenReaction) else {
                return nil
            }
            ids = [id]
        } else {
            ids = transaction.getMessageIndicesWithTag(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, tag: .unseenReaction).map({ $0.id })
        }
        for id in ids {
            transaction.updateMessage(id, update: { currentMessage in
                let storeForwardInfo = currentMessage.forwardInfo.flatMap(StoreMessageForwardInfo.init)
                var attributes = currentMessage.attributes
                for i in 0 ..< attributes.count {
                    if let attribute = attributes[i] as? ReactionsMessageAttribute {
                        attributes[i] = attribute.withAllSeen()
                        break
                    }
                }
                var tags = currentMessage.tags
                tags.remove(.unseenReaction)
                return .update(StoreMessage(id: currentMessage.id, customStableId: nil, globallyUniqueId: currentMessage.globallyUniqueId, groupingKey: currentMessage.groupingKey, threadId: currentMessage.threadId, timestamp: currentMessage.timestamp, flags: StoreMessageFlags(currentMessage.flags), tags: tags, globalTags: currentMessage.globalTags, localTags: currentMessage.localTags, forwardInfo: storeForwardInfo, authorId: currentMessage.author?.id, text: currentMessage.text, attributes: attributes, media: currentMessage.media))
            })
        }
        if let summary = transaction.getMessageTagSummary(peerId: peerId, threadId: nil, tagMask: .unseenReaction, namespace: Namespaces.Message.Cloud, customTag: nil) {
            if messageId > 0 {
                transaction.replaceMessageTagSummary(peerId: peerId, threadId: nil, tagMask: .unseenReaction, namespace: Namespaces.Message.Cloud, customTag: nil, count: max(0, summary.count - 1), maxId: summary.range.maxId)
            } else {
                var maxId: Int32 = summary.range.maxId
                if let index = transaction.getTopPeerMessageIndex(peerId: peerId, namespace: Namespaces.Message.Cloud) {
                    maxId = index.id.id
                }
                transaction.replaceMessageTagSummary(peerId: peerId, threadId: nil, tagMask: .unseenReaction, namespace: Namespaces.Message.Cloud, customTag: nil, count: 0, maxId: maxId)
                addSynchronizeMarkAllUnseenReactionsOperation(transaction: transaction, peerId: peerId, maxId: summary.range.maxId, threadId: nil)
            }
        }
        return nil
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { error -> Signal<Never, AyuPluginCoreError> in
        if let error {
            return .fail(error)
        }
        return .complete()
    }
}

/// Android's `StoriesController.markStoriesAsReadFromServer(dialogId, maxStoryId)`: what the app does
/// when the server says the stories of a peer were read up to `maxId` on another device
/// (`applyUpdateReadStories`). Nothing is sent.
public func ayuPluginReadStoriesLocally(account: Account, dialogId: Int64, maxId: Int32) -> Signal<Never, AyuPluginCoreError> {
    let stateManager: AccountStateManager = account.stateManager
    return account.postbox.transaction { transaction -> PeerId? in
        guard let peer = ayuPluginCachedPeer(transaction: transaction, dialogId: dialogId) else {
            return nil
        }
        var appliedMaxReadId = maxId
        if let currentState = transaction.getPeerStoryState(peerId: peer.id)?.entry.get(Stories.PeerState.self) {
            appliedMaxReadId = max(appliedMaxReadId, currentState.maxReadId)
        }
        transaction.setPeerStoryState(peerId: peer.id, state: Stories.PeerState(maxReadId: appliedMaxReadId).postboxRepresentation)
        return peer.id
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { peerId -> Signal<Never, AyuPluginCoreError> in
        guard let peerId else {
            return .fail(.invalidArguments("dialog_id is not known to the account"))
        }
        stateManager.injectStoryUpdates(updates: [.read(peerId: peerId, maxId: maxId)])
        return .complete()
    }
}

/// AyuGram's ghost mode: the master switch of the app's own setting (`AyuGhostSettings`), which is one
/// setting for every account.
public func ayuPluginGhostModeActive() -> Bool {
    return AyuGhostSettings.shared.isGhostModeActive
}
