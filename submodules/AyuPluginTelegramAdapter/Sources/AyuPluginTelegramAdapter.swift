import AyuPluginBridge
import Foundation
import SwiftSignalKit
import TelegramCore

/// The app's `AyuPluginTelegramBackend`: maps the bridge's account slots to `Account`s and
/// carries each operation out through TelegramCore's plugin surface (`Sources/AyuPlugins`).
/// It holds no Telegram logic of its own and no Postbox access; what a request asks for is
/// decided by `AyuPluginTelegramSendPlan` and its siblings in the bridge module, where it is tested.
///
/// Methods are called on the bridge's host worker and return at once; completions run on
/// TelegramCore's queues.
public final class AyuPluginTelegramAdapter: AyuPluginTelegramBackend, @unchecked Sendable {
    public static let shared = AyuPluginTelegramAdapter()

    /// One account slot of the application bridge. `identity` is the slot's, so a reference the
    /// bridge resolved before the slot was rebound is refused.
    public struct Slot {
        public let index: Int64
        public let identity: UUID
        public let account: Account

        public init(index: Int64, identity: UUID, account: Account) {
            self.index = index
            self.identity = identity
            self.account = account
        }
    }

    /// Opens a chat, a profile or a username on main. Injected by app UI code; without it
    /// `telegram.navigation.open` is not served.
    public typealias Navigator = @Sendable (_ account: Account, _ target: AyuPluginTelegramNavigationTarget,
                                            _ completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) -> Void
    /// Drives the shared audio player. Injected by app UI code; without it `telegram.player` is not served.
    public typealias Player = @Sendable (_ action: AyuPluginTelegramPlayerAction,
                                         _ completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) -> Void
    /// Starts `messages[index]` in the shared audio player with `messages` as its playlist, in the player's
    /// order. Injected by app UI code; without it `telegram.action.set_playlist` is not served.
    public typealias PlaylistStarter = @Sendable (_ account: Account, _ messages: [EngineRawMessage], _ index: Int,
                                                  _ completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) -> Void

    /// The waveform bytes of an Ogg Opus file, or nil for a file the decoder does not open. Blocking; called
    /// on a background queue. Injected by app UI code (the decoder lives there); without it
    /// `telegram.media.waveform` is not served.
    public typealias WaveformReader = @Sendable (_ path: String) -> Data?

    private struct State {
        var waveformReader: WaveformReader?
        var slots: [Int64: Slot] = [:]
        var bridge: AyuPluginTelegramBridge?
        var describesScreen = false
        var routesSendHook = false
        var routesURLOpen = false
        var routedHookPoints: Set<String> = []
        var navigator: Navigator?
        var player: Player?
        var playlistStarter: PlaylistStarter?
    }

    private let lock = NSLock()
    private var state = State()
    /// File preparation blocks; it never runs on the bridge's worker or on a TelegramCore queue.
    private let preparationQueue = DispatchQueue(label: "AyuPluginTelegramAdapter.media", qos: .userInitiated, attributes: .concurrent)

    private static let coreOperations: Set<String> = [
        "telegram.request", "telegram.request.cancel", "telegram.connection", "telegram.send_message", "telegram.edit_message",
        "telegram.dialog_muted",
        "telegram.peer", "telegram.messages", "telegram.dialogs", "telegram.files.path", "telegram.files.load",
        "telegram.peer_photo", "telegram.ghost_mode",
        "telegram.stickers.fave",
    ]
    /// Every action of the bridge has its TelegramCore call in `perform` below; the playlist also needs the
    /// app's player (`setPlaylistStarter`).
    private static let actionOperations = AyuPluginTelegramAction.operations

    private func read<Value>(_ body: (State) -> Value) -> Value {
        self.lock.lock(); defer { self.lock.unlock() }
        return body(self.state)
    }

    private func write(_ body: (inout State) -> Void) {
        self.lock.lock(); defer { self.lock.unlock() }
        body(&self.state)
    }

    // MARK: Application wiring

    /// Replaces the registered accounts; the application binding calls it whenever its slots change.
    public func setAccounts(_ slots: [Slot]) {
        self.write { $0.slots = Dictionary(slots.map { ($0.index, $0) }, uniquingKeysWith: { _, last in last }) }
    }

