import CoreText
import Foundation
@preconcurrency import PDFKit
import XCTest
@testable import AyuPluginBridge

/// A backend whose only file is at `path`: a download is accepted and the test decides when the file appears.
private final class FileEventsBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served.union([
        AyuPluginTelegramAction.readDialogOperation, AyuPluginTelegramAction.readReactionsOperation, AyuPluginTelegramAction.readStoriesOperation])
    let actions = AyuTestBox<[AyuPluginTelegramAction]>([])
    let ghost = AyuTestBox(false)

    func perform(account: AyuPluginTelegramAccount, action: AyuPluginTelegramAction,
                 completion: @escaping @Sendable (Result<Int32?, AyuPluginTelegramBackendError>) -> Void) {
        self.actions.update { $0.append(action) }
        DispatchQueue.global().async { completion(.success(nil)) }
    }
    func ghostModeActive() throws -> Bool { self.ghost.value }
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = []
    let path: String
    let loads = AyuTestBox(0)
    let load = AyuTestBox<AyuPluginTelegramFileLoadState>(.idle)
    let waveform = AyuTestBox<Data?>(nil)
    let waveformPaths = AyuTestBox<[String]>([])

    init(path: String) { self.path = path }

    func audioWaveform(path: String, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        self.waveformPaths.update { $0.append(path) }
        let value = self.waveform.value
        DispatchQueue.global().async { completion(.success(value)) }
    }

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

/// A bulletin the plugin names (`id`): Android's `Bulletin.make(fragment, layout, duration)` with a spinner, a
/// button, any duration up to an hour, `hide()` and a live `textView.setText`.
@MainActor final class AyuWave9NamedBulletinTests: XCTestCase {
    private func context(_ owner: String = "alpha") -> AyuBridgeAdapterContext {
        AyuBridgeAdapterContext(pluginID: owner, resolveCallback: { _ in throw AyuBridgeFailure("resource_limit", "Synthetic callback quota") },
                                resolve: { _ in throw AyuBridgeFailure.unsupported("synthetic") })
    }

    private func codes(_ provider: AyuPluginApplicationBridge, _ configs: [[String: AyuBridgeValue]], commit: Bool = true) async -> [String] {
        let context = self.context()
        return await Task.detached { () -> [String] in
            configs.map { config in
                do {
                    let pending = try provider.prepareCall(pluginID: "alpha", operation: "ui.present", arguments: ["kind": .string("bulletin"), "config": .object(config)], context: context)
                    if commit { pending.commit(.null) } else { pending.rollback() }
                    return "SUCCESS"
                } catch { return (error as? AyuBridgeFailure)?.code ?? "UNEXPECTED_ERROR" }
            }
        }.value
    }

    private func flushMain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { continuation.resume() } }
    }

    /// Hiding or retitling a bulletin that is gone does nothing and needs no screen, as on Android.
    func testHidingOrRetitlingABulletinThatIsGoneDoesNothing() async {
        let provider = AyuPluginApplicationBridge()
        let name = AyuBridgeValue.string(UUID().uuidString)
        let codes = await self.codes(provider, [
            ["id": name, "hide": .bool(true)], ["id": name, "text": .string("Step 2")],
            ["id": .string("not-a-uuid"), "hide": .bool(true)], ["id": name, "hide": .bool(false)],
            ["id": name, "text": .string("")], ["id": .integer(1), "text": .string("x")]
        ])
        await self.flushMain()
        XCTAssertEqual(codes, ["SUCCESS", "SUCCESS"] + Array(repeating: "INVALID_ARGUMENTS", count: 4))
    }

    /// (Needs a window scene.) A named bulletin shows a spinner and its text, takes an hour as its duration, is
    /// retitled in place and hidden by name; the unnamed form keeps its ten seconds.
    func testANamedBulletinIsShownRetitledAndHidden() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("Presentation integration requires an application-owned UIWindowScene")
        }
        let provider = AyuPluginApplicationBridge()
        provider.updateAccounts([AyuPluginAccountSnapshot(index: 0, identity: UUID(), userID: 12)], selected: 0)
        let screen = AyuPluginScreenSnapshot(identity: UUID(), accountIndex: 0)
        let presenter = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        window.rootViewController = presenter
        window.isHidden = false
        defer { window.isHidden = true; provider.invalidatePresentations() }
        provider.bindScreen(screen: { screen }, presenter: { presenter })
        let name = AyuBridgeValue.string(UUID().uuidString)
        let show: [String: AyuBridgeValue] = ["style": .string("simple"), "text": .string("Voicing"), "id": name,
                                              "duration_ms": .integer(3_600_000), "progress": .bool(true)]
        var refused = show; refused["id"] = nil
        var tooLong = show; tooLong["duration_ms"] = .integer(3_600_001)
        var withIcon = show; withIcon["icon"] = .integer(7)
        let first = await self.codes(provider, [refused, tooLong, withIcon, show, show])
        XCTAssertEqual(first, ["INVALID_ARGUMENTS", "INVALID_ARGUMENTS", "INVALID_ARGUMENTS", "SUCCESS", "INVALID_STATE"])
        await self.flushMain()
        func labels() -> [UILabel] { presenter.view.subviews.flatMap(\.subviews).compactMap { $0 as? UILabel } }
        XCTAssertEqual(labels().map(\.text), ["Voicing"])
        XCTAssertEqual(presenter.view.subviews.flatMap(\.subviews).filter { $0 is UIActivityIndicatorView }.count, 1)
        _ = await self.codes(provider, [["id": name, "text": .string("Step 2")]])
        await self.flushMain(); await self.flushMain()
        XCTAssertEqual(labels().map(\.text), ["Step 2"])
        _ = await self.codes(provider, [["id": name, "hide": .bool(true)]])
        await self.flushMain(); await self.flushMain()
        XCTAssertTrue(labels().isEmpty)
        let again = await self.codes(provider, [show])
        XCTAssertEqual(again, ["SUCCESS"], "A hidden bulletin can be shown again")
    }
}

/// `telegram.media.waveform` and `MediaController.getWaveform(path)`: the backend's 63 bytes or null, as Android.
@MainActor final class AyuWave9WaveformTests: XCTestCase {
    private static let plugin = """
    from base_plugin import BasePlugin
    from org.telegram.messenger import MediaController
    from org.telegram.tgnet import TLRPC


    class WavePlugin(BasePlugin):
        def on_plugin_load(self):
            path = "VOICE_PATH"
            wave = MediaController.getWaveform(path)
            attribute = TLRPC.TL_documentAttributeAudio()
            attribute.voice, attribute.duration = True, 2.0
            if wave is not None:
                attribute.waveform = wave
                attribute.flags |= 4
            missing = MediaController.getWaveform(path + ".absent")
            self.set_setting("wave", [type(wave).__name__, len(wave or b""), list(wave or b"")[:3], missing is None,
                                      len(attribute.to_bridge()["tl"]) > 80])
    """

