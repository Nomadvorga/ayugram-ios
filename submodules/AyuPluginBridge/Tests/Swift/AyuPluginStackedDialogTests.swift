import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Android stacks dialogs. The runner has no window, so the rules are driven with plain nodes standing for
/// presented controllers, and the dialog classes are asked directly for what each rule needs of them.
@MainActor final class AyuPluginStackedDialogTests: XCTestCase {
    private final class Node: AyuPluginPresentationNode {
        let name: String
        var standing: AyuPluginModalStack.Standing
        var presented: Node?
        init(_ name: String, _ standing: AyuPluginModalStack.Standing = .foreign) { self.name = name; self.standing = standing }
        var presentedNode: (any AyuPluginPresentationNode)? { self.presented }
        /// `self` presents each of `chain` in turn.
        @discardableResult func presenting(_ chain: Node...) -> Node {
            var node = self
            for next in chain { node.presented = next; node = next }
            return self
        }
    }

    private func decide(base: Node, windowRoot: Node? = nil) -> String {
        switch AyuPluginModalStack.decide(base: base, windowRoot: windowRoot, standing: { ($0 as! Node).standing }) {
        case let .present(from): return "present from " + (from as! Node).name
        case .wait: return "wait"
        case .refuse: return "refuse"
        }
    }

    private func top(base: Node, windowRoot: Node? = nil) -> String? {
        (AyuPluginModalStack.top(base: base, windowRoot: windowRoot, standing: { ($0 as! Node).standing }) as? Node)?.name
    }

    private func ghost(_ node: Node) -> Bool {
        AyuPluginModalStack.closesAsGhost(node, standing: { ($0 as! Node).standing })
    }

    func testANewDialogGoesOverTheTopmostDialogInOrder() {
        let screen = Node("screen")
        XCTAssertEqual(self.decide(base: screen), "present from screen")
        XCTAssertNil(self.top(base: screen), "A bulletin of a bare screen is drawn in the screen")

        // A picker, the board over it, a confirmation over the board: each new one hangs on the last.
        let picker = Node("picker", .modal), board = Node("board", .modal), confirm = Node("confirm", .modal)
        screen.presenting(picker)
        XCTAssertEqual(self.decide(base: screen), "present from picker")
        screen.presenting(picker, board)
        XCTAssertEqual(self.decide(base: screen), "present from board")
        screen.presenting(picker, board, confirm)
        XCTAssertEqual(self.decide(base: screen), "present from confirm")
        XCTAssertEqual(self.top(base: screen), "confirm", "Bulletins and toasts are above every dialog")
    }

    func testTelegramScreensPresentThroughTheirWindowRoot() {
        // `Display.ViewController.present` forwards to the window's root controller: the screen itself reports
        // nothing presented while a dialog hangs on the root.
        let chat = Node("chat"), root = Node("root")
        XCTAssertEqual(self.decide(base: chat, windowRoot: root), "present from chat")
        let board = Node("board", .modal)
        root.presenting(board)
        XCTAssertEqual(self.decide(base: chat, windowRoot: root), "present from board")
        XCTAssertEqual(self.top(base: chat, windowRoot: root), "board")
        // Something of the application on the root (a system share sheet): refused, never presented under it.
        root.presenting(Node("share sheet", .foreign))
        XCTAssertEqual(self.decide(base: chat, windowRoot: root), "refuse")
        XCTAssertNil(self.top(base: chat, windowRoot: root))
        // The screen's own chain wins when it presents something itself (the plugin manager's screen does).
        let manager = Node("manager"), settings = Node("settings", .hostScreen)
        manager.presenting(settings)
        root.presented = nil
        XCTAssertEqual(self.decide(base: manager, windowRoot: root), "present from settings")
    }

