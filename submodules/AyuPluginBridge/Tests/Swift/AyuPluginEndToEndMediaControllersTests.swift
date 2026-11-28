import Foundation
import XCTest
@testable import AyuPluginBridge

/// A backend that carries out the two media actions by recording them, and nothing else.
private final class MediaActionBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let performed = AyuTestBox<[AyuPluginTelegramAction]>([])
    let playerActions = AyuTestBox<[AyuPluginTelegramPlayerAction]>([])
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served.union([AyuPluginTelegramAction.loadStickersOperation,
                                                                                  AyuPluginTelegramAction.setPlaylistOperation])
    var sendMessageParameters: Set<String> { [] }
    var sendHookMutableFields: Set<String> { [] }

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("telegram.request")
    }
    func connectionState(account: AyuPluginTelegramAccount,
                         completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("telegram.connection")))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("send"))) }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("edit"))) }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
              completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) { completion(.success(nil)) }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32],
                  completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) { completion(.success(ids.map { _ in nil })) }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("navigate"))) }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool,
                  completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("path"))) }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("load"))) }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data,
                        completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("cancel"))) }
    func player(action: AyuPluginTelegramPlayerAction,
                completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        self.playerActions.update { $0.append(action) }
        completion(.success(AyuPluginTelegramPlayerState(accountIndex: 0, paused: true)))
    }
    func perform(account: AyuPluginTelegramAccount, action: AyuPluginTelegramAction,
                 completion: @escaping @Sendable (Result<Int32?, AyuPluginTelegramBackendError>) -> Void) {
        self.performed.update { $0.append(action) }
        completion(.success(nil))
    }
}

/// `MediaController.setPlaylist`, `MediaDataController` and `UserConfig.isPremium` end to end: the real SDK in
/// the real interpreter, the bridge and a recording backend. The plugin follows the order such plugins call in:
/// stop the player, hand over a list, refresh the installed sets, cache a set, ask for Premium.
@MainActor
final class AyuPluginEndToEndMediaControllersTests: XCTestCase {
    func testAPlaylistAStickerRefreshAndThePremiumFlagReachTheApp() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        stack.application.updateAccounts([AyuPluginAccountSnapshot(index: 0, identity: UUID(), userID: 9_007_199_254_740_993,
                                                                   firstName: "Synthetic", isPremium: true)], selected: 0)
        let backend = MediaActionBackend()
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_media_controllers", """
        import base64
        from base_plugin import BasePlugin
        from java.util import ArrayList
        from org.telegram.messenger import MediaController, MediaDataController, MessageObject, UserConfig
        from org.telegram.tgnet import SerializedData, TLRPC
        \(AyuEndToEnd.recorder)


        def wire(value):
            stream = SerializedData()
            value.serializeToStream(stream)
            return base64.b64encode(bytes(stream.toByteArray())).decode("ascii")


        def track(message_id, voice=False):
            attribute = TLRPC.TL_documentAttributeAudio()
            attribute.voice, attribute.title, attribute.duration = voice, "Song", 3.0
            document = TLRPC.TL_document()
            document.id, document.dc_id, document.mime_type, document.size = message_id, 2, "audio/mpeg", 10
            document.attributes.add(attribute)
            value = TLRPC.TL_message()
            value.id, value.date, value.message = message_id, 1700000000, ""
            value.peer_id = TLRPC.TL_peerChannel()
            value.peer_id.channel_id = 5
            value.media = TLRPC.TL_messageMediaDocument()
            value.media.document = document
            return value


        class MediaPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("wires", lambda: [wire(track(30)), wire(track(20)), wire(track(10))])
                def playlist():
                    tracks = ArrayList()
                    for message_id in (30, 10, 20):
                        tracks.add(MessageObject(0, track(message_id), True, True))
                    tracks.add(MessageObject(0, track(25, True), True, True))
                    player = MediaController.getInstance()
                    player.cleanupPlayer(True, True)
                    if player.setPlaylist(tracks, tracks.get(2), 0):
                        return [True, player.setPlaylist(tracks, None, 0)]
                    return [False]
                self.record("playlist", playlist)
                def stickers():
                    controller = MediaDataController.getInstance(0)
                    controller.loadStickers(MediaDataController.TYPE_EMOJIPACKS, True, True)
                    controller.loadStickers(MediaDataController.TYPE_IMAGE, True, True)
                    stored = TLRPC.TL_messages_stickerSet()
                    stored.set = TLRPC.TL_stickerSet()
                    stored.set.short_name = "SyntheticPack"
                    before = controller.getStickerSetByName("SyntheticPack")
                    controller.putStickerSet(stored, False)
                    return [before, MediaDataController.getInstance(0).getStickerSetByName("syntheticpack") is stored]
                self.record("stickers", stickers)
                self.record("premium", lambda: UserConfig.getInstance(0).isPremium())
                self.record("featured", lambda: MediaDataController.getInstance(0).loadStickers(MediaDataController.TYPE_FEATURED, True, True))
        """))
        let stored = { (key: String) in stack.stored(id, key) }
        XCTAssertEqual(stored("playlist"), .array([.bool(true), .bool(false)]))
        XCTAssertEqual(stored("stickers"), .array([.null, .bool(true)]))
        XCTAssertEqual(stored("premium"), .bool(true))
        XCTAssertEqual(stored("featured").string?.contains("UNSUPPORTED_API: MediaDataController.loadStickers serves"), true, "\(stored("featured"))")
        let wires = try XCTUnwrap(stored("wires").array).map { try XCTUnwrap(Data(base64Encoded: try XCTUnwrap($0.string))) }
        XCTAssertEqual(wires.count, 3)
        // The voice message is no track; the music goes to the player newest first, so its next track is the older one.
        XCTAssertEqual(backend.performed.value, [.setPlaylist(messages: wires, index: 1), .loadStickers(kind: .emoji), .loadStickers(kind: .stickers)])
        XCTAssertEqual(backend.playerActions.value, [.stop])
        await stack.remove(id)
    }

    func testWithoutTheAppsPlayerThePlaylistIsABlockerNotASilentFailure() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        defer { stack.unbindApplication() }
        // No Telegram backend is bound, so neither action is declared: the same source is refused at import.
        let preview = try await stack.preview(AyuEndToEnd.source(id: "e2e_media_blocked", """
        from base_plugin import BasePlugin
        from org.telegram.messenger import MediaController, MediaDataController


        class BlockedPlugin(BasePlugin):
            def on_plugin_load(self):
                MediaDataController.getInstance(0).loadStickers(MediaDataController.TYPE_IMAGE, True, True)
                if MediaController.getInstance().setPlaylist([], None, 0):
                    return
        """))
        let blockers = Set(preview.plugin.blockers)
        XCTAssertTrue(blockers.isSuperset(of: ["OPERATION: telegram.action.load_stickers (loadStickers())",
                                               "OPERATION: telegram.action.set_playlist (setPlaylist())"]), "\(blockers)")
    }
}
