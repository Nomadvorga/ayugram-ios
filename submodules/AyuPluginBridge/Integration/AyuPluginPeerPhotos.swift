import Foundation

/// `telegram.peer_photo`: the small profile photo of a user or chat as a file the image service decodes.
///
/// `{account, kind, id, callback}` answers a request id at once; the callback gets the path when the application's
/// avatar cache has the whole file, or null for a peer without a photo. `{account, document, thumb, callback}` does
/// the same for one thumbnail of a document (a sticker's still preview), which the file operations cannot name. `{cancel: id}` drops a request, as does the
/// plugin's unload. No image bytes cross the bridge: the plugin's view gets the picture through `image.decode`.
final class AyuPluginPeerPhotos: @unchecked Sendable {
    static let inFlightPerPlugin = 16

    private struct Request {
        let callback: AyuBridgeNativeCallback
        var cancellation: AyuPluginTelegramCancellation?
    }
    private let lock = NSLock()
    private var requests: [String: [Int64: Request]] = [:]
    private var epochs: [String: UUID] = [:]
    private var nextID: Int64 = 1

    func prepare(owner: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext, backend: AyuPluginTelegramBackend,
                 environment: AyuPluginTelegramBridge.Environment, document: Data? = nil) throws -> AyuBridgeProviderResult {
        if arguments["cancel"] != nil {
            try AyuPluginTelegramBridge.closed(arguments, required: ["cancel"])
            let id = try AyuPluginTelegramBridge.integer(arguments["cancel"], 1...Int64.max, "cancel")
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.drop(owner: owner, id: id) })
        }
        let callback = try AyuPluginTelegramBridge.callback(arguments["callback"], context: context)
        do {
            let account = try AyuPluginTelegramBridge.account(arguments["account"], environment: environment)
            let start: (@escaping @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void) -> AyuPluginTelegramCancellation
            if let document {
                try AyuPluginTelegramBridge.closed(arguments, required: ["account", "document", "thumb", "callback"])
                let type = try AyuPluginTelegramBridge.text(arguments["thumb"], maxBytes: 8, "thumb")
                guard !type.isEmpty else { throw AyuPluginTelegramBridge.invalid("thumb must be a photo size type") }
                start = { backend.documentThumb(account: account, document: document, type: type, completion: $0) }
            } else {
                try AyuPluginTelegramBridge.closed(arguments, required: ["account", "kind", "id", "callback"])
                guard let kind = arguments["kind"]?.string.flatMap(AyuPluginTelegramPeerKind.init(rawValue:)), kind == .user || kind == .chat else {
                    throw AyuPluginTelegramBridge.invalid("kind must be user or chat")
                }
                let peer = try AyuPluginTelegramBridge.integer(arguments["id"], 1...Int64.max, "id")
                start = { backend.peerPhoto(account: account, kind: kind, id: peer, completion: $0) }
            }
            self.lock.lock()
            guard (self.requests[owner]?.count ?? 0) < Self.inFlightPerPlugin else {
                self.lock.unlock()
                throw AyuBridgeFailure("resource_limit", "Too many peer photos in flight")
            }
            let id = self.nextID
            self.nextID += 1
            let epoch = self.epochs[owner] ?? UUID()
            self.epochs[owner] = epoch
            self.requests[owner, default: [:]][id] = Request(callback: callback, cancellation: nil)
            self.lock.unlock()
            let cancellation = start { result in
                self.finish(owner: owner, epoch: epoch, id: id, result: result)
            }
            self.lock.lock()
            let pending = self.epochs[owner] == epoch && self.requests[owner]?[id] != nil
            if pending { self.requests[owner]?[id]?.cancellation = cancellation }
            self.lock.unlock()
            // Answered or revoked while the backend was starting it.
            if !pending { cancellation.cancel() }
            return AyuBridgeProviderResult(.value(.integer(id)), rollback: { self.drop(owner: owner, id: id) })
        } catch {
            callback.release()
            throw error
        }
    }

    private func finish(owner: String, epoch: UUID, id: Int64, result: Result<String?, AyuPluginTelegramBackendError>) {
        self.lock.lock()
        guard self.epochs[owner] == epoch, let request = self.requests[owner]?.removeValue(forKey: id) else { self.lock.unlock(); return }
        self.lock.unlock()
        var path: AyuBridgeValue = .null
        if case let .success(found) = result, let found, found.hasPrefix("/"), found.utf8.count <= 4096 { path = .string(found) }
        request.callback.send([path], orOnOverflow: [.null])
        request.callback.release()
    }

    private func drop(owner: String, id: Int64) {
        self.lock.lock()
        let request = self.requests[owner]?.removeValue(forKey: id)
        self.lock.unlock()
        request?.callback.release()
        request?.cancellation?.cancel()
    }

    func detach(pluginID: String) {
        self.lock.lock()
        let dropped = self.requests.removeValue(forKey: pluginID) ?? [:]
        self.epochs.removeValue(forKey: pluginID)
        self.lock.unlock()
        for request in dropped.values {
            request.callback.release()
            request.cancellation?.cancel()
        }
    }
}