    /// Makes this adapter the bridge's backend. `describesScreen`, `routesSendHook` and
    /// `routesURLOpen` state what the caller wired: that its screen snapshot fills `telegram`,
    /// that outgoing messages of the chat screen pass `applySendHooks`, and that the URLs the
    /// app opens pass `applyURLOpenHooks`. The three operations are listed only then.
    public func bind(to bridge: AyuPluginTelegramBridge = .shared, describesScreen: Bool, routesSendHook: Bool, routesURLOpen: Bool) {
        self.write {
            $0.bridge = bridge
            $0.describesScreen = describesScreen
            $0.routesSendHook = routesSendHook
            $0.routesURLOpen = routesURLOpen
        }
        bridge.bind(backend: self)
        self.installReactionSendHook(bridge)
        self.installGroupCallStartHook(bridge)
        // Read by the message's buttons (`ayuPluginBotButtonColor`), which are laid out below this module.
        ayuPluginSetBotButtonColorsDisabled({ [weak self] in self?.disablesBotButtonColors ?? false })
        // Read by the chat list (`ayuPluginForcesUnviewedDownloads`), which is laid out below this module.
        ayuPluginSetUnviewedDownloadsForced({ [weak self] in self?.forcesUnviewedDownloads ?? false })
    }

    /// Hook-point operations whose gate lives in app UI code and that the caller wired
    /// (`applyMessageCopyHooks`): each is listed only once it is named here.
    public func setRoutedHookPoints(_ operations: Set<String>) {
        self.write { $0.routedHookPoints = operations.intersection(Self.uiHookPoints) }
    }

    private static let uiHookPoints: Set<String> = Set(AyuPluginStaticOverride.allCases.map(\.rawValue)).union(["hooks.message_copy", "hooks.call_start"])

    /// Whether a plugin switched off the tap on a member's rank badge in a chat; cheap, read where the tap is handled.
    public var disablesAdminRankTap: Bool { self.holds(.adminRankTap) }
    /// Whether a plugin switched off the tap on the boost badge under a sender's name.
    public var disablesBoostCounterTap: Bool { self.holds(.boostCounterTap) }
    /// Whether a plugin switched off the colours of the buttons bots send under messages.
    public var disablesBotButtonColors: Bool { self.holds(.botButtonColor) }
    /// Whether a plugin makes the chat list keep its downloads button.
    public var forcesUnviewedDownloads: Bool { self.holds(.unviewedDownloads) }

    private func holds(_ point: AyuPluginStaticOverride) -> Bool {
        guard let bridge = self.read({ $0.routedHookPoints.contains(point.rawValue) ? $0.bridge : nil }) else { return false }
        return bridge.hasOverride(point)
    }

    public func setNavigator(_ navigator: Navigator?) {
        self.write { $0.navigator = navigator }
    }

    public func setPlayer(_ player: Player?) {
        self.write { $0.player = player }
    }

    public func setWaveformReader(_ reader: WaveformReader?) {
        self.write { $0.waveformReader = reader }
    }

    public func setPlaylistStarter(_ starter: PlaylistStarter?) {
        self.write { $0.playlistStarter = starter }
    }

    private func account(_ reference: AyuPluginTelegramAccount) -> Account? {
        return self.read { state in
            guard let slot = state.slots[reference.index], slot.identity == reference.identity else { return nil }
            return slot.account
        }
    }

    private func slotIndex(where matches: (Account) -> Bool) -> Int64? {
        return self.read { state in state.slots.values.first(where: { matches($0.account) })?.index }
    }

    private static func backendError(_ error: AyuPluginCoreError) -> AyuPluginTelegramBackendError {
        switch error {
        case let .invalidArguments(text): return .invalidArguments(text)
        case let .unsupported(text): return .unsupported(text)
        }
    }

    private static func backendError(_ error: Error) -> AyuPluginTelegramBackendError {
        if let error = error as? AyuPluginTelegramBackendError { return error }
        if let error = error as? AyuPluginCoreError { return self.backendError(error) }
        return .invalidArguments("The request could not be read")
    }

    // MARK: AyuPluginTelegramBackend

    public var operations: Set<String> {
        let state = self.read { $0 }
        var result = Self.coreOperations.union(Self.actionOperations)
        if state.describesScreen { result.insert("telegram.screen") }
        if state.routesSendHook { result.insert("telegram.hooks.send_message") }
        if state.routesURLOpen { result.insert("hooks.url_open") }
        // `installReactionSendHook` wired it when this adapter was bound.
        if state.bridge != nil { result.insert("hooks.reaction_send") }
        result.formUnion(state.routedHookPoints)
        if ayuPluginInterceptsAllHookStreams { result.insert("telegram.hooks.set") }
        if state.navigator != nil { result.insert("telegram.navigation.open") }
        if state.player != nil { result.insert("telegram.player") }
        if state.waveformReader != nil { result.insert("telegram.media.waveform") }
        if state.playlistStarter == nil { result.remove(AyuPluginTelegramAction.setPlaylistOperation) }
        return result
    }

    public var sendMessageParameters: Set<String> { AyuPluginTelegramSendPlan.supportedParameters }

    public var sendHookMutableFields: Set<String> { ayuPluginSendHookMutableFields }