    func testTheMemberAnswersTheBackendsBytesAndNullForWhatCannotBeOpened() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-waveform-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("voice.ogg").path
        try Data("OggS".utf8).write(to: URL(fileURLWithPath: path))
        let backend = FileEventsBackend(path: path)
        backend.waveform.value = Data((0 ..< 63).map { UInt8($0) })
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
            try? FileManager.default.removeItem(at: directory)
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_waveform", Self.plugin.replacingOccurrences(of: "VOICE_PATH", with: path)))
        let wave = await stack.waitForStored(id, "wave")
        XCTAssertEqual(wave, .array([.string("bytes"), .integer(63), .array([.integer(0), .integer(1), .integer(2)]), .bool(true), .bool(true)]))
        // A path that is not a file never reaches the decoder: Android's null for a file it cannot open.
        XCTAssertEqual(backend.waveformPaths.value, [path])

        func ask(_ arguments: [String: AyuBridgeValue]) async -> String {
            do {
                let answer = try await stack.host(id, "telegram.media.waveform", arguments)
                return String(decoding: try AyuBridgeJSON.encode(answer), as: UTF8.self)
            } catch { return (error as? AyuBridgeFailure)?.code ?? "\(error)" }
        }
        backend.waveform.value = nil
        let notOpus = await ask(["path": .string(path)])
        XCTAssertEqual(notOpus, "null")
        backend.waveform.value = Data(count: 62)
        let short = await ask(["path": .string(path)])
        XCTAssertEqual(short, "INVALID_STATE")
        let relative = await ask(["path": .string("voice.ogg")])
        XCTAssertEqual(relative, "INVALID_ARGUMENTS")
        let extra = await ask(["path": .string(path), "account": .integer(0)])
        XCTAssertEqual(extra, "INVALID_ARGUMENTS")
        let folder = await ask(["path": .string(directory.path)])
        XCTAssertEqual(folder, "null")
        // A backend without a decoder keeps the protocol's default and refuses.
        AyuPluginTelegramBridge.shared.bind(backend: SilentLoadBackend())
        let refused = await ask(["path": .string(path)])
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        await stack.remove(id)
    }
}

/// The reads of an "auto read" plugin: the dialog, its reactions (all, and one message's), a peer's stories,
/// and AyuGram's ghost-mode switch, each as its own narrow operation.
@MainActor final class AyuWave9ReadActionsTests: XCTestCase {
    private static let plugin = """
    from base_plugin import BasePlugin
    from client_utils import get_messages_controller
    from org.telegram.messenger import NotificationCenter


    class ReadPlugin(BasePlugin):
        def ghost(self, account):
            try:
                from com.radolyn.ayugram.controllers import AyuGhostController
                return AyuGhostController.getInstance(account)
            except Exception:
                return None

        def on_plugin_load(self):
            mc = get_messages_controller()
            log = []
            controller = self.ghost(mc.currentAccount)
            log.append(None if controller is None else bool(controller.isGhostModeActive()))
            mc.markDialogAsRead(77, 9, 9, 0, False, 0, 0, True, 0)
            center = NotificationCenter.getInstance(mc.currentAccount)
            center.postNotificationName(NotificationCenter.dialogsUnreadCounterChanged)
            center.postNotificationName(NotificationCenter.dialogsNeedReload)
            mc.markReactionsAsRead(77, 0)
            storage = mc.getMessagesStorage()
            storage.markMessageReactionsAsRead(77, 0, 9)
            storage.markMessageReactionsAsRead(77, 0, 0)
            stories = mc.getStoriesController()
            stories.markStoriesAsReadFromServer(77, 999999999)
            stories.markStoriesAsReadFromServer(77, 0)
            for call in (lambda: mc.markReactionsAsRead(77, 5), lambda: storage.markMessageReactionsAsRead(77, 5, 9)):
                try:
                    call()
                    log.append("served")
                except Exception as error:
                    log.append("topic" in str(error))
            log.append(NotificationCenter.dialogsUnreadCounterChanged)
            log.append(hasattr(mc, "dialogs"))
            self.set_setting("read", log)
    """

    func testEachReadReachesTheBackendAsItsOwnAction() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let backend = FileEventsBackend(path: "/dev/null")
        backend.ghost.value = true
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_reads", Self.plugin))
        let read = await stack.waitForStored(id, "read")
        XCTAssertEqual(read, .array([.bool(true), .bool(true), .bool(true), .integer(147), .bool(false)]))
        // A message id of 0 (no row on Android) and a story id of 0 (`Math.max` changes nothing) send nothing.
        XCTAssertEqual(backend.actions.value, [.readDialog(dialogID: 77, maxID: 9), .readReactions(dialogID: 77, messageID: 0),
                                               .readReactions(dialogID: 77, messageID: 9), .readStories(dialogID: 77, maxID: 999_999_999)])

        func ask(_ operation: String, _ arguments: [String: AyuBridgeValue]) async -> String {
            do {
                let answer = try await stack.host(id, operation, arguments)
                return String(decoding: try AyuBridgeJSON.encode(answer), as: UTF8.self)
            } catch { return (error as? AyuBridgeFailure)?.code ?? "\(error)" }
        }
        let active = await ask("telegram.ghost_mode", [:])
        XCTAssertEqual(active, "true")
        backend.ghost.value = false
        let inactive = await ask("telegram.ghost_mode", [:])
        XCTAssertEqual(inactive, "false")
        let extra = await ask("telegram.ghost_mode", ["account": .integer(0)])
        XCTAssertEqual(extra, "INVALID_ARGUMENTS")
        let negative = await ask("telegram.action.read_reactions", ["account": .integer(0), "dialog_id": .integer(77), "message_id": .integer(-1)])
        XCTAssertEqual(negative, "INVALID_ARGUMENTS")
        let noStory = await ask("telegram.action.read_stories", ["account": .integer(0), "dialog_id": .integer(77), "max_id": .integer(0)])
        XCTAssertEqual(noStory, "INVALID_ARGUMENTS")
        let noDialog = await ask("telegram.action.read_stories", ["account": .integer(0), "dialog_id": .integer(0), "max_id": .integer(5)])
        XCTAssertEqual(noDialog, "INVALID_ARGUMENTS")
        XCTAssertEqual(backend.actions.value.count, 4)
        // A backend without the setting keeps the protocol's default: the plugin sees a client that is not AyuGram.
        AyuPluginTelegramBridge.shared.bind(backend: SilentLoadBackend())
        let refused = await ask("telegram.ghost_mode", [:])
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        await stack.remove(id)
    }
}

