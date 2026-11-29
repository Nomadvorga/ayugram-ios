import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// A Telegram backend that records what the bridge asks of it and answers from what the test stored.
private final class RecordingTelegramBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    struct Request {
        let account: AyuPluginTelegramAccount
        let function: Data
        let flags: Int32
        let completion: @Sendable (AyuPluginTelegramRequestResult) -> Void
    }
    struct PeerRead: Equatable { let kind: AyuPluginTelegramPeerKind; let id: Int64 }
    struct PhotoRead {
        let peer: PeerRead
        let completion: @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void
    }
    struct ThumbRead {
        let document: Data
        let type: String
        let completion: @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void
    }
    struct State {
        var thumbReads: [ThumbRead] = []
        var faved: [Bool] = []
        var opensDialogs = false
        var dialogsOpened: [String] = []
        var requests: [Request] = []
        var cancelled: [Int] = []
        var filters: [AyuPluginTelegramHookFilter] = []
        var peers: [String: Data] = [:]
        var peerReads: [PeerRead] = []
        var photoReads: [PhotoRead] = []
        var photoCancelled: [Int] = []
        var stickerSets: [AyuPluginTelegramNavigationTarget.StickerSet] = []
        var messages: [Int32: Data] = [:]
        var messageReads: [[Int64]] = []
        var outgoing: [AyuPluginTelegramOutgoingMessage] = []
        var fileTargets: [Data] = []
        var path = "/var/mobile/Containers/Data/Application/cache/missing.ogg"
        var player = AyuPluginTelegramPlayerState(accountIndex: 0, paused: true)
        var actions: [AyuPluginTelegramPlayerAction] = []
    }
    let state = AyuTestBox(State())
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = ["message", "caption", "entities", "notify"]

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        var count = 0
        self.state.update { $0.requests.append(Request(account: account, function: function, flags: flags, completion: completion)); count = $0.requests.count }
        let index = count - 1
        return AyuPluginTelegramCancellation { [state] in state.update { $0.cancelled.append(index) } }
    }
    func connectionState(account: AyuPluginTelegramAccount, completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(AyuPluginTelegramConnectionState(timeMilliseconds: 1_700_000_123_456, timeDifference: -2, status: .connected, datacenterID: 4)))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) { self.state.update { $0.filters.append(filter) } }
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { $0.outgoing.append(message) }
        completion(.success(()))
    }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("edit")))
    }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { $0.peerReads.append(PeerRead(kind: kind, id: id)) }
        completion(.success(self.state.value.peers[kind.rawValue + ":" + String(id)]))
    }
    func peerPhoto(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
                   completion: @escaping @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void) -> AyuPluginTelegramCancellation {
        var count = 0
        self.state.update { $0.photoReads.append(PhotoRead(peer: PeerRead(kind: kind, id: id), completion: completion)); count = $0.photoReads.count }
        let index = count - 1
        return AyuPluginTelegramCancellation { [state] in state.update { $0.photoCancelled.append(index) } }
    }
    func documentThumb(account: AyuPluginTelegramAccount, document: Data, type: String,
                       completion: @escaping @Sendable (Result<String?, AyuPluginTelegramBackendError>) -> Void) -> AyuPluginTelegramCancellation {
        self.state.update { $0.thumbReads.append(ThumbRead(document: document, type: type, completion: completion)) }
        return AyuPluginTelegramCancellation {}
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { $0.messageReads.append([dialogID] + ids.map(Int64.init)) }
        let stored = self.state.value.messages
        completion(.success(ids.map { stored[$0] }))
    }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        if case let .dialog(id, screen, messageID) = target, self.state.value.opensDialogs {
            self.state.update { $0.dialogsOpened.append("\(id) \(screen.rawValue) \(messageID ?? 0)") }
            completion(.success(()))
            return
        }
        guard case let .stickerSet(set) = target else { completion(.failure(.unsupported("navigate"))); return }
        self.state.update { $0.stickerSets.append(set) }
        completion(.success(()))
    }
    func faveSticker(account: AyuPluginTelegramAccount, document: Data, remove: Bool) throws {
        self.state.update { $0.faved.append(remove) }
    }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool, completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { $0.fileTargets.append(target) }
        completion(.success(self.state.value.path))
    }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(()))
    }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(()))
    }
    func player(action: AyuPluginTelegramPlayerAction, completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { state in
            state.actions.append(action)
            if action == .pause { state.player.paused = true }
            if action == .resume { state.player.paused = false }
        }
        completion(.success(self.state.value.player))
    }
}

/// A hand-rolled reader of boxed TL, so the bytes the backend receives are checked without the SDK.
private struct TLReader {
    private let bytes: [UInt8]
    private(set) var offset = 0
    init(_ data: Data) { self.bytes = Array(data) }
    var isAtEnd: Bool { self.offset == self.bytes.count }
    mutating func uint32() -> UInt32 {
        guard self.offset + 4 <= self.bytes.count else { self.offset = self.bytes.count + 1; return 0 }
        defer { self.offset += 4 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self.bytes[self.offset + $1]) << (8 * UInt32($1)) }
    }
    mutating func int32() -> Int32 { Int32(bitPattern: self.uint32()) }
    mutating func int64() -> Int64 {
        let low = UInt64(self.uint32()), high = UInt64(self.uint32())
        return Int64(bitPattern: low | high << 32)
    }
    mutating func string() -> String {
        guard self.offset < self.bytes.count else { self.offset = self.bytes.count + 1; return "" }
        var length = Int(self.bytes[self.offset]), header = 1
        if length == 254 {
            guard self.offset + 4 <= self.bytes.count else { self.offset = self.bytes.count + 1; return "" }
            length = Int(self.bytes[self.offset + 1]) | Int(self.bytes[self.offset + 2]) << 8 | Int(self.bytes[self.offset + 3]) << 16
            header = 4
        }
        let start = self.offset + header
        guard start + length <= self.bytes.count else { self.offset = self.bytes.count + 1; return "" }
        self.offset = start + length
        while (self.offset - (start - header)) % 4 != 0 { self.offset += 1 }
        return String(decoding: self.bytes[start..<(start + length)], as: UTF8.self)
    }
}

private func tlBytes(_ words: [UInt32]) -> Data {
    Data(words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * UInt32($0))) } })
}

/// The Telegram plane end to end: the real SDK in the real interpreter, `AyuPluginTelegramBridge`
/// and a recording backend. TL bytes are checked by hand or produced by the SDK in a plugin.
@MainActor
final class AyuPluginEndToEndTelegramTests: XCTestCase {
    private static let helpers = """
    import base64
    from org.telegram.tgnet import SerializedData, TLRPC

    def wire(value):
        stream = SerializedData()
        value.serializeToStream(stream)
        return base64.b64encode(bytes(stream.toByteArray())).decode("ascii")
    """