    public func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                            completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        guard let target = self.account(account) else { throw AyuPluginTelegramBackendError.accountUnavailable }
        let disposable: Disposable
        do {
            // Android's RequestFlagFailOnServerErrors.
            disposable = try ayuPluginSendRawRequest(account: target, function: function, failOnServerErrors: flags & 2 != 0, completion: { result in
                switch result {
                case let .response(data): completion(.response(data))
                case let .rpcError(code, text): completion(.rpcError(AyuPluginTelegramRPCError(code: code, text: text)))
                case .sessionClosed: completion(.transportFailure("SESSION_CLOSED"))
                case .cancelledByHook: completion(.cancelledByHook)
                }
            })
        } catch {
            throw Self.backendError(error)
        }
        let cancellation = AyuPluginDisposableBox(disposable)
        return AyuPluginTelegramCancellation { cancellation.dispose() }
    }

    public func connectionState(account: AyuPluginTelegramAccount,
                                completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let network = target.network
        let time = network.globalTime
        let difference = network.globalTimeDifference
        let datacenterID = Int32(clamping: network.datacenterId)
        let _ = (target.networkState |> take(1)).start(next: { state in
            let status: AyuPluginTelegramConnectionState.Status
            switch state {
            case .waitingForNetwork: status = .init(networkAvailable: false, connected: false, updating: false, usesProxy: false)
            case let .connecting(proxy): status = .init(networkAvailable: true, connected: false, updating: false, usesProxy: proxy != nil)
            case let .updating(proxy): status = .init(networkAvailable: true, connected: true, updating: true, usesProxy: proxy != nil)
            case let .online(proxy): status = .init(networkAvailable: true, connected: true, updating: false, usesProxy: proxy != nil)
            }
            completion(.success(AyuPluginTelegramConnectionState(timeMilliseconds: Int64((time * 1000).rounded()),
                timeDifference: Int32(clamping: Int64(difference.rounded())), status: status, datacenterID: datacenterID)))
        })
    }

    public func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage,
                            completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let plan: AyuPluginTelegramSendPlan
        do { plan = try AyuPluginTelegramSendPlan(message) } catch { completion(.failure(Self.backendError(error))); return }
        let target_ = AyuPluginUncheckedBox(target)
        self.preparationQueue.async {
            let media: AyuPluginOutgoingMedia
            do { media = try AyuPluginLocalMedia.prepare(plan.media, highQuality: plan.highQuality) } catch { completion(.failure(Self.backendError(error))); return }
            let outgoing = AyuPluginOutgoingMessage(dialogId: plan.dialog.dialogID, text: plan.text, entities: plan.entities, media: media,
                replyTo: plan.reply.map { (dialogId: $0.dialog.dialogID, messageId: $0.messageID) }, threadMessageId: plan.threadMessageID,
                silent: plan.silent, scheduleTime: plan.scheduleDate, scheduleRepeatPeriod: plan.scheduleRepeatPeriod,
                disablesLinkPreview: plan.disablesLinkPreview, invertsMedia: plan.invertsMedia, effectId: plan.effectID, hasSpoiler: plan.hasSpoiler)
            let _ = ayuPluginEnqueueMessage(account: target_.value, message: outgoing).start(error: { error in
                completion(.failure(Self.backendError(error)))
            }, completed: {
                completion(.success(()))
            })
        }
    }

    public func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit,
                            completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let plan: AyuPluginTelegramEditPlan
        do { plan = try AyuPluginTelegramEditPlan(edit) } catch { completion(.failure(Self.backendError(error))); return }
        let target_ = AyuPluginUncheckedBox(target)
        self.preparationQueue.async {
            var media: AyuPluginOutgoingMedia = .none
            if let attachment = plan.attachment {
                do {
                    media = try AyuPluginLocalMedia.prepare(.file(path: attachment.path, kind: attachment.kind, description: nil), highQuality: false)
                } catch { completion(.failure(Self.backendError(error))); return }
            }
            let request = AyuPluginMessageEdit(dialogId: plan.dialog.dialogID, messageId: plan.messageID, text: plan.text, entities: plan.entities,
                                               media: media, hasSpoiler: plan.attachment?.spoiler ?? false)
            let _ = ayuPluginRequestEditMessage(account: target_.value, edit: request).start(error: { error in
                completion(.failure(Self.backendError(error)))
            }, completed: {
                completion(.success(()))
            })
        }
    }

    public func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
                     completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        guard AyuPluginTelegramDialog.isPeerID(id) else { completion(.success(nil)); return }
        let coreKind: AyuPluginPeerKind
        switch kind {
        case .user: coreKind = .user
        case .chat: coreKind = .chat
        case .userFull: coreKind = .userFull
        case .chatFull: coreKind = .chatFull
        }
        let _ = ayuPluginPeerTL(account: target, kind: coreKind, id: id).start(next: { data in
            completion(.success(data))
        })
    }

    public func peerPhoto(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
                          completion: @escaping @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void) -> AyuPluginTelegramCancellation {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return AyuPluginTelegramCancellation {} }
        guard AyuPluginTelegramDialog.isPeerID(id), kind == .user || kind == .chat else { completion(.success(nil)); return AyuPluginTelegramCancellation {} }
        let disposable = AyuPluginDisposableBox(ayuPluginPeerPhotoPath(account: target, isUser: kind == .user, id: id).start(next: { path in
            completion(.success(path))
        }))
        return AyuPluginTelegramCancellation { disposable.dispose() }
    }

    public func documentThumb(account: AyuPluginTelegramAccount, document: Data, type: String,
                              completion: @escaping @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void) -> AyuPluginTelegramCancellation {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return AyuPluginTelegramCancellation {} }
        let disposable = AyuPluginDisposableBox(ayuPluginDocumentThumbPath(account: target, document: document, type: type).start(next: { path in
            completion(.success(path))
        }))
        return AyuPluginTelegramCancellation { disposable.dispose() }
    }

    public func dialogMuted(account: AyuPluginTelegramAccount, dialogID: Int64, topicID: Int64,
                            completion: @escaping @Sendable (Result<Bool, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        guard AyuPluginTelegramDialog(dialogID: dialogID) != nil else { completion(.failure(.invalidArguments("Invalid dialog"))); return }
        let _ = ayuPluginDialogMuted(account: target, dialogId: dialogID, topicId: topicID).start(next: { muted in
            guard let muted else { completion(.failure(.invalidArguments("Unknown dialog"))); return }
            completion(.success(muted))
        })
    }

    public func dialogs(account: AyuPluginTelegramAccount,
                        completion: @escaping @Sendable (Result<[AyuPluginTelegramDialogEntry], AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let _ = ayuPluginDialogsTL(account: target, limit: AyuPluginTelegramBridge.dialogListLimit).start(next: { rows in
            completion(.success(rows.map { AyuPluginTelegramDialogEntry(dialog: $0.dialog, lastMessageDate: $0.lastMessageDate, pinnedNumber: $0.pinnedNumber) }))
        })
    }

    public func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32],
                         completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        guard let dialog = AyuPluginTelegramDialog(dialogID: dialogID) else {
            completion(.failure(.invalidArguments("dialog_id is not a user, group or channel")))
            return
        }
        let _ = ayuPluginMessagesTL(account: target, dialogId: dialog.dialogID, ids: ids).start(next: { values in
            completion(.success(values))
        }, error: { error in
            completion(.failure(Self.backendError(error)))
        })
    }

    public func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget,
                         completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        guard let navigator = self.read({ $0.navigator }) else { completion(.failure(.unsupported("telegram.navigation.open"))); return }
        guard let resolved = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        navigator(resolved, target, completion)
    }

    public func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool,
                         completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        guard let resolved = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        // `cache` selects one of Android's directories; the app has one media store.
        do { completion(.success(try ayuPluginFilePath(account: resolved, target: target))) } catch { completion(.failure(Self.backendError(error))) }
    }

    public func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32,
                         completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        guard let resolved = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        // `priority` and `cacheType` have no counterpart: the media store schedules by its own
        // fetch priorities and has one location.
        let _ = ayuPluginLoadFile(account: resolved, target: target, parent: parent).start(error: { error in
            completion(.failure(Self.backendError(error)))
        }, completed: {
            completion(.success(()))
        })
    }

    public func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data,
                               completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        guard let resolved = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        do { try ayuPluginCancelFileLoad(account: resolved, target: target); completion(.success(())) } catch { completion(.failure(Self.backendError(error))) }
    }

    public func fileLoadState(account: AyuPluginTelegramAccount, target: Data,
                              completion: @escaping @Sendable (Result<AyuPluginTelegramFileLoadState, AyuPluginTelegramBackendError>) -> Void) {
        guard let resolved = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let _ = (ayuPluginFileLoadState(account: resolved, target: target) |> take(1)).start(next: { state in
            switch state {
            case .idle: completion(.success(.idle))
            case let .loading(progress): completion(.success(.loading(progress: Double(progress))))
            case .failed: completion(.success(.failed))
            }
        }, error: { error in
            completion(.failure(Self.backendError(error)))
        })
    }

    public func ghostModeActive() throws -> Bool { ayuPluginGhostModeActive() }

    public func faveSticker(account: AyuPluginTelegramAccount, document: Data, remove: Bool) throws {
        guard let target = self.account(account) else { throw AyuPluginTelegramBackendError.accountUnavailable }
        do { try ayuPluginFaveSticker(account: target, document: document, remove: remove) } catch { throw Self.backendError(error) }
    }

    public func audioWaveform(path: String, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        guard let reader = self.read({ $0.waveformReader }) else { completion(.failure(.unsupported("telegram.media.waveform"))); return }
        // Decoding the whole file blocks: never on the bridge's worker's caller or on main.
        DispatchQueue.global(qos: .userInitiated).async { completion(.success(reader(path))) }
    }

    public func player(action: AyuPluginTelegramPlayerAction,
                       completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        guard let player = self.read({ $0.player }) else { completion(.failure(.unsupported("telegram.player"))); return }
        player(action, completion)
    }

    public func perform(account: AyuPluginTelegramAccount, action: AyuPluginTelegramAction,
                        completion: @escaping @Sendable (Result<Int32?, AyuPluginTelegramBackendError>) -> Void) {
        guard let target = self.account(account) else { completion(.failure(.accountUnavailable)); return }
        let signal: Signal<Never, AyuPluginCoreError>
        switch action {
        case let .deleteMessages(dialogID, ids, revoke):
            signal = ayuPluginDeleteMessages(account: target, dialogId: dialogID, ids: ids, forEveryone: revoke)
        case let .deleteMessagesLocally(dialogID, ids):
            signal = ayuPluginDeleteMessagesLocally(account: target, dialogId: dialogID, ids: ids)
        case let .readDialog(dialogID, maxID):
            signal = ayuPluginReadDialog(account: target, dialogId: dialogID, maxId: maxID)
        case let .readAllDialogs(folderID):
            signal = ayuPluginReadAllDialogs(account: target, folderId: folderID)
        case let .processUpdates(updates):
            do { try ayuPluginProcessUpdates(account: target, updates: updates); completion(.success(nil)) } catch { completion(.failure(Self.backendError(error))) }
            return
        case let .storePeers(users, chats):
            signal = ayuPluginStorePeers(account: target, users: users, chats: chats)
        case let .loadFullPeer(kind, id):
            signal = ayuPluginLoadFullPeer(account: target, isUser: kind == .user, id: id)
        case let .addDialogsToFolder(dialogIDs, folderID):
            // The transaction yields its one value, Android's result, and nothing else.
            let _ = ayuPluginAddDialogsToFolder(account: target, dialogIds: dialogIDs, folderId: folderID).start(next: { result in
                completion(.success(result))
            }, error: { error in
                completion(.failure(Self.backendError(error)))
            })
            return
        case let .loadStickers(kind):
            signal = ayuPluginSynchronizeStickerSets(account: target, type: kind.rawValue)
        case let .readReactions(dialogID, messageID):
            signal = ayuPluginReadReactions(account: target, dialogId: dialogID, messageId: messageID)
        case let .readStories(dialogID, maxID):
            signal = ayuPluginReadStoriesLocally(account: target, dialogId: dialogID, maxId: maxID)
        case let .setPlaylist(messages, index):
            guard let starter = self.read({ $0.playlistStarter }) else { completion(.failure(.unsupported(action.operation))); return }
            let _ = ayuPluginPlaylistMessages(account: target, messages: messages).start(next: { rendered in
                starter(target, rendered, index) { completion($0.map { nil }) }
            }, error: { error in
                completion(.failure(Self.backendError(error)))
            })
            return
        }
        let _ = signal.start(error: { error in
            completion(.failure(Self.backendError(error)))
        }, completed: {
            completion(.success(nil))
        })
    }

    // MARK: Request and update hooks

    public func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {
        guard !filter.isEmpty, let bridge = self.read({ $0.bridge }) else {
            ayuPluginSetHookInterceptor(nil)
            return
        }
        func ids(_ values: Set<UInt32>) -> Set<Int32> { Set(values.map { Int32(bitPattern: $0) }) }
        ayuPluginSetHookInterceptor(AyuPluginHookInterceptor(
            requests: ids(filter.requests), updates: ids(filter.updates), containers: ids(filter.containers),
            servesNetwork: { [weak self] network in
                self?.slotIndex(where: { $0.network === network }) != nil
            },
            servesAccount: { [weak self] peerId in
                self?.slotIndex(where: { $0.peerId == peerId }) != nil
            },
            interceptRequest: { [weak self] network, function, completion in
                guard let index = self?.slotIndex(where: { $0.network === network }) else { completion(function); return }
                let completion = AyuPluginUncheckedBox(completion)
                bridge.interceptRequest(account: index, function: function) { decision in
                    switch decision {
                    case let .proceed(data): completion.value(data)
                    case .cancel: completion.value(nil)
                    }
                }
            },
            interceptResponse: { [weak self] network, constructorId, response, error, completion in
                guard let index = self?.slotIndex(where: { $0.network === network }) else { completion(response, error); return }
                let completion = AyuPluginUncheckedBox(completion)
                let result = AyuPluginTelegramResponse(response: response, error: error.map { AyuPluginTelegramRPCError(code: $0.code, text: $0.text) })
                bridge.interceptResponse(account: index, constructor: UInt32(bitPattern: constructorId), result: result) { answer in
                    completion.value(answer.response, answer.error.map { (code: $0.code, text: $0.text) })
                }
            },
            interceptContainer: { [weak self] peerId, container, completion in
                guard let index = self?.slotIndex(where: { $0.peerId == peerId }) else { completion(container); return }
                let completion = AyuPluginUncheckedBox(completion)
                bridge.interceptUpdates(account: index, container: container) { decision in
                    switch decision {
                    case let .proceed(data): completion.value(data)
                    case .cancel: completion.value(nil)
                    }
                }
            },
            interceptUpdate: { [weak self] peerId, update, completion in
                guard let index = self?.slotIndex(where: { $0.peerId == peerId }) else { completion(update); return }
                let completion = AyuPluginUncheckedBox(completion)
                bridge.interceptUpdate(account: index, update: update) { decision in
                    switch decision {
                    case let .proceed(data): completion.value(data)
                    case .cancel: completion.value(nil)
                    }
                }
            }
        ))
    }

    // MARK: Send-message hook (called by the chat screen)

    /// Shows a URL the app is about to open to the plugins that hook Android's `Browser.openUrl`
    /// (`systemBrowser`: `openUrlInSystemBrowser`, a URL that leaves the app). `completion` gets
    /// the URL to open, which a plugin may have replaced, or nil when one cancelled the opening:
    /// at once on the caller's thread while no plugin hooks, on main otherwise.
    public func applyURLOpenHooks(url: String, systemBrowser: Bool, completion: @escaping (String?) -> Void) {
        guard let bridge = self.read({ $0.routesURLOpen ? $0.bridge : nil }), bridge.hasURLOpenHooks else {
            completion(url)
            return
        }
        let completion = AyuPluginURLOpenCompletion(completion)
        bridge.interceptOpenURL(url, systemBrowser: systemBrowser) { opened in
            Queue.mainQueue().async { completion.body(opened) }
        }
    }

    // MARK: Call hook (called where the user starts a call)

    /// Shows a call to a user that is about to start to the plugins that hook Android's
    /// `VoIPHelper.startCall` (`confirmed`: the app will not ask first; `isEntry`: the tap that
    /// starts the call, false for the call the person confirmed). `completion` gets
    /// `confirmed` as the plugins left it, or nil when one skipped the call: at once on the
    /// caller's thread while no plugin hooks (or the peer is not a user), on main otherwise.
    public func applyCallStartHooks(account: Account, peerId: EnginePeer.Id, isVideo: Bool, confirmed: Bool, isEntry: Bool, completion: @escaping (Bool?) -> Void) {
        guard let bridge = self.read({ $0.routedHookPoints.contains("hooks.call_start") ? $0.bridge : nil }), bridge.hasCallStartHooks,
              peerId.namespace == Namespaces.Peer.CloudUser, let index = self.slotIndex(where: { $0 === account }) else {
            completion(confirmed)
            return
        }
        let completion = AyuPluginUncheckedBox(completion)
        bridge.interceptStartCall(account: index, userID: peerId.id._internalGetInt64Value(), isVideo: isVideo, confirmed: confirmed, isEntry: isEntry) { decided in
            Queue.mainQueue().async { completion.value(decided) }
        }
    }

    /// Gives TelegramCore's gate (`ayuPluginGateGroupCallStart`, called where the app joins or creates a
    /// voice chat) the plugins that hook Android's `VoIPHelper`. A chat of an account without a slot, and
    /// every call while the app's gates are not wired, passes.
    private func installGroupCallStartHook(_ bridge: AyuPluginTelegramBridge) {
        ayuPluginSetGroupCallStartHook(AyuPluginGroupCallStartHook(isActive: { bridge.hasCallStartHooks }, intercept: { [weak self] account, peerId, start, invite, completion in
            guard let self, self.read({ $0.routedHookPoints.contains("hooks.call_start") }),
                  peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel,
                  let index = self.slotIndex(where: { $0 === account }), let start = AyuPluginTelegramGroupCallStart(rawValue: start.rawValue) else {
                completion(true)
                return
            }
            let completion = AyuPluginUncheckedBox(completion)
            bridge.interceptStartGroupCall(account: index, chatID: peerId.id._internalGetInt64Value(), start: start, invite: invite) { completion.value($0) }
        }))
    }

    // MARK: Copy hook (called by the chat screen)

    /// Shows the text the chat screen is about to copy for `message` to the plugins that hook
    /// Android's `ChatActivity.getMessageContent`. `completion` gets the text a plugin put in its
    /// place, or nil when the text stays as it is: at once on the caller's thread while no plugin
    /// hooks (or the message cannot be described), on main otherwise.
    public func applyMessageCopyHooks(account: Account, message: EngineRawMessage, text: String, completion: @escaping (String?) -> Void) {
        guard let bridge = self.read({ $0.routedHookPoints.contains("hooks.message_copy") ? $0.bridge : nil }), bridge.hasMessageCopyHooks,
              let index = self.slotIndex(where: { $0 === account }), let described = ayuPluginMessageTL(message) else {
            completion(nil)
            return
        }
        let completion = AyuPluginURLOpenCompletion(completion)
        bridge.interceptCopyMessage(account: index, message: described, text: text) { copied in
            Queue.mainQueue().async { completion.body(copied == text ? nil : copied) }
        }
    }

    // MARK: Reaction hook (called by TelegramCore)

    /// Routes `updateMessageReactionsInteractively` through the plugins that hook Android's
    /// `SendMessagesHelper.sendReaction`. TelegramCore reads `hasReactionSendHooks` first and
    /// does nothing more while no plugin hooks; a reaction of an account without a slot passes unchanged.
    private func installReactionSendHook(_ bridge: AyuPluginTelegramBridge) {
        ayuPluginSetReactionSendHook(AyuPluginReactionSendHook(isActive: { bridge.hasReactionSendHooks }, intercept: { [weak self] account, reaction, completion in
            guard let index = self?.slotIndex(where: { $0 === account }) else {
                completion(reaction.isLarge)
                return
            }
            func wire(_ value: MessageReaction.Reaction) -> AyuPluginTelegramHookedReaction.Reaction {
                switch value {
                case let .builtin(emoji): return .emoji(emoji)
                case let .custom(fileId): return .customEmoji(fileId)
                case .stars: return .star
                }
            }
            let completion = AyuPluginUncheckedBox(completion)
            let hooked = AyuPluginTelegramHookedReaction(message: reaction.message, reactions: reaction.reactions.map(wire), added: reaction.added.map(wire),
                                                         isBig: reaction.isLarge, addToRecent: reaction.storeAsRecentlyUsed)
            bridge.interceptSendReaction(account: index, reaction: hooked) { isLarge in completion.value(isLarge) }
        }))
    }

    /// Whether any plugin hooks outgoing messages. Cheap; the chat screen checks it before
    /// taking the asynchronous path of `applySendHooks`.
    public var hasSendMessageHooks: Bool {
        return self.read({ $0.bridge })?.hasSendMessageHooks ?? false
    }

    /// Shows the messages the chat screen is about to queue for `peerId` to the plugins' send
    /// hooks, one after another, and reports on main what to queue instead: the messages with
    /// the hooks' changes applied, or nil when a hook cancelled the send. Forwards, and chats
    /// without an Android dialog id, pass unchanged.
    public func applySendHooks(account: Account, peerId: EnginePeer.Id, messages: [EnqueueMessage], completion: @escaping ([EnqueueMessage]?) -> Void) {
        let finish: ([EnqueueMessage]?) -> Void = { result in
            Queue.mainQueue().async { completion(result) }
        }
        guard let bridge = self.read({ $0.bridge }), let index = self.slotIndex(where: { $0 === account }) else {
            finish(messages)
            return
        }
        let _ = ayuPluginDescribeOutgoingMessages(account: account, peerId: peerId, messages: messages).start(next: { described in
            let run = AyuPluginSendHookRun(bridge: bridge, accountIndex: index, peerId: peerId, messages: messages, described: described, finish: finish)
            run.step(0)
        })
    }
}