    func testPluginSettingsAreAScreenDialogsAndBulletinsGoOver() {
        // The settings modal of the plugin manager: Android shows settings as a fragment, so a row's dialog,
        // sheet and bulletin appear over them.
        let manager = Node("manager"), settings = Node("settings", .hostScreen)
        manager.presenting(settings)
        XCTAssertEqual(self.decide(base: manager), "present from settings")
        XCTAssertEqual(self.top(base: manager), "settings")
        let alert = Node("alert", .modal)
        manager.presenting(settings, alert)
        XCTAssertEqual(self.decide(base: manager), "present from alert")
        XCTAssertEqual(self.top(base: manager), "alert")
        // The manager's own alert over the settings (an error, a text field) is not the bridge's.
        manager.presenting(settings, Node("manager alert", .foreign))
        XCTAssertEqual(self.decide(base: manager), "refuse")
        XCTAssertEqual(self.top(base: manager), "settings")
        // While the settings screen is still sliding in or out nothing is presented from it.
        settings.presented = nil
        settings.standing = .arriving
        XCTAssertEqual(self.decide(base: manager), "wait")
        settings.standing = .leaving
        XCTAssertEqual(self.decide(base: manager), "wait")
        XCTAssertNil(self.top(base: manager))

        XCTAssertTrue(AyuPluginApplicationBridge.isBridgeDialog(AyuPluginScreenNavigationController(rootViewController: UIViewController())),
                      "The application keeps the screen below plugin settings visible to plugins")
        XCTAssertFalse(AyuPluginApplicationBridge.isBridgeDialog(UINavigationController(rootViewController: UIViewController())))
        XCTAssertFalse(AyuPluginApplicationBridge.isBridgeDialog(UIAlertController(title: "T", message: nil, preferredStyle: .alert)))
        XCTAssertFalse(AyuPluginScreenNavigationController.closeAll(animated: false), "No settings screen is presented here")
    }

    func testADialogClosedUnderAnotherOneStaysAsAGhostUntilTheUpperOneLeft() {
        let screen = Node("screen"), board = Node("board", .modal), result = Node("result", .modal)
        screen.presenting(board, result)
        // Android removes the board and leaves the result; UIKit would remove both.
        XCTAssertTrue(self.ghost(board))
        XCTAssertFalse(self.ghost(result), "The topmost dialog is simply dismissed")
        board.standing = .ghost
        XCTAssertEqual(self.top(base: screen), "result", "A ghost is invisible: the bulletin belongs to what is above it")
        XCTAssertEqual(self.decide(base: screen), "present from result", "A new dialog still stacks over the upper one")
        // A second lower dialog closed under a ghost and a live one is a ghost too.
        let picker = Node("picker", .modal)
        screen.presenting(picker, board, result)
        XCTAssertTrue(self.ghost(picker))
        // The upper one leaves: nothing that stays hangs on the ghost any more, and until it is removed a new
        // dialog waits instead of being presented from a controller that is about to go.
        result.standing = .leaving
        XCTAssertFalse(self.ghost(board))
        XCTAssertEqual(self.decide(base: screen), "wait")
        XCTAssertEqual(self.top(base: screen), "picker")
        board.presented = nil
        XCTAssertEqual(self.decide(base: screen), "wait", "A ghost with nothing above it is on its way out")
        picker.presented = nil
        XCTAssertEqual(self.decide(base: screen), "present from picker")
        // What a dialog presented itself (the spinner's "stop loading?" prompt, a picker) goes with it.
        let spinner = Node("spinner", .modal)
        screen.presenting(spinner, Node("prompt", .foreign))
        XCTAssertFalse(self.ghost(spinner))
        // A plugin's settings opened over a dialog stay when the dialog is closed.
        screen.presenting(spinner, Node("settings", .hostScreen))
        XCTAssertTrue(self.ghost(spinner))
    }

    func testADialogWaitsForTheOneBeforeItToLeaveOrToFinishAppearing() {
        let screen = Node("screen"), first = Node("first", .leaving)
        screen.presenting(first)
        // `first.dismiss(); second.show()` in one callback: the sheet is still sliding out.
        XCTAssertEqual(self.decide(base: screen), "wait")
        XCTAssertNil(self.top(base: screen), "A leaving dialog is no place for a bulletin")
        // `first.show(); second.show()`: UIKit is still animating the first one in.
        first.standing = .arriving
        XCTAssertEqual(self.decide(base: screen), "wait")
        XCTAssertEqual(self.top(base: screen), "first", "A dialog that is appearing already takes the bulletin")
        XCTAssertTrue(self.ghost(screen), "What is appearing stays")
        first.standing = .modal
        XCTAssertEqual(self.decide(base: screen), "present from first")
        // A runaway chain is not walked for ever.
        var node = screen
        for index in 0...AyuPluginModalStack.maximumDepth { let next = Node("m\(index)", .modal); node.presented = next; node = next }
        XCTAssertEqual(self.decide(base: screen), "refuse")
    }

