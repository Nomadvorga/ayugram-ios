import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// The file behind a plugin's `FileLoader` target: the media as the app models it and the
/// resource that holds its bytes.
private struct AyuPluginFileTarget {
    var media: Media
    var resource: TelegramMediaResource
    var contentType: MediaResourceUserContentType
    /// The message the target itself is, when it is one.
    var messageId: MessageId?
}

private func ayuPluginFileTarget(document: Api.Document) -> AyuPluginFileTarget? {
    guard let file = telegramMediaFileFromApiDocument(document, altDocuments: nil) else {
        return nil
    }
    return AyuPluginFileTarget(media: file, resource: file.resource, contentType: MediaResourceUserContentType(file: file), messageId: nil)
}

private func ayuPluginFileTarget(photo: Api.Photo) -> AyuPluginFileTarget? {
    guard let image = telegramMediaImageFromApiPhoto(photo), let representation = largestImageRepresentation(image.representations) else {
        return nil
    }
    return AyuPluginFileTarget(media: image, resource: representation.resource, contentType: .image, messageId: nil)
}

/// `target` is a boxed `Message`, `Document` or `Photo`. A `PhotoSize` or a `VideoSize` names a
/// size, not a file: this layer's TL gives them no location.
private func ayuPluginFileTarget(_ target: Data, operation: String) throws -> AyuPluginFileTarget {
    guard ayuPluginConstructorId(target) != nil, let object = Api.parse(Buffer(data: target)) else {
        throw AyuPluginCoreError.invalidArguments("target is not a TL object of layer \(ayuPluginApiLayer)")
    }
    if let document = object as? Api.Document {
        if let result = ayuPluginFileTarget(document: document) {
            return result
        }
        throw AyuPluginCoreError.invalidArguments("target is an empty document")
    } else if let photo = object as? Api.Photo {
        if let result = ayuPluginFileTarget(photo: photo) {
            return result
        }
        throw AyuPluginCoreError.invalidArguments("target is a photo without sizes")
    } else if let message = object as? Api.Message {
        guard case let .message(data) = message, let peerId = apiMessagePeerId(message) else {
            throw AyuPluginCoreError.invalidArguments("target message has no file")
        }
        var result: AyuPluginFileTarget?
        switch data.media {
        case let .messageMediaDocument(media):
            result = media.document.flatMap { ayuPluginFileTarget(document: $0) }
        case let .messageMediaPhoto(media):
            result = media.photo.flatMap { ayuPluginFileTarget(photo: $0) }
        default:
            break
        }
        guard var result else {
            throw AyuPluginCoreError.invalidArguments("target message has no file")
        }
        result.messageId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: data.id)
        return result
    } else if object is Api.PhotoSize || object is Api.VideoSize {
        throw AyuPluginCoreError.unsupported(operation + " for a PhotoSize or VideoSize, which names no file in this layer")
    } else {
        throw AyuPluginCoreError.invalidArguments("target must be a Message, Document or Photo")
    }
}

/// Where the file of `target` (a boxed `Message`, `Document` or `Photo`) is, or will be, in the
/// account's media store: the complete local copy when there is one, else the path at which the
/// store puts the file once its download finishes (nothing exists there before). The store names
/// files by resource id, without an extension; Android's file has the document's extension (`.jpg`
/// for a photo), and plugins read it (`os.path.splitext`, `mimetypes.guess_type`). So the path
/// carries that extension: for a complete file it is the store's own hard link beside the file
/// (`completedResourcePath(_:pathExtension:)`), which is what the app shares too.
public func ayuPluginFilePath(account: Account, target: Data) throws -> String {
    let file = try ayuPluginFileTarget(target, operation: "telegram.files.path")
    let mediaBox = account.postbox.mediaBox
    guard let pathExtension = ayuPluginFileExtension(file.media) else {
        return mediaBox.completedResourcePath(file.resource) ?? mediaBox.resourcePath(file.resource)
    }
    if let linked = mediaBox.completedResourcePath(file.resource, pathExtension: pathExtension) {
        // The link is made on demand; when it could not be made the file itself is the answer.
        if FileManager.default.fileExists(atPath: linked) {
            return linked
        }
        return mediaBox.completedResourcePath(file.resource) ?? linked
    }
    return mediaBox.resourcePath(file.resource) + "." + pathExtension
}

/// The extension Android's `FileLoader.getAttachFileName` gives the file: the one of the document's
/// file name, `jpg` for a photo; nil when the name has none that is plain letters and digits.
private func ayuPluginFileExtension(_ media: Media) -> String? {
    if media is TelegramMediaImage {
        return "jpg"
    }
    guard let file = media as? TelegramMediaFile, let name = file.fileName else {
        return nil
    }
    let value = (name as NSString).pathExtension.lowercased()
    guard !value.isEmpty, value.count <= 10, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
        return nil
    }
    return value
}

/// Downloads in flight for plugins, by account and resource, so that a cancel finds them.
private final class AyuPluginFileLoads {
    private struct Key: Hashable {
        var account: AccountRecordId
        var resource: MediaResourceId
    }

    private let lock = NSLock()
    private var disposables: [Key: MetaDisposable] = [:]
    /// Downloads that ended in an error and have not been reported yet.
    private var failed: Set<Key> = []
    private let limit = 64