/// `MediaScannerConnection.scanFile`: an image goes to the photo library (a stand-in here), any
/// other file to the export sheet, and the listener learns which files were published.
@MainActor final class AyuWave9PublicFilesTests: XCTestCase {
    private static let plugin = """
    import os
    from collections import Counter
    from base_plugin import BasePlugin
    from hook_utils import find_class
    from java import dynamic_proxy
    from org.telegram.messenger import ApplicationLoader

    Listener = find_class("android.media.MediaScannerConnection$OnScanCompletedListener")


    class PublishPlugin(BasePlugin):
        def on_plugin_load(self):
            Environment = find_class("android.os.Environment")
            folder = str(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).getAbsolutePath())
            Scanner = find_class("android.media.MediaScannerConnection")
            context = ApplicationLoader.applicationContext
            seen, plugin = [], self

            class Done(dynamic_proxy(Listener)):
                def onScanCompleted(self, path, uri):
                    seen.append(os.path.basename(path) + ":" + ("null" if uri is None else uri.getScheme()))
                    if len(seen) == 16:
                        plugin.set_setting("done", sorted([key, count] for key, count in Counter(seen).items()))

            def write(name, data):
                path = os.path.join(folder, name)
                with open(path, "wb") as stream:
                    stream.write(data)
                return path

            image = write("wallpaper_77.jpg", b"\\xff\\xd8\\xff\\xe0" + bytes(2048))
            denied = write("denied.png", b"\\x89PNG" + bytes(64))
            note = write("notes.txt", b"text")
            # The call of download_chat_wallpaper: no listener.
            Scanner.scanFile(context, [image], None, None)
            Scanner.scanFile(context, [image, note, os.path.join(folder, "absent.jpg"), denied], None, Done())
            # A loop cannot flood the library: 10 saves a minute, the rest are refused and reported as failed.
            for _ in range(12):
                Scanner.scanFile(context, [image], None, Done())
            self.set_setting("folder", folder)
    """

    func testImagesReachThePhotoLibraryOtherFilesTheSheetAndTheListenerLearnsTheOutcome() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        let saved = AyuTestBox<[String]>([]), shared = AyuTestBox<[[AyuPluginShareItem]]>([])
        stack.application.intents.photoLibrary = AyuPluginPhotoLibrary { url, media, completion in
            saved.update { $0.append(url.lastPathComponent + ":" + media.rawValue) }
            completion(url.lastPathComponent == "denied.png" ? nil : "ASSET-\(saved.value.count)")
        }
        stack.application.intents.presentation = AyuPluginIntentPresentation(canPresent: { _ in true }, pick: { _, _, _ in {} }, share: { _, items, completion in
            shared.update { $0.append(items) }
            completion()
            return {}
        })
        defer {
            stack.application.intents.photoLibrary = .system
            stack.application.intents.presentation = .uiKit
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_publish", Self.plugin))
        let done = await stack.waitForStored(id, "done")
        XCTAssertEqual(done, .array([
            .array([.string("absent.jpg:null"), .integer(1)]),
            .array([.string("denied.png:null"), .integer(1)]),
            .array([.string("notes.txt:file"), .integer(1)]),
            .array([.string("wallpaper_77.jpg:null"), .integer(5)]),
            .array([.string("wallpaper_77.jpg:ph"), .integer(8)])
        ]))
        XCTAssertEqual(saved.value.count, 10)
        XCTAssertEqual(saved.value.filter { $0 == "wallpaper_77.jpg:image" }.count, 9)
        XCTAssertEqual(saved.value.filter { $0 == "denied.png:image" }.count, 1)
        XCTAssertEqual(shared.value.count, 1)
        if case let .file(url)? = shared.value.first?.first { XCTAssertEqual(url.lastPathComponent, "notes.txt") } else { XCTFail("the note was not offered") }

        func ask(_ arguments: [String: AyuBridgeValue]) async -> String {
            do { _ = try await stack.host(id, "intents.launch", arguments); return "ok" } catch { return (error as? AyuBridgeFailure)?.code ?? "\(error)" }
        }
        // Without the context the SDK passes, or for a file outside the plugin storage, nothing is published.
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-publish-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let noContext = await ask(["kind": .string("publish"), "path": .string(outside.path)])
        XCTAssertEqual(noContext, "INVALID_ARGUMENTS")
        XCTAssertEqual(saved.value.count, 10)
        XCTAssertEqual(AyuPluginIntentBridge.publicMedia(URL(fileURLWithPath: "/a/clip.mp4"), mimeType: nil), .video)
        XCTAssertEqual(AyuPluginIntentBridge.publicMedia(URL(fileURLWithPath: "/a/clip.mp4"), mimeType: "application/pdf"), nil)
        XCTAssertEqual(AyuPluginIntentBridge.publicMedia(URL(fileURLWithPath: "/a/book.pdf"), mimeType: nil), nil)
        XCTAssertEqual(AyuPluginIntentBridge.publicMedia(URL(fileURLWithPath: "/a/raw"), mimeType: "image/png"), .image)
        await stack.remove(id)
    }
}

/// `android.graphics.pdf.PdfDocument`: text wrapped with `Paint.breakText` and drawn on page
/// canvases becomes a real PDF with pages in points and text that is still text.
@MainActor final class AyuWave9PdfDocumentTests: XCTestCase {
    private static let plugin = """
    import os
    from base_plugin import BasePlugin
    from file_utils import get_cache_dir
    from java import jclass


    def wrap(text, paint, max_width):
        for source_line in text.expandtabs(4).splitlines() or [""]:
            remaining = source_line
            if not remaining:
                yield ""
                continue
            while remaining:
                count = int(paint.breakText(remaining, True, max_width, None))
                if count <= 0:
                    count = 1
                if count < len(remaining):
                    whitespace = remaining.rfind(" ", 0, count + 1)
                    if whitespace > 0:
                        count = whitespace
                yield remaining[:count].rstrip()
                remaining = remaining[count:].lstrip()


    class PdfPlugin(BasePlugin):
        def on_plugin_load(self):
            PdfDocument = jclass("android.graphics.pdf.PdfDocument")
            PageInfoBuilder = jclass("android.graphics.pdf.PdfDocument$PageInfo$Builder")
            Paint = jclass("android.graphics.Paint")
            Typeface = jclass("android.graphics.Typeface")
            FileOutputStream = jclass("java.io.FileOutputStream")
            output = os.path.join(get_cache_dir(), "wave9-converted.pdf")
            width, height, margin, top, bottom = 595, 842, 42, 50, 46
            document = PdfDocument()
            paint = Paint(Paint.ANTI_ALIAS_FLAG)
            paint.setColor(-15658735)
            paint.setTextSize(11.0)
            text = "\\n".join("Line %d of the converted document, long enough to be wrapped at the right margin of an A4 page once or twice." % n for n in range(60))
            lines = list(wrap(text, paint, width - margin * 2))
            widest = max(float(paint.measureText(line)) for line in lines)
            page_number = index = 0
            try:
                while index < len(lines) or page_number == 0:
                    page_number += 1
                    page = document.startPage(PageInfoBuilder(width, height, page_number).create())
                    canvas = page.getCanvas()
                    y = top
                    if page_number == 1:
                        paint.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD))
                        paint.setTextSize(18.0)
                        canvas.drawText("Synthetic title", float(margin), float(y), paint)
                        y += 30
                        paint.setTypeface(Typeface.DEFAULT)
                        paint.setTextSize(11.0)
                    while index < len(lines) and y <= height - bottom:
                        canvas.drawText(lines[index], float(margin), float(y), paint)
                        y += 15
                        index += 1
                    document.finishPage(page)
                stream = FileOutputStream(output)
                try:
                    document.writeTo(stream)
                finally:
                    stream.close()
            finally:
                document.close()
            self.set_setting("pdf", [output, page_number, len(lines) > 60, widest <= width - margin * 2, canvas.getWidth(), canvas.getHeight()])
    """

