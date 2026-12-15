import Foundation
import SwiftSignalKit
import TelegramCore
import Postbox
import Photos
import TelegramUIPreferences
import AccountContext
import PlatformRestrictionMatching

extension AyuChatStorage {
    struct Page {
        var next: MessageIndex?
        var scanned = 0
        var copied = 0
        var failed = 0
        var stopped = false
    }

    private static let worker = Queue(queue: AyuChatStorage.queue)

    func copyPage(postbox: Postbox, peerId: PeerId, settings: ContentSettings, before: MessageIndex? = nil,
                  download: (MessageId, MediaId)? = nil, active: @escaping () -> Bool) -> Signal<Page, NoError> {
        typealias File = (id: MediaId, resource: MediaResourceId, name: String)
        return postbox.transaction { transaction -> (Page, [File]) in
            var page = Page()
            let cached = transaction.getPeerCachedData(peerId: peerId)
            let user = cached as? CachedUserData
            guard peerId.namespace != Namespaces.Peer.SecretChat, let peer = transaction.getPeer(peerId),
                  !peer.isCopyProtectionEnabled, peer.restrictionText(platform: "ios", contentSettings: settings) == nil,
                  user?.flags.contains(.copyProtectionEnabled) != true, user?.flags.contains(.myCopyProtectionEnabled) != true,
                  (cached as? CachedChannelData)?.isNotAccessible != true else {
                page.stopped = true
                return (page, [])
            }
            let messages: [Message]
            if let (id, _) = download {
                guard id.peerId == peerId, let item = transaction.getMessage(id), item.flags.contains(.Incoming) else { return (page, []) }
                messages = [item]
            } else {
                let indices = transaction.earlierMessageIndices(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, before: before, limit: 32)
                page.next = indices.count == 32 ? indices.last : nil
                page.scanned = indices.count
                messages = indices.compactMap { transaction.getMessage(at: $0) }
            }
            var files: [File] = []
            for message in messages where message.id.peerId == peerId && message.id.namespace == Namespaces.Message.Cloud {
                guard !message.isSelfExpiring, message.minAutoremoveOrClearTimeout == nil, message.autoremoveAttribute == nil,
                      ayuMayCopyContent(message, settings: settings) else { continue }
                for item in message.media {
                    guard let id = item.id, download == nil || download?.1 == id else { continue }
                    if let file = item as? TelegramMediaFile {
                        let ext = file.isVideo ? "mp4" : (file.isVoice ? "ogg" : "bin")
                        files.append((id, file.resource.id, file.fileName ?? "file-\(id.id).\(ext)"))
                    } else if let image = item as? TelegramMediaImage, let rep = largestImageRepresentation(image.representations) {
                        files.append((id, rep.resource.id, "photo-\(id.id).jpg"))
                    }
                }
            }
            return (page, files)
        } |> deliverOn(Self.worker) |> map { initial, files -> Page in
            var page = initial
            for file in files {
                guard active() else { page.stopped = true; break }
                guard let path = postbox.mediaBox.completedResourcePath(id: file.resource) else { continue }
                do {
                    let key = Self.mediaKey(namespace: file.id.namespace, id: file.id.id)
                    if try self.copy(URL(fileURLWithPath: path), name: file.name, key: key, active: active) != nil { page.copied += 1 }
                } catch {
                    page.failed += 1
                    if (error as NSError).code == NSFileWriteOutOfSpaceError { page.stopped = true; break }
                }
            }
            return page
        }
    }
}

private func appSpecificAssetCollection() -> Signal<PHAssetCollection, NoError> {
    return Signal { subscriber in
        let fetchOption = PHFetchOptions()
        let albumName = "Telegram"
        fetchOption.predicate = NSPredicate(format: "title == '" + albumName + "'")
        
        let fetchResult = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .albumRegular,
            options: fetchOption)
        
        if let collection = fetchResult.firstObject {
            subscriber.putNext(collection)
            subscriber.putCompletion()
        } else {
            PHPhotoLibrary.shared().performChanges({
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
            }, completionHandler: { success, error in
                if let error = error {
                    Logger.shared.log("appSpecificAssetCollection", "error: \(error)")
                }
                
                if success {
                    let fetchResult = PHAssetCollection.fetchAssetCollections(
                        with: .album,
                        subtype: .albumRegular,
                        options: fetchOption)
                    if let collection = fetchResult.firstObject {
                        subscriber.putNext(collection)
                        subscriber.putCompletion()
                    }
                }
            })
        }
        
        return EmptyDisposable
    }
}

