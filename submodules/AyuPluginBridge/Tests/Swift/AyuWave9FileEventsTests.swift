import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// A backend whose only file is at `path`: a download is accepted and the test decides when the file appears.
private final class FileEventsBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = []
    let path: String
    let loads = AyuTestBox(0)
    let load = AyuTestBox<AyuPluginTelegramFileLoadState>(.idle)

    init(path: String) { self.path = path }

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("request")
    }
    func connectionState(account: AyuPluginTelegramAccount, completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("connection")))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("send")))
    }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("edit")))
    }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(nil))
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(ids.map { _ in nil }))
    }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("navigate")))
    }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool, completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(self.path))
    }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        self.loads.update { $0 += 1 }
        completion(.success(()))
    }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(()))
    }
    func fileLoadState(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<AyuPluginTelegramFileLoadState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(self.load.value))
    }
    func player(action: AyuPluginTelegramPlayerAction, completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("player")))
    }
}

/// A backend that starts downloads and cannot tell what became of them: it keeps the protocol's default.
private final class SilentLoadBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = []

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("request")
    }
    func connectionState(account: AyuPluginTelegramAccount, completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("connection")))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("send")))
    }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("edit")))
    }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(nil))
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(ids.map { _ in nil }))
    }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("navigate")))
    }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool, completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success("/nonexistent/ayu-wave9-file"))
    }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(()))
    }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(()))
    }
    func player(action: AyuPluginTelegramPlayerAction, completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("player")))
    }
}

/// `FileLoader.loadFile` and the file events of the account `NotificationCenter` in the real interpreter,
/// on the host's real scheduler.
@MainActor
final class AyuWave9FileEventsTests: XCTestCase {
    private static let plugin = """
    from base_plugin import BasePlugin
    from client_utils import get_file_loader, get_notification_center
    from java import dynamic_proxy
    from org.telegram.messenger import FileLoader, NotificationCenter
    from org.telegram.tgnet import TLRPC


    class Observer(dynamic_proxy(NotificationCenter.NotificationCenterDelegate)):
        def __init__(self):
            super().__init__()
            self.plugin = None

        def didReceivedNotification(self, id, account, args):
            self.plugin.seen(id, account, args)


    class LoadPlugin(BasePlugin):
        def on_plugin_load(self):
            self.events = []
            self.observer = Observer()
            self.observer.plugin = self
            center = get_notification_center()
            center.addObserver(self.observer, NotificationCenter.fileLoaded)
            center.addObserver(self.observer, NotificationCenter.fileLoadProgressChanged)
            center.addObserver(self.observer, NotificationCenter.fileLoadFailed)
            document = TLRPC.TL_document()
            document.id, document.dc_id, document.mime_type, document.file_reference = 9, 2, "audio/mpeg", b""
            document.size = 1000
            attribute = TLRPC.TL_documentAttributeFilename()
            attribute.file_name = "track.mp3"
            document.attributes.add(attribute)
            self.name = FileLoader.getAttachFileName(document)
            self.document = document
            loader = get_file_loader()
            loader.loadFile(document, None, FileLoader.PRIORITY_HIGH, 0)
            self.set_setting("loading", [self.name, bool(loader.isLoadingFile(self.name)),
                                         NotificationCenter.fileLoaded, NotificationCenter.fileLoadProgressChanged])

        def seen(self, id, account, args):
            if id == NotificationCenter.fileLoadProgressChanged:
                self.events.append(["progress", str(args[0]), int(args[1]), int(args[2]), account])
            elif id == NotificationCenter.fileLoaded:
                self.events.append(["loaded", str(args[0]), str(args[1].getAbsolutePath()), bool(args[1].exists()),
                                    bool(get_file_loader().isLoadingFile(self.name))])
                self.set_setting("events", self.events)
            elif id == NotificationCenter.fileLoadFailed:
                self.events.append(["failed", str(args[0]), int(args[1]), bool(get_file_loader().isLoadingFile(self.name))])
                self.set_setting("failed", self.events)
                if int(args[1]) == 0:
                    self.events = []
                    get_file_loader().loadFile(self.document, None, FileLoader.PRIORITY_HIGH, 0)
    """