#if targetEnvironment(simulator)
extension AyuPluginTelegramAdapter {
    public func probeSendHooks(_ text: String, completion: @escaping @Sendable (String?, Bool) -> Void) {
        guard let bridge = self.read({ $0.bridge }) else { return completion(nil, false) }
        let (peer, original, described) = ayuPluginProbeText(text)
        let run = AyuPluginSendHookRun(bridge: bridge, accountIndex: 0, peerId: peer, messages: [original], described: [described]) { output in
            guard let output else { return completion(nil, true) }
            guard output.count == 1, case let .message(value, _, _, _, _, _, _, _, correlation, _) = output[0], correlation == 42 else {
                return completion(nil, false)
            }
            completion(value, false)
        }
        run.step(0)
    }
}
#endif

/// Carries a main-thread completion through the bridge's queue.
private final class AyuPluginURLOpenCompletion: @unchecked Sendable {
    let body: (String?) -> Void
    init(_ body: @escaping (String?) -> Void) { self.body = body }
}

/// One pass of the send hooks over a batch of outgoing messages.
private final class AyuPluginSendHookRun: @unchecked Sendable {
    private let bridge: AyuPluginTelegramBridge
    private let accountIndex: Int64
    private let peerId: EnginePeer.Id
    private let described: [AyuPluginHookedOutgoingMessage?]
    private let finish: ([EnqueueMessage]?) -> Void
    private let lock = NSLock()
    private var messages: [EnqueueMessage]