private final class DownloadedMediaStoreContext {
    private let queue: Queue
    private var disposable: Disposable?
    
    init(queue: Queue) {
        self.queue = queue
    }
    
    deinit {
        self.disposable?.dispose()
    }
    
    func start(postbox: Postbox, collection: Signal<PHAssetCollection, NoError>, peerId: EnginePeer.Id, timestamp: Int32, media: AnyMediaReference, completed: @escaping () -> Void) {
        var resource: TelegramMediaResource?
        if let image = media.media as? TelegramMediaImage {
            resource = largestImageRepresentation(image.representations)?.resource
        } else if let file = media.media as? TelegramMediaFile {
            resource = file.resource
        }
        if let resource = resource {
            self.disposable = (postbox.transaction { transaction -> (MediaAutoSaveSettings, EnginePeer?, CachedPeerData?) in
                let peer = transaction.getPeer(peerId).flatMap(EnginePeer.init)
                let cachedData = transaction.getPeerCachedData(peerId: peerId)
                guard let entry = transaction.getPreferencesEntry(key: ApplicationSpecificPreferencesKeys.mediaAutoSaveSettings)?.get(MediaAutoSaveSettings.self) else {
                    return (.default, peer, cachedData)
                }
                return (entry, peer, cachedData)
            }
            |> map { storeSettings, peer, cachedData -> Bool in
                guard let peer = peer else {
                    return false
                }
                
                let configuration: MediaAutoSaveConfiguration
                if let exception = storeSettings.exceptions.first(where: { $0.id == peerId }) {
                    configuration = exception.configuration
                } else {
                    let peerTypeValue: MediaAutoSaveSettings.PeerType
                    switch peer {
                    case .user:
                        if let cachedUserData = cachedData as? CachedUserData, cachedUserData.flags.contains(.copyProtectionEnabled) || cachedUserData.flags.contains(.myCopyProtectionEnabled) {
                            return false
                        }
                        peerTypeValue = .users
                    case .secretChat, .community:
                        return false
                    case .legacyGroup:
                        peerTypeValue = .groups
                    case let .channel(channel):
                        if channel.flags.contains(.copyProtectionEnabled) {
                            return false
                        }
                        
                        if case .broadcast = channel.info {
                            peerTypeValue = .channels
                        } else {
                            peerTypeValue = .groups
                        }
                    }
                    configuration = storeSettings.configurations[peerTypeValue] ?? .default
                }
                
                if let _ = media.media as? TelegramMediaImage {
                    if configuration.photo {
                        return true
                    } else {
                        return false
                    }
                } else if let file = media.media as? TelegramMediaFile {
                    if configuration.video, let fileSize = file.size, fileSize <= configuration.maximumVideoSize {
                        return true
                    } else {
                        return false
                    }
                } else {
                    return false
                }
            }
            |> take(1)
            |> mapToSignal { store -> Signal<(PHAssetCollection, MediaResourceData), NoError> in
                if !store {
                    return .complete()
                } else {
                    return combineLatest(collection |> take(1), postbox.mediaBox.resourceData(resource))
                }
            }
            |> deliverOn(queue)).startStrict(next: { collection, data in
                if !data.complete {
                    return
                }
                
                var filename: String?
                if let image = media.media as? TelegramMediaImage {
                    filename = "telegram-photo-\(image.imageId.namespace)-\(image.imageId.id).jpg"
                } else if let file = media.media as? TelegramMediaFile {
                    filename = "telegram-video-\(file.fileId.namespace)-\(file.fileId.id).mov"
                }
                let creationDate = Date(timeIntervalSince1970: TimeInterval(timestamp))
                
                let storeAsset: () -> Void = {
                    if let _ = media.media as? TelegramMediaImage {
                        PHPhotoLibrary.shared().performChanges({
                            if let fileData = try? Data(contentsOf: URL(fileURLWithPath: data.path)) {
                                let creationRequest = PHAssetCreationRequest.forAsset()
                                let options = PHAssetResourceCreationOptions()
                                if let filename = filename {
                                    options.originalFilename = filename
                                }
                                creationRequest.addResource(with: .photo, data: fileData, options: options)
                                creationRequest.creationDate = creationDate
                                let request = PHAssetCollectionChangeRequest(for: collection)
                                if let placeholderForCreatedAsset = creationRequest.placeholderForCreatedAsset {
                                    request?.addAssets([placeholderForCreatedAsset] as NSArray)
                                }
                            }
                        })
                    } else if let file = media.media as? TelegramMediaFile, file.isVideo {
                        let tempFile = TempBox.shared.tempFile(fileName: filename ?? "file.mov")
                        
                        PHPhotoLibrary.shared().performChanges({
                            if let _ = try? FileManager.default.copyItem(atPath: data.path, toPath: tempFile.path) {
                                let creationRequest = PHAssetCreationRequest.forAsset()
                                let options = PHAssetResourceCreationOptions()
                                if let filename = filename {
                                    options.originalFilename = filename
                                }
                                creationRequest.addResource(with: .video, fileURL: URL(fileURLWithPath: tempFile.path), options: options)
                                creationRequest.creationDate = creationDate
                                let request = PHAssetCollectionChangeRequest(for: collection)
                                if let placeholderForCreatedAsset = creationRequest.placeholderForCreatedAsset {
                                    request?.addAssets([placeholderForCreatedAsset] as NSArray)
                                }
                            }
                        }, completionHandler: { _, error in
                            if let error = error {
                                print("\(error)")
                            }
                            TempBox.shared.dispose(tempFile)
                        })
                    }
                }
                
                let options = PHFetchOptions()
                if #available(iOSApplicationExtension 9.0, iOS 9.0, *) {
                    options.fetchLimit = 11
                }
                
                options.predicate = NSPredicate(format: "creationDate == %@", creationDate as CVarArg)
                var alreadyStored = false
                let assets = PHAsset.fetchAssets(in: collection, options: options)
                assets.enumerateObjects({ asset, _, done in
                    if #available(iOSApplicationExtension 9.0, iOS 9.0, *) {
                        if let assetResource = PHAssetResource.assetResources(for: asset).first {
                            if assetResource.originalFilename == filename {
                                alreadyStored = true
                                done.pointee = true
                            }
                        }
                    }
                })
                
                if !alreadyStored {
                    storeAsset()
                }
                
                completed()
            }, completed: completed)
        } else {
            completed()
        }
    }
}