    func testDialogsAndBulletinsHaveTheirOwnQuotas() throws {
        let bridge = AyuPluginApplicationBridge()
        // A game stacks a picker, a board, a confirmation, a result and a spinner; eight leave room.
        var tokens: [String] = []
        for _ in 0..<AyuPluginApplicationBridge.maximumDialogsPerPlugin {
            let token = UUID().uuidString
            try bridge.reserveDialogToken(token, pluginID: "alpha")
            tokens.append(token)
        }
        XCTAssertEqual(AyuPluginApplicationBridge.maximumDialogsPerPlugin, 8)
        XCTAssertThrowsError(try bridge.reserveDialogToken(UUID().uuidString, pluginID: "alpha")) {
            XCTAssertEqual(($0 as? AyuBridgeFailure)?.code.lowercased(), "resource_limit")
        }
        XCTAssertThrowsError(try bridge.reserveDialogToken(tokens[0], pluginID: "beta"), "A token is reserved once")
        // Another plugin has its own eight; a closed dialog frees its place.
        try bridge.reserveDialogToken(UUID().uuidString, pluginID: "beta")
        bridge.dismissBridgeDialog(token: tokens[0], pluginID: "beta")
        XCTAssertThrowsError(try bridge.reserveDialogToken(UUID().uuidString, pluginID: "alpha"), "Only the owner closes its dialog")
        bridge.dismissBridgeDialog(token: tokens[0], pluginID: "alpha")
        try bridge.reserveDialogToken(UUID().uuidString, pluginID: "alpha")
        // All plugins together.
        var total = AyuPluginApplicationBridge.maximumDialogsPerPlugin + 1
        var plugin = 0
        while total < AyuPluginApplicationBridge.maximumDialogs {
            plugin += 1
            for _ in 0..<min(AyuPluginApplicationBridge.maximumDialogsPerPlugin, AyuPluginApplicationBridge.maximumDialogs - total) {
                try bridge.reserveDialogToken(UUID().uuidString, pluginID: "plugin\(plugin)")
                total += 1
            }
        }
        XCTAssertThrowsError(try bridge.reserveDialogToken(UUID().uuidString, pluginID: "last")) {
            XCTAssertEqual(($0 as? AyuBridgeFailure)?.code.lowercased(), "resource_limit")
        }
        XCTAssertGreaterThan(AyuPluginApplicationBridge.maximumBulletinsPerPlugin, AyuPluginApplicationBridge.maximumDialogsPerPlugin,
                             "A bulletin over a full stack of dialogs is not refused")
    }

    // MARK: The dialog classes