    func testWrappedTextBecomesAPagedPDFWhoseTextIsText() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        defer { stack.unbindApplication() }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_pdf", Self.plugin))
        guard case let .array(stored) = await stack.waitForStored(id, "pdf"), let path = stored.first?.string, let pages = stored.dropFirst().first?.integer else {
            return XCTFail("the plugin wrote no PDF")
        }
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(Array(stored.dropFirst(2)), [.bool(true), .bool(true), .integer(595), .integer(842)])
        XCTAssertGreaterThan(pages, 1)
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertEqual(data.prefix(5), Data("%PDF-".utf8))
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return XCTFail("not a PDF") }
        XCTAssertEqual(document.numberOfPages, Int(pages))
        XCTAssertEqual(document.page(at: 1)?.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 595, height: 842))
        // Text, not pictures of text: the page has fonts and no images.
        guard let resources = document.page(at: 1)?.dictionary.flatMap({ dictionary -> CGPDFDictionaryRef? in
            var found: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(dictionary, "Resources", &found) ? found : nil
        }) else { return XCTFail("the page has no resources") }
        var fonts: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(resources, "Font", &fonts))
        XCTAssertGreaterThanOrEqual(fonts.map(CGPDFDictionaryGetCount) ?? 0, 2, "the bold title and the body")
        XCTAssertFalse(CGPDFDictionaryGetDictionary(resources, "XObject", &objects))
        // The words can be read back, and the title's baseline is 50 points below the top, 42 from the left.
        guard let readable = PDFDocument(data: data), let first = readable.page(at: 0), let words = first.string else { return XCTFail("PDFKit cannot read it") }
        XCTAssertTrue(words.hasPrefix("Synthetic title"), String(words.prefix(40)))
        XCTAssertTrue(words.contains("Line 0 of the converted document"))
        let letter = first.characterBounds(at: 0)
        XCTAssertEqual(letter.minX, 42, accuracy: 2)
        XCTAssertTrue((842 - 50 - 6 ... 842 - 50 + 1).contains(letter.minY), "\(letter)")
        XCTAssertGreaterThan(letter.maxY, 842 - 50 + 8)
        await stack.remove(id)
    }
}

/// The "save to device" tail of a converter: a worker thread stages the file in
/// `MediaStore.Downloads`, and clearing `IS_PENDING` offers it in the export sheet.
@MainActor final class AyuWave9StagedDownloadTests: XCTestCase {
    private static let plugin = """
    import mimetypes
    import os
    import threading
    from base_plugin import BasePlugin
    from client_utils import get_last_fragment
    from file_utils import get_cache_dir
    from java import jclass


    class SavePlugin(BasePlugin):
        def on_plugin_load(self):
            output = os.path.join(get_cache_dir(), "table_1a2b3c.csv")
            with open(output, "wb") as stream:
                stream.write(b"a,b\\n1,2\\n" * 20000)
            activity = get_last_fragment().getParentActivity()

            def worker():
                uri = resolver = None
                try:
                    source_name = os.path.basename(output)
                    BuildVersion = jclass("android.os.Build$VERSION")
                    assert int(BuildVersion.SDK_INT) >= 29
                    ContentValues = jclass("android.content.ContentValues")
                    Environment = jclass("android.os.Environment")
                    MediaColumns = jclass("android.provider.MediaStore$MediaColumns")
                    Downloads = jclass("android.provider.MediaStore$Downloads")
                    values = ContentValues()
                    values.put(MediaColumns.DISPLAY_NAME, source_name)
                    values.put(MediaColumns.MIME_TYPE, mimetypes.guess_type(output)[0] or "application/octet-stream")
                    values.put(MediaColumns.RELATIVE_PATH, f"{Environment.DIRECTORY_DOWNLOADS}/Convert Anything")
                    values.put(MediaColumns.IS_PENDING, 1)
                    resolver = activity.getContentResolver()
                    uri = resolver.insert(Downloads.EXTERNAL_CONTENT_URI, values)
                    stream = resolver.openOutputStream(uri)
                    try:
                        with open(output, "rb") as source:
                            while True:
                                chunk = source.read(65536)
                                if not chunk:
                                    break
                                stream.write(chunk)
                        stream.flush()
                    finally:
                        stream.close()
                    values.clear()
                    values.put(MediaColumns.IS_PENDING, 0)
                    resolver.update(uri, values, None, None)
                    self.set_setting("saved", [str(uri.toString()).rsplit("/", 1)[0], os.path.getsize(output)])
                except Exception as error:
                    if uri is not None and resolver is not None:
                        resolver.delete(uri, None, None)
                    self.set_setting("saved", ["error", repr(error)])

            threading.Thread(target=worker, name="SyntheticSave", daemon=True).start()
    """

    func testAWorkerThreadStagesTheFileAndClearingPendingOffersIt() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        let saved = AyuTestBox<[String]>([]), shared = AyuTestBox<[[AyuPluginShareItem]]>([])
        stack.application.intents.photoLibrary = AyuPluginPhotoLibrary { url, _, completion in
            saved.update { $0.append(url.lastPathComponent) }
            completion("ASSET")
        }
        stack.application.intents.presentation = AyuPluginIntentPresentation(canPresent: { _ in true }, pick: { _, _, _ in {} }, share: { _, items, completion in
            shared.update { $0.append(items) }
            completion()
            return {}
        })
        defer {
            stack.application.intents.photoLibrary = .system
            stack.application.intents.presentation = .uiKit
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_staged", Self.plugin))
        let stored = await stack.waitForStored(id, "saved")
        XCTAssertEqual(stored, .array([.string("content://media/external/downloads"), .integer(160_000)]))
        let deadline = Date().addingTimeInterval(10)
        while shared.value.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(shared.value.count, 1)
        XCTAssertEqual(saved.value, [])
        guard case let .file(url)? = shared.value.first?.first else { return XCTFail("nothing was offered") }
        XCTAssertEqual(url.lastPathComponent, "table_1a2b3c.csv")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Convert Anything")
        XCTAssertEqual(try Data(contentsOf: url).count, 160_000)
        try? FileManager.default.removeItem(at: url)
        await stack.remove(id)
    }
}