private final class DownloadedMediaStoreManagerPrivateImpl {
    private let queue: Queue
    private let postbox: Postbox
    
    private var nextId: Int32 = 1
    private var storeContexts: [MediaId: DownloadedMediaStoreContext] = [:]
    
    private let appSpecificAssetCollectionValue: Promise<PHAssetCollection>
    private let storeSettings = Promise<MediaAutoDownloadSettings>()
    
    init(queue: Queue, postbox: Postbox, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        self.queue = queue
        self.postbox = postbox
        
        self.appSpecificAssetCollectionValue = Promise(initializeOnFirstAccess: appSpecificAssetCollection())
        self.storeSettings.set(accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.automaticMediaDownloadSettings])
        |> map { sharedData -> MediaAutoDownloadSettings in
            if let settings = sharedData.entries[ApplicationSpecificSharedDataKeys.automaticMediaDownloadSettings]?.get(MediaAutoDownloadSettings.self) {
                return settings
            } else {
                return .defaultSettings
            }
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
    }
    
    private func takeNextId() -> Int32 {
        let nextId = self.nextId
        self.nextId += 1
        return nextId
    }
    
    func store(_ media: AnyMediaReference, timestamp: Int32, peerId: EnginePeer.Id) {
        guard let id = media.media.id else {
            return
        }
        if self.storeContexts[id] == nil {
            let context = DownloadedMediaStoreContext(queue: self.queue)
            self.storeContexts[id] = context
            let appSpecificAssetCollectionValue = self.appSpecificAssetCollectionValue
            context.start(postbox: self.postbox, collection: deferred { appSpecificAssetCollectionValue.get() }, peerId: peerId, timestamp: timestamp, media: media, completed: { [weak self, weak context] in
                guard let strongSelf = self, let context = context else {
                    return
                }
                assert(strongSelf.queue.isCurrent())
                if strongSelf.storeContexts[id] === context {
                    strongSelf.storeContexts.removeValue(forKey: id)
                }
            })
        }
    }
}