    init(bridge: AyuPluginTelegramBridge, accountIndex: Int64, peerId: EnginePeer.Id, messages: [EnqueueMessage],
         described: [AyuPluginHookedOutgoingMessage?], finish: @escaping ([EnqueueMessage]?) -> Void) {
        self.bridge = bridge
        self.accountIndex = accountIndex
        self.peerId = peerId
        self.messages = messages
        self.described = described
        self.finish = finish
    }

    func step(_ index: Int) {
        self.lock.lock()
        let count = self.messages.count
        let original: EnqueueMessage? = index < count ? self.messages[index] : nil
        self.lock.unlock()
        guard let original else {
            self.lock.lock(); let result = self.messages; self.lock.unlock()
            self.finish(result)
            return
        }
        guard index < self.described.count, let described = self.described[index] else {
            self.step(index + 1)
            return
        }
        let peerId = self.peerId
        self.bridge.interceptSendMessage(account: self.accountIndex, message: AyuPluginSendHookValues.hooked(described)) { decision in
            switch decision {
            case .cancel:
                self.finish(nil)
            case let .send(hooked, remapEntities):
                let result = AyuPluginSendHookValues.result(hooked, described: described)
                let applied = ayuPluginApplySendHook(peerId: peerId, original: original, described: described, result: result, remapEntities: remapEntities)
                if applied == nil, ayuPluginSendHookReplacesFile(described: described, result: result) {
                    // A plugin put another file in place of the one being sent (a copy without metadata)
                    // and it cannot be queued: nothing is sent, never the original in its place.
                    self.finish(nil)
                    return
                }
                // Any other result that cannot be applied changes nothing.
                let updated = applied ?? original
                self.lock.lock(); self.messages[index] = updated; self.lock.unlock()
                self.step(index + 1)
            }
        }
    }
}