/// `Image.save(path, "PDF", save_all=True, append_images=..., resolution=...)`: JPEG pages sized in points.
@MainActor final class AyuWave9PillowPdfTests: XCTestCase {
    private static let plugin = """
    import io
    import os
    from base_plugin import BasePlugin
    from file_utils import get_cache_dir
    from PIL import Image


    class PagesPlugin(BasePlugin):
        def on_plugin_load(self):
            output = os.path.join(get_cache_dir(), "wave9-pages.pdf")
            pages = [Image.new("RGB", (300, 150), "white"), Image.new("RGB", (150, 300), (200, 30, 30)), Image.new("L", (75, 75), 128)]
            pages[0].save(output, "PDF", save_all=True, append_images=pages[1:], resolution=150.0)
            single = io.BytesIO()
            pages[1].save(single, "PDF")
            refused = []
            for bad in (lambda: Image.new("RGBA", (4, 4)).save(output + ".x", "PDF"), lambda: pages[0].save(output + ".x", "PDF", title="t")):
                try:
                    bad()
                    refused.append("saved")
                except Exception as error:
                    refused.append(type(error).__name__)
            self.set_setting("pages", [output, single.getvalue()[:5].decode(), refused, os.path.exists(output + ".x")])
    """

    func testPagesAreJPEGsOnPagesMeasuredInPoints() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        defer { stack.unbindApplication() }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_pillow_pdf", Self.plugin))
        guard case let .array(stored) = await stack.waitForStored(id, "pages"), let path = stored.first?.string else { return XCTFail("no PDF") }
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(Array(stored.dropFirst()), [.string("%PDF-"), .array([.string("UnsupportedAPI"), .string("UnsupportedAPI")]), .bool(false)])
        guard let document = PDFDocument(url: URL(fileURLWithPath: path)) else { return XCTFail("not a PDF") }
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 144, height: 72))
        XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 72, height: 144))
        XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 36, height: 36))
        // The second page is the red image, edge to edge.
        guard let page = document.page(at: 1)?.pageRef, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 72, height: 144, bitsPerComponent: 8, bytesPerRow: 72 * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return XCTFail("cannot draw the page") }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 72, height: 144))
        context.drawPDFPage(page)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return XCTFail("no pixels") }
        for (x, y) in [(2, 2), (36, 72), (69, 141)] {
            let offset = (y * 72 + x) * 4
            XCTAssertEqual(Double(pixels[offset]), 200, accuracy: 12, "red at \(x),\(y)")
            XCTAssertEqual(Double(pixels[offset + 1]), 30, accuracy: 12, "green at \(x),\(y)")
        }
        await stack.remove(id)
    }
}

/// Frames of a multi-frame image are decoded one at a time on `seek`, composited as the file
/// says, and `PIL.ImageSequence` walks them; BMP, TIFF and GIF (also animated) are written.
@MainActor final class AyuWave9ImageFramesTests: XCTestCase {
    /// A hand-made GIF89a, 4x4, looping forever: all red for 100 ms; then a 2x2 green block at
    /// (1, 1) for 250 ms; then one blue pixel at (0, 0) for 50 ms. Later frames are partial.
    private static let gif = "R0lGODlhBAAEAPEAAP8AAAD/AAAA/////yH/C05FVFNDQVBFMi4wAwEAAAAh+QQECgAAACwAAAAABAAEAAACCgQIECBAgAABAgUAIfkEBBkAAAAsAQABAAIAAgAAAgNMmBQAIfkEBAUAAAAsAAAAAAEAAQAAAgJUAQA7"

    private static let plugin = """
    import io
    import os
    from base_plugin import BasePlugin
    from PIL import Image, ImageSequence

    SOURCE = "GIF_PATH"


    def flatten(image):
        if image.mode in {"RGBA", "LA"} or (image.mode == "P" and "transparency" in image.info):
            rgba = image.convert("RGBA")
            background = Image.new("RGB", rgba.size, "white")
            background.paste(rgba, mask=rgba.getchannel("A"))
            return background
        return image.convert("RGB")


    def look(image):
        rgb = image.convert("RGB")
        return [list(rgb.getpixel(point)) for point in ((0, 0), (1, 1), (3, 3))]


    class FramesPlugin(BasePlugin):
        def on_plugin_load(self):
            folder = os.path.dirname(SOURCE)
            with Image.open(SOURCE) as image:
                seen = [[frame.tell(), frame.info.get("duration"), look(frame)] for frame in ImageSequence.Iterator(image)]
                self.set_setting("frames", [image.format, image.n_frames, image.is_animated, image.info.get("loop"), image.tell(), seen])
                # image -> pdf, as the converter does it
                pages = [flatten(frame.copy()) for frame in ImageSequence.Iterator(image)]
                pages[0].save(os.path.join(folder, "frames.pdf"), "PDF", save_all=True, append_images=pages[1:], resolution=150.0)
                try:
                    image.seek(3)
                    beyond = "sought"
                except EOFError:
                    beyond = "EOFError"
                image.seek(1)
                copies = ImageSequence.all_frames(image)
                position = image.tell()
            written = []
            for name, kind in (("one.bmp", "BMP"), ("one.tiff", "TIFF"), ("one.gif", "GIF")):
                path = os.path.join(folder, name)
                flatten(copies[1]).save(path, kind)
                with Image.open(path) as back:
                    written.append([back.format, list(back.size), back.n_frames, look(back)])
            try:
                copies[1].save(os.path.join(folder, "one.webp"), "WEBP", quality=90, method=4)
                webp = "written"
            except Exception as error:
                webp = getattr(error, "code", type(error).__name__)
            animated = os.path.join(folder, "again.gif")
            copies[0].save(animated, "GIF", save_all=True, append_images=copies[1:], duration=[120, 340, 60], loop=3)
            with Image.open(animated) as back:
                again = [back.n_frames, back.info.get("loop"), [[frame.info.get("duration"), look(frame)] for frame in ImageSequence.Iterator(back)]]
            with open(SOURCE, "rb") as stream:
                held = Image.open(io.BytesIO(stream.read()))
            held.seek(2)
            self.set_setting("written", [beyond, position, len(copies), written, webp, again, look(held), held.tell()])
    """