final class DownloadedMediaStoreManagerImpl: DownloadedMediaStoreManager {
    private let queue = Queue()
    private let postbox: Postbox
    private let impl: QueueLocalObject<DownloadedMediaStoreManagerPrivateImpl>
    
    private let base: URL
    private let accountId: Int64
    private let settings: Atomic<ContentSettings>

    init(account: Account, accountManager: AccountManager<TelegramAccountManagerTypes>, settings: Atomic<ContentSettings>) {
        let postbox = account.postbox
        self.base = URL(fileURLWithPath: account.basePath, isDirectory: true)
        self.accountId = account.id.int64
        self.settings = settings
        let queue = self.queue
        self.postbox = postbox
        self.impl = QueueLocalObject(queue: queue, generate: {
            return DownloadedMediaStoreManagerPrivateImpl(queue: queue, postbox: postbox, accountManager: accountManager)
        })
    }
    
    func store(_ media: AnyMediaReference, timestamp: Int32, peerId: EnginePeer.Id) {
        storeChatDownload(media)
        self.impl.with { impl in
            impl.store(media, timestamp: timestamp, peerId: peerId)
        }
    }

    func storeChatDownload(_ media: AnyMediaReference) {
        guard case let .message(reference, item) = media, reference.isIncoming == true, reference.isSecret == false,
              let id = reference.id, id.namespace == Namespaces.Message.Cloud, id.peerId.namespace != Namespaces.Peer.SecretChat,
              let mediaId = item.id, AyuChatOption.enabled("chat_storage") else { return }
        let key = AyuChatStorage.autoKey(account: accountId, peer: id.peerId.toInt64())
        guard let token = UserDefaults.standard.string(forKey: key) else { return }
        let generation = AyuChatOption.text("chat_storage.native_generation")
        let current = settings.with { $0 }
        let storage = AyuChatStorage(base: base, peer: id.peerId.toInt64())
        let active = { [weak self] in
            self?.settings.with({ $0 }) == current && AyuChatOption.enabled("chat_storage")
                && generation == AyuChatOption.text("chat_storage.native_generation") && UserDefaults.standard.string(forKey: key) == token
        }
        let _ = storage.copyPage(postbox: postbox, peerId: id.peerId, settings: current, download: (id, mediaId), active: active).startStandalone()
    }

    func copyCachedChatPage(peer: EnginePeer.Id, before: EngineMessage.Index?, settings: ContentSettings, active: @escaping () -> Bool) -> Signal<AyuChatStorage.Page, NoError> {
        let storage = AyuChatStorage(base: base, peer: peer.toInt64())
        return storage.copyPage(postbox: postbox, peerId: peer, settings: settings, before: before, active: active)
    }
    
    func runTasks() {
        let _ = (self.postbox.transaction({ transaction -> [(index: Int32, message: Message, mediaId: MediaId)] in
            return _internal_getSynchronizeAutosaveItemOperations(transaction: transaction)
        })
        |> deliverOnMainQueue).startStandalone(next: { [weak self] items in
            guard let self else {
                return
            }
            for item in items {
                for media in item.message.effectiveMedia {
                    if let id = media.id, id == item.mediaId {
                    self.store(.message(message: MessageReference(item.message), media: media), timestamp: item.message.timestamp, peerId: item.message.id.peerId)
                        break
                    }
                }
            }
            
            let _ = self.postbox.transaction({ transaction -> Void in
                return _internal_removeSyncrhonizeAutosaveItemOperations(transaction: transaction, indices: items.map(\.index))
            }).startStandalone()
        })
    }
}