    func testALoadRaisesProgressAndLoadedOnceTheFileIsComplete() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-file-events-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("store-file").path
        let backend = FileEventsBackend(path: path)
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
            try? FileManager.default.removeItem(at: directory)
        }

        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_file_events", Self.plugin))
        let loading = await stack.waitForStored(id, "loading")
        XCTAssertEqual(loading, .array([.string("2_9.mp3"), .bool(true), .integer(142), .integer(141)]))
        XCTAssertEqual(backend.loads.value, 1)

        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(stack.stored(id, "events"), .null, "Nothing is raised while the file is incomplete")
        XCTAssertEqual(stack.stored(id, "failed"), .null, "An idle answer is not a failure")

        // The host reports the download failed: Android's reason 0. The plugin starts it again from the event.
        backend.load.value = .loading(progress: 0.5)
        try await Task.sleep(nanoseconds: 400_000_000)
        backend.load.value = .failed
        let failed = await stack.waitForStored(id, "failed")
        backend.load.value = .idle
        XCTAssertEqual(failed, .array([
            .array([.string("progress"), .string("2_9.mp3"), .integer(500), .integer(1000), .integer(0)]),
            .array([.string("failed"), .string("2_9.mp3"), .integer(0), .bool(false)])
        ]))
        XCTAssertEqual(backend.loads.value, 2)

        try Data([1, 2, 3]).write(to: URL(fileURLWithPath: path))
        let events = await stack.waitForStored(id, "events")
        XCTAssertEqual(events, .array([
            .array([.string("progress"), .string("2_9.mp3"), .integer(3), .integer(3), .integer(0)]),
            .array([.string("loaded"), .string("2_9.mp3"), .string(path), .bool(true), .bool(false)])
        ]))

        // The status form itself, as the SDK sends it.
        var document = Data([0xd8, 0xc4, 0xd4, 0x8f])
        document.append(Data(count: 16))
        let target: AyuBridgeValue = .object(["tl": .string(document.base64EncodedString())])
        func status(_ extra: [String: AyuBridgeValue]) async -> String {
            do {
                let answer = try await stack.host(id, "telegram.files.load", ["account": AyuBridgeValue.integer(0), "target": target].merging(extra) { $1 })
                return String(decoding: try AyuBridgeJSON.encode(answer), as: UTF8.self)
            } catch { return (error as? AyuBridgeFailure)?.code ?? "\(error)" }
        }
        let idle = await status(["status": .bool(true)])
        XCTAssertEqual(idle, #"{"state":"idle"}"#)
        backend.load.value = .loading(progress: 0.25)
        let loadingState = try await stack.host(id, "telegram.files.load", ["account": .integer(0), "target": target, "status": .bool(true)])
        XCTAssertEqual(loadingState, .object(["state": .string("loading"), "progress": .number(0.25)]))
        backend.load.value = .loading(progress: 1.5)
        let outOfRange = await status(["status": .bool(true)])
        XCTAssertEqual(outOfRange, "INVALID_STATE")
        let notTrue = await status(["status": .bool(false)])
        XCTAssertEqual(notTrue, "INVALID_ARGUMENTS")
        let mixed = await status(["status": .bool(true), "priority": .integer(1)])
        XCTAssertEqual(mixed, "INVALID_ARGUMENTS")

        // A backend that cannot tell refuses; it is never read as "idle".
        AyuPluginTelegramBridge.shared.bind(backend: SilentLoadBackend())
        let refused = await status(["status": .bool(true)])
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        await stack.remove(id)
    }
}