    func testFramesAreSoughtCompositedIteratedAndWrittenBack() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-frames-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("three.gif")
        try XCTUnwrap(Data(base64Encoded: Self.gif)).write(to: source)
        defer {
            stack.unbindApplication()
            try? FileManager.default.removeItem(at: folder)
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_frames", Self.plugin.replacingOccurrences(of: "GIF_PATH", with: source.path)))
        func rgb(_ r: Int64, _ g: Int64, _ b: Int64) -> AyuBridgeValue { .array([.integer(r), .integer(g), .integer(b)]) }
        let red = rgb(255, 0, 0), green = rgb(0, 255, 0), blue = rgb(0, 0, 255)
        // Each frame is the whole picture so far: the partial frames are drawn over the ones before.
        let first: AyuBridgeValue = .array([red, red, red]), second: AyuBridgeValue = .array([red, green, red]), third: AyuBridgeValue = .array([blue, green, red])
        let frames = await stack.waitForStored(id, "frames")
        XCTAssertEqual(frames, .array([.string("GIF"), .integer(3), .bool(true), .integer(0), .integer(2), .array([
            .array([.integer(0), .integer(100), first]), .array([.integer(1), .integer(250), second]), .array([.integer(2), .integer(50), third]),
        ])]))
        let written = await stack.waitForStored(id, "written")
        guard case let .array(values) = written, values.count == 8 else { return XCTFail("\(written)") }
        XCTAssertEqual(Array(values.prefix(3)), [.string("EOFError"), .integer(1), .integer(3)])
        let size: AyuBridgeValue = .array([.integer(4), .integer(4)])
        XCTAssertEqual(values[3], .array([
            .array([.string("BMP"), size, .integer(1), second]), .array([.string("TIFF"), size, .integer(1), second]), .array([.string("GIF"), size, .integer(1), second]),
        ]))
        // WebP is written only where the system has an encoder; otherwise the save is refused, never faked.
        XCTAssertEqual(values[4], .string(AyuBridgeImageCodec.canEncode("WEBP") ? "written" : "UNSUPPORTED_API"))
        XCTAssertEqual(values[5], .array([.integer(3), .integer(3), .array([
            .array([.integer(120), first]), .array([.integer(340), second]), .array([.integer(60), third]),
        ])]))
        XCTAssertEqual(Array(values.suffix(2)), [third, .integer(2)])
        guard let document = PDFDocument(url: folder.appendingPathComponent("frames.pdf")) else { return XCTFail("image -> pdf wrote no PDF") }
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox).width ?? 0, 4 * 72.0 / 150, accuracy: 0.001)
        await stack.remove(id)
    }
}

/// Animated drawables: one shared file per plugin, a decoder per running drawable, frames timed
/// by a clock the test steps by hand, and nothing left after a drawable ends or the plugin goes.
@MainActor final class AyuWave9AnimatedImageTests: XCTestCase {
    /// The hand-made GIF of `AyuWave9ImageFramesTests`: red 100 ms, a green block 250 ms, a blue pixel 50 ms; loops forever.
    static let gif = "R0lGODlhBAAEAPEAAP8AAAD/AAAA/////yH/C05FVFNDQVBFMi4wAwEAAAAh+QQECgAAACwAAAAABAAEAAACCgQIECBAgAABAgUAIfkEBBkAAAAsAQABAAIAAgAAAgNMmBQAIfkEBAUAAAAsAAAAAAEAAQAAAgJUAQA7"