/// The two shapes of an outgoing message: TelegramCore's description and the bridge's hook value.
enum AyuPluginSendHookValues {
    static func hooked(_ described: AyuPluginHookedOutgoingMessage) -> AyuPluginTelegramHookedMessage {
        var message = AyuPluginTelegramHookedMessage(peer: described.dialogId)
        // An attachment always has a caption, possibly empty, so that a hook can write one.
        if described.isMedia { message.caption = described.text } else { message.message = described.text }
        message.entities = described.entities.isEmpty ? nil : described.entities
        message.replyTo = described.replyTo.map { AyuPluginTelegramMessageReference(dialogID: $0.dialogId, messageID: $0.messageId, message: $0.message) }
        message.replyToTop = described.replyToTop.map { AyuPluginTelegramMessageReference(dialogID: $0.dialogId, messageID: $0.messageId, message: $0.message) }
        message.path = described.path
        message.document = described.document
        message.photo = described.photo
        message.webPage = described.webPage
        message.mediaWebPage = described.mediaWebPage
        message.replyQuote = described.replyQuote.map { AyuPluginTelegramReplyQuote(text: $0.text, offset: $0.offset, entities: $0.entities) }
        message.notify = !described.silent
        message.scheduleDate = described.scheduleTime
        message.scheduleRepeatPeriod = described.scheduleRepeatPeriod
        message.searchLinks = !described.disablesLinkPreview
        message.invertMedia = described.invertsMedia
        message.effectID = described.effectId
        message.hasMediaSpoilers = described.hasSpoiler
        message.isComplete = described.isComplete
        return message
    }

