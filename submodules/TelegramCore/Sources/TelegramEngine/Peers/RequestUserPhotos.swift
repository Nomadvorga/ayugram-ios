
import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit


public struct TelegramPeerPhoto {
    public let image: TelegramMediaImage
    public let reference: TelegramMediaImageReference?
    public let date: Int32
    public let index: Int
    public let totalCount: Int
    public let messageId: MessageId?
    public init(image: TelegramMediaImage, reference: TelegramMediaImageReference?, date: Int32, index: Int, totalCount: Int, messageId: MessageId?) {
        self.image = image
        self.reference = reference
        self.date = date
        self.index = index
        self.totalCount = totalCount
        self.messageId = messageId
    }
}

func _internal_requestPeerPhotos(accountPeerId: PeerId, postbox: Postbox, network: Network, peerId: PeerId) -> Signal<[TelegramPeerPhoto], NoError> {
    return _internal_peerPhotoPage(accountPeerId: accountPeerId, postbox: postbox, network: network, peerId: peerId, offset: 0, chatLimit: 1000)
    |> map { $0?.photos ?? [] }
}

public struct PeerPhotoPage {
    public let photos: [TelegramPeerPhoto]
    public let nextOffset: Int32?
}

func _internal_peerPhotoPage(accountPeerId: PeerId, postbox: Postbox, network: Network, peerId: PeerId, offset: Int32, chatLimit: Int32) -> Signal<PeerPhotoPage?, NoError> {
    return postbox.transaction{ transaction -> Peer? in
        return transaction.getPeer(peerId)
    }
    |> mapToSignal { peer -> Signal<PeerPhotoPage?, NoError> in
        if let peer = peer as? TelegramUser, let inputUser = apiInputUser(peer) {
            return network.request(Api.functions.photos.getUserPhotos(userId: inputUser, offset: offset, maxId: 0, limit: 100))
            |> map {Optional($0)}
            |> mapError {_ in}
            |> `catch` { _ -> Signal<Api.photos.Photos?, NoError> in
                return .single(nil)
            }
            |> map { result -> PeerPhotoPage? in
                if let result = result {
                    let totalCount:Int
                    let photos: [Api.Photo]
                    switch result {
                        case let .photos(photosData):
                            let (photosValue, _) = (photosData.photos, photosData.users)
                            photos = photosValue
                            totalCount = Int(offset) + photos.count
                        case let .photosSlice(photosSliceData):
                            let (count, photosValue, _) = (photosSliceData.count, photosSliceData.photos, photosSliceData.users)
                            photos = photosValue
                            totalCount = Int(count)
                    }
                    
                    var images: [TelegramPeerPhoto] = []
                    for i in 0 ..< photos.count {
                        if let image = telegramMediaImageFromApiPhoto(photos[i]), let reference = image.reference {
                            var date: Int32 = 0
                            switch photos[i] {
                                case let .photo(photoData):
                                    let apiDate = photoData.date
                                    date = apiDate
                                case .photoEmpty:
                                    break
                            }
                            images.append(TelegramPeerPhoto(image: image, reference: reference, date: date, index: Int(offset) + i, totalCount: totalCount, messageId: nil))
                        }
                    }
                    
                    let end = Int(offset) + photos.count
                    return PeerPhotoPage(photos: images, nextOffset: !photos.isEmpty && end < totalCount ? Int32(exactly: end) : nil)
                } else {
                    return nil
                }
            }
        } else if let peer = peer, let inputPeer = apiInputPeer(peer) {
            return network.request(Api.functions.messages.search(flags: 0, peer: inputPeer, q: "", fromId: nil, savedPeerId: nil, savedReaction: nil, topMsgId: nil, filter: .inputMessagesFilterChatPhotos, minDate: 0, maxDate: 0, offsetId: 0, addOffset: offset, limit: chatLimit, maxId: 0, minId: 0, hash: 0))
            |> map(Optional.init)
            |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                return .single(nil)
            }
            |> mapToSignal { result -> Signal<PeerPhotoPage?, NoError> in
                if let result = result {
                    let messages: [Api.Message]
                    let chats: [Api.Chat]
                    let users: [Api.User]
                    let total: Int
                    switch result {
                        case let .channelMessages(channelMessagesData):
                            total = Int(channelMessagesData.count)
                            let (apiMessages, apiChats, apiUsers) = (channelMessagesData.messages, channelMessagesData.chats, channelMessagesData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messages(messagesData):
                            total = Int(offset) + messagesData.messages.count
                            let (apiMessages, apiChats, apiUsers) = (messagesData.messages, messagesData.chats, messagesData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messagesSlice(messagesSliceData):
                            total = Int(messagesSliceData.count)
                            let (apiMessages, apiChats, apiUsers) = (messagesSliceData.messages, messagesSliceData.chats, messagesSliceData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case .messagesNotModified:
                            total = 0
                            messages = []
                            chats = []
                            users = []
                    }
                    
                    let end = Int(offset) + messages.count
                    let next = !messages.isEmpty && end < total ? Int32(exactly: end) : nil
                    return postbox.transaction { transaction -> [Message] in
                        var peers: [PeerId: Peer] = [:]
                        
                        for user in users {
                            if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
                                peers[user.id] = user
                            }
                        }
                        
                        for chat in chats {
                            if let groupOrChannel = parseTelegramGroupOrChannel(chat: chat) {
                                peers[groupOrChannel.id] = groupOrChannel
                            }
                        }
                        
                        var renderedMessages: [Message] = []
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum), let renderedMessage = locallyRenderedMessage(message: message, peers: peers) {
                                renderedMessages.append(renderedMessage)
                            }
                        }
                        
                        return renderedMessages
                    } |> map { messages -> PeerPhotoPage? in
                        var photos: [TelegramPeerPhoto] = []
                        var index = Int(offset)
                        for message in messages {
                            if let media = message.media.first as? TelegramMediaAction {
                                switch media.action {
                                    case let .photoUpdated(image):
                                        if let image = image {
                                            photos.append(TelegramPeerPhoto(image: image, reference: image.reference, date: message.timestamp, index: index, totalCount: total, messageId: message.id))
                                        }
                                    default:
                                        break
                                }
                            }
                            index += 1
                        }
                        return PeerPhotoPage(photos: photos, nextOffset: next)
                    }
                    
                } else {
                    return .single(nil)
                }
            }
        } else {
            return .single(nil)
        }
    }
}
