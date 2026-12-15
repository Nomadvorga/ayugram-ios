import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit

public enum GetMessagesResult {
    case progress
    case result([Message])
}

public enum GetMessagesStrategy  {
    case local
    case cloud(skipLocal: Bool)
}

public enum GetMessagesError {
    case privateChannel
}

extension TelegramEngine.Messages {
    /// Read-only check for a confirmed batch. Never infer absence from a cache miss or an incomplete response.
    public func ayuUnavailableMessages(_ ids: [MessageId]) -> Signal<Set<MessageId>?, NoError> {
        guard let peerId = ids.first?.peerId, ids.count <= 100, Set(ids).count == ids.count,
              ids.allSatisfy({ $0.peerId == peerId && $0.namespace == Namespaces.Message.Cloud && $0.id > 0 }) else { return .single(nil) }
        let account = self.account
        let input = ids.map { Api.InputMessage.inputMessageID(.init(id: $0.id)) }
        return account.postbox.transaction { transaction -> Api.InputChannel? in
            guard let peer = transaction.getPeer(peerId) else { return nil }
            return apiInputChannel(peer)
        }
        |> mapToSignal { channel -> Signal<Set<MessageId>?, NoError> in
            let request: Signal<Api.messages.Messages, MTRpcError>
            if peerId.namespace == Namespaces.Peer.CloudChannel, let channel {
                request = account.network.request(Api.functions.channels.getMessages(channel: channel, id: input), automaticFloodWait: false)
            } else if peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudUser {
                request = account.network.request(Api.functions.messages.getMessages(id: input), automaticFloodWait: false)
            } else { return .single(nil) }
            return request |> map { response -> Set<MessageId>? in
                let messages: [Api.Message]
                switch response {
                case let .messages(data): messages = data.messages
                case let .messagesSlice(data): messages = data.messages
                case let .channelMessages(data): messages = data.messages
                case .messagesNotModified: return nil
                }
                var pending = Set(ids)
                var missing = Set<MessageId>()
                for message in messages {
                    let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.rawId)
                    guard pending.remove(id) != nil, message.id().map({ $0 == id }) ?? true else { return nil }
                    if case .messageEmpty = message { missing.insert(id) }
                }
                return pending.isEmpty ? missing : nil
            } |> `catch` { _ -> Signal<Set<MessageId>?, NoError> in .single(nil) }
        }
        |> timeout(15, queue: .mainQueue(), alternate: .single(nil))
    }
}

func _internal_getMessagesLoadIfNecessary(_ messageIds: [MessageId], postbox: Postbox, network: Network, accountPeerId: PeerId, strategy: GetMessagesStrategy = .cloud(skipLocal: false)) -> Signal<GetMessagesResult, GetMessagesError> {
    let postboxSignal = postbox.transaction { transaction -> ([Message], Set<MessageId>, SimpleDictionary<PeerId, Peer>) in
        var ids = messageIds
        
        if let cachedData = transaction.getPeerCachedData(peerId: messageIds[0].peerId) as? CachedChannelData {
            if let minAvailableMessageId = cachedData.minAvailableMessageId {
                ids = ids.filter({$0 < minAvailableMessageId})
            }
        }
        
        var messages:[Message] = []
        var missingMessageIds:Set<MessageId> = Set()
        var supportPeers: SimpleDictionary<PeerId, Peer> = SimpleDictionary()
        for messageId in ids {
            if case let .cloud(skipLocal) = strategy, skipLocal {
                missingMessageIds.insert(messageId)
                if let peer = transaction.getPeer(messageId.peerId) {
                    supportPeers[messageId.peerId] = peer
                }
            } else {
                if let message = transaction.getMessage(messageId) {
                    messages.append(message)
                    
                } else {
                    missingMessageIds.insert(messageId)
                    if let peer = transaction.getPeer(messageId.peerId) {
                        supportPeers[messageId.peerId] = peer
                    }
                }
            }
        }
        return (messages, missingMessageIds, supportPeers)
    }
    
    if case .cloud = strategy {
        return postboxSignal
        |> castError(GetMessagesError.self)
        |> mapToSignal { (existMessages, missingMessageIds, supportPeers) in
            var signals: [Signal<(Peer, [Api.Message], [Api.Chat], [Api.User]), GetMessagesError>] = []
            for (peerId, messageIds) in messagesIdsGroupedByPeerId(missingMessageIds) {
                if let peer = supportPeers[peerId] {
                    var signal: Signal<Api.messages.Messages, MTRpcError>?
                    if peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup {
                        signal = network.request(Api.functions.messages.getMessages(id: messageIds.map({ Api.InputMessage.inputMessageID(.init(id: $0.id)) })))
                    } else if peerId.namespace == Namespaces.Peer.CloudChannel {
                        if let inputChannel = apiInputChannel(peer) {
                            signal = network.request(Api.functions.channels.getMessages(channel: inputChannel, id: messageIds.map({ Api.InputMessage.inputMessageID(.init(id: $0.id)) })))
                        }
                    }
                    if let signal = signal {
                        signals.append(signal |> map { result in
                            switch result {
                                case let .messages(messagesData):
                                    let (messages, _, chats, users) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                                    return (peer, messages, chats, users)
                                case let .messagesSlice(messagesSliceData):
                                    let (_, _, _, _, _, messages, _, chats, users) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                                    return (peer, messages, chats, users)
                                case let .channelMessages(channelMessagesData):
                                    let (_, _, _, _, messages, apiTopics, chats, users) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                                    let _ = apiTopics
                                    return (peer, messages, chats, users)
                                case .messagesNotModified:
                                    return (peer, [], [], [])
                            }
                            } |> `catch` { error in
                                if error.errorDescription == "CHANNEL_PRIVATE" {
                                    return .fail(.privateChannel)
                                } else {
                                    return Signal<(Peer, [Api.Message], [Api.Chat], [Api.User]), GetMessagesError>.single((peer, [], [], []))
                                }
                            })
                    }
                }
            }
            
            return .single(.progress) 
            |> castError(GetMessagesError.self)
            |> then(combineLatest(signals) |> mapToSignal { results -> Signal<GetMessagesResult, GetMessagesError> in
                return postbox.transaction { transaction -> GetMessagesResult in
                    for (peer, messages, chats, users) in results {
                        if !messages.isEmpty {
                            var storeMessages: [StoreMessage] = []
                            
                            for message in messages {
                                if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum) {
                                    storeMessages.append(message)
                                }
                            }
                            _ = transaction.addMessages(storeMessages, location: .Random)
                        }
                        
                        let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                    }
                    var loadedMessages:[Message] = []
                    for messageId in missingMessageIds {
                        if let message = transaction.getMessage(messageId) {
                            loadedMessages.append(message)
                        }
                    }
                    
                    return .result(existMessages + loadedMessages)
                }
                |> castError(GetMessagesError.self)
            })
        }
    } else {
        return postboxSignal
        |> castError(GetMessagesError.self)
        |> map {
            return .result($0.0)
        }
    }
}