    private final class Screen: AyuBridgeAnimationTarget {
        var frames: [Int] = []
        /// Which frame an image is: 0 all red, 1 with the green block, 2 with the blue pixel as well.
        func showAnimationFrame(_ image: CGImage) {
            var pixels = [UInt8](repeating: 0, count: 64)
            let context = CGContext(data: &pixels, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4))
            let corner = pixels[2] > 128, middle = pixels[(1 * 4 + 1) * 4 + 1] > 128
            self.frames.append(corner ? 2 : middle ? 1 : 0)
        }
    }

    func testDelaysFollowTheFileWithTheBrowsersClampAndRunsEndOnTheLastFrame() {
        XCTAssertEqual(AyuBridgeAnimationTimeline.delay(0), 0.1)
        XCTAssertEqual(AyuBridgeAnimationTimeline.delay(0.01), 0.1)
        XCTAssertEqual(AyuBridgeAnimationTimeline.delay(0.02), 0.02)
        // Android clamps GIF frames only (`adjustFrameDuration`).
        XCTAssertEqual(AyuBridgeAnimationTimeline.delay(0.01, gif: false), 0.01)
        XCTAssertEqual(AyuBridgeAnimationTimeline.delay(0, gif: false), 0)
        let timeline = AyuBridgeAnimationTimeline(delays: [0.1, 0.25, 0.05])
        func at(_ time: Double, _ repeats: Int) -> String { let position = timeline.position(elapsed: time, repeatCount: repeats); return "\(position.frame)\(position.ended ? "!" : "")" }
        XCTAssertEqual([0, 0.099, 0.1, 0.349, 0.35, 0.399, 0.4, 9].map { at($0, 0) }, ["0", "0", "1", "1", "2", "2", "2!", "2!"])
        XCTAssertEqual([0.4, 0.5, 0.79, 0.8].map { at($0, 1) }, ["0", "1", "2", "2!"])
        XCTAssertEqual([0.4, 4.05, 400.36].map { at($0, -1) }, ["0", "0", "2"])
    }

    func testDrawablesShareTheFileAreTimedByTheClockAndLeaveNothingBehind() throws {
        let service = AyuBridgeAnimatedImages()
        service.usesDisplayLink = false
        let clock = AyuTestBox(100.0)
        service.now = { clock.value }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-animation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("three.gif").path
        try XCTUnwrap(Data(base64Encoded: Self.gif)).write(to: URL(fileURLWithPath: path))
        let events = AyuTestBox<[String]>([])
        func call(_ arguments: [String: AyuBridgeValue], owner: String = "plugin") throws -> AyuBridgeValue {
            try service.perform(owner: owner, arguments: arguments) { value in
                let name = value.string ?? "?"
                return AyuBridgeNativeCallback(id: name, sink: { _ in events.update { $0.append(name) } })
            }
        }
        func step(_ time: Double) { clock.value = 100 + time; service.tick(); service.waitForDecoders() }
        let opened = try call(["open": .string(path)])
        XCTAssertEqual([opened["frames"], opened["width"], opened["height"], opened["repeat"], opened["duration_ms"]],
                       [.integer(3), .integer(4), .integer(4), .integer(-1), .integer(400)])
        let first = try XCTUnwrap(opened["animation"].string), second = try XCTUnwrap(try call(["open": .string(path)])["animation"].string)
        XCTAssertEqual(service.usage(owner: "plugin"), .init(animations: 2, running: 0, sources: 1, decoderBytes: 0))
        let screen = Screen(), other = Screen()
        service.attach(screen, animation: first)
        service.attach(other, animation: second)
        XCTAssertEqual(screen.frames, [0], "a view shows the first frame before the drawable starts")
        _ = try call(["animation": .string(first), "callbacks": .object(["start": .string("start"), "end": .string("end")])])
        _ = try call(["animation": .string(first), "repeat": .integer(0)])
        _ = try call(["animation": .string(first), "start": .bool(true)])
        _ = try call(["animation": .string(first), "start": .bool(true)])
        XCTAssertEqual(try call(["animation": .string(first), "running": .bool(true)]), .bool(true))
        XCTAssertEqual(service.usage(owner: "plugin"), .init(animations: 2, running: 1, sources: 1, decoderBytes: 3 * 64))
        for time in [0, 0.05, 0.1, 0.2, 0.34, 0.36, 0.39] { step(time) }
        XCTAssertEqual(screen.frames, [0, 0, 1, 2], "one hand-over per frame, however often the clock ticks")
        // The second drawable starts later and runs on its own time over the same file.
        _ = try call(["animation": .string(second), "start": .bool(true)])
        step(0.4)
        XCTAssertEqual(screen.frames.last, 2, "the last frame stays")
        XCTAssertEqual(try call(["animation": .string(first), "running": .bool(true)]), .bool(false))
        XCTAssertEqual(events.value, ["start", "end"], "once per run")
        step(0.52)
        step(0.8)
        XCTAssertEqual(other.frames, [0, 0, 1, 0], "started at 0.39 s: first frame; 0.52: the second; 0.8: it has looped")
        XCTAssertEqual(service.usage(owner: "plugin").running, 1)
        // Starting again runs it again from the first frame.
        _ = try call(["animation": .string(first), "start": .bool(true)])
        step(0.85)
        XCTAssertEqual(screen.frames.last, 0)
        _ = try call(["animation": .string(first), "stop": .bool(true)])
        XCTAssertEqual(events.value, ["start", "end", "start", "end"])
        // Quota, other owners, and unload.
        service.limits.runningPerPlugin = 1
        XCTAssertThrowsError(try call(["animation": .string(first), "start": .bool(true)])) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "RESOURCE_LIMIT") }
        XCTAssertThrowsError(try call(["animation": .string(first), "start": .bool(true)], owner: "stranger")) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "INVALID_HANDLE") }
        XCTAssertFalse(service.owns(owner: "stranger", animation: first))
        // A running drawable whose view is gone stops decoding at the next tick and is forgotten at the next open.
        service.limits.runningPerPlugin = 32
        let third = try XCTUnwrap(try call(["open": .string(path)])["animation"].string)
        var gone: Screen? = Screen()
        service.attach(try XCTUnwrap(gone), animation: third)
        _ = try call(["animation": .string(third), "start": .bool(true)])
        XCTAssertEqual(service.usage(owner: "plugin"), .init(animations: 3, running: 2, sources: 1, decoderBytes: 6 * 64))
        gone = nil
        step(0.95)
        XCTAssertEqual(service.usage(owner: "plugin").running, 1)
        let still = folder.appendingPathComponent("one.png").path
        let one = AyuBridgePixelImage(mode: .rgb, width: 2, height: 2, color: [1, 2, 3])
        try AyuBridgeImageCodec.encode(one, format: "PNG", quality: 75).write(to: URL(fileURLWithPath: still))
        XCTAssertEqual(service.usage(owner: "plugin").animations, 3)
        XCTAssertEqual(try call(["open": .string(path)])["frames"], .integer(3))
        XCTAssertEqual(service.usage(owner: "plugin").animations, 3, "the drawable without views made room for the new one")
        XCTAssertEqual(try call(["open": .string(still)]), .object(["frames": .integer(1), "width": .integer(2), "height": .integer(2)]))
        service.removeAll(owner: "plugin")
        XCTAssertEqual(service.usage(owner: "plugin"), .init(animations: 0, running: 0, sources: 0, decoderBytes: 0))
        let shown = screen.frames.count
        step(1.5)
        XCTAssertEqual(screen.frames.count, shown, "nothing is shown after the plugin is gone")
    }

    private static let plugin = """
    import os
    from base_plugin import BasePlugin
    from client_utils import get_last_fragment
    from hook_utils import find_class

    ImageView = find_class("android.widget.ImageView")
    File = find_class("java.io.File")
    try:
        ImageDecoder = find_class("android.graphics.ImageDecoder")
    except:
        ImageDecoder = None


    class TomatoPlugin(BasePlugin):
        def on_plugin_load(self):
            activity = get_last_fragment().getParentActivity()
            seen = []
            for name in ("three.gif", "three.gif", "one.png"):
                image = ImageView(activity)
                source = ImageDecoder.createSource(File(os.path.join("FOLDER", name)))
                drawable = ImageDecoder.decodeDrawable(source)
                if hasattr(drawable, 'setRepeatCount'):
                    drawable.setRepeatCount(0)
                image.setImageDrawable(drawable)
                running = None
                if hasattr(drawable, 'start'):
                    drawable.start()
                    running = drawable.isRunning()
                seen.append([type(drawable).__name__, drawable.getIntrinsicWidth(), drawable.getIntrinsicHeight(), running])
            self.views = seen
            self.set_setting("seen", seen)
    """

    func testThePluginsFlowDecodesSetsAndStartsADrawablePerView() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-tomato-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(Data(base64Encoded: Self.gif)).write(to: folder.appendingPathComponent("three.gif"))
        let one = AyuBridgePixelImage(mode: .rgb, width: 2, height: 2, color: [1, 2, 3])
        try AyuBridgeImageCodec.encode(one, format: "PNG", quality: 75).write(to: folder.appendingPathComponent("one.png"))
        defer {
            stack.unbindApplication()
            try? FileManager.default.removeItem(at: folder)
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_tomato", Self.plugin.replacingOccurrences(of: "FOLDER", with: folder.path)))
        let seen = await stack.waitForStored(id, "seen")
        let animated: AyuBridgeValue = .array([.string("AnimatedImageDrawable"), .integer(4), .integer(4), .bool(true)])
        XCTAssertEqual(seen, .array([animated, animated, .array([.string("BitmapDrawable"), .integer(2), .integer(2), .null])]))
        let usage = AyuBridgeAnimatedImages.shared.usage(owner: id)
        XCTAssertEqual([usage.animations, usage.sources], [2, 1], "two drawables over one decoded file")
        // Each run is 0.4 s on the real clock and then frees its decoder.
        let deadline = Date().addingTimeInterval(5)
        while AyuBridgeAnimatedImages.shared.usage(owner: id).running > 0, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(AyuBridgeAnimatedImages.shared.usage(owner: id).running, 0)
        await stack.remove(id)
        XCTAssertEqual(AyuBridgeAnimatedImages.shared.usage(owner: id), .init(animations: 0, running: 0, sources: 0, decoderBytes: 0))
    }
}

/// Android's system font files (`/system/fonts/Roboto-Bold.ttf`) do not exist on iOS: a path that
/// names one loads the system font in that face's weight and slant, any other missing path raises.
@MainActor final class AyuWave9AndroidSystemFontTests: XCTestCase {
    private static let plugin = """
    from base_plugin import BasePlugin
    from PIL import Image, ImageDraw, ImageFont


    class FontsPlugin(BasePlugin):
        def on_plugin_load(self):
            text = "Demotivator 123"
            faces = {}
            for name in ("Roboto-Regular", "Roboto-Bold", "Roboto-Italic", "Roboto-Light", "DroidSans-Bold"):
                font = ImageFont.truetype("/system/fonts/" + name + ".ttf", 48)
                faces[name] = [font.getlength(text), font.getmetrics()[0], font.size]
            small = ImageFont.truetype("/system/fonts/Roboto-Bold.ttf", 24).getlength(text)
            default = ImageFont.load_default(48).getlength(text)
            refused = []
            for path in ("/system/fonts/NoSuchFont.ttf", "/system/fonts/sub/Roboto-Bold.ttf", "/other/Roboto-Bold.ttf", "Roboto-Bold.ttf"):
                try:
                    ImageFont.truetype(path, 48)
                    refused.append("loaded")
                except OSError as error:
                    refused.append(str(error))
            canvas = Image.new("RGB", (600, 80), "black")
            ImageDraw.Draw(canvas).text((4, 4), text, fill="white", font=ImageFont.truetype("/system/fonts/Roboto-Bold.ttf", 48))
            lit = sum(1 for x in range(0, 600, 3) for y in range(0, 80, 3) if canvas.getpixel((x, y))[0] > 128)
            self.set_setting("fonts", [faces, small, default, refused, lit])
    """