    /// What the hooks left of `described`. The bridge knows a reply only when the app could
    /// describe it, so an untouched reply target keeps the app's own id.
    static func result(_ hooked: AyuPluginTelegramHookedMessage, described: AyuPluginHookedOutgoingMessage) -> AyuPluginHookedOutgoingMessage {
        var result = described
        result.text = (described.isMedia ? hooked.caption : hooked.message) ?? described.text
        result.entities = hooked.entities ?? []
        if hooked.replyToMessageID != described.replyTo?.messageId {
            result.replyToMessageId = hooked.replyToMessageID
        }
        result.silent = !hooked.notify
        result.scheduleTime = hooked.scheduleDate
        result.scheduleRepeatPeriod = hooked.scheduleRepeatPeriod
        result.disablesLinkPreview = !hooked.searchLinks
        result.invertsMedia = hooked.invertMedia
        result.effectId = hooked.effectID
        result.hasSpoiler = hooked.hasMediaSpoilers
        result.mediaWebPage = hooked.mediaWebPage
        result.path = hooked.path
        result.replyQuote = hooked.replyQuote.map { AyuPluginHookedOutgoingMessage.Quote(text: $0.text, offset: $0.offset, entities: $0.entities) }
        return result
    }
}

/// Carries a value TelegramCore does not mark `Sendable` (an `Account`, a completion of its
/// plugin surface) into a `@Sendable` closure. Each use hands the value to one queue.
final class AyuPluginUncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// A request's disposable as the bridge's cancellation: disposing is thread-safe and idempotent.
final class AyuPluginDisposableBox: @unchecked Sendable {
    private let disposable: Disposable
    init(_ disposable: Disposable) { self.disposable = disposable }
    func dispose() { self.disposable.dispose() }
}
