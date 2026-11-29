import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// The file of a peer's small profile photo in the media box, fetched the way the avatar views fetch it.
/// One value: the path once the file is complete, or nil for a peer that is not cached, has no photo, or whose
/// photo could not be fetched.
public func ayuPluginPeerPhotoPath(account: Account, isUser: Bool, id: Int64) -> Signal<String?, NoError> {
    let mediaBox = account.postbox.mediaBox
    return account.postbox.transaction { transaction -> (PeerReference, MediaResource)? in
        guard let peer = ayuPluginCachedPeer(transaction: transaction, dialogId: isUser ? id : -id),
              let representation = peer.smallProfileImage, let reference = PeerReference(peer) else {
            return nil
        }
        return (reference, representation.resource)
    }
    |> mapToSignal { found -> Signal<String?, NoError> in
        guard let (reference, resource) = found else {
            return .single(nil)
        }
        return Signal { subscriber in
            let data = mediaBox.resourceData(resource).start(next: { data in
                if data.complete {
                    subscriber.putNext(data.path)
                    subscriber.putCompletion()
                }
            })
            let fetch = fetchedMediaResource(mediaBox: mediaBox, userLocation: .other, userContentType: .avatar,
                                             reference: .avatar(peer: reference, resource: resource), statsCategory: .generic).start(error: { _ in
                subscriber.putNext(nil)
                subscriber.putCompletion()
            })
            return ActionDisposable {
                data.dispose()
                fetch.dispose()
            }
        }
    }
}

/// The file of one thumbnail of a document (`type` is its `PhotoSize.type`) in the media box, fetched as the
/// sticker views fetch it. One value: the path once the file is complete, or nil for a document without that
/// thumbnail or one that could not be fetched.
public func ayuPluginDocumentThumbPath(account: Account, document: Data, type: String) -> Signal<String?, NoError> {
    guard ayuPluginConstructorId(document) != nil, let parsed = Api.parse(Buffer(data: document)) as? Api.Document,
          let file = telegramMediaFileFromApiDocument(parsed, altDocuments: nil),
          let resource = file.previewRepresentations.lazy.compactMap({ $0.resource as? CloudDocumentSizeMediaResource }).first(where: { $0.sizeSpec == type }) else {
        return .single(nil)
    }
    let mediaBox = account.postbox.mediaBox
    return Signal { subscriber in
        let data = mediaBox.resourceData(resource).start(next: { data in
            if data.complete {
                subscriber.putNext(data.path)
                subscriber.putCompletion()
            }
        })
        let fetch = fetchedMediaResource(mediaBox: mediaBox, userLocation: .other, userContentType: MediaResourceUserContentType(file: file),
                                         reference: .media(media: .standalone(media: file), resource: resource), statsCategory: .generic).start(error: { _ in
            subscriber.putNext(nil)
            subscriber.putCompletion()
        })
        return ActionDisposable {
            data.dispose()
            fetch.dispose()
        }
    }
}