    func testAKnownAndroidFontFileIsTheSystemFontInThatWeightAndAnUnknownPathRaises() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        defer { stack.unbindApplication() }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_android_fonts", Self.plugin))
        let fonts = await stack.waitForStored(id, "fonts")
        // The stack is shared: a plugin left enabled fails the next class's start.
        await stack.remove(id)
        guard case let .array(stored) = fonts, stored.count == 5, case let .object(faces) = stored[0] else { return XCTFail("no fonts") }
        func length(_ name: String) -> Double { faces[name]?.array?.first?.number ?? -1 }
        let regular = length("Roboto-Regular"), bold = length("Roboto-Bold")
        XCTAssertGreaterThan(regular, 200)
        XCTAssertGreaterThan(bold, regular, "the bold face is wider than the regular one")
        XCTAssertLessThan(length("Roboto-Light"), regular)
        XCTAssertEqual(length("DroidSans-Bold"), bold)
        XCTAssertNotEqual(length("Roboto-Italic"), -1)
        XCTAssertEqual(faces["Roboto-Bold"]?.array?.last?.number, 48)
        // The size scales the text, and the regular face is the plain system font.
        XCTAssertEqual((stored[1].number ?? 0) * 2, bold, accuracy: bold * 0.05)
        XCTAssertEqual(stored[2].number ?? 0, regular, accuracy: 0.01)
        XCTAssertEqual(stored[3], .array(Array(repeating: .string("cannot open resource"), count: 4)))
        XCTAssertGreaterThan(stored[4].number ?? 0, 50, "the text is drawn")
    }

    func testWeightAndSlantBelongToTheSystemFontOnly() {
        XCTAssertEqual(AyuBridgeImageFont.weightTrait(400), 0)
        XCTAssertEqual(AyuBridgeImageFont.weightTrait(700), 0.4)
        let regular = AyuBridgeImageFont.system(size: 40), bold = AyuBridgeImageFont.system(size: 40, weight: 700, italic: false)
        let italic = AyuBridgeImageFont.system(size: 40, weight: 400, italic: true)
        XCTAssertTrue(CTFontGetSymbolicTraits(bold.font).contains(.traitBold))
        XCTAssertFalse(CTFontGetSymbolicTraits(regular.font).contains(.traitBold))
        XCTAssertTrue(CTFontGetSymbolicTraits(italic.font).contains(.traitItalic))
        XCTAssertEqual(CTFontGetSize(bold.font), 40)
    }
}

/// A backend that answers every request with `nearestDc` a moment later, from another queue.
private final class AnsweringBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = ["message"]
    let requests = AyuTestBox(0)

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        self.requests.update { $0 += 1 }
        // nearestDc#8e1a1775 country:string this_dc:int nearest_dc:int.
        let answer = Data([0x75, 0x17, 0x1a, 0x8e, 2, 0x55, 0x53, 0, 2, 0, 0, 0, 4, 0, 0, 0])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { completion(.response(answer)) }
        return AyuPluginTelegramCancellation {}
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

/// A send hook that waits on an `Event` for the answer of a request it sent (songlinker's shape). On Android the
/// answer arrives on another thread; here it is a delivery queued behind the hook, and the wait takes it from the
/// interpreter queue (`_ayu_host.deliver`). The real interpreter, runtime queue, delivery queue and Telegram bridge.
@MainActor final class AyuWave9WaitingHookTests: XCTestCase {
    private static let plugin = """
    import queue
    import threading
    import time
    from base_plugin import BasePlugin, HookResult, HookStrategy
    from client_utils import run_on_ui_thread, send_request
    from org.telegram.tgnet import TLRPC


    class WaitingPlugin(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook()

        def on_send_message_hook(self, account, params):
            started = time.monotonic()
            done = threading.Event()
            answers = queue.Queue()
            seen = []

            def answered(response, error):
                seen.append(None if response is None else response.country)
                answers.put(len(seen))
                done.set()
            if params.message == "ui":
                run_on_ui_thread(done.set)
                arrived = done.wait(0.5)
            elif params.message == "two":
                send_request(TLRPC.TL_help_getNearestDc(), answered)
                send_request(TLRPC.TL_help_getNearestDc(), answered)
                try:
                    arrived = [answers.get(timeout=8), answers.get(timeout=8)]
                except queue.Empty:
                    arrived = "empty"
            else:
                send_request(TLRPC.TL_help_getNearestDc(), answered)
                arrived = done.wait(8)
            params.message = "%s %s %s" % (arrived, seen, time.monotonic() - started < 4)
            return HookResult(strategy=HookStrategy.MODIFY, params=params)
    """

    func testAHookWaitingForItsRequestAnswerGetsItAtOnceAndAUIRunnableStaysBehindIt() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let backend = AnsweringBackend()
        let bridge = AyuPluginTelegramBridge.shared
        bridge.bind(backend: backend)
        defer {
            bridge.bind(backend: nil)
            stack.unbindApplication()
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_waiting_hook", Self.plugin))
        func send(_ text: String) async -> (String?, TimeInterval) {
            var message = AyuPluginTelegramHookedMessage(peer: 77)
            message.message = text
            let started = Date()
            let decision: AyuPluginTelegramSendDecision = await withCheckedContinuation { continuation in
                bridge.interceptSendMessage(account: 0, message: message) { continuation.resume(returning: $0) }
            }
            guard case let .send(result, _) = decision else { return (nil, Date().timeIntervalSince(started)) }
            return (result.message, Date().timeIntervalSince(started))
        }
        let (answer, elapsed) = await send("ask")
        XCTAssertEqual(answer, "True ['US'] True")
        XCTAssertLessThan(elapsed, 4, "The hook ends when the answer arrives, not at its 8 s timeout")
        XCTAssertEqual(backend.requests.value, 1)

        let (two, twoElapsed) = await send("two")
        XCTAssertEqual(two, "[1, 2] ['US', 'US'] True")
        XCTAssertLessThan(twoElapsed, 4)

        // Android runs the hook on the UI thread: a runnable posted to that thread cannot run while the hook blocks it.
        let (ui, _) = await send("ui")
        XCTAssertEqual(ui, "False [] True")

        // The queue is whole afterwards: the next hook call is delivered and answered as before.
        let (again, _) = await send("ask")
        XCTAssertEqual(again, "True ['US'] True")
        await stack.remove(id)
    }
}