    private func bind(_ stack: AyuEndToEnd, dialogID: Int64 = 77) -> (RecordingTelegramBackend, AyuPluginScreenSnapshot) {
        let screen = stack.bindApplication(dialogID: dialogID, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: dialogID))
        let backend = RecordingTelegramBackend()
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        return (backend, screen)
    }

    private func unbind(_ stack: AyuEndToEnd) {
        AyuPluginTelegramBridge.shared.bind(backend: nil)
        stack.unbindApplication()
    }

    private func wait(_ condition: @escaping () -> Bool, timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    func testEveryTelegramOperationIsDeclaredOnlyWhileABackendIsBound() async throws {
        let stack = try AyuEndToEnd.shared()
        let before = try await AyuEndToEnd.capabilities(of: stack.service.host)["operations"].array ?? []
        XCTAssertFalse(before.contains { $0.string?.hasPrefix("telegram.") == true }, "\(before)")
        XCTAssertFalse(before.contains(.string("menus.add")))
        let (_, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let bound = Set((try await AyuEndToEnd.capabilities(of: stack.service.host)["operations"].array ?? []).compactMap(\.string))
        XCTAssertTrue(bound.isSuperset(of: AyuPluginTelegramBridge.Operation.served), "\(AyuPluginTelegramBridge.Operation.served.subtracting(bound))")
        XCTAssertTrue(bound.contains("menus.add"))
    }

    /// `BackupImageView.setForUserOrChat`: the placeholder at once, the peer's photo when the backend has the file,
    /// and a read still in flight is cancelled when the plugin is unloaded.
    func testAStickerSetIsOpenedThroughTheAlertItsConstructorIsFoundFor() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_sticker_set", """
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from java import cast
        from android.graphics.drawable import Drawable
        from android_utils import run_on_ui_thread
        from org.telegram.messenger import ImageLocation, MediaDataController, UserConfig
        from org.telegram.tgnet import TLRPC
        from org.telegram.ui.Components import BackupImageView, StickersAlert
        \(AyuEndToEnd.recorder)


        class StickerPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("opened", self.open)
                self.record("bound", self.bind)

            def open(self):
                fragment = get_last_fragment()
                named = TLRPC.TL_inputStickerSetID()
                named.id, named.access_hash = 77, -4611686018427387904
                best = None
                for c in StickersAlert.getClass().getConstructors():
                    names = [p.getSimpleName() for p in c.getParameterTypes()]
                    if len(names) >= 3 and "Context" in names[0] and "BaseFragment" in names[1] and "InputStickerSet" in names[2]:
                        if best is None or len(names) < len(best.getParameterTypes()):
                            best = c
                args = [fragment.getParentActivity(), fragment, named]
                for p in best.getParameterTypes()[3:]:
                    args.append(False if p.getSimpleName() == "boolean" else None)
                best.newInstance(*args).show()
                short = TLRPC.TL_inputStickerSetShortName()
                short.short_name = "Animals"
                StickersAlert(fragment.getParentActivity(), fragment, short, None, None, False).show()
                return [len(args), cast(Drawable, None) is None,
                        MediaDataController.getInstance(UserConfig.selectedAccount).getStickerSetById(77) is None]

            def bind(self):
                document = TLRPC.TL_document()
                document.id, document.access_hash, document.dc_id, document.mime_type = 500, 6, 2, "application/x-tgsticker"
                document.file_reference = bytes([1, 2])
                thumb = TLRPC.TL_photoSize()
                thumb.type, thumb.w, thumb.h, thumb.size = "m", 320, 320, 4000
                document.thumbs.add(thumb)
                self.view = BackupImageView(get_last_fragment().getParentActivity())
                self.view.setImage(ImageLocation.getForDocument(thumb, document), "100_100", cast(Drawable, None), document)
                self.polls = 0
                run_on_ui_thread(self.poll, 50)
                return self.view.getImageReceiver().getBitmap() is None

            def poll(self):
                bitmap = self.view.getImageReceiver().getBitmap()
                if bitmap is not None:
                    self.record("thumb", lambda: [bitmap.getWidth(), bitmap.getHeight(), bitmap.getPixel(5, 5) & 0xFFFFFF])
                    return
                self.polls += 1
                if self.polls < 150:
                    run_on_ui_thread(self.poll, 50)
        """))
        XCTAssertEqual(stack.stored(id, "opened"), .array([.integer(6), .bool(true), .bool(true)]), "\(stack.stored(id, "opened"))")
        XCTAssertEqual(backend.state.value.stickerSets, [.id(77, accessHash: -4611686018427387904), .shortName("Animals")])
        // An animated sticker's still thumbnail: the host reads it from the document, the file loader is not asked.
        XCTAssertEqual(stack.stored(id, "bound"), .bool(true), "\(stack.stored(id, "bound"))")
        let asked = await self.wait { backend.state.value.thumbReads.count == 1 }
        XCTAssertTrue(asked)
        XCTAssertEqual(backend.state.value.thumbReads.map(\.type), ["m"])
        XCTAssertEqual(backend.state.value.fileTargets.count, 0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-thumb-" + UUID().uuidString + ".png")
        try picture.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        backend.state.value.thumbReads[0].completion(.success(file.path))
        let thumb = await stack.waitForStored(id, "thumb")
        XCTAssertEqual(thumb, .array([.integer(64), .integer(64), .integer(0x0000FF)]), "\(thumb)")
        await stack.remove(id)
    }

    /// The calls of a sticker browser (chatstickers), in its order: sheet, history page, rows and grid, the
    /// long-press menu and its four actions. The history answer is built in Python, not decoded from the wire.
    func testAStickerBrowsersSheetPagingMenuAndActionsRun() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        backend.state.update { $0.opensDialogs = true }
        let colors = Dictionary(uniqueKeysWithValues: AyuPluginThemePalette.Slot.allCases.map { ($0, UInt32(0xFF80_8080)) })
        stack.application.presentation.bind(palette: { AyuPluginThemePalette(isDark: false, isNight: false, colors: colors) }, language: nil)
        defer { stack.application.presentation.bind(palette: nil, language: nil) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_sticker_browser", """
        import time
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment, get_messages_controller, send_request, RequestCallback
        from android_utils import run_on_ui_thread
        from java import dynamic_proxy, cast
        from java.lang import Runnable, System
        from android.view import View, Gravity, MotionEvent
        from android.widget import LinearLayout, FrameLayout, TextView, ScrollView, ProgressBar
        from android.graphics import Typeface, Color
        from android.graphics.drawable import Drawable
        from android.os import Bundle
        from org.telegram.messenger import AndroidUtilities, FileLoader, ImageLocation, MediaDataController, UserConfig
        from org.telegram.tgnet import TLRPC
        from org.telegram.ui import ChatActivity
        from org.telegram.ui.ActionBar import Theme, BottomSheet, AlertDialog
        from org.telegram.ui.Components import BackupImageView
        \(AyuEndToEnd.recorder)


        def dp(v):
            return AndroidUtilities.dp(v)


        def click_listener(fn):
            class _C(dynamic_proxy(View.OnClickListener)):
                def onClick(self, v):
                    fn()
            return _C()


        def long_click_listener(fn):
            class _C(dynamic_proxy(View.OnLongClickListener)):
                def onLongClick(self, v):
                    fn()
                    return True
            return _C()


        class BrowserPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.items, self.ui = {}, {}
                self.record("sheet", self.sheet)
                self.record("request", self.request)
                self.record("page", self.page)
                self.record("rows", self.rows)
                self.record("grid", self.grid)
                self.record("animated", self.animated)
                self.record("menu", self.menu)
                self.record("fave", self.fave)
                self.record("save", self.save)
                self.record("jump", self.jump)

            def sheet(self):
                activity = get_last_fragment().getParentActivity()
                root = LinearLayout(activity)
                root.setOrientation(LinearLayout.VERTICAL)
                root.setBackgroundColor(Theme.getColor(Theme.key_dialogBackground))
                root.setLayoutParams(FrameLayout.LayoutParams(-1, -1))
                wrap = LinearLayout(activity)
                wrap.setOrientation(LinearLayout.VERTICAL)
                handle = View(activity)
                handle.setBackgroundDrawable(Theme.createRoundRectDrawable(dp(2), Theme.getColor(Theme.key_sheet_scrollUp)))
                hlp = LinearLayout.LayoutParams(dp(34), dp(4))
                hlp.gravity = Gravity.CENTER_HORIZONTAL
                hlp.setMargins(0, dp(8), 0, 0)
                wrap.addView(handle, hlp)
                header = LinearLayout(activity)
                header.setOrientation(LinearLayout.HORIZONTAL)
                header.setGravity(Gravity.CENTER_VERTICAL)
                header.setPadding(dp(18), dp(8), dp(10), dp(6))
                title = TextView(activity)
                title.setText("Stickers")
                title.setTextSize(1, 19.0)
                title.setTypeface(Typeface.DEFAULT_BOLD)
                title.setTextColor(Theme.getColor(Theme.key_dialogTextBlack))
                header.addView(title, LinearLayout.LayoutParams(0, -2, 1.0))
                btn = TextView(activity)
                btn.setText("x")
                btn.setGravity(Gravity.CENTER)
                btn.setClickable(True)
                lp = LinearLayout.LayoutParams(dp(40), dp(40))
                lp.setMargins(dp(2), 0, dp(2), 0)
                btn.setOnClickListener(click_listener(lambda: self.ui["sheet"].dismiss()))

                class _T(dynamic_proxy(View.OnTouchListener)):
                    def onTouch(s, v, event):
                        action = event.getAction()
                        if action == MotionEvent.ACTION_DOWN:
                            v.animate().scaleX(0.82).scaleY(0.82).setDuration(60).start()
                        elif action in (MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL):
                            v.animate().scaleX(1.0).scaleY(1.0).setDuration(90).start()
                        return False
                btn.setOnTouchListener(_T())
                header.addView(btn, lp)
                btn.setTextColor(Theme.getColor(Theme.key_featuredStickers_addButton))
                wrap.addView(header)
                root.addView(wrap)
                status_row = LinearLayout(activity)
                status_row.setOrientation(LinearLayout.HORIZONTAL)
                status_row.setGravity(Gravity.CENTER_VERTICAL)
                status_row.setPadding(dp(16), dp(2), dp(16), dp(2))
                progress = ProgressBar(activity)
                plp = LinearLayout.LayoutParams(dp(14), dp(14))
                plp.setMargins(0, 0, dp(8), 0)
                status_row.addView(progress, plp)
                status_tv = TextView(activity)
                status_tv.setTextSize(1, 12.0)
                status_tv.setTextColor(Theme.getColor(Theme.key_windowBackgroundWhiteGrayText))
                status_row.addView(status_tv)
                root.addView(status_row)
                scroll = ScrollView(activity)

                class ScrollGuard(dynamic_proxy(View.OnTouchListener)):
                    def onTouch(s, v, event):
                        action = event.getAction()
                        if action == MotionEvent.ACTION_DOWN:
                            v.getParent().requestDisallowInterceptTouchEvent(True)
                        elif action in (MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL):
                            v.getParent().requestDisallowInterceptTouchEvent(False)
                        return False
                scroll.setOnTouchListener(ScrollGuard())
                content = LinearLayout(activity)
                content.setOrientation(LinearLayout.VERTICAL)
                content.setPadding(dp(10), dp(6), dp(10), dp(16))
                scroll.addView(content)
                root.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1.0))
                sheet = BottomSheet(activity, False)
                sheet.setCustomView(root)
                self.ui.update(activity=activity, content=content, sheet=sheet, status=status_tv, progress=progress, scroll=scroll)
                try:
                    sheet.show()
                    shown = "shown"
                except Exception as error:
                    shown = str(error)[:18]
                content.removeAllViews()
                status_tv.setText("0")
                progress.setVisibility(View.VISIBLE)
                empty = TextView(activity)
                empty.setText("none yet")
                empty.setGravity(Gravity.CENTER)
                empty.setPadding(0, dp(40), 0, dp(20))
                content.addView(empty, LinearLayout.LayoutParams(-1, -2))
                return shown

            def request(self):
                req = TLRPC.TL_messages_getHistory()
                req.peer = get_messages_controller().getInputPeer(int(77))
                req.offset_id, req.offset_date, req.add_offset, req.limit, req.max_id, req.min_id, req.hash = 0, 0, 0, 100, 0, 0, 0
                send_request(req, RequestCallback(lambda response, error: None))
                return type(req.peer).__name__

            def sticker(self, identifier, mime, message_id):
                doc = TLRPC.TL_document()
                doc.id, doc.access_hash, doc.dc_id, doc.mime_type, doc.file_reference = identifier, 6, 2, mime, bytes([1])
                attribute = TLRPC.TL_documentAttributeSticker()
                attribute.alt = "s"
                attribute.stickerset = TLRPC.TL_inputStickerSetID()
                attribute.stickerset.id, attribute.stickerset.access_hash = 900, 901
                doc.attributes.add(attribute)
                thumb = TLRPC.TL_photoSize()
                thumb.type, thumb.w, thumb.h, thumb.size = "m", 320, 320, 4000
                doc.thumbs.add(thumb)
                msg = TLRPC.TL_message()
                msg.id, msg.date = message_id, 1700000000
                msg.from_id = TLRPC.TL_peerUser()
                msg.from_id.user_id = 9
                msg.media = TLRPC.TL_messageMediaDocument()
                msg.media.document = doc
                return msg

            def page(self):
                response = TLRPC.TL_messages_messages()
                for index, mime in enumerate(("image/webp", "application/x-tgsticker", "image/webp")):
                    response.messages.add(self.sticker(500 + min(index, 1), mime, 40 - index))
                text = TLRPC.TL_message()
                text.id, text.message = 30, "plain"
                response.messages.add(text)
                messages = response.getClass().getField("messages").get(response)
                seen = []
                for i in range(messages.size()):
                    msg = messages.get(i)
                    media = getattr(msg, "media", None)
                    doc = getattr(media, "document", None) if media is not None else None
                    attrs = getattr(doc, "attributes", None) if doc is not None else None
                    if attrs is None:
                        seen.append("skip")
                        continue
                    found = None
                    for j in range(attrs.size()):
                        a = attrs.get(j)
                        if "Sticker" in type(a).__name__ and hasattr(a, "stickerset"):
                            found = a
                            break
                    entry = self.items.get(int(doc.id))
                    if entry is not None:
                        entry["count"] += 1
                        continue
                    sset = getattr(found, "stickerset", None)
                    mime = str(getattr(doc, "mime_type", "") or "")
                    fid = getattr(msg, "from_id", None)
                    self.items[int(doc.id)] = {
                        "doc": doc, "doc_id": int(doc.id), "set_id": int(getattr(sset, "id", 0) or 0),
                        "set_hash": int(getattr(sset, "access_hash", 0) or 0), "emoji": str(getattr(found, "alt", "") or ""),
                        "sender_id": int(getattr(fid, "user_id", 0) or 0), "date": int(getattr(msg, "date", 0) or 0),
                        "msg_id": int(getattr(msg, "id", 0) or 0), "count": 1,
                        "animated": ("tgs" in mime) or ("webm" in mime) or ("video" in mime)}
                    seen.append([int(doc.id), self.items[int(doc.id)]["set_id"], self.items[int(doc.id)]["animated"]])
                return seen + [self.items[500]["count"], self.items[501]["count"]]

            def bind(self, iv, entry):
                doc = entry["doc"]
                thumbs = getattr(doc, "thumbs", None)
                thumb = None
                if thumbs is not None and thumbs.size() > 0:
                    thumb = FileLoader.getClosestPhotoSizeWithSize(thumbs, 320)
                if entry["animated"] and thumb is not None:
                    loc = ImageLocation.getForDocument(thumb, doc)
                else:
                    loc = ImageLocation.getForDocument(doc)
                iv.setImage(loc, "100_100", cast(Drawable, None), doc)

            def name(self, sender_id):
                user = get_messages_controller().getUser(sender_id)
                if user is not None:
                    return f"{getattr(user, 'first_name', '') or ''} {getattr(user, 'last_name', '') or ''}".strip()
                return str(sender_id)

            def rows(self):
                activity, content = self.ui["activity"], self.ui["content"]
                content.removeAllViews()
                self.ui["progress"].setVisibility(View.GONE)
                titles = []
                for idx, entry in enumerate(self.items.values()):
                    if idx:
                        divider = View(activity)
                        divider.setBackgroundColor(Theme.getColor(Theme.key_divider))
                        dlp = LinearLayout.LayoutParams(-1, 1)
                        dlp.setMargins(dp(80), 0, 0, 0)
                        content.addView(divider, dlp)
                    row = LinearLayout(activity)
                    row.setOrientation(LinearLayout.HORIZONTAL)
                    row.setGravity(Gravity.CENTER_VERTICAL)
                    row.setPadding(dp(4), dp(6), dp(4), dp(6))
                    stack = FrameLayout(activity)
                    ghost = BackupImageView(activity)
                    self.bind(ghost, entry)
                    ghost.setAlpha(0.5)
                    glp = FrameLayout.LayoutParams(dp(64), dp(64), Gravity.CENTER_VERTICAL)
                    glp.setMargins(dp(20), 0, 0, 0)
                    stack.addView(ghost, glp)
                    iv = BackupImageView(activity)
                    self.bind(iv, entry)
                    stack.addView(iv, FrameLayout.LayoutParams(dp(64), dp(64), Gravity.CENTER_VERTICAL))
                    row.addView(stack, LinearLayout.LayoutParams(dp(84), dp(68)))
                    col = LinearLayout(activity)
                    col.setOrientation(LinearLayout.VERTICAL)
                    clp = LinearLayout.LayoutParams(0, -2, 1.0)
                    clp.setMargins(dp(12), 0, dp(6), 0)
                    title = TextView(activity)
                    sset = MediaDataController.getInstance(UserConfig.selectedAccount).getStickerSetById(entry["set_id"])
                    title.setText(str(sset.set.title) if sset is not None else (entry["emoji"] or "Sticker"))
                    title.setTextSize(1, 15.0)
                    title.setTypeface(Typeface.DEFAULT_BOLD)
                    title.setSingleLine(True)
                    col.addView(title)
                    sub = TextView(activity)
                    when = time.strftime("%d.%m.%Y %H:%M", time.localtime(entry["date"]))
                    sub.setText(f"{self.name(entry['sender_id'])} · {when} · ×{entry['count']}")
                    sub.setSingleLine(True)
                    col.addView(sub)
                    row.addView(col, clp)
                    row.setOnClickListener(click_listener(lambda: None))
                    row.setOnLongClickListener(long_click_listener(lambda: None))
                    content.addView(row, LinearLayout.LayoutParams(-1, -2))
                    titles.append(str(sub.getText())[:1])
                    self.ui["row"] = row
                return [content.getChildCount(), titles]

            def grid(self):
                activity, content = self.ui["activity"], self.ui["content"]
                content.removeAllViews()
                row_layout = LinearLayout(activity)
                row_layout.setOrientation(LinearLayout.HORIZONTAL)
                content.addView(row_layout, LinearLayout.LayoutParams(-1, -2))
                for entry in self.items.values():
                    lp = LinearLayout.LayoutParams(0, dp(92), 1.0)
                    lp.setMargins(dp(3), dp(3), dp(3), dp(3))
                    frame = FrameLayout(activity)
                    frame.setBackgroundDrawable(Theme.createRoundRectDrawable(dp(10), Theme.getColor(Theme.key_graySection)))
                    iv = BackupImageView(activity)
                    self.bind(iv, entry)
                    ilp = FrameLayout.LayoutParams(-1, -1)
                    ilp.setMargins(dp(8), dp(8), dp(8), dp(8))
                    frame.addView(iv, ilp)
                    badge = TextView(activity)
                    badge.setText(f"×{entry['count']}")
                    badge.setTextSize(1, 11.0)
                    badge.setTextColor(Color.WHITE)
                    badge.setBackgroundDrawable(Theme.createRoundRectDrawable(dp(9), Theme.getColor(Theme.key_featuredStickers_addButton)))
                    badge.setPadding(dp(6), dp(1), dp(6), dp(1))
                    blp = FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.END)
                    blp.setMargins(0, dp(2), dp(2), 0)
                    frame.addView(badge, blp)
                    frame.setOnClickListener(click_listener(lambda: None))
                    frame.setOnLongClickListener(long_click_listener(lambda: None))
                    row_layout.addView(frame, lp)
                for _ in range(2):
                    lp = LinearLayout.LayoutParams(0, dp(92), 1.0)
                    lp.setMargins(dp(3), dp(3), dp(3), dp(3))
                    row_layout.addView(View(activity), lp)
                return row_layout.getChildCount()

            def animated(self):
                content, plugin = self.ui["content"], self

                class _After(dynamic_proxy(Runnable)):
                    def run(s):
                        content.setAlpha(0.0)
                        content.animate().alpha(1.0).setDuration(160).start()
                        plugin.set_setting("faded", True)
                content.animate().alpha(0.0).setDuration(110).withEndAction(_After()).start()
                return "started"

            def menu(self):
                activity = self.ui["activity"]
                builder = AlertDialog.Builder(activity)
                builder.setTitle("s")
                container = LinearLayout(activity)
                container.setOrientation(LinearLayout.VERTICAL)
                container.setPadding(0, dp(8), 0, dp(8))
                for text in ("Open", "Fave", "Save", "Jump"):
                    tv = TextView(activity)
                    tv.setText(text)
                    tv.setTextSize(1, 16.0)
                    tv.setPadding(dp(22), dp(12), dp(22), dp(12))
                    tv.setClickable(True)
                    tv.setOnClickListener(click_listener(lambda: None))
                    container.addView(tv, LinearLayout.LayoutParams(-1, -2))
                builder.setView(container)
                builder.setNegativeButton("Cancel", None)
                try:
                    dialog = builder.show()
                except Exception as error:
                    return str(error)[:18]
                dialog.dismiss()
                return "dismissed"

            def fave(self):
                MediaDataController.getInstance(UserConfig.selectedAccount).addRecentSticker(
                    MediaDataController.TYPE_FAVE, None, self.items[500]["doc"], int(System.currentTimeMillis() / 1000), False)
                return "sent"

            def save(self):
                loader = FileLoader.getInstance(UserConfig.selectedAccount)
                path = loader.getPathToAttach(self.items[500]["doc"], True)
                if path is None or not path.exists():
                    loader.loadFile(self.items[500]["doc"], "chat_stickers", 0, 0)
                    return "loading"
                return "there"

            def jump(self):
                self.ui["sheet"].dismiss()
                args = Bundle()
                args.putLong("user_id", 77)
                args.putInt("message_id", self.items[500]["msg_id"])
                get_last_fragment().presentFragment(ChatActivity(args))
                return "opened"
        """))
        // The test runner has no window, so the sheet and the menu are built and their presentation is refused;
        // on screen they are the bottom sheet and the alert that `AyuPluginEndToEndSheetTests` and the dialog tests cover.
        for (stage, expected) in [("sheet", AyuBridgeValue.string("SCREEN_UNAVAILABLE")), ("request", .string("TL_inputPeerUser")),
                                  ("page", .array([.array([.integer(500), .integer(900), .bool(false)]), .array([.integer(501), .integer(900), .bool(true)]),
                                                   .string("skip"), .integer(1), .integer(2)])),
                                  ("rows", .array([.integer(3), .array([.string("9"), .string("9")])])), ("grid", .integer(4)), ("animated", .string("started")),
                                  ("menu", .string("SCREEN_UNAVAILABLE")), ("fave", .string("sent")), ("save", .string("loading")), ("jump", .string("opened"))] {
            XCTAssertEqual(stack.stored(id, stage), expected, "\(stage): \(stack.stored(id, stage))")
        }
        XCTAssertEqual(backend.state.value.requests.count, 1)
        XCTAssertEqual(backend.state.value.faved, [false])
        XCTAssertEqual(backend.state.value.dialogsOpened, ["77 chat 40"])
        // The animated sticker's thumbnail is read by the host (row, its ghost and the grid cell wait for one read each).
        XCTAssertEqual(Set(backend.state.value.thumbReads.map(\.type)), ["m"])
        let faded = await stack.waitForStored(id, "faded")
        XCTAssertEqual(faded, .bool(true))
        await stack.remove(id)
    }

    /// The calls of a pack copier (choice, new-pack and progress dialogs, the short-name suggestion, the six requests) in its order.
    func testAPackCopiersDialogsInputsAndRequestsRun() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let colors = Dictionary(uniqueKeysWithValues: AyuPluginThemePalette.Slot.allCases.map { ($0, UInt32(0xFF80_8080)) })
        stack.application.presentation.bind(palette: { AyuPluginThemePalette(isDark: false, isNight: false, colors: colors) }, language: nil)
        defer { stack.application.presentation.bind(palette: nil, language: nil) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_pack_copier", """
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment, send_request
        from android_utils import run_on_ui_thread
        from java import dynamic_proxy
        from java.lang import Long
        from java.util import ArrayList
        from android.view import View
        from android.widget import LinearLayout, TextView, ScrollView, EditText
        from android.graphics import Typeface
        from org.telegram.tgnet import TLRPC
        from org.telegram.ui.ActionBar import Theme, AlertDialog
        \(AyuEndToEnd.recorder)


        def dp(v):
            from org.telegram.messenger import AndroidUtilities
            return AndroidUtilities.dp(v)


        def click_listener(fn):
            class _C(dynamic_proxy(View.OnClickListener)):
                def onClick(self, v):
                    fn()
            return _C()


        def shown(builder):
            try:
                return builder.show()
            except Exception as error:
                return str(error)[:18]


        class CopierPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.ui = {"activity": get_last_fragment().getParentActivity()}
                self.record("options", self.options)
                self.record("create", self.create)
                self.record("status", self.status)
                self.record("progress", self.progress)
                self.record("targets", self.targets)
                self.record("requests", self.requests)

            def options(self):
                activity = self.ui["activity"]
                builder = AlertDialog.Builder(activity)
                builder.setTitle("Copy pack")
                container = LinearLayout(activity)
                container.setOrientation(LinearLayout.VERTICAL)
                container.setPadding(0, dp(6), 0, dp(6))
                for title_text, subtext in (("New", "t.me/addemoji/..."), ("Existing", "@stickers")):
                    row = LinearLayout(activity)
                    row.setOrientation(LinearLayout.VERTICAL)
                    row.setPadding(dp(22), dp(11), dp(22), dp(11))
                    title = TextView(activity)
                    title.setText(title_text)
                    title.setTextSize(1, 16.0)
                    title.setTypeface(Typeface.DEFAULT_BOLD)
                    title.setTextColor(Theme.getColor(Theme.key_dialogTextBlack))
                    row.addView(title, LinearLayout.LayoutParams(-1, -2))
                    sub = TextView(activity)
                    sub.setText(subtext)
                    sub.setTextSize(1, 13.0)
                    sub.setTextColor(Theme.getColor(Theme.key_windowBackgroundWhiteGrayText))
                    row.addView(sub, LinearLayout.LayoutParams(-1, -2))
                    row.setOnClickListener(click_listener(lambda: None))
                    container.addView(row, LinearLayout.LayoutParams(-1, -2))
                builder.setView(container)
                builder.setNegativeButton("Cancel", None)
                return [container.getChildCount(), shown(builder)]

            def style(self, edit_text):
                text_color = Theme.getColor(Theme.key_dialogTextBlack)
                skipped = []
                for name, call in (("text", lambda: edit_text.setTextColor(text_color)),
                                   ("hint", lambda: edit_text.setHintTextColor(Theme.getColor(Theme.key_windowBackgroundWhiteGrayText))),
                                   ("highlight", lambda: edit_text.setHighlightColor(Theme.getColor(Theme.key_windowBackgroundWhiteBlueText)))):
                    try:
                        call()
                    except Exception:
                        skipped.append(name)
                try:
                    cursor = edit_text.getTextCursorDrawable()
                    if cursor is not None:
                        try:
                            cursor = cursor.mutate()
                        except Exception:
                            pass
                        try:
                            cursor.setTint(text_color)
                        except Exception:
                            try:
                                Theme.setDrawableColor(cursor, text_color)
                            except Exception:
                                pass
                        edit_text.setTextCursorDrawable(cursor)
                except Exception:
                    skipped.append("cursor")
                return skipped

            def create(self):
                activity = self.ui["activity"]
                builder = AlertDialog.Builder(activity)
                builder.setTitle("New pack")
                container = LinearLayout(activity)
                container.setOrientation(LinearLayout.VERTICAL)
                container.setPadding(dp(22), dp(10), dp(22), dp(10))
                title_label = TextView(activity)
                title_label.setText("Title")
                title_label.setTextColor(Theme.getColor(Theme.key_windowBackgroundWhiteBlueText))
                container.addView(title_label, LinearLayout.LayoutParams(-1, -2))
                title_input = EditText(activity)
                title_input.setSingleLine(True)
                skipped = self.style(title_input)
                title_input.setText("Pack copy"[:64])
                container.addView(title_input, LinearLayout.LayoutParams(-1, -2))
                short_label = TextView(activity)
                short_label.setText("Link")
                short_label.setPadding(0, dp(10), 0, 0)
                container.addView(short_label, LinearLayout.LayoutParams(-1, -2))
                short_input = EditText(activity)
                short_input.setSingleLine(True)
                self.style(short_input)
                short_input.setText("pack_copy_123456")
                container.addView(short_input, LinearLayout.LayoutParams(-1, -2))
                create_button = TextView(activity)
                create_button.setText("Create")
                create_button.setTypeface(Typeface.DEFAULT_BOLD)
                create_button.setTextColor(Theme.getColor(Theme.key_featuredStickers_addButton))
                create_button.setPadding(0, dp(18), 0, dp(8))
                container.addView(create_button, LinearLayout.LayoutParams(-1, -2))
                builder.setView(container)
                builder.setNegativeButton("Cancel", None)
                result = shown(builder)
                self.ui["short_input"] = short_input
                create_button.setOnClickListener(click_listener(lambda: None))
                suggest = TLRPC.TL_stickers_suggestShortName()
                suggest.title = str(title_input.getText() or "Pack copy")

                def on_response(response, error):
                    def apply_suggestion():
                        suggestion = str(getattr(response, "short_name", "") or "").strip()
                        if error is None and suggestion and str(short_input.getText() or "").strip() == "pack_copy_123456":
                            short_input.setText(suggestion[:64])
                        self.set_setting("suggested", str(short_input.getText()))
                    run_on_ui_thread(apply_suggestion)
                send_request(suggest, on_response)
                return [str(title_input.getText()), str(short_input.getText()), skipped, result]

            def status(self):
                builder = AlertDialog.Builder(self.ui["activity"])
                builder.setTitle("Creating")
                builder.setMessage("Sending")
                try:
                    builder.setCancelable(False)
                    outcome = "set"
                except AttributeError:
                    outcome = "AttributeError"
                return [outcome, shown(builder)]

            def progress(self):
                activity = self.ui["activity"]
                builder = AlertDialog.Builder(activity)
                builder.setTitle("Copying")
                progress_text = TextView(activity)
                progress_text.setTextSize(1, 15.0)
                progress_text.setTextColor(Theme.getColor(Theme.key_dialogTextBlack))
                progress_text.setPadding(dp(22), dp(16), dp(22), dp(16))
                builder.setView(progress_text)
                result = shown(builder)
                progress_text.setText("Copying: 1 of 3\\nAdded: 1   Skipped: 0")
                return [str(progress_text.getText()).split("\\n")[0], result]

            def targets(self):
                activity = self.ui["activity"]
                builder = AlertDialog.Builder(activity)
                builder.setTitle("Copy to")
                scroll = ScrollView(activity)
                container = LinearLayout(activity)
                container.setOrientation(LinearLayout.VERTICAL)
                container.setPadding(0, dp(6), 0, dp(6))
                for name in ("Mine", "Other"):
                    row = LinearLayout(activity)
                    row.setOrientation(LinearLayout.VERTICAL)
                    row.setPadding(dp(22), dp(10), dp(22), dp(10))
                    title = TextView(activity)
                    title.setText(name)
                    row.addView(title, LinearLayout.LayoutParams(-1, -2))
                    row.setOnClickListener(click_listener(lambda: None))
                    container.addView(row, LinearLayout.LayoutParams(-1, -2))
                scroll.addView(container)
                builder.setView(scroll)
                builder.setNegativeButton("Cancel", None)
                return [container.getChildCount(), shown(builder)]

            def requests(self):
                documents = TLRPC.TL_messages_getCustomEmojiDocuments()
                documents.document_id.add(Long.valueOf(5001))
                source = TLRPC.TL_messages_getStickerSet()
                source.stickerset = TLRPC.TL_inputStickerSetID()
                source.stickerset.id, source.stickerset.access_hash, source.hash = 900, 901, 0
                document = TLRPC.TL_inputDocument()
                document.id, document.access_hash, document.file_reference = 5001, 6, bytes([1])
                item = TLRPC.TL_inputStickerSetItem()
                item.document, item.emoji = document, "s"
                try:
                    item.keywords = "smile"
                    keywords = "set"
                except Exception as error:
                    keywords = type(error).__name__
                create = TLRPC.TL_stickers_createStickerSet()
                create.user_id, create.title, create.short_name, create.emojis = TLRPC.TL_inputUserSelf(), "Pack copy", "pack_copy_123456", True
                try:
                    create.text_color = False
                except AttributeError:
                    pass
                create.flags = 32
                create.stickers = ArrayList()
                create.stickers.add(item)
                add = TLRPC.TL_stickers_addStickerToSet()
                add.stickerset, add.sticker = source.stickerset, item
                mine = TLRPC.TL_messages_getMyStickers()
                mine.offset_id, mine.limit = 0, 100
                for request in (documents, source, create, add, mine):
                    send_request(request, lambda response, error: None)
                return keywords
        """))
        // No window in the test runner: every dialog is built and its presentation refused (on screen: the alert the dialog tests cover).
        let refused = AyuBridgeValue.string("SCREEN_UNAVAILABLE")
        XCTAssertEqual(stack.stored(id, "options"), .array([.integer(2), refused]))
        // The selection highlight and the cursor drawable are not served: the plugin skips them (Android below API 29 does the same for the cursor).
        XCTAssertEqual(stack.stored(id, "create"), .array([.string("Pack copy"), .string("pack_copy_123456"), .array([.string("highlight"), .string("cursor")]), refused]))
        XCTAssertEqual(stack.stored(id, "status"), .array([.string("AttributeError"), refused]))
        XCTAssertEqual(stack.stored(id, "progress"), .array([.string("Copying: 1 of 3"), refused]))
        XCTAssertEqual(stack.stored(id, "targets"), .array([.integer(2), refused]))
        XCTAssertEqual(stack.stored(id, "requests"), .string("AttributeError"))
        let requests = backend.state.value.requests
        let constructors: [UInt32] = requests.map { request in var reader = TLReader(request.function); return reader.uint32() }
        XCTAssertEqual(constructors, [0x4daf_c503, 0xd9ab_0f54, 0xc8a0_ec74, 0x9021_ab67, 0x8653_febe, 0xd0b5_e1fc])
        // stickers.suggestedShortName: the suggestion replaces the local short name the field still shows.
        requests[0].completion(.response(tlBytes([0x85fe_a03f]) + Data([9]) + Data("pack_free".utf8) + Data([0, 0])))
        let suggested = await stack.waitForStored(id, "suggested")
        XCTAssertEqual(suggested, .string("pack_free"))
        await stack.remove(id)
    }

    func testAPeerPhotoReplacesThePlaceholderAndUnloadCancelsTheReadInFlight() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 32), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 48, height: 32))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-avatar-" + UUID().uuidString + ".png")
        try picture.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_peer_photo", """
        from android_utils import run_on_ui_thread
        from base_plugin import BasePlugin
        from org.telegram.messenger import ApplicationLoader
        from org.telegram.tgnet import TLRPC
        from org.telegram.ui.Components import AvatarDrawable, BackupImageView
        \(AyuEndToEnd.recorder)


        def person(identifier, photo):
            user = TLRPC.TL_user()
            user.id, user.first_name = identifier, "John"
            if photo:
                user.photo = TLRPC.TL_userProfilePhoto()
                user.photo.photo_id = photo
            return user


        class PhotoPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                self.views = [BackupImageView(context) for _ in range(3)]
                for view, user in zip(self.views, (person(9, 77), person(10, 78), person(11, 0))):
                    avatar = AvatarDrawable()
                    avatar.setInfo(user)
                    view.setForUserOrChat(user, avatar)
                self.record("before", lambda: [view.getImageReceiver().getBitmap() is None for view in self.views])
                self.polls = 0
                run_on_ui_thread(self.poll, 50)

            def poll(self):
                bitmap = self.views[0].getImageReceiver().getBitmap()
                if bitmap is not None:
                    self.record("photo", lambda: [bitmap.getWidth(), bitmap.getHeight(), bitmap.getPixel(5, 5) & 0xFFFFFF,
                                                  self.views[1].getImageReceiver().getBitmap() is None])
                    return
                self.polls += 1
                if self.polls < 150:
                    run_on_ui_thread(self.poll, 50)
        """))
        XCTAssertEqual(stack.stored(id, "before"), .array([.bool(true), .bool(true), .bool(true)]), "\(stack.stored(id, "before"))")
        // The peer without a photo is not asked for.
        let asked = await self.wait { backend.state.value.photoReads.count == 2 }
        XCTAssertTrue(asked)
        XCTAssertEqual(backend.state.value.photoReads.map(\.peer), [.init(kind: .user, id: 9), .init(kind: .user, id: 10)])
        backend.state.value.photoReads[0].completion(.success(file.path))
        let photo = await stack.waitForStored(id, "photo")
        XCTAssertEqual(photo, .array([.integer(48), .integer(32), .integer(0xFF0000), .bool(true)]), "\(photo)")
        XCTAssertEqual(backend.state.value.photoCancelled, [])
        await stack.remove(id)
        let cancelled = await self.wait { backend.state.value.photoCancelled == [1] }
        XCTAssertTrue(cancelled, "\(backend.state.value.photoCancelled)")
        // An answer after the unload goes nowhere.
        backend.state.value.photoReads[1].completion(.success(file.path))
    }

    func testRequestsReachTheBackendAsTLAndAnswersAreDecodedByTheSDK() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_requests", """
        from base_plugin import BasePlugin
        from client_utils import RequestCallback, get_connections_manager, send_request
        from org.telegram.tgnet import TLRPC, Vector
        \(AyuEndToEnd.recorder)


        class RequestPlugin(Recorder, BasePlugin):
            def answer(self, name):
                def callback(response, error):
                    fields = []
                    if isinstance(response, TLRPC.TL_messages_affectedMessages):
                        fields = [response.pts, response.pts_count]
                    elif isinstance(response, TLRPC.TL_nearestDc):
                        fields = [response.country, response.this_dc, response.nearest_dc]
                    elif isinstance(response, Vector):
                        fields = [type(item).__name__ + ":" + str(item.id) for item in response.objects]
                    self.set_setting("answer_" + name, [None if response is None else type(response).__name__, fields,
                                                        None if error is None else [type(error).__name__, error.code, error.text]])
                return callback

            def on_plugin_load(self):
                read = TLRPC.TL_messages_readHistory()
                read.peer = TLRPC.TL_inputPeerSelf()
                read.max_id = 77
                self.record("read", lambda: send_request(read, self.answer("read")))
                resolve = TLRPC.TL_contacts_resolveUsername()
                resolve.username = "durov"
                self.record("resolve", lambda: send_request(resolve, self.answer("resolve")))
                self.record("nearest", lambda: get_connections_manager().sendRequest(TLRPC.TL_help_getNearestDc(), RequestCallback(self.answer("nearest"))))
                users = TLRPC.TL_users_getUsers()
                users.id.add(TLRPC.TL_inputUserSelf())
                self.record("users", lambda: send_request(users, self.answer("users")))
                self.record("transport", lambda: send_request(TLRPC.TL_help_getConfig(), self.answer("transport")))
                self.record("hooked", lambda: send_request(TLRPC.TL_help_getConfig(), self.answer("hooked")))
                self.record("held", lambda: send_request(TLRPC.TL_help_getConfig(), self.answer("held")))
                self.record("cancel", lambda: get_connections_manager().cancelRequest(self.get_setting("held"), True))
                self.record("refused", lambda: send_request(TLRPC.TL_auth_logOut(), self.answer("refused")))
                self.record("not_a_function", lambda: send_request(TLRPC.TL_inputPeerSelf(), self.answer("not_a_function")))
                self.record("time", lambda: [get_connections_manager().getCurrentTime(), get_connections_manager().getConnectionState()])
        """))
        let stored = { (key: String) in stack.stored(id, key) }
        let ids = ["read", "resolve", "nearest", "users", "transport", "hooked", "held"].map { stored($0).integer }
        XCTAssertEqual(ids.compactMap { $0 }.count, 7, "Every request returns its id: \(ids)")
        XCTAssertEqual(Set(ids.compactMap { $0 }).count, 7, "Request ids are unique")
        XCTAssertEqual(stored("cancel"), .null)
        XCTAssertEqual(stored("refused"), .string("!BridgeError: UNSUPPORTED_API: Unsupported API: telegram.request does not send auth.logOut"))
        XCTAssertTrue(stored("not_a_function").string?.hasPrefix("!TypeError") == true, "\(stored("not_a_function"))")
        XCTAssertEqual(stored("time"), .array([.integer(1_700_000_123), .integer(3)]))

        let requests = backend.state.value.requests
        XCTAssertEqual(requests.count, 7, "The refused function and the non-function never reach the backend")
        XCTAssertEqual(requests.map(\.account.index), Array(repeating: 0, count: 7))
        XCTAssertEqual(requests.map(\.flags), Array(repeating: 0, count: 7))
        // messages.readHistory#0e306d3a peer:InputPeer max_id:int, with inputPeerSelf#7da07ec9.
        var read = TLReader(requests[0].function)
        XCTAssertEqual([read.uint32(), read.uint32()], [0x0e30_6d3a, 0x7da0_7ec9])
        XCTAssertEqual(read.int32(), 77)
        XCTAssertTrue(read.isAtEnd)
        // contacts.resolveUsername#725afbbc flags:# username:string referer:flags.0?string.
        var resolve = TLReader(requests[1].function)
        XCTAssertEqual([resolve.uint32(), resolve.uint32()], [0x725a_fbbc, 0])
        XCTAssertEqual(resolve.string(), "durov")
        XCTAssertTrue(resolve.isAtEnd)
        XCTAssertEqual(requests[2].function, tlBytes([0x1fb3_3026]), "help.getNearestDc")
        // users.getUsers#0d91a548 id:Vector<InputUser>, with inputUserSelf#f7c1b13f.
        XCTAssertEqual(requests[3].function, tlBytes([0x0d91_a548, 0x1cb5_c415, 1, 0xf7c1_b13f]))
        XCTAssertEqual(requests[4].function, tlBytes([0xc4f9_186b]), "help.getConfig")
        XCTAssertEqual(backend.state.value.cancelled, [6], "cancelRequest reaches the backend's cancellation")

        // messages.affectedMessages#84d19185 pts:int pts_count:int.
        requests[0].completion(.response(tlBytes([0x84d1_9185, 5, 2])))
        requests[1].completion(.rpcError(AyuPluginTelegramRPCError(code: 400, text: "USERNAME_INVALID")))
        // nearestDc#8e1a1775 country:string this_dc:int nearest_dc:int.
        requests[2].completion(.response(Data([0x75, 0x17, 0x1a, 0x8e, 2, 0x55, 0x53, 0]) + tlBytes([2, 4])))
        // Vector<User> with userEmpty#d3bc4b7a id:long.
        requests[3].completion(.response(tlBytes([0x1cb5_c415, 1, 0xd3bc_4b7a, 77, 0])))
        requests[4].completion(.transportFailure("NETWORK_LOST"))
        requests[5].completion(.cancelledByHook)
        requests[6].completion(.response(tlBytes([0x84d1_9185, 1, 1])))

        let readAnswer = await stack.waitForStored(id, "answer_read")
        XCTAssertEqual(readAnswer, .array([.string("TL_messages_affectedMessages"), .array([.integer(5), .integer(2)]), .null]))
        let resolveAnswer = await stack.waitForStored(id, "answer_resolve")
        XCTAssertEqual(resolveAnswer, .array([.null, .array([]), .array([.string("TL_error"), .integer(400), .string("USERNAME_INVALID")])]))
        let nearestAnswer = await stack.waitForStored(id, "answer_nearest")
        XCTAssertEqual(nearestAnswer, .array([.string("TL_nearestDc"), .array([.string("US"), .integer(2), .integer(4)]), .null]))
        let usersAnswer = await stack.waitForStored(id, "answer_users")
        XCTAssertEqual(usersAnswer, .array([.string("Vector"), .array([.string("TL_userEmpty:77")]), .null]))
        let transportAnswer = await stack.waitForStored(id, "answer_transport")
        XCTAssertEqual(transportAnswer, .array([.null, .array([]), .array([.string("TL_error"), .integer(-1), .string("NETWORK_LOST")])]))
        let hookedAnswer = await stack.waitForStored(id, "answer_hooked")
        XCTAssertEqual(hookedAnswer, .array([.null, .array([]), .null]), "A request cancelled by a hook completes with neither")
        XCTAssertEqual(stack.stored(id, "answer_held"), .null, "A cancelled request's callback never fires")
        XCTAssertEqual(stack.record(id)?.error, nil)
        await stack.remove(id)
    }

    func testPeersMessagesFilesAndThePlayerDecodeWhatTheBackendStores() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let factory = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_factory", """
        from base_plugin import BasePlugin
        \(Self.helpers)
        \(AyuEndToEnd.recorder)


        class FactoryPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                def user():
                    value = TLRPC.TL_user()
                    value.id, value.first_name, value.last_name, value.username = 77, "Ann", "Lee", "annlee"
                    value.access_hash, value.bot = 0x1122334455667788, True
                    value.flags = 1 | 2 | 4 | 8
                    return wire(value)
                def channel():
                    value = TLRPC.TL_channel()
                    value.id, value.title, value.megagroup, value.access_hash, value.date = 5, "News", True, -42, 1700000000
                    value.photo = TLRPC.TL_chatPhotoEmpty()
                    value.flags = 0x2000
                    return wire(value)
                def message():
                    value = TLRPC.TL_message()
                    value.id, value.date, value.message = 12, 1700000000, "hello"
                    value.peer_id = TLRPC.TL_peerUser()
                    value.peer_id.user_id = 77
                    return wire(value)
                self.record("user", user)
                self.record("channel", channel)
                self.record("message", message)
        """))
        func made(_ key: String) throws -> Data {
            let text = try XCTUnwrap(stack.stored(factory, key).string, "\(stack.stored(factory, key))")
            XCTAssertFalse(text.hasPrefix("!"), text)
            return try XCTUnwrap(Data(base64Encoded: text), text)
        }
        let user = try made("user"), channel = try made("channel"), message = try made("message")
        await stack.remove(factory)
        // user#31774388 for layer 233 starts with its constructor and the flags the SDK derived (bot is bit 14).
        var userReader = TLReader(user)
        _ = userReader.uint32()
        XCTAssertEqual(userReader.uint32() & 0x400f, 0x400f)
        backend.state.update {
            $0.peers = ["user:77": user, "chat:5": channel]
            $0.messages = [12: message]
            $0.player = AyuPluginTelegramPlayerState(accountIndex: 0, paused: false, message: message, progress: 0.5, positionMilliseconds: 61_500, durationMilliseconds: 123_000)
        }

        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_state", """
        from base_plugin import BasePlugin
        from client_utils import get_file_loader, get_media_controller, get_messages_controller, get_messages_storage
        from org.telegram.messenger import ChatObject, FileLoader, MediaController, MessageObject, MessagesController, MessagesStorage, UserObject
        from org.telegram.tgnet import TLRPC
        \(AyuEndToEnd.recorder)


        class StatePlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                controller = get_messages_controller()
                def user():
                    value = controller.getUser(77)
                    return [type(value).__name__, value.id, value.first_name, value.last_name, value.username, value.access_hash, value.bot,
                            getattr(value, "self"), UserObject.isUserSelf(value), isinstance(value, TLRPC.User)]
                self.record("user", user)
                def chat():
                    value = MessagesController.getInstance(0).getChat(5)
                    return [type(value).__name__, value.id, value.title, value.megagroup, value.access_hash, ChatObject.isChannel(value),
                            ChatObject.isChannelAndNotMegaGroup(value)]
                self.record("chat", chat)
                self.record("unknown", lambda: [controller.getUser(404), controller.getChat(404)])
                def stored():
                    value = MessagesStorage.getInstance(0).getMessage(77, 12)
                    missing = get_messages_storage().getMessage(77, 13)
                    return [type(value).__name__, value.id, value.message, value.date, type(value.peer_id).__name__, value.peer_id.user_id, missing]
                self.record("message", stored)
                def path():
                    value = MessagesStorage.getInstance(0).getMessage(77, 12)
                    file = FileLoader.getInstance(0).getPathToMessage(value)
                    return [file.getAbsolutePath(), file.exists(), get_file_loader().getPathToMessage(None).getPath()]
                self.record("path", path)
                def player():
                    media = MediaController.getInstance()
                    playing = media.getPlayingMessageObject()
                    return [type(playing).__name__, playing.getId(), playing.getDialogId(), playing.audioProgress, type(playing.audioProgress).__name__,
                            playing.audioProgressSec, media.isMessagePaused(), media.isPlayingMessage(playing), media.getDuration(),
                            media.pauseMessage(playing), media.isMessagePaused(), media.playMessage(playing), get_media_controller().isMessagePaused(),
                            media.seekToProgress(playing, 1), media.getProgressMs(playing)]
                self.record("player", player)
        """))
        let stored = { (key: String) in stack.stored(id, key) }
        XCTAssertEqual(stored("user"), .array([.string("TL_user"), .integer(77), .string("Ann"), .string("Lee"), .string("annlee"),
                                               .integer(0x1122_3344_5566_7788), .bool(true), .bool(false), .bool(false), .bool(true)]))
        XCTAssertEqual(stored("chat"), .array([.string("TL_channel"), .integer(5), .string("News"), .bool(true), .integer(-42), .bool(true), .bool(false)]))
        XCTAssertEqual(stored("unknown"), .array([.null, .null]))
        XCTAssertEqual(stored("message"), .array([.string("TL_message"), .integer(12), .string("hello"), .integer(1_700_000_000), .string("TL_peerUser"), .integer(77), .null]))
        XCTAssertEqual(stored("path"), .array([.string(backend.state.value.path), .bool(false), .string("")]))
        XCTAssertEqual(stored("player"), .array([.string("MessageObject"), .integer(12), .integer(77), .number(0.5), .string("float"), .integer(61),
                                                 .bool(false), .bool(true), .integer(123_000), .bool(true), .bool(true), .bool(true), .bool(false),
                                                 .bool(true), .integer(61_500)]))
        let state = backend.state.value
        XCTAssertEqual(Array(state.peerReads.prefix(4)), [.init(kind: .user, id: 77), .init(kind: .chat, id: 5), .init(kind: .user, id: 404), .init(kind: .chat, id: 404)])
        XCTAssertEqual(Array(state.messageReads.prefix(2)), [[77, 12], [77, 13]])
        XCTAssertEqual(state.fileTargets, [message], "The file target is the message the SDK was given, byte for byte")
        XCTAssertTrue(state.actions.contains(.pause) && state.actions.contains(.resume) && state.actions.contains(.seek(1)), "\(state.actions)")
        await stack.remove(id)
    }

    func testSendMessageParametersArriveAsTheBackendTypes() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let attachment = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-e2e-" + UUID().uuidString + ".txt")
        try Data("attachment".utf8).write(to: attachment)
        defer { try? FileManager.default.removeItem(at: attachment) }
        // message#… as the SDK serializes it, produced by the plugin itself before it replies to it.
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_send", """
        from base_plugin import BasePlugin
        from client_utils import send_document, send_message, send_photo, send_text
        from org.telegram.messenger import MessageObject
        \(Self.helpers)
        \(AyuEndToEnd.recorder)

        PATH = "\(attachment.path)"


        class SendPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("plain", lambda: send_text(77, "plain"))
                def rich():
                    bold = TLRPC.TL_messageEntityBold()
                    bold.offset, bold.length = 0, 4
                    replied = TLRPC.TL_message()
                    replied.id, replied.date, replied.message = 12, 1700000000, "hello"
                    replied.peer_id = TLRPC.TL_peerUser()
                    replied.peer_id.user_id = 77
                    self.set_setting("replied", wire(replied))
                    return send_message({"peer": -1001234567890, "message": "rich text", "entities": [bold], "replyToMsg": MessageObject(0, replied),
                                         "notify": False, "scheduleDate": 1700000100, "searchLinks": False, "params": {"k": 1}})
                self.record("rich", rich)
                self.record("markdown", lambda: send_text(77, "*bold* tail", parse_mode="markdown"))
                self.record("html", lambda: send_text(77, "<i>it</i> tail", parse_mode="HTML"))
                self.record("document", lambda: send_document(77, PATH, "caption"))
                self.record("photo", lambda: send_photo(77, PATH, "", True))
                self.record("unknown_key", lambda: send_message({"peer": 77, "message": "x", "no_such_field": 1}))
                self.record("no_peer", lambda: send_message({"message": "x"}))
                self.record("outside", lambda: send_document(77, "/etc/hosts", "caption"))
        """))
        let stored = { (key: String) in stack.stored(id, key) }
        for key in ["plain", "rich", "markdown", "html", "document", "photo", "unknown_key"] { XCTAssertEqual(stored(key), .null, key) }
        XCTAssertTrue(stored("no_peer").string?.hasPrefix("!") == true, "\(stored("no_peer"))")
        XCTAssertTrue(stored("outside").string?.hasPrefix("!BridgeError: INVALID_ARGUMENTS") == true, "A file outside the app container is refused: \(stored("outside"))")
        let outgoing = backend.state.value.outgoing
        XCTAssertEqual(outgoing.count, 7, "\(outgoing.map(\.keys))")
        guard outgoing.count == 7 else { await stack.remove(id); return }

        XCTAssertEqual(outgoing[0].keys, ["message", "peer"])
        XCTAssertEqual(outgoing[0].peer, 77)
        XCTAssertEqual(outgoing[0].message, "plain")
        XCTAssertNil(outgoing[0].entities)

        let rich = outgoing[1]
        XCTAssertEqual(rich.keys, ["entities", "message", "notify", "params", "peer", "replyToMsg", "scheduleDate", "searchLinks"])
        XCTAssertEqual(rich.peer, -1_001_234_567_890)
        XCTAssertEqual(rich.message, "rich text")
        // messageEntityBold#bd610bc9 offset:int length:int.
        XCTAssertEqual(rich.entities, [tlBytes([0xbd61_0bc9, 0, 4])])
        XCTAssertEqual(rich.replyTo?.dialogID, 77)
        XCTAssertEqual(rich.replyTo?.messageID, 12)
        XCTAssertEqual(rich.replyTo?.message, Data(base64Encoded: stored("replied").string ?? ""))
        XCTAssertEqual(rich.booleans, ["notify": false, "searchLinks": false])
        XCTAssertEqual(rich.integers, ["scheduleDate": 1_700_000_100])
        XCTAssertEqual(rich.parameters, ["k": "1"])

        XCTAssertEqual(outgoing[2].message, "bold tail", "parse_mode strips the markup")
        XCTAssertEqual(outgoing[2].entities, [tlBytes([0xbd61_0bc9, 0, 4])])

        XCTAssertEqual(outgoing[3].message, "it tail")
        // messageEntityItalic#826f8b60 offset:int length:int.
        XCTAssertEqual(outgoing[3].entities, [tlBytes([0x826f_8b60, 0, 2])])

        XCTAssertEqual(outgoing[4].path, attachment.path)
        XCTAssertEqual(outgoing[4].attachment, .document)
        XCTAssertEqual(outgoing[4].caption, "caption")
        XCTAssertNil(outgoing[4].message)
        XCTAssertEqual(outgoing[5].attachment, .photo)
        XCTAssertEqual(outgoing[5].booleans, ["sendingHighQuality": true])
        XCTAssertEqual(outgoing[5].caption, "", "Android's send_photo sets the empty caption it was given; the backend sees it")
        XCTAssertEqual(outgoing[6].keys, ["message", "peer"], "A field SendMessageParams does not have is logged and left out")
        await stack.remove(id)
    }

    func testTheTypedSendMessageHookSeesAndRewritesTheOutgoingMessage() async throws {
        let stack = try AyuEndToEnd.shared()
        let (_, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_send_hook", """
        from base_plugin import BasePlugin, HookResult, HookStrategy
        from org.telegram.tgnet import TLRPC
        \(AyuEndToEnd.recorder)


        class SendHookPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("hook", lambda: type(self.add_on_send_message_hook(7)).__name__)

            def on_send_message_hook(self, account, params):
                reply = params.replyToMsg
                self.set_setting("seen", _plain([account, type(params).__name__, params.peer, params.message, params.caption, params.notify,
                                                 params.scheduleDate, None if params.entities is None else [type(entity).__name__ + ":" + str(entity.offset) + "+" + str(entity.length) for entity in params.entities],
                                                 None if reply is None else [type(reply).__name__, reply.getId(), reply.messageOwner.message], params.path]))
                if params.message == "drop":
                    return HookResult(strategy=HookStrategy.CANCEL)
                if params.message == "keep":
                    return HookResult()
                if params.message == "move":
                    params.peer = 99
                    return HookResult(strategy=HookStrategy.MODIFY, params=params)
                italic = TLRPC.TL_messageEntityItalic()
                italic.offset, italic.length = 0, 2
                params.message = params.message.upper()
                params.entities = [italic]
                params.notify = False
                return HookResult(strategy=HookStrategy.MODIFY_FINAL, params=params)
        """))
        XCTAssertEqual(stack.stored(id, "hook"), .string("Registration"))
        let bridge = AyuPluginTelegramBridge.shared
        XCTAssertTrue(bridge.hasSendMessageHooks)
        func send(_ message: AyuPluginTelegramHookedMessage) async -> AyuPluginTelegramSendDecision {
            await withCheckedContinuation { continuation in bridge.interceptSendMessage(account: 0, message: message) { continuation.resume(returning: $0) } }
        }
        // message#… with id 12 and text "hello" is rebuilt here by hand: messageEmpty#90a6ca84 has no text, so the reply is a service-free minimum.
        var original = AyuPluginTelegramHookedMessage(peer: -1_001_234_567_890)
        original.message = "edit me"
        original.entities = [tlBytes([0xbd61_0bc9, 0, 4])]
        original.scheduleDate = 1_700_000_100
        let edited = await send(original)
        XCTAssertEqual(stack.stored(id, "seen"), .array([.integer(0), .string("SendMessageParams"), .integer(-1_001_234_567_890), .string("edit me"), .null,
                                                         .bool(true), .integer(1_700_000_100), .array([.string("TL_messageEntityBold:0+4")]), .null, .null]))
        guard case let .send(message, remapEntities) = edited else { return XCTFail("\(edited)") }
        XCTAssertEqual(message.message, "EDIT ME")
        // messageEntityItalic#826f8b60 offset:int length:int.
        XCTAssertEqual(message.entities, [tlBytes([0x826f_8b60, 0, 2])])
        XCTAssertFalse(message.notify)
        XCTAssertFalse(remapEntities, "Entities the plugin supplied are applied as given")
        XCTAssertEqual(message.peer, -1_001_234_567_890)
        XCTAssertEqual(message.scheduleDate, 1_700_000_100)

        var kept = AyuPluginTelegramHookedMessage(peer: 77)
        kept.message = "keep"
        let unchanged = await send(kept)
        guard case let .send(same, _) = unchanged else { return XCTFail("\(unchanged)") }
        XCTAssertEqual(same.message, "keep")
        XCTAssertTrue(same.notify)

        var moved = AyuPluginTelegramHookedMessage(peer: 77)
        moved.message = "move"
        let refused = await send(moved)
        guard case let .send(stays, _) = refused else { return XCTFail("\(refused)") }
        XCTAssertEqual(stays.peer, 77, "A changed peer discards the modification")

        var dropped = AyuPluginTelegramHookedMessage(peer: 77)
        dropped.message = "drop"
        let cancelled = await send(dropped)
        XCTAssertEqual(cancelled, .cancel)

        await stack.remove(id)
        XCTAssertFalse(bridge.hasSendMessageHooks)
    }

    func testRequestAndUpdateHooksRunByPriorityWithTheirStrategies() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        func plugin(_ id: String, priority: Int, body: String) -> String {
            AyuEndToEnd.source(id: id, """
            from base_plugin import BasePlugin, HookResult, HookStrategy
            from org.telegram.tgnet import TLRPC
            \(AyuEndToEnd.recorder)


            class HookPlugin(Recorder, BasePlugin):
                def on_plugin_load(self):
                    self.log_lines = []
                    for name in ("TL_messages_readHistory", "TL_updateDeleteMessages", "TL_updateShort", "TL_help_getConfig"):
                        self.record("add_" + name, lambda: type(self.add_hook(name, priority=\(priority))).__name__)
                    self.record("unknown", lambda: self.add_hook("TL_noSuchConstructor"))

                def note(self, *values):
                    self.log_lines.append(list(values))
                    self.set_setting("log", self.log_lines)

            \(body.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasPrefix("    ") ? String($0.dropFirst(4)) : String($0) }.joined(separator: "\n"))
            """)
        }
        let first = try await stack.start(plugin("e2e_tg_hooks_a", priority: 10, body: """
                def pre_request_hook(self, request_name, account, request):
                    self.note("pre", request_name, account, type(request).__name__, getattr(request, "max_id", None))
                    if request_name == "TL_help_getConfig":
                        return HookResult(strategy=HookStrategy.CANCEL)
                    request.max_id += 1
                    return HookResult(strategy=HookStrategy.MODIFY, request=request)

                def post_request_hook(self, request_name, account, response, error):
                    self.note("post", request_name, account, None if response is None else [type(response).__name__, response.pts], None if error is None else [error.code, error.text])
                    if response is not None:
                        response.pts += 100
                        return HookResult(strategy=HookStrategy.MODIFY, response=response)
                    replaced = TLRPC.TL_error()
                    replaced.code, replaced.text = 420, "FLOOD_WAIT_3"
                    return HookResult(strategy=HookStrategy.MODIFY, error=replaced)

                def on_update_hook(self, update_name, account, update):
                    self.note("update", update_name, account, list(update.messages), update.pts)
                    if update.pts == 1:
                        return HookResult(strategy=HookStrategy.CANCEL)
                    update.pts += 10
                    return HookResult(strategy=HookStrategy.MODIFY_FINAL, update=update)

                def on_updates_hook(self, container_name, account, updates):
                    self.note("updates", container_name, account, type(updates.update).__name__, updates.date)
                    updates.date += 1
                    return HookResult(strategy=HookStrategy.MODIFY, updates=updates)
        """))
        let second = try await stack.start(plugin("e2e_tg_hooks_b", priority: 1, body: """
                def pre_request_hook(self, request_name, account, request):
                    self.note("pre", request_name, account, type(request).__name__, getattr(request, "max_id", None))
                    return HookResult()

                def post_request_hook(self, request_name, account, response, error):
                    self.note("post", request_name, account, None if response is None else [type(response).__name__, response.pts], None if error is None else [error.code, error.text])
                    return HookResult()

                def on_update_hook(self, update_name, account, update):
                    self.note("update", update_name, account, list(update.messages), update.pts)
                    return HookResult()

                def on_updates_hook(self, container_name, account, updates):
                    self.note("updates", container_name, account, type(updates.update).__name__, updates.date)
                    return HookResult(strategy=HookStrategy.CANCEL)
        """))
        for id in [first, second] {
            XCTAssertEqual(stack.stored(id, "add_TL_messages_readHistory"), .string("EventHook"), "\(stack.stored(id, "add_TL_messages_readHistory"))")
            XCTAssertEqual(stack.stored(id, "unknown"), .string("<EventHook>"), "A name no constructor has is a filter that never matches, as on Android")
        }
        // messages.readHistory, help.getConfig; updateDeleteMessages#a20db0e5; updateShort#78d4dec1.
        let filter = try XCTUnwrap(backend.state.value.filters.last)
        XCTAssertEqual(filter.requests, [0x0e30_6d3a, 0xc4f9_186b])
        XCTAssertEqual(filter.updates, [0xa20d_b0e5])
        XCTAssertEqual(filter.containers, [0x78d4_dec1])
        let bridge = AyuPluginTelegramBridge.shared
        XCTAssertEqual(bridge.hookFilter, filter)

        let readHistory = tlBytes([0x0e30_6d3a, 0x7da0_7ec9, 77])
        let request = await withCheckedContinuation { continuation in bridge.interceptRequest(account: 0, function: readHistory) { continuation.resume(returning: $0) } }
        XCTAssertEqual(request, .proceed(tlBytes([0x0e30_6d3a, 0x7da0_7ec9, 78])), "The higher priority's change reaches the backend")
        let config = await withCheckedContinuation { continuation in bridge.interceptRequest(account: 0, function: tlBytes([0xc4f9_186b])) { continuation.resume(returning: $0) } }
        XCTAssertEqual(config, .cancel)
        let unlisted = await withCheckedContinuation { continuation in bridge.interceptRequest(account: 0, function: tlBytes([0x1fb3_3026])) { continuation.resume(returning: $0) } }
        XCTAssertEqual(unlisted, .proceed(tlBytes([0x1fb3_3026])), "A constructor nobody listed is not shown to plugins")

        let answered = await withCheckedContinuation { continuation in
            bridge.interceptResponse(account: 0, constructor: 0x0e30_6d3a, result: AyuPluginTelegramResponse(response: tlBytes([0x84d1_9185, 5, 2]), error: nil)) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(answered, AyuPluginTelegramResponse(response: tlBytes([0x84d1_9185, 105, 2]), error: nil))
        let failed = await withCheckedContinuation { continuation in
            bridge.interceptResponse(account: 0, constructor: 0x0e30_6d3a, result: AyuPluginTelegramResponse(response: nil, error: AyuPluginTelegramRPCError(code: 400, text: "PEER_ID_INVALID"))) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(failed, AyuPluginTelegramResponse(response: nil, error: AyuPluginTelegramRPCError(code: 420, text: "FLOOD_WAIT_3")))

        // updateDeleteMessages#a20db0e5 messages:Vector<int> pts:int pts_count:int.
        func deletion(pts: UInt32) -> Data { tlBytes([0xa20d_b0e5, 0x1cb5_c415, 1, 7, pts, 1]) }
        let update = await withCheckedContinuation { continuation in bridge.interceptUpdate(account: 0, update: deletion(pts: 3)) { continuation.resume(returning: $0) } }
        XCTAssertEqual(update, .proceed(deletion(pts: 13)), "MODIFY_FINAL ends the chain with the change")
        let droppedUpdate = await withCheckedContinuation { continuation in bridge.interceptUpdate(account: 0, update: deletion(pts: 1)) { continuation.resume(returning: $0) } }
        XCTAssertEqual(droppedUpdate, .cancel)
        // updateShort#78d4dec1 update:Update date:int.
        let container = await withCheckedContinuation { continuation in
            bridge.interceptUpdates(account: 0, container: tlBytes([0x78d4_dec1]) + deletion(pts: 3) + tlBytes([9])) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(container, .cancel, "The lower priority cancels after the higher one modified")

        XCTAssertEqual(stack.stored(first, "log"), .array([
            .array([.string("pre"), .string("TL_messages_readHistory"), .integer(0), .string("TL_messages_readHistory"), .integer(77)]),
            .array([.string("pre"), .string("TL_help_getConfig"), .integer(0), .string("TL_help_getConfig"), .null]),
            .array([.string("post"), .string("TL_messages_readHistory"), .integer(0), .array([.string("TL_messages_affectedMessages"), .integer(5)]), .null]),
            .array([.string("post"), .string("TL_messages_readHistory"), .integer(0), .null, .array([.integer(400), .string("PEER_ID_INVALID")])]),
            .array([.string("update"), .string("TL_updateDeleteMessages"), .integer(0), .array([.integer(7)]), .integer(3)]),
            .array([.string("update"), .string("TL_updateDeleteMessages"), .integer(0), .array([.integer(7)]), .integer(1)]),
            .array([.string("updates"), .string("TL_updateShort"), .integer(0), .string("TL_updateDeleteMessages"), .integer(9)]),
        ]))
        XCTAssertEqual(stack.stored(second, "log"), .array([
            .array([.string("pre"), .string("TL_messages_readHistory"), .integer(0), .string("TL_messages_readHistory"), .integer(78)]),
            .array([.string("post"), .string("TL_messages_readHistory"), .integer(0), .array([.string("TL_messages_affectedMessages"), .integer(105)]), .null]),
            .array([.string("post"), .string("TL_messages_readHistory"), .integer(0), .null, .array([.integer(420), .string("FLOOD_WAIT_3")])]),
            .array([.string("updates"), .string("TL_updateShort"), .integer(0), .string("TL_updateDeleteMessages"), .integer(10)]),
        ]), "The lower priority sees what the higher one made, and nothing after CANCEL or MODIFY_FINAL")

        await stack.remove(first)
        XCTAssertEqual(backend.state.value.filters.last, filter, "The remaining plugin keeps the constructors listed")
        await stack.remove(second)
        XCTAssertEqual(backend.state.value.filters.last?.isEmpty, true)
    }

    func testAChatActionMenuItemReceivesTheBackendsTLContext() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, screen) = self.bind(stack)
        let menus = AyuPluginMenuBridge.shared
        let account = try XCTUnwrap(AyuPluginTelegramBridge.shared.currentEnvironment()?.account(0)).identity
        menus.bindLocations(resolve: { request in
            AyuPluginMenuLocation(kind: request.kind, screen: screen, accountIdentity: account,
                                  dialogID: request.kind.needsDialog ? 77 : nil, messageID: request.messageID)
        }, isCurrent: { location, _ in location.isCurrent(screen: screen, accountIdentity: account) })
        defer {
            menus.unbindLocations()
            self.unbind(stack)
        }
        // userEmpty#d3bc4b7a id:long; messageEmpty#90a6ca84 flags:# id:int.
        backend.state.update {
            $0.peers = ["user:77": tlBytes([0xd3bc_4b7a, 77, 0])]
            $0.messages = [12: tlBytes([0x90a6_ca84, 0, 12])]
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tg_menu", """
        from base_plugin import BasePlugin, MenuItemData, MenuItemType
        \(AyuEndToEnd.recorder)


        class MenuPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("chat", lambda: self.add_menu_item(MenuItemData(menu_type=MenuItemType.CHAT_ACTION_MENU, text="Chat row", item_id="chat",
                                                                            on_click=self.clicked, condition=lambda context: context["user"].id == 77)))
                self.record("message", lambda: self.add_menu_item(MenuItemData(menu_type=MenuItemType.MESSAGE_CONTEXT_MENU, text="Message row", item_id="message",
                                                                               on_click=self.message_clicked)))

            def clicked(self, context):
                self.set_setting("clicked", [context["account"], context["dialog_id"], type(context["user"]).__name__, context["user"].id, sorted(key for key in context if key not in ("fragment", "context"))])

            def message_clicked(self, context):
                self.set_setting("message_clicked", [context["dialog_id"], type(context["message"]).__name__, context["message"].getId(), type(context["user"]).__name__])
        """))
        XCTAssertEqual(stack.stored(id, "chat"), .string("chat"))
        let chat = await menus.open(AyuPluginMenuRequest(kind: .chatActionMenu, accountKey: nil), isPresented: { true })
        XCTAssertEqual(chat.entries.map(\.identifier), ["e2e_tg_menu:chat"])
        if let row = chat.entries.first { chat.activate(row) }
        let clicked = await stack.waitForStored(id, "clicked")
        XCTAssertEqual(Array(clicked.array?.prefix(4) ?? []), [.integer(0), .integer(77), .string("TL_userEmpty"), .integer(77)], "\(clicked)")
        let message = await menus.open(AyuPluginMenuRequest(kind: .messageContextMenu, accountKey: nil, messageID: 12), isPresented: { true })
        XCTAssertEqual(message.entries.map(\.identifier), ["e2e_tg_menu:message"])
        if let row = message.entries.first { message.activate(row) }
        let messageClicked = await stack.waitForStored(id, "message_clicked")
        XCTAssertEqual(messageClicked, .array([.integer(77), .string("MessageObject"), .integer(12), .string("TL_userEmpty")]))
        XCTAssertTrue(backend.state.value.peerReads.contains(.init(kind: .user, id: 77)))
        XCTAssertTrue(backend.state.value.messageReads.contains([77, 12]))
        await stack.remove(id)
    }

    /// The run-time path of an outgoing-text filter of the corpus shape: settings rows, the send
    /// hook that rewrites or holds a message, a confirmation built from HTML, and a chat menu row
    /// that opens the plugin's own settings.
    func testAnOutgoingTextFilterRewritesHoldsAndConfirmsLikeOnAndroid() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, screen) = self.bind(stack)
        let menus = AyuPluginMenuBridge.shared
        let account = try XCTUnwrap(AyuPluginTelegramBridge.shared.currentEnvironment()?.account(0)).identity
        menus.bindLocations(resolve: { request in
            AyuPluginMenuLocation(kind: request.kind, screen: screen, accountIdentity: account,
                                  dialogID: request.kind.needsDialog ? 77 : nil, messageID: request.messageID)
        }, isCurrent: { location, _ in location.isCurrent(screen: screen, accountIdentity: account) })
        defer {
            menus.unbindLocations()
            self.unbind(stack)
        }
        backend.state.update { $0.peers = ["user:77": tlBytes([0xd3bc_4b7a, 77, 0])] }
        let source = AyuEndToEnd.source(id: "e2e_tg_filter", metadata: "__min_version__ = \"11.12.0\"", """
        import re
        import string
        from typing import Any
        from base_plugin import BasePlugin, HookResult, HookStrategy, MenuItemData, MenuItemType
        from ui.settings import Switch, Header, Divider, Input
        from android_utils import run_on_ui_thread
        from client_utils import send_message, get_last_fragment
        from ui.alert import AlertDialogBuilder
        from ui.bulletin import BulletinHelper
        from hook_utils import find_class
        from com.exteragram.messenger.plugins import PluginsController
        from com.exteragram.messenger.plugins.ui import PluginSettingsActivity
        \(AyuEndToEnd.recorder)


        class FilterPlugin(Recorder, BasePlugin):
            def open_settings(self, context: dict):
                @run_on_ui_thread
                def action():
                    def step():
                        plugin = PluginsController.getInstance().plugins.get(self.id)
                        fragment = context.get("fragment")
                        self.set_setting("menu", [plugin is not None, fragment is not None])
                        if plugin and fragment:
                            fragment.presentFragment(PluginSettingsActivity(plugin))
                        return "presented"
                    self.record("menu_result", step)

            def on_plugin_load(self):
                self.add_on_send_message_hook()
                self.record("row", lambda: self.add_menu_item(MenuItemData(menu_type=MenuItemType.CHAT_ACTION_MENU, text="Filter settings",
                                                                           icon="msg_settings_solar", on_click=self.open_settings)))

            def create_settings(self):
                return [
                    Header(text="Filter"),
                    Switch(key="master_enabled", text="Enabled", subtext="Main switch", default=True, icon="msg_power"),
                    Switch(key="show_warning", text="Warn", subtext="Ask before sending", default=False, icon="msg_warning"),
                    Divider(),
                    Input(key="words_to_filter", text="Words", subtext="Comma separated", default="", icon="input_bot1_remix"),
                    Divider(),
                ]

            def confirm(self, params: Any, original: str, final: str):
                @run_on_ui_thread
                def action():
                    def step():
                        fragment = get_last_fragment()
                        self.set_setting("fragment", [fragment is not None, bool(fragment and fragment.getParentActivity())])
                        if not fragment or not fragment.getParentActivity():
                            send_message({"peer": params.peer, "message": final, "replyToMsg": getattr(params, "replyToMsg", None)})
                            return "sent without asking"
                        activity = fragment.getParentActivity()
                        TextUtils = find_class("android.text.TextUtils")
                        Html = find_class("android.text.Html")
                        Build = find_class("android.os.Build")
                        AndroidUtilities = find_class("org.telegram.messenger.AndroidUtilities")
                        html = ("Changed:<br><br><b>Was:</b><br><code>" + TextUtils.htmlEncode(original) + "</code><br><br>"
                                "<b>Now:</b><br><code>" + TextUtils.htmlEncode(final) + "</code><br><br>Send?")
                        if Build.VERSION.SDK_INT >= 24:
                            formatted = Html.fromHtml(html, Html.FROM_HTML_MODE_LEGACY)
                        else:
                            formatted = Html.fromHtml(html)
                        self.set_setting("formatted", [type(formatted).__name__, str(formatted)])
                        builder = AlertDialogBuilder(activity)
                        builder.set_title("Warning")
                        builder.set_message(formatted)

                        def send_action(dialog, which):
                            send_message({"peer": params.peer, "message": final, "replyToMsg": getattr(params, "replyToMsg", None)})
                            dialog.dismiss()

                        def cancel_action(dialog, which):
                            AndroidUtilities.addToClipboard(original)
                            BulletinHelper.show_info("Copied", fragment)
                            dialog.dismiss()

                        builder.set_positive_button("Send", send_action)
                        builder.set_negative_button("Cancel", cancel_action)
                        builder.show()
                        return "asked"
                    self.record("confirm", step)

            def filter_words(self, text: str) -> str:
                words = [word.strip().strip(string.punctuation) for word in self.get_setting("words_to_filter", "").split(",") if word.strip()]
                if not words:
                    return text
                pattern = r"\\b(" + "|".join(re.escape(word) for word in words) + r")\\b"
                return re.sub(r"\\s{2,}", " ", re.sub(pattern, "", text, flags=re.IGNORECASE)).strip()

            def on_send_message_hook(self, account: int, params: Any) -> HookResult:
                if not self.get_setting("master_enabled", True):
                    return HookResult()
                if not hasattr(params, "message") or not isinstance(params.message, str):
                    return HookResult()
                original = params.message
                final = self.filter_words(original)
                if original != final:
                    if self.get_setting("show_warning", False):
                        self.confirm(params, original, final)
                        return HookResult(strategy=HookStrategy.CANCEL)
                    params.message = final
                    return HookResult(strategy=HookStrategy.MODIFY, params=params)
                return HookResult()
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let id = try await stack.start(source)
        XCTAssertNotNil(stack.stored(id, "row").string, "\(stack.stored(id, "row"))")
        let rows = try await stack.service.settings(id)
        XCTAssertEqual(rows.map { ($0.descriptor.object?["type"]?.string ?? "?") + ":" + ($0.descriptor.object?["key"]?.string ?? "") + "=" + "\($0.value)" },
                       ["Header:=null", "Switch:master_enabled=bool(true)", "Switch:show_warning=bool(false)", "Divider:=null", "Input:words_to_filter=string(\"\")", "Divider:=null"])
        let bridge = AyuPluginTelegramBridge.shared
        func send(_ text: String) async -> String {
            var message = AyuPluginTelegramHookedMessage(peer: 77)
            message.message = text
            let decision = await withCheckedContinuation { continuation in bridge.interceptSendMessage(account: 0, message: message) { continuation.resume(returning: $0) } }
            guard case let .send(sent, _) = decision else { return "<held>" }
            return sent.message ?? "<nil>"
        }
        let unfiltered = await send("hello bad world")
        XCTAssertEqual(unfiltered, "hello bad world", "nothing to remove yet")
        try stack.store(id, "words_to_filter", .string("bad, Ugly!"))
        let rewritten = await send("hello BAD  ugly world")
        XCTAssertEqual(rewritten, "hello world")
        try stack.store(id, "master_enabled", .bool(false))
        let off = await send("hello bad world")
        XCTAssertEqual(off, "hello bad world")
        try stack.store(id, "master_enabled", .bool(true))
        try stack.store(id, "show_warning", .bool(true))

        // With a chat screen the message is held and the plugin asks. The question itself needs a
        // window, which this runner does not have: the path is checked up to the presentation.
        let held = await send("a <bad> & 'b'")
        XCTAssertEqual(held, "<held>")
        let asked = await stack.waitForStored(id, "confirm")
        XCTAssertEqual(asked, .string("!BridgeError: SCREEN_UNAVAILABLE: Presentation root is not visible"))
        XCTAssertEqual(stack.stored(id, "fragment"), .array([.bool(true), .bool(true)]))
        // `Html.fromHtml` of the escaped text: line breaks for <br>, the entities read back.
        XCTAssertEqual(stack.stored(id, "formatted"), .array([.string("SpannableStringBuilder"), .string("Changed:\n\nWas:\na <bad> & 'b'\n\nNow:\na <> & 'b'\n\nSend?")]))
        XCTAssertEqual(backend.state.value.outgoing.count, 0, "a held message is not sent")

        let chat = await menus.open(AyuPluginMenuRequest(kind: .chatActionMenu, accountKey: nil), isPresented: { true })
        XCTAssertEqual(chat.entries.map(\.text), ["Filter settings"])
        XCTAssertEqual(chat.entries.map { $0.icon != nil }, [true], "msg_settings_solar has an iOS icon")
        if let row = chat.entries.first { chat.activate(row) }
        let opened = await stack.waitForStored(id, "menu_result")
        XCTAssertEqual(stack.stored(id, "menu"), .array([.bool(true), .bool(true)]), "the plugin finds itself and the chat screen")
        XCTAssertEqual(opened, .string("!BridgeError: SCREEN_UNAVAILABLE: No visible screen can show plugin settings"))

        // Without a screen there is nobody to ask: the plugin sends the filtered text itself.
        try stack.store(id, "confirm", .null)
        stack.application.bindScreen(screen: { nil }, presenter: { nil })
        let direct = await send("x bad y")
        XCTAssertEqual(direct, "<held>")
        let sent = await stack.waitForStored(id, "confirm")
        XCTAssertEqual(sent, .string("sent without asking"))
        XCTAssertEqual(stack.stored(id, "fragment"), .array([.bool(false), .bool(false)]))
        XCTAssertEqual(backend.state.value.outgoing.map { "\($0.peer):\($0.message ?? "<nil>")" }, ["77:x y"])
        await stack.remove(id)
    }

    /// Android's cancel, change, `sendMessage(params)`: the delivered object is sent again as a new
    /// message when the host described all of the original, and refused otherwise.
    func testAHookSendsItsDeliveredParametersAgain() async throws {
        let stack = try AyuEndToEnd.shared()
        let (backend, _) = self.bind(stack)
        defer { self.unbind(stack) }
        let source = AyuEndToEnd.source(id: "e2e_tg_resend", """
        from base_plugin import BasePlugin, HookResult, HookStrategy
        from android_utils import run_on_ui_thread
        from client_utils import get_send_messages_helper, run_on_queue
        from java.util import ArrayList
        from org.telegram.tgnet import TLRPC
        \(AyuEndToEnd.recorder)


        class LookupPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.add_on_send_message_hook()

            def on_send_message_hook(self, account, params):
                if not hasattr(params, "message") or not isinstance(params.message, str):
                    return HookResult()
                if not params.message.startswith(".wiki "):
                    return HookResult()
                query = params.message[6:].strip()
                run_on_queue(lambda: self._answer(params, query))
                return HookResult(strategy=HookStrategy.CANCEL)

            def _answer(self, params, query):
                params.message = "Wikipedia: " + query
                if not hasattr(params, "entities") or params.entities is None:
                    params.entities = ArrayList()
                entity = TLRPC.TL_messageEntityBold()
                entity.offset, entity.length = 0, 9
                params.entities.add(entity)
                run_on_ui_thread(lambda: self.record("sent:" + query, lambda: self._send(params)))

            def _send(self, params):
                get_send_messages_helper().sendMessage(params)
                return "sent"
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let id = try await stack.start(source)
        let bridge = AyuPluginTelegramBridge.shared
        func send(_ text: String, complete: Bool) async -> String {
            var message = AyuPluginTelegramHookedMessage(peer: 77)
            message.message = text
            message.notify = false
            message.isComplete = complete
            let decision = await withCheckedContinuation { continuation in bridge.interceptSendMessage(account: 0, message: message) { continuation.resume(returning: $0) } }
            guard case let .send(sent, _) = decision else { return "<held>" }
            return sent.message ?? "<nil>"
        }
        let untouched = await send("hello", complete: true)
        XCTAssertEqual(untouched, "hello")

        let held = await send(".wiki cats", complete: true)
        XCTAssertEqual(held, "<held>")
        let sent = await stack.waitForStored(id, "sent:cats")
        XCTAssertEqual(sent, .string("sent"))
        let outgoing = backend.state.value.outgoing
        XCTAssertEqual(outgoing.map { "\($0.peer):\($0.message ?? "<nil>")" }, ["77:Wikipedia: cats"])
        XCTAssertEqual(outgoing.first?.entities?.count, 1)
        XCTAssertEqual(outgoing.first?.booleans["notify"], false, "what the original said is kept")

        // An original the host could only describe in part would lose that part: refused, nothing sent.
        let partial = await send(".wiki dogs", complete: false)
        XCTAssertEqual(partial, "<held>")
        let refused = await stack.waitForStored(id, "sent:dogs")
        XCTAssertEqual(refused.string?.contains("UNSUPPORTED_API: A SendMessageParams delivered to the send-message hook cannot be sent again"), true, "\(refused)")
        XCTAssertEqual(backend.state.value.outgoing.count, 1)
        await stack.remove(id)
    }

    func testBrowserOpenUrlHooksSeeRewriteAndCancelTheURLTheAppOpens() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = self.bind(stack)
        defer { self.unbind(stack) }
        // The shape of a link interceptor: one hook object on both methods, the URL found by scanning the arguments.
        let source = AyuEndToEnd.source(id: "e2e_tg_url_open", """
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import find_class
        \(AyuEndToEnd.recorder)


        class LinkHook(MethodHook):
            def __init__(self, plugin):
                self.plugin = plugin

            def before_hooked_method(self, param):
                for arg in param.args:
                    text = str(arg).strip() if arg is not None else ""
                    if text.startswith("https://music.example/"):
                        self.plugin.record("held", lambda: text)
                        param.setResult(None)
                        return
                    if text.startswith("https://short.example/"):
                        param.args[1] = "https://long.example/" + text.rsplit("/", 1)[1]
                        return


        class LinkPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                browser = find_class("org.telegram.messenger.browser.Browser")
                self.unhooks = []
                for name in ("openUrl", "openUrlInSystemBrowser"):
                    self.unhooks.extend(self.hook_all_methods(browser, name, LinkHook(self)) or [])
                self.record("hooks", lambda: len(self.unhooks))
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let bridge = AyuPluginTelegramBridge.shared
        func open(_ url: String, system: Bool = false) async -> String {
            await withCheckedContinuation { continuation in
                bridge.interceptOpenURL(url, systemBrowser: system) { continuation.resume(returning: $0 ?? "<cancelled>") }
            }
        }
        XCTAssertFalse(bridge.hasURLOpenHooks)
        let id = try await stack.start(source)
        let hooks = await stack.waitForStored(id, "hooks")
        XCTAssertEqual(hooks, .integer(2), "\(hooks)")
        XCTAssertTrue(bridge.hasURLOpenHooks)

        let untouched = await open("https://a.example/page")
        XCTAssertEqual(untouched, "https://a.example/page")
        let rewritten = await open("https://short.example/abc")
        XCTAssertEqual(rewritten, "https://long.example/abc")
        let external = await open("https://short.example/xyz", system: true)
        XCTAssertEqual(external, "https://long.example/xyz", "openUrlInSystemBrowser runs its own hooks")
        let cancelled = await open("https://music.example/track/1")
        XCTAssertEqual(cancelled, "<cancelled>")
        let held = await stack.waitForStored(id, "held")
        XCTAssertEqual(held, .string("https://music.example/track/1"))

        await stack.remove(id)
        XCTAssertFalse(bridge.hasURLOpenHooks, "A removed plugin is no longer asked")
        let after = await open("https://music.example/track/1")
        XCTAssertEqual(after, "https://music.example/track/1")
    }

    func testSendReactionHooksSeeAndroidsArgumentsAndRewriteTheBigFlag() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = self.bind(stack)
        defer { self.unbind(stack) }
        // The shape of a "big reactions" plugin: one hook object on every overload, the flag forced when a reaction is added.
        let source = AyuEndToEnd.source(id: "e2e_tg_reaction_send", """
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import find_class
        \(AyuEndToEnd.recorder)


        class ForceBig(MethodHook):
            def __init__(self, plugin):
                self.plugin = plugin

            def before_hooked_method(self, param):
                args = param.args
                self.plugin.note(len(args), args[0], args[1], args[2], args[3], args[4], args[5])
                if len(args) >= 5 and args[2] is not None:
                    args[3] = True


        class ReactionPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.seen = 0
                helper = find_class("org.telegram.messenger.SendMessagesHelper")
                self.unhooks = self.hook_all_methods(helper, "sendReaction", ForceBig(self)) or []
                self.record("hooks", lambda: len(self.unhooks))

            def note(self, count, message, chosen, added, big, recent, fragment):
                self.seen += 1
                self.record("seen:%d" % self.seen, lambda: "%d|%d|%d|%s|%s|%s|%s|%s" % (
                    count, message.getId(), message.getDialogId(),
                    ",".join(item.emojicon or str(item.documentId) for item in chosen),
                    None if added is None else added.toTLReaction().emoticon, big, recent, type(fragment).__name__))
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let bridge = AyuPluginTelegramBridge.shared
        // messages.message#7600b9d3 id 7 in the chat with user 42, "hello" (layer 233).
        let message = Data([0xd3, 0xb9, 0x00, 0x76, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0x22, 0x17, 0x51, 0x59, 0x2a, 0, 0, 0, 0, 0, 0, 0,
                            0x00, 0xf1, 0x53, 0x65, 0x05, 0x68, 0x65, 0x6c, 0x6c, 0x6f, 0, 0])
        func send(added: AyuPluginTelegramHookedReaction.Reaction?, big: Bool) async -> Bool {
            let reaction = AyuPluginTelegramHookedReaction(message: message, reactions: [.emoji("👍"), .customEmoji(5)], added: added, isBig: big, addToRecent: true)
            return await withCheckedContinuation { continuation in
                bridge.interceptSendReaction(account: 0, reaction: reaction) { continuation.resume(returning: $0) }
            }
        }
        XCTAssertFalse(bridge.hasReactionSendHooks)
        let id = try await stack.start(source)
        let hooks = await stack.waitForStored(id, "hooks")
        XCTAssertEqual(hooks, .integer(1), "\(hooks)")
        XCTAssertTrue(bridge.hasReactionSendHooks)

        let forced = await send(added: .emoji("👍"), big: false)
        XCTAssertTrue(forced, "an added reaction is sent big")
        let first = await stack.waitForStored(id, "seen:1")
        XCTAssertEqual(first, .string("7|7|42|👍,5|👍|False|True|ChatActivity"), "\(first)")
        let removal = await send(added: nil, big: false)
        XCTAssertFalse(removal, "a removal keeps the flag the app chose")
        let second = await stack.waitForStored(id, "seen:2")
        XCTAssertEqual(second, .string("7|7|42|👍,5|None|False|True|ChatActivity"), "\(second)")

        await stack.remove(id)
        XCTAssertFalse(bridge.hasReactionSendHooks, "A removed plugin is no longer asked")
        let after = await send(added: .emoji("👍"), big: false)
        XCTAssertFalse(after)
    }

    func testGetMessageContentHooksRewriteTheTextTheAppCopies() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = self.bind(stack)
        defer { self.unbind(stack) }
        // The shape of a "copy with the date" plugin: an after hook that reads the message and prefixes the result.
        let source = AyuEndToEnd.source(id: "e2e_tg_message_copy", """
        from datetime import datetime, timezone
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import find_class
        \(AyuEndToEnd.recorder)


        class StampHook(MethodHook):
            def __init__(self, plugin):
                self.plugin = plugin

            def after_hooked_method(self, param):
                try:
                    message = param.args[0]
                    result = param.getResult()
                    if result is None:
                        return
                    owner = getattr(message, "messageOwner", None)
                    date = getattr(owner, "date", None) if owner else None
                    if date is None:
                        return
                    stamp = datetime.fromtimestamp(int(date), timezone.utc).strftime("%d/%m/%Y %H:%M")
                    param.setResult(f"[{stamp}] {str(result)}")
                except Exception as error:
                    self.plugin.log(f"copy hook failed: {error}")


        class CopyPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                try:
                    chat = find_class("org.telegram.ui.ChatActivity")
                    self.record("hooks", lambda: len(self.hook_all_methods(chat, "getMessageContent", StampHook(self)) or []))
                except Exception as error:
                    self.record("hooks", lambda: str(error))
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let bridge = AyuPluginTelegramBridge.shared
        // messages.message#7600b9d3 id 7 in the chat with user 42, date 1700000000, "hello" (layer 233).
        let message = Data([0xd3, 0xb9, 0x00, 0x76, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0x22, 0x17, 0x51, 0x59, 0x2a, 0, 0, 0, 0, 0, 0, 0,
                            0x00, 0xf1, 0x53, 0x65, 0x05, 0x68, 0x65, 0x6c, 0x6c, 0x6f, 0, 0])
        func copy(_ text: String) async -> String {
            await withCheckedContinuation { continuation in
                bridge.interceptCopyMessage(account: 0, message: message, text: text) { continuation.resume(returning: $0) }
            }
        }
        XCTAssertFalse(bridge.hasMessageCopyHooks)
        let id = try await stack.start(source)
        let hooks = await stack.waitForStored(id, "hooks")
        XCTAssertEqual(hooks, .integer(1), "\(hooks)")
        XCTAssertTrue(bridge.hasMessageCopyHooks)

        let stamped = await copy("hello")
        XCTAssertEqual(stamped, "[14/11/2023 22:13] hello")
        let translated = await copy("привет")
        XCTAssertEqual(translated, "[14/11/2023 22:13] привет", "the hook sees the text the app is about to copy")

        await stack.remove(id)
        XCTAssertFalse(bridge.hasMessageCopyHooks, "A removed plugin is no longer asked")
        let after = await copy("hello")
        XCTAssertEqual(after, "hello")
    }

    func testAHookThatOnlySetsAConstantBecomesAHostFlag() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = self.bind(stack)
        defer { self.unbind(stack) }
        // The shape of a "switch this tap off" plugin: names through constants, one constant hook on each touch method.
        let source = AyuEndToEnd.source(id: "e2e_tg_static_override", """
        from typing import Any, List
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import find_class
        \(AyuEndToEnd.recorder)

        TARGET_CLASS = "org.telegram.ui.Cells.ChatMessageCell"
        TOUCH_METHODS = ("checkAdminMotionEvent", "checkAdminTouchEvent")


        class ForceFalse(MethodHook):
            def __init__(self, plugin):
                self.plugin = plugin

            def before_hooked_method(self, param: Any):
                try:
                    param.setResult(False)
                except Exception as error:
                    self.plugin.log(f"override failed: {error}")


        class OverridePlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.on_plugin_unload()
                cell = find_class(TARGET_CLASS)
                if cell is None:
                    self.record("hooks", lambda: "missing class")
                    return
                for name in TOUCH_METHODS:
                    unhooks = self.hook_all_methods(cell, name, ForceFalse(self), priority=10000)
                    if unhooks:
                        self.unhook_objects.extend(unhooks)
                self.record("hooks", lambda: len(self.unhook_objects))

            def on_plugin_unload(self):
                for unhook in list(getattr(self, "unhook_objects", [])):
                    try:
                        self.unhook_method(unhook)
                    except Exception:
                        pass
                self.unhook_objects: List[Any] = []
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let bridge = AyuPluginTelegramBridge.shared
        XCTAssertFalse(bridge.hasOverride(.adminRankTap))
        let id = try await stack.start(source)
        let hooks = await stack.waitForStored(id, "hooks")
        XCTAssertEqual(hooks, .integer(2), "\(hooks)")
        XCTAssertTrue(bridge.hasOverride(.adminRankTap))
        XCTAssertTrue(bridge.hasOverride(.boostCounterTap))

        await stack.remove(id)
        XCTAssertFalse(bridge.hasOverride(.adminRankTap), "A removed plugin holds nothing")
        XCTAssertFalse(bridge.hasOverride(.boostCounterTap))
    }

    func testConstantHooksIOSAlreadyBehavesLikeAndClassesAndroidLacksLoadWithoutTheHost() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = self.bind(stack)
        defer { self.unbind(stack) }
        // Three shapes at once: a reflected method replaced by a constant, a controller switched off by name,
        // and handlers of a client the emulated Android build is not.
        let source = AyuEndToEnd.source(id: "e2e_tg_held_on_ios", """
        from base_plugin import BasePlugin, MethodReplacement
        from hook_utils import find_class
        \(AyuEndToEnd.recorder)

        FEED_AD_CONTROLLER_CLASS = "com.exteragram.messenger.feed.ads.FeedAdController"
        HANDLER_CLASSES = ("com.radolyn.ayugram.AyuInAppHandlers", "com.radolyn.ayugram.utils.AyuInAppHandlers")


        class Disable(MethodReplacement):
            def replace_hooked_method(self, param):
                return False


        class NoOp(MethodReplacement):
            def replace_hooked_method(self, param):
                return None


        class HeldPlugin(Recorder, BasePlugin):
            class Edge(MethodReplacement):
                def replace_hooked_method(self, param):
                    return True

            def on_plugin_load(self):
                fragment = find_class("org.telegram.ui.ActionBar.BaseFragment")
                edge = self.hook_method(fragment.getClass().getMethod("isSupportEdgeToEdge"), self.Edge())
                ads = self.hook_all_methods(find_class(FEED_AD_CONTROLLER_CLASS), "isEnabled", Disable()) or []
                handlers = []
                for name in HANDLER_CLASSES:
                    clazz = find_class(name)
                    if clazz is None:
                        continue
                    handlers.extend(self.hook_all_methods(clazz, "handleAyu", NoOp(), priority=10000) or [])
                self.record("hooks", lambda: "%s|%d|%d" % (edge.getHookedMethod().getName(), len(ads), len(handlers)))
        """)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let id = try await stack.start(source)
        let hooks = await stack.waitForStored(id, "hooks")
        XCTAssertEqual(hooks, .string("isSupportEdgeToEdge|1|0"), "\(hooks)")
        XCTAssertTrue(AyuPluginStaticOverride.allCases.allSatisfy { !AyuPluginTelegramBridge.shared.hasOverride($0) }, "nothing was asked of the host")
        await stack.remove(id)
    }
}