/// The loading dialog (`AlertDialogBuilder.ALERT_TYPE_LOADING`) redraws its texts while on screen, as Android's
/// `AlertDialog.setTitle`/`setMessage` do.
@MainActor final class AyuWave9LoadingDialogTests: XCTestCase {
    func testTheLoadingDialogRedrawsItsTitleAndMessage() {
        let dialog = AyuPluginProgressDialogController(spinner: false, title: "Playlist", message: nil, progress: 0, cancelable: true, buttons: [])
        dialog.loadViewIfNeeded()
        XCTAssertTrue(dialog.bar.isDescendant(of: dialog.box))
        XCTAssertTrue(dialog.titleLabel.isDescendant(of: dialog.box))
        XCTAssertTrue(dialog.messageLabel.isDescendant(of: dialog.box))
        XCTAssertTrue(dialog.messageLabel.isHidden, "An absent message takes no room")
        XCTAssertEqual(dialog.titleLabel.text, "Playlist")
        dialog.setMessage("Track 1 / 3")
        XCTAssertEqual(dialog.messageLabel.text, "Track 1 / 3")
        XCTAssertFalse(dialog.messageLabel.isHidden)
        dialog.setTitle("Other")
        XCTAssertEqual(dialog.titleLabel.text, "Other")
        XCTAssertFalse(dialog.titleLabel.isHidden)
        dialog.setTitle(nil)
        dialog.setMessage(nil)
        XCTAssertTrue(dialog.titleLabel.isHidden)
        XCTAssertTrue(dialog.messageLabel.isHidden)
    }

    func testTextsSetBeforeTheViewLoadsAreShown() {
        let dialog = AyuPluginProgressDialogController(spinner: false, title: nil, message: "Scanning", progress: 0, cancelable: true, buttons: [])
        dialog.setTitle("Late title")
        dialog.setMessage("Late message")
        dialog.loadViewIfNeeded()
        XCTAssertEqual(dialog.titleLabel.text, "Late title")
        XCTAssertFalse(dialog.titleLabel.isHidden)
        XCTAssertEqual(dialog.messageLabel.text, "Late message")
        XCTAssertFalse(dialog.messageLabel.isHidden)
    }
}