    /// False when the per-process bound is reached; a download of the same file is replaced.
    /// `start` receives the closure to call when the download ends by itself (with whether it
    /// failed), which may be before `start` returns.
    func begin(account: AccountRecordId, resource: MediaResourceId, start: (@escaping (Bool) -> Void) -> Disposable) -> Bool {
        let key = Key(account: account, resource: resource)
        let holder = MetaDisposable()
        self.lock.lock()
        if self.disposables[key] == nil && self.disposables.count >= self.limit {
            self.lock.unlock()
            return false
        }
        let previous = self.disposables.updateValue(holder, forKey: key)
        self.failed.remove(key)
        self.lock.unlock()
        previous?.dispose()
        holder.set(start({ didFail in
            self.lock.lock()
            if self.disposables[key] === holder {
                self.disposables.removeValue(forKey: key)
                if didFail {
                    // Unreported failures are bounded like the downloads themselves.
                    if self.failed.count >= self.limit {
                        self.failed.removeAll()
                    }
                    self.failed.insert(key)
                }
            }
            self.lock.unlock()
        }))
        return true
    }

    func cancel(account: AccountRecordId, resource: MediaResourceId) {
        let key = Key(account: account, resource: resource)
        self.lock.lock()
        let disposable = self.disposables.removeValue(forKey: key)
        self.failed.remove(key)
        self.lock.unlock()
        disposable?.dispose()
    }

    /// Whether a download is in flight, and whether the last one failed; a failure is told once.
    func state(account: AccountRecordId, resource: MediaResourceId) -> (loading: Bool, failed: Bool) {
        let key = Key(account: account, resource: resource)
        self.lock.lock()
        defer { self.lock.unlock() }
        return (self.disposables[key] != nil, self.failed.remove(key) != nil)
    }
}

private let ayuPluginFileLoads = AyuPluginFileLoads()

/// Starts downloading the file of `target` into the media store, as opening it in a chat would.
/// `parent` (a boxed `Message`) or a `Message` target supplies the stored message whose file
/// reference the download may refresh; without one that is stored, an expired reference fails
/// the download. Completes once the download is started; its progress is observed through
/// `ayuPluginFilePath`.
public func ayuPluginLoadFile(account: Account, target: Data, parent: Data?) -> Signal<Never, AyuPluginCoreError> {
    let file: AyuPluginFileTarget
    var parentId: MessageId?
    do {
        file = try ayuPluginFileTarget(target, operation: "telegram.files.load")
        parentId = file.messageId
        if let parent {
            guard ayuPluginConstructorId(parent) != nil, let message = Api.parse(Buffer(data: parent)) as? Api.Message, let peerId = apiMessagePeerId(message), case let .message(data) = message else {
                throw AyuPluginCoreError.invalidArguments("parent must be a Message")
            }
            parentId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: data.id)
        }
    } catch let error as AyuPluginCoreError {
        return .fail(error)
    } catch {
        return .fail(.invalidArguments("target could not be read"))
    }
    let postbox = account.postbox
    let accountId = account.id
    return postbox.transaction { transaction -> Message? in
        return parentId.flatMap { transaction.getMessage($0) }
    }
    |> castError(AyuPluginCoreError.self)
    |> mapToSignal { stored -> Signal<Never, AyuPluginCoreError> in
        let reference: MediaResourceReference
        var location: MediaResourceUserLocation = .other
        if let stored {
            reference = AnyMediaReference.message(message: MessageReference(stored), media: file.media).resourceReference(file.resource)
            location = .peer(stored.id.peerId)
        } else {
            reference = .standalone(resource: file.resource)
        }
        let resourceId = file.resource.id
        let started = ayuPluginFileLoads.begin(account: accountId, resource: resourceId, start: { finished in
            return fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: location, userContentType: file.contentType, reference: reference).start(error: { _ in
                finished(true)
            }, completed: {
                finished(false)
            })
        })
        return started ? .complete() : .fail(.unsupported("more than 64 plugin downloads at once"))
    }
}

/// What became of the download `ayuPluginLoadFile` started for a target.
public enum AyuPluginFileLoadState: Equatable {
    /// No plugin download of the file is in flight: none was started, or it ended without an error.
    case idle
    /// In flight, with the part of the file the media store has (0...1).
    case loading(progress: Float)
    /// Ended in an error; reported once, then `idle`.
    case failed
}

/// The state of the download a plugin started for `target` (a download the app itself started
/// for the file is not one).
public func ayuPluginFileLoadState(account: Account, target: Data) -> Signal<AyuPluginFileLoadState, AyuPluginCoreError> {
    let file: AyuPluginFileTarget
    do {
        file = try ayuPluginFileTarget(target, operation: "telegram.files.load")
    } catch let error as AyuPluginCoreError {
        return .fail(error)
    } catch {
        return .fail(.invalidArguments("target could not be read"))
    }
    let state = ayuPluginFileLoads.state(account: account.id, resource: file.resource.id)
    if state.failed {
        return .single(.failed)
    }
    if !state.loading {
        return .single(.idle)
    }
    return account.postbox.mediaBox.resourceStatus(file.resource)
    |> take(1)
    |> castError(AyuPluginCoreError.self)
    |> map { status -> AyuPluginFileLoadState in
        switch status {
        case let .Fetching(_, progress), let .Remote(progress), let .Paused(progress):
            return .loading(progress: progress)
        case .Local:
            return .loading(progress: 1.0)
        }
    }
}

/// Stops a download `ayuPluginLoadFile` started for the same target. A download the app itself
/// started for the file (the user opened it) is not touched.
public func ayuPluginCancelFileLoad(account: Account, target: Data) throws {
    let file = try ayuPluginFileTarget(target, operation: "telegram.files.load")
    ayuPluginFileLoads.cancel(account: account.id, resource: file.resource.id)
}