    private final class DialogProvider: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, @unchecked Sendable {
        let dismissed = AyuTestBox<[String]>([])
        let presented = AyuTestBox<[UIViewController]>([])
        let window = AyuTestBox<UIView?>(nil)
        @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { self.window.value }
        var capabilities: [String] { ["ui.present"] }
        func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
            throw AyuBridgeFailure.unsupported(operation)
        }
        func detach(pluginID: String) {}
        func reserveDialogToken(_ token: String, pluginID: String) throws {}
        @MainActor func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
            self.presented.update { $0.append(controller) }
        }
        func dismissBridgeDialog(token: String, pluginID: String) { self.dismissed.update { $0.append(token) } }
    }

    private func present(_ host: AyuMemberTestHost, kind: String = "alert", _ config: [String: AyuBridgeValue]) async throws -> AyuBridgeValue {
        try await host.call("ui.present", ["kind": .string(kind), "config": .object(config)])
    }

    func testACustomViewDialogClosedUnderAnotherOneIsGoneForItsPlugin() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let content = try await host.construct("android.widget.LinearLayout")
        _ = try await self.present(host, ["title": .string("Board"), "view": content])
        let dialog = try XCTUnwrap(provider.presented.value.first as? AyuBridgeDialogViewController)
        dialog.loadViewIfNeeded()
        XCTAssertFalse(dialog.isLeaving)
        XCTAssertEqual(provider.dismissed.value.count, 0)

        // The plugin dismisses the board while its result alert is shown over it.
        dialog.closeUnderModal()
        dialog.closeUnderModal()
        XCTAssertTrue(dialog.view.isHidden, "Nothing of it is seen while it stays as UIKit's presenter of the alert")
        XCTAssertTrue(dialog.isLeaving)
        XCTAssertEqual(provider.dismissed.value.count, 1, "The dismissal is reported once, at once")
        // Android lets the same view go into the next dialog (the board is opened again).
        _ = try await self.present(host, ["title": .string("Board again"), "view": content])
        XCTAssertEqual(provider.presented.value.count, 2)
        // Covered by an upper dialog is not gone: only a real disappearance reports.
        let second = try XCTUnwrap(provider.presented.value.last as? AyuBridgeDialogViewController)
        second.loadViewIfNeeded()
        XCTAssertEqual(provider.dismissed.value.count, 1)
    }

    func testASheetAndADialogWindowClosedUnderAnotherDialogReportOnce() async throws {
        let provider = DialogProvider()
        provider.window.value = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let host = try await AyuMemberTestHost(provider: provider)
        _ = try await self.present(host, kind: "sheet", ["title": .string("Sheet"), "on_dismiss": .object(["$callback": .string("sheet-gone")])])
        let sheet = try XCTUnwrap(provider.presented.value.first as? AyuBridgeSheetViewController)
        sheet.loadViewIfNeeded()
        sheet.closeUnderModal()
        XCTAssertTrue(sheet.isLeaving)
        // The host removes the ghost later, when what was above it left: nothing is reported twice.
        sheet.dismiss(animated: false)
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["sheet-gone"])
        XCTAssertEqual(provider.dismissed.value.count, 1)

        // Android's `Dialog`: "closed" is its dismissal (`onDismiss`), told once.
        let decor = try await host.construct("android.widget.FrameLayout")
        let attributes: [String: AyuBridgeValue] = [
            "width": .integer(-2), "height": .integer(-2), "gravity": .integer(17), "x": .integer(0), "y": .integer(0), "inset": .integer(16),
            "background": .integer(-1), "corner_radius": .integer(2), "dim": .number(0.6), "alpha": .number(1),
            "status_bar_hidden": .bool(false), "navigation_hidden": .bool(false), "top": .string("safe"), "bottom": .string("safe"),
            "sides": .string("safe"), "top_band": .null, "bottom_band": .null, "keep_screen_on": .bool(false), "soft_input": .string("auto"),
            "orientation": .integer(-1),
        ]
        _ = try await self.present(host, kind: "dialog", ["context": .null, "view": decor, "window": .object(attributes),
                                                         "on_event": .object(["$callback": .string("window-events")])])
        let window = try XCTUnwrap(provider.presented.value.last as? AyuBridgeWindowDialogController)
        window.loadViewIfNeeded()
        window.closeUnderModal()
        XCTAssertTrue(window.isLeaving)
        XCTAssertTrue(window.view.isHidden)
        window.dismiss(animated: false)
        let events = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(events.filter { $0.id == "window-events" }.map(\.arguments), [[.string("closed")]])
        // The decor view is free again: the plugin shows the same dialog once more.
        _ = try await self.present(host, kind: "dialog", ["context": .null, "view": decor, "window": .object(attributes),
                                                         "on_event": .object(["$callback": .string("window-events-2")])])
        XCTAssertEqual(provider.presented.value.count, 3)
    }

    // MARK: Cancel listener of a custom-view dialog

    func testACustomViewDialogReportsTheUsersCancel() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let reference = try await self.present(host, [
            "title": .string("Welcome"), "view": try await host.construct("android.widget.LinearLayout"),
            "negative_button": .object(["text": .string("Close"), "on_click": .object(["$callback": .string("close")])]),
            "on_cancel": .object(["$callback": .string("cancelled")]),
        ])
        XCTAssertEqual(reference["$class"], .string("org.telegram.ui.ActionBar.AlertDialog"))
        let dialog = try XCTUnwrap(provider.presented.value.first as? AyuBridgeDialogViewController)
        dialog.loadViewIfNeeded()
        XCTAssertNotNil(dialog.onCancel)
        XCTAssertEqual(dialog.view.gestureRecognizers?.count, 1, "A tap outside cancels a cancelable dialog")
        // UIKit runs this once the dialog left the screen after the outside tap.
        dialog.onCancel?()
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["cancelled"])
        XCTAssertEqual(delivered.first?.arguments, [reference], "Android's onCancel(dialog)")

        // A dialog that is not cancelable has no way out for the user, so nothing can be reported.
        _ = try await self.present(host, [
            "view": try await host.construct("android.widget.LinearLayout"), "cancelable": .bool(false),
            "on_cancel": .object(["$callback": .string("never")]),
        ])
        let locked = try XCTUnwrap(provider.presented.value.last as? AyuBridgeDialogViewController)
        locked.loadViewIfNeeded()
        XCTAssertNil(locked.view.gestureRecognizers)
        XCTAssertFalse(locked.accessibilityPerformEscape())
        // Without a listener nothing is registered; a wrong value is refused before anything is reserved.
        _ = try await self.present(host, ["view": try await host.construct("android.widget.LinearLayout"), "on_cancel": .null])
        XCTAssertNil((provider.presented.value.last as? AyuBridgeDialogViewController)?.onCancel)
        let refused = await host.failure { try await self.present(host, ["view": try await host.construct("android.widget.LinearLayout"), "on_cancel": .integer(1)]) }
        XCTAssertNotNil(refused)
        XCTAssertEqual(provider.presented.value.count, 3)
    }

    func testACustomViewDialogReportsThatItIsOnScreenOnce() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let reference = try await self.present(host, [
            "view": try await host.construct("android.widget.LinearLayout"), "on_show": .object(["$callback": .string("shown")]),
        ])
        let dialog = try XCTUnwrap(provider.presented.value.first as? AyuBridgeDialogViewController)
        dialog.loadViewIfNeeded()
        // Accepted, but not on screen yet (it may be waiting for the dialog before it): nothing is reported.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.callbacks.value.count, 0)
        XCTAssertNotNil(dialog.onShown)
        // UIKit runs this when the presentation has ended.
        dialog.viewDidAppear(true)
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["shown"])
        XCTAssertEqual(delivered.first?.arguments, [reference], "Android's onShow(dialog)")
        // Seen again when a dialog over it has left: not shown a second time.
        dialog.viewDidAppear(true)

        // A dialog that left before it was on screen was never shown.
        _ = try await self.present(host, [
            "view": try await host.construct("android.widget.LinearLayout"), "on_show": .object(["$callback": .string("never")]),
        ])
        let gone = try XCTUnwrap(provider.presented.value.last as? AyuBridgeDialogViewController)
        gone.loadViewIfNeeded()
        gone.viewDidDisappear(false)
        gone.viewDidAppear(false)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.callbacks.value.map(\.id), ["shown"])

        // Without a listener nothing is registered; a wrong value is refused before anything is reserved.
        _ = try await self.present(host, ["view": try await host.construct("android.widget.LinearLayout"), "on_show": .null])
        XCTAssertNil((provider.presented.value.last as? AyuBridgeDialogViewController)?.onShown)
        let refused = await host.failure { try await self.present(host, ["view": try await host.construct("android.widget.LinearLayout"), "on_show": .integer(1)]) }
        XCTAssertNotNil(refused)
        XCTAssertEqual(provider.presented.value.count, 3)
    }

    func testADialogTakesALongMessage() async throws {
        // A log or a summary in Cyrillic: two bytes a character. Android has no limit and the text scrolls.
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let long = String(repeating: "\u{044F}", count: 20_000)
        _ = try await self.present(host, ["message": .string(long), "view": try await host.construct("android.widget.LinearLayout")])
        XCTAssertEqual(provider.presented.value.count, 1)
        XCTAssertEqual(AyuPluginApplicationBridge.maximumAlertMessageBytes, 65_536)
        let tooLong = String(repeating: "a", count: AyuPluginApplicationBridge.maximumAlertMessageBytes + 1)
        let code = await host.failure { try await self.present(host, ["message": .string(tooLong), "view": try await host.construct("android.widget.LinearLayout")]) }
        XCTAssertEqual(code, "INVALID_ARGUMENTS")
        XCTAssertEqual(provider.presented.value.count, 1)
    }

    // MARK: A Python callable where Java takes a Runnable

    func testAPlainCallableStandsInForARunnable() async throws {
        let host = try await AyuMemberTestHost()
        let view = try await host.construct("android.widget.EditText")
        // Chaquopy converts a callable to the single-method interface; the SDK sends it as a callback reference.
        ayuExpect(try await host.invoke(view, "post", [.object(["$callback": .string("focus")])]), .bool(true))
        ayuExpect(try await host.invoke(view, "postDelayed", [.object(["$callback": .string("later")]), .integer(1)]), .bool(true))
        let runnable = try await host.proxy("java.lang.Runnable", ["run": "proxy-run"])
        ayuExpect(try await host.invoke(view, "post", [runnable]), .bool(true))
        let delivered = await host.deliveredCallbacks(count: 3)
        XCTAssertEqual(Set(delivered.map(\.id)), ["focus", "later", "proxy-run"])
        XCTAssertTrue(delivered.allSatisfy { $0.arguments.isEmpty })
        // Anything else is still refused: another interface, a view, a number.
        let listener = try await host.proxy("android.view.View$OnClickListener", ["onClick": "click"])
        for wrong in [listener, view, AyuBridgeValue.integer(1), .null] {
            let code = await host.failure { try await host.invoke(view, "post", [wrong]) }
            XCTAssertNotNil(code, "\(wrong)")
        }
        // The end action of an animation and a click listener take a callable the same way.
        let animator = try await host.invoke(view, "animate")
        _ = try await host.invoke(animator, "withEndAction", [.object(["$callback": .string("ended")])])
        _ = try await host.invoke(view, "setOnClickListener", [.object(["$callback": .string("clicked")])])
        let wrongEnd = await host.failure { try await host.invoke(animator, "withEndAction", [listener]) }
        XCTAssertNotNil(wrongEnd)
    }

    // MARK: Through the SDK and the interpreter

    /// The call shapes of the plugins this is for, through the real SDK. The runner has no window: a dialog the
    /// host accepts whole stops at the missing screen, never at a refused listener.
    func testThePluginShapesReachTheHost() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_presentation_shapes", """
        from android.widget import EditText, LinearLayout
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from org.telegram.messenger import AndroidUtilities
        from ui.alert import AlertDialogBuilder

        \(AyuEndToEnd.recorder)


        class ShapesPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                act = get_last_fragment().getParentActivity()

                def welcome():
                    builder = AlertDialogBuilder(act)
                    builder.set_title("Welcome")
                    builder.set_view(LinearLayout(act))
                    builder.set_positive_button("Continue", lambda b, which: b.dismiss())
                    builder.set_on_cancel_listener(lambda b: None)
                    builder.set_on_dismiss_listener(lambda b: None)
                    builder.show()
                self.record("welcome", welcome)

                def long_message():
                    AlertDialogBuilder(act).set_title("Log").set_message("\\u044f" * 20000).set_view(LinearLayout(act)).show()
                self.record("long_message", long_message)

                field = EditText(act)
                def focus():
                    self.set_setting("posted", "function")
                self.record("post", lambda: field.post(focus))
                self.record("post_delayed", lambda: field.postDelayed(lambda: self.set_setting("delayed", "lambda"), 5))
                self.record("ui_thread_call", lambda: AndroidUtilities.runOnUIThread(lambda: self.set_setting("ui_thread", "lambda")))
                self.record("click", lambda: field.setOnClickListener(lambda view: None))
                context = act.getApplicationContext()
                self.record("delete_database", lambda: [context.deleteDatabase("webview.db"), context.deleteDatabase("webviewCache.db")])
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("welcome").string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(stored("welcome"))")
        XCTAssertEqual(stored("long_message").string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(stored("long_message"))")
        XCTAssertEqual(stored("post"), .bool(true))
        XCTAssertEqual(stored("post_delayed"), .bool(true))
        XCTAssertEqual(stored("ui_thread_call"), .null)
        XCTAssertEqual(stored("click"), .null)
        XCTAssertEqual(stored("delete_database"), .array([.bool(false), .bool(false)]))
        let posted = await stack.waitForStored(id, "posted"), delayed = await stack.waitForStored(id, "delayed")
        let uiThread = await stack.waitForStored(id, "ui_thread")
        XCTAssertEqual([posted, delayed, uiThread], [.string("function"), .string("lambda"), .string("lambda")])
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }
}