/// Wake locks hold the idle timer off through `window.keep_screen_on`, and `BulletinFactory.createSimpleBulletin`
/// makes a bulletin with the host's icon for an Android drawable; real interpreter, real scheduler.
@MainActor final class AyuWave9WakeLockTests: XCTestCase {
    private static let plugin = """
    from base_plugin import BasePlugin
    from java import jclass, dynamic_proxy
    import client_utils

    AndroidUtilities = jclass("org.telegram.messenger.AndroidUtilities")


    class Task(dynamic_proxy(jclass("java.lang.Runnable"))):
        def __init__(self, action):
            super().__init__()
            self.action = action

        def run(self):
            self.action()


    class Click(dynamic_proxy(jclass("android.view.View$OnClickListener"))):
        def __init__(self, action):
            super().__init__()
            self.action = action

        def onClick(self, view):
            self.action()


    class WakePlugin(BasePlugin):
        def step(self):
            self.runs += 1
            if self.runs < 4:
                AndroidUtilities.runOnUIThread(self.task, 50)
            else:
                self.set_setting("runs", self.runs)

        def on_plugin_load(self):
            self.runs = 0
            self.task = Task(self.step)
            AndroidUtilities.runOnUIThread(self.task, 50)
            Context = jclass("android.content.Context")
            PowerManager = jclass("android.os.PowerManager")
            WifiManager = jclass("android.net.wifi.WifiManager")
            context = jclass("org.telegram.messenger.ApplicationLoader").applicationContext
            pm = context.getSystemService(Context.POWER_SERVICE)
            self.lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Test:WakeLock")
            self.lock.acquire(3 * 60 * 60 * 1000)
            wifi = context.getSystemService(Context.WIFI_SERVICE).createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Test:WifiLock")
            wifi.acquire()
            held = [bool(self.lock.isHeld()), bool(wifi.isHeld())]
            wifi.release()
            held.append(bool(wifi.isHeld()))
            self.short = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Test:Short")
            self.short.acquire(300)
            self.set_setting("held", held)
            client_utils.run_on_ui_thread(self.later, 900)

            notes = []
            factory = jclass("org.telegram.ui.Components.BulletinFactory").of(client_utils.get_last_fragment())
            drawable = jclass("org.telegram.messenger.R$drawable")
            notes.append(hasattr(drawable, "msg_music"))
            bulletin = factory.createSimpleBulletin(drawable.msg_music, "Found tracks: 12. Starting the download...")
            notes.append(bool(bulletin.isShowing()))
            two = factory.createSimpleBulletin(0, "Title", "Subtitle")
            notes.append(bool(two.isShowing()))
            for wrong in (lambda: factory.createSimpleBulletin(7, "text"), lambda: factory.createSimpleBulletin(drawable.msg_music)):
                try:
                    wrong()
                    notes.append("accepted")
                except Exception as error:
                    notes.append(type(error).__name__)
            self.set_setting("bulletin", notes)

            activity = client_utils.get_last_fragment().getParentActivity()
            LinearLayout = jclass("android.widget.LinearLayout")
            RadioColorCell = jclass("org.telegram.ui.Cells.RadioColorCell")
            linear = LinearLayout(activity)
            linear.setOrientation(LinearLayout.VERTICAL)
            cells = []
            for index, text in enumerate(["Old first", "New first"]):
                cell = RadioColorCell(activity)
                cell.setPadding(AndroidUtilities.dp(4), 0, AndroidUtilities.dp(4), 0)
                cell.setCheckColor(-5000269, -13397547)
                cell.setTextAndValue(text, index == 1)
                cell.setOnClickListener(Click(lambda index=index: self.set_setting("clicked", index)))
                linear.addView(cell)
                cells.append(cell)
            before = [bool(cell.isChecked()) for cell in cells]
            cells[0].setChecked(True, True)
            row = linear.getChildAt(0)
            self.set_setting("cells", [linear.getChildCount(), before, bool(cells[0].isChecked()), row.getChildCount(),
                                       row.getMinimumHeight(), row.getPaddingLeft(), row.getChildAt(2).getText()])

        def later(self):
            after = [bool(self.short.isHeld()), bool(self.lock.isHeld())]
            self.lock.release()
            after.append(bool(self.lock.isHeld()))
            self.set_setting("after", after)
    """

    func testAWakeLockHoldsTheIdleTimerUntilItIsReleasedOrTimesOut() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let saved = AyuBridgeScreenWake.environment
        let disabled = AyuTestBox<[Bool]>([])
        AyuBridgeScreenWake.environment = .init(isDisabled: { disabled.value.last ?? false }, setDisabled: { value in disabled.update { $0.append(value) } })
        defer {
            AyuBridgeScreenWake.environment = saved
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_wake_lock", Self.plugin))
        let held = await stack.waitForStored(id, "held")
        XCTAssertEqual(held, .array([.bool(true), .bool(true), .bool(false)]))
        XCTAssertEqual(disabled.value, [true], "One hold for both wake locks; the Wi-Fi lock holds nothing")
        let bulletin = await stack.waitForStored(id, "bulletin")
        XCTAssertEqual(bulletin, .array([.bool(true), .bool(false), .bool(false), .string("BridgeError"), .string("BridgeError")]))
        let runs = await stack.waitForStored(id, "runs")
        XCTAssertEqual(runs, .integer(4), "One Runnable object is posted again from its own run, as a polling loop does")
        let cells = await stack.waitForStored(id, "cells")
        XCTAssertEqual(cells, .array([.integer(2), .array([.bool(false), .bool(true)]), .bool(true), .integer(3), .integer(50), .integer(4),
                                      .string("Old first")]))
        let after = await stack.waitForStored(id, "after")
        XCTAssertEqual(after, .array([.bool(false), .bool(true), .bool(false)]), "The timed lock left by itself, the long one when released")
        XCTAssertEqual(disabled.value, [true, false])
        await stack.remove(id)
    }
}
