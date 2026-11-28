import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Dialog windows (`ui.present` of kind `dialog`, `window.dialog.update`), the application's decor view
/// (`window.decor`), the window service's overlays (`window.overlay.*`) and `window.metrics`, against a
/// provider that records what it is asked to present and gives a plain view as the application's window.
@MainActor final class AyuBridgeWindowTests: XCTestCase {
    private final class WindowProvider: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, @unchecked Sendable {
        let dismissed = AyuTestBox<[String]>([])
        let presented = AyuTestBox<[UIViewController]>([])
        let window = AyuTestBox<UIView?>(nil)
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
        @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { self.window.value }
    }

    private nonisolated static let screen = CGSize(width: 390, height: 844)
    private let notch = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)

    private func argb(_ value: UInt32) -> AyuBridgeValue { .integer(Int64(Int32(bitPattern: value))) }

    /// A floating dialog's window as the SDK describes the default theme.
    private func attributes(_ changes: [String: AyuBridgeValue] = [:]) -> AyuBridgeValue {
        var fields: [String: AyuBridgeValue] = [
            "width": .integer(-2), "height": .integer(-2), "gravity": .integer(17), "x": .integer(0), "y": .integer(0), "inset": .integer(16),
            "background": self.argb(0xFFFF_FFFF), "corner_radius": .integer(2), "dim": .number(0.6), "alpha": .number(1),
            "status_bar_hidden": .bool(false), "navigation_hidden": .bool(false), "top": .string("safe"), "bottom": .string("safe"),
            "sides": .string("safe"), "top_band": .null, "bottom_band": .null, "keep_screen_on": .bool(false), "soft_input": .string("auto"),
            "orientation": .integer(-1),
        ]
        for (key, value) in changes { fields[key] = value }
        return .object(fields)
    }

    private func fullscreen(_ changes: [String: AyuBridgeValue] = [:]) -> AyuBridgeValue {
        var fields: [String: AyuBridgeValue] = ["width": .integer(-1), "height": .integer(-1), "inset": .integer(0), "corner_radius": .integer(0),
                                                "background": self.argb(0xFF30_3030), "dim": .number(0), "status_bar_hidden": .bool(true),
                                                "top_band": self.argb(0xFF00_0000), "bottom_band": self.argb(0xFF00_0000)]
        for (key, value) in changes { fields[key] = value }
        return self.attributes(fields)
    }

    private func callback(_ id: String) -> AyuBridgeValue { .object(["$callback": .string(id)]) }

    /// A decor view holding one coloured child of the given layout size.
    private func decor(_ host: AyuMemberTestHost, width: Int64, height: Int64, color: UInt32 = 0xFF3D_7BF5) async throws -> AyuBridgeValue {
        let decor = try await host.construct("android.widget.FrameLayout")
        let child = try await host.construct("android.view.View")
        _ = try await host.invoke(child, "setBackgroundColor", [self.argb(color)])
        _ = try await host.invoke(decor, "addView", [child, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(width), .integer(height)])])
        return decor
    }

    private func present(_ host: AyuMemberTestHost, _ provider: WindowProvider, view: AyuBridgeValue, window: AyuBridgeValue,
                         events: String = "events") async throws -> (reference: AyuBridgeValue, controller: AyuBridgeWindowDialogController) {
        let reference = try await host.call("ui.present", ["kind": .string("dialog"), "config": .object([
            "context": .null, "view": view, "window": window, "on_event": self.callback(events)])])
        XCTAssertEqual(reference["$class"], .string("org.telegram.ui.ActionBar.AlertDialog"))
        let controller = try XCTUnwrap(provider.presented.value.last as? AyuBridgeWindowDialogController)
        controller.loadViewIfNeeded()
        self.layout(controller.view)
        return (reference, controller)
    }

    private func layout(_ view: UIView, size: CGSize = AyuBridgeWindowTests.screen) {
        view.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<3 { view.setNeedsLayout(); view.layoutIfNeeded() }
    }

    private func snapshot(_ view: UIView, _ name: String) {
        guard let directory = ProcessInfo.processInfo.environment["AYU_PLUGIN_TEST_SNAPSHOT_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            // What a chat would leave behind: a light screen with a darker header.
            UIColor(white: 0.93, alpha: 1).setFill(); context.fill(view.bounds)
            UIColor(white: 0.8, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: view.bounds.width, height: 91))
            view.layer.render(in: context.cgContext)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private func makeHost() async throws -> (AyuMemberTestHost, WindowProvider) {
        let provider = WindowProvider()
        let window = UIView(frame: CGRect(origin: .zero, size: Self.screen))
        provider.window.value = window
        return (try await AyuMemberTestHost(provider: provider), provider)
    }

    // MARK: Dialogs

    func testAFloatingDialogWrapsItsContentInTheMiddleOfADimmedScreen() async throws {
        let (host, provider) = try await self.makeHost()
        let shown = try await self.present(host, provider, view: try await self.decor(host, width: 200, height: 120), window: self.attributes())
        let controller = shown.controller
        XCTAssertEqual(controller.frameView.frame, CGRect(x: 95, y: 362, width: 200, height: 120))
        XCTAssertEqual(controller.dimView.frame, controller.view.bounds)
        XCTAssertEqual(controller.dimView.alpha, 0.6, accuracy: 0.001)
        XCTAssertEqual(controller.frameView.subviews.count, 2, "the theme's background and the decor view")
        XCTAssertEqual(controller.frameView.subviews.last?.frame, CGRect(x: 0, y: 0, width: 200, height: 120))
        XCTAssertFalse(controller.prefersStatusBarHidden)
        XCTAssertTrue(controller.topBand.isHidden && controller.bottomBand.isHidden)
        XCTAssertEqual(controller.modalPresentationStyle, .overFullScreen)
        self.snapshot(controller.view, "window-dialog-floating.png")

        // MATCH_PARENT keeps the theme's 16 unit inset; a size larger than the screen is cut to it.
        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.attributes(["width": .integer(-1)])])
        self.layout(controller.view)
        XCTAssertEqual(controller.frameView.frame, CGRect(x: 16, y: 362, width: 358, height: 120))
        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.attributes(["width": .integer(5000), "height": .integer(300), "inset": .integer(0)])])
        self.layout(controller.view)
        XCTAssertEqual(controller.frameView.frame, CGRect(x: 0, y: 272, width: 390, height: 300))
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    func testGravityOffsetsAndTheAreaOfTheBarsPlaceTheWindow() async throws {
        let (host, provider) = try await self.makeHost()
        let shown = try await self.present(host, provider, view: try await self.decor(host, width: -1, height: 180),
                                           window: self.attributes(["width": .integer(-1), "gravity": .integer(80), "inset": .integer(0), "background": .null]))
        let controller = shown.controller
        XCTAssertEqual(controller.frameView.frame, CGRect(x: 0, y: 664, width: 390, height: 180), "MATCH_PARENT by WRAP_CONTENT at the bottom")
        XCTAssertEqual(controller.frameView.subviews.first?.isHidden, true, "no theme background once the plugin set one")
        self.snapshot(controller.view, "window-dialog-bottom.png")
        // The same window on a phone with a status bar and a home indicator: it stays inside them.
        XCTAssertEqual(controller.windowFrame(bounds: controller.view.bounds, safe: self.notch, keyboard: 0), CGRect(x: 0, y: 630, width: 390, height: 180))
        // The keyboard takes the bottom of a window that has nothing scrolling only by moving it (ADJUST_PAN): the frame itself stays.
        XCTAssertEqual(controller.windowFrame(bounds: controller.view.bounds, safe: self.notch, keyboard: 300), CGRect(x: 0, y: 630, width: 390, height: 180))

        for (changes, expected) in [
            (["gravity": AyuBridgeValue.integer(51), "x": .integer(20), "y": .integer(30), "width": .integer(100), "height": .integer(60)], CGRect(x: 20, y: 77, width: 100, height: 60)),
            (["gravity": .integer(85), "x": .integer(20), "y": .integer(30), "width": .integer(100), "height": .integer(60)], CGRect(x: 270, y: 720, width: 100, height: 60)),
            (["gravity": .integer(17), "x": .integer(-40), "y": .integer(50), "width": .integer(100), "height": .integer(60)], CGRect(x: 105, y: 448, width: 100, height: 60)),
            // Outside the area the window is moved back in, as Android's Gravity.applyDisplay does.
            (["gravity": .integer(51), "x": .integer(-500), "y": .integer(5000), "width": .integer(100), "height": .integer(60)], CGRect(x: 0, y: 750, width: 100, height: 60)),
            // START is left: Telegram's Android lays out left to right.
            (["gravity": .integer(0x0080_0003 | 48), "width": .integer(100), "height": .integer(60)], CGRect(x: 0, y: 47, width: 100, height: 60)),
            // ADJUST_RESIZE: the area ends at the keyboard.
            (["gravity": .integer(80), "width": .integer(-1), "height": .integer(-1), "soft_input": .string("resize")], CGRect(x: 0, y: 47, width: 390, height: 497)),
            // The window may use the home indicator's strip, and the status bar's.
            (["width": .integer(-1), "height": .integer(-1), "bottom": .string("edge")], CGRect(x: 0, y: 47, width: 390, height: 797)),
            (["width": .integer(-1), "height": .integer(-1), "bottom": .string("edge"), "top": .string("edge")], CGRect(x: 0, y: 0, width: 390, height: 844)),
        ] as [([String: AyuBridgeValue], CGRect)] {
            var fields = changes
            fields["inset"] = .integer(0)
            controller.update(try AyuBridgeWindowAttributes(self.attributes(fields)))
            XCTAssertEqual(controller.windowFrame(bounds: controller.view.bounds, safe: self.notch, keyboard: fields["soft_input"] == nil ? 0 : 300), expected, "\(changes)")
        }
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    func testAFullscreenDialogHidesTheStatusBarAndLetterboxesInBlack() async throws {
        let (host, provider) = try await self.makeHost()
        let view = try await self.decor(host, width: -1, height: -1, color: 0xFF70_C5CE)
        let shown = try await self.present(host, provider, view: view, window: self.fullscreen(["bottom": .string("edge"), "navigation_hidden": .bool(true), "orientation": .integer(0)]))
        let controller = shown.controller
        XCTAssertTrue(controller.prefersStatusBarHidden)
        XCTAssertTrue(controller.prefersHomeIndicatorAutoHidden)
        XCTAssertEqual(controller.supportedInterfaceOrientations, .landscapeRight)
        XCTAssertTrue(controller.modalPresentationCapturesStatusBarAppearance)
        XCTAssertEqual(controller.frameView.frame, controller.view.bounds, "no safe area in the test runner: the window covers the screen")
        XCTAssertEqual(controller.dimView.alpha, 0)
        XCTAssertFalse(controller.topBand.isHidden)
        XCTAssertEqual(controller.topBand.backgroundColor, AyuBridgeWindowAttributes.color(0xFF00_0000))
        // With a display cutout the window starts below it and reaches the bottom edge.
        XCTAssertEqual(controller.windowFrame(bounds: controller.view.bounds, safe: self.notch, keyboard: 0), CGRect(x: 0, y: 47, width: 390, height: 797))
        self.snapshot(controller.view, "window-dialog-fullscreen.png")

        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.fullscreen(["status_bar_hidden": .bool(false), "orientation": .integer(1), "alpha": .number(0.5)])])
        XCTAssertFalse(controller.prefersStatusBarHidden)
        XCTAssertEqual(controller.supportedInterfaceOrientations, .portrait)
        XCTAssertEqual(controller.frameView.alpha, 0.5, accuracy: 0.001)
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    func testAWebViewFillsAFullscreenDialogAndLoadsItsPage() async throws {
        let (host, provider) = try await self.makeHost()
        let decor = try await host.construct("android.widget.FrameLayout")
        let layout = try await host.construct("android.widget.FrameLayout")
        let web = try await host.construct("android.webkit.WebView", [.null])
        _ = try await host.invoke(web, "setWebSource", [self.callback("web")])
        _ = try await host.invoke(layout, "addView", [web, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(-1)])])
        _ = try await host.invoke(decor, "addView", [layout, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(-1)])])
        let shown = try await self.present(host, provider, view: decor, window: self.fullscreen(["bottom": .string("edge")]))
        _ = try await host.invoke(web, "loadDataWithBaseURL", [.null, .string("<html><body style='background:#70c5ce'>game</body></html>"), .string("text/html"), .string("UTF-8"), .null])
        self.layout(shown.controller.view)
        let engine = try XCTUnwrap(AyuBridgeWebView.liveViews(owner: "alpha").first)
        let page = try XCTUnwrap(engine.webView)
        XCTAssertTrue(page.isDescendant(of: shown.controller.frameView), "the page is inside the dialog's window")
        XCTAssertEqual(page.convert(page.bounds, to: shown.controller.view), shown.controller.view.bounds, "and covers the screen")
        ayuExpect(try await host.invoke(web, "getWidth"), .integer(390))
        ayuExpect(try await host.invoke(web, "getHeight"), .integer(844))
        // Dismissed, the views are the plugin's again: the same page can be shown in another dialog.
        shown.controller.dismiss(animated: false)
        let again = try await self.present(host, provider, view: decor, window: self.fullscreen(), events: "again")
        XCTAssertTrue(page.isDescendant(of: again.controller.frameView))
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    func testTheHostReportsBackOutsideAndClosedAndNeverClosesByItself() async throws {
        let (host, provider) = try await self.makeHost()
        let view = try await self.decor(host, width: 200, height: 120)
        let shown = try await self.present(host, provider, view: view, window: self.attributes())
        let controller = shown.controller
        XCTAssertTrue(controller.accessibilityPerformEscape())
        let tap = try XCTUnwrap(controller.dimView.gestureRecognizers?.first as? UITapGestureRecognizer)
        XCTAssertNotNil(tap)
        controller.onEvent?("outside")
        var delivered = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(delivered.map(\.id), ["events", "events"])
        XCTAssertEqual(delivered.map(\.arguments), [[.string("back")], [.string("outside")]])
        XCTAssertFalse(controller.isLeaving, "the plugin decides what a back gesture or an outside touch does")
        XCTAssertTrue(provider.dismissed.value.isEmpty)
        XCTAssertNotNil((controller.view.gestureRecognizers ?? []).first { $0 is UIScreenEdgePanGestureRecognizer })

        // The view is the dialog's while it is shown, and free again once the dialog is gone.
        let again = await host.failure { try await host.call("ui.present", ["kind": .string("dialog"), "config": .object([
            "context": .null, "view": view, "window": self.attributes(), "on_event": self.callback("other")])]) }
        XCTAssertEqual(again, "INVALID_STATE")
        controller.dismiss(animated: false)
        delivered = await host.deliveredCallbacks(count: 3)
        XCTAssertEqual(delivered.last?.arguments, [.string("closed")])
        XCTAssertEqual(provider.dismissed.value.count, 2, "the refused presentation and the closed dialog give their tokens back")
        XCTAssertTrue(controller.isLeaving)
        XCTAssertFalse(controller.accessibilityPerformEscape())
        // An update of a dialog that left is accepted and changes nothing.
        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.attributes()])
        let second = try await self.present(host, provider, view: view, window: self.attributes(), events: "second")
        XCTAssertFalse(second.controller === controller)
        XCTAssertEqual(second.controller.frameView.frame.size, CGSize(width: 200, height: 120))
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    func testADialogKeepsTheScreenOnWhileItIsOnScreen() async throws {
        let saved = AyuBridgeScreenWake.environment
        defer { AyuBridgeScreenWake.environment = saved }
        let disabled = AyuTestBox<[Bool]>([])
        AyuBridgeScreenWake.environment = .init(isDisabled: { disabled.value.last ?? false }, setDisabled: { value in disabled.update { $0.append(value) } })
        let (host, provider) = try await self.makeHost()
        let shown = try await self.present(host, provider, view: try await self.decor(host, width: 200, height: 120), window: self.attributes(["keep_screen_on": .bool(true)]))
        XCTAssertEqual(disabled.value, [], "not before the window is on screen")
        shown.controller.viewDidAppear(false)
        XCTAssertEqual(disabled.value, [true])
        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.attributes()])
        XCTAssertEqual(disabled.value, [true, false])
        _ = try await host.call("window.dialog.update", ["dialog": shown.reference, "window": self.attributes(["keep_screen_on": .bool(true)])])
        // The activity's flag holds the timer on its own account.
        _ = try await host.call("window.keep_screen_on", ["on": .bool(true)])
        shown.controller.dismiss(animated: false)
        XCTAssertEqual(disabled.value, [true, false, true], "the activity's flag still holds")
        XCTAssertTrue(AyuBridgeScreenWake.isHeld)
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
        XCTAssertEqual(disabled.value, [true, false, true, false], "released with the plugin, back to the application's value")
        XCTAssertFalse(AyuBridgeScreenWake.isHeld)
    }

    func testMalformedDialogsAreRefused() async throws {
        let (host, provider) = try await self.makeHost()
        let view = try await self.decor(host, width: 10, height: 10)
        func present(_ config: [String: AyuBridgeValue]) async -> String? {
            await host.failure { try await host.call("ui.present", ["kind": .string("dialog"), "config": .object(config)]) }
        }
        let base: [String: AyuBridgeValue] = ["context": .null, "view": view, "window": self.attributes(), "on_event": self.callback("events")]
        var missing = base; missing["on_event"] = nil
        var extra = base; extra["title"] = .string("T")
        let unsupportedMissing = await present(missing), unsupportedExtra = await present(extra)
        XCTAssertEqual([unsupportedMissing, unsupportedExtra], ["UNSUPPORTED_API", "UNSUPPORTED_API"])
        for changes in [["width": AyuBridgeValue.integer(-3)], ["dim": .number(2)], ["top": .string("middle")], ["orientation": .integer(9)],
                        ["soft_input": .string("visible")], ["gravity": .integer(-1)], ["background": .string("red")], ["keep_screen_on": .integer(1)]] as [[String: AyuBridgeValue]] {
            var config = base; config["window"] = self.attributes(changes)
            let code = await present(config)
            XCTAssertEqual(code, "INVALID_ARGUMENTS", "\(changes)")
        }
        var partial = base; partial["window"] = .object(["width": .integer(1)])
        let code = await present(partial)
        XCTAssertEqual(code, "INVALID_ARGUMENTS")
        XCTAssertTrue(provider.presented.value.isEmpty)
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    // MARK: The application's window

    func testTheDecorViewPutsPluginViewsOverTheApplicationAndLetsTouchesThrough() async throws {
        let (host, provider) = try await self.makeHost()
        let window = try XCTUnwrap(provider.window.value)
        let underneath = UIButton(frame: window.bounds)
        window.addSubview(underneath)

        let decor = try await host.call("window.decor")
        XCTAssertEqual(decor["$class"], .string("android.widget.FrameLayout"))
        let again = try await host.call("window.decor")
        XCTAssertEqual(again, decor, "one decor view per plugin")
        let container = try XCTUnwrap(AyuBridgeOverlayContainer.existing(in: window))
        XCTAssertTrue(window.subviews.last === container, "above the application's views")
        ayuExpect(try await host.invoke(decor, "getWidth"), .integer(390))
        ayuExpect(try await host.invoke(decor, "getHeight"), .integer(844))
        ayuExpect(try await host.invoke(decor, "isAttachedToWindow"), .bool(false))

        // A clickable card in the middle and a passive label at the top.
        let card = try await host.construct("android.widget.FrameLayout")
        _ = try await host.invoke(card, "setBackgroundColor", [self.argb(0xFF22_AA66)])
        _ = try await host.invoke(card, "setClickable", [.bool(true)])
        let params = try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(310), .integer(200)])
        _ = try await host.call("java.set_field", ["target": params, "name": .string("gravity"), "value": .integer(17)])
        _ = try await host.invoke(decor, "addView", [card, params])
        let label = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(label, "setText", [.string("Overlay")])
        _ = try await host.invoke(label, "setBackgroundColor", [self.argb(0xCC00_0000)])
        _ = try await host.invoke(label, "setTextColor", [self.argb(0xFFFF_FFFF)])
        _ = try await host.invoke(label, "setPadding", [.integer(12), .integer(8), .integer(12), .integer(8)])
        _ = try await host.invoke(decor, "addView", [label, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-2), .integer(-2)])])
        try await host.flush(decor)
        self.layout(window)
        ayuExpect(try await host.invoke(decor, "getChildCount"), .integer(2))
        ayuExpect(try await host.invoke(card, "getWidth"), .integer(310))

        let middle = window.hitTest(CGPoint(x: 195, y: 422), with: nil)
        XCTAssertTrue(middle is AyuBridgeView, "the clickable card takes its touches")
        XCTAssertEqual(middle.map { $0.convert($0.bounds, to: window) }, CGRect(x: 40, y: 322, width: 310, height: 200))
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 700), with: nil) === underneath, "outside the plugin's views the application is touched")
        XCTAssertTrue(window.hitTest(CGPoint(x: 10, y: 10), with: nil) === underneath, "a passive view lets the touch through, as on Android")
        self.snapshot(window, "window-decor-overlay.png")

        _ = try await host.invoke(decor, "removeView", [card])
        try await host.flush(decor)
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 422), with: nil) === underneath)
        // The decor root is the host's: it cannot be given another parent or released into a dialog.
        let other = try await host.construct("android.widget.FrameLayout")
        let adopted = await host.failure { try await host.invoke(other, "addView", [decor]) }
        XCTAssertNotNil(adopted)

        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
        XCTAssertNil(AyuBridgeOverlayContainer.existing(in: window), "the plugin's overlay leaves with it")
        XCTAssertTrue(window.subviews.last === underneath)
    }

    func testNoWindowAndNoOverlayHost() async throws {
        let (host, provider) = try await self.makeHost()
        provider.window.value = nil
        for operation in ["window.decor", "window.metrics"] {
            let code = await host.failure { try await host.call(operation) }
            XCTAssertEqual(code, "SCREEN_UNAVAILABLE", operation)
        }
        let view = try await host.construct("android.view.View")
        let params = self.overlay([:])
        let added = await host.failure { try await host.call("window.overlay.add", ["view": view, "params": params]) }
        XCTAssertEqual(added, "SCREEN_UNAVAILABLE")
        // The view stays the plugin's to use elsewhere.
        let frame = try await host.construct("android.widget.FrameLayout")
        _ = try await host.invoke(frame, "addView", [view])
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])

        // A host whose provider gives no application window declares none of the window operations.
        let plain = try await AyuMemberTestHost()
        let capabilities = try await plain.call("runtime.capabilities", pluginID: "$runtime")
        let operations = Set((capabilities["operations"].array ?? []).compactMap(\.string))
        XCTAssertTrue(operations.isDisjoint(with: AyuBridgeWindowOperations.operations))
        XCTAssertTrue(operations.isSuperset(of: AyuBridgeAudio.operations))
        let refused = await plain.failure { try await plain.call("window.metrics") }
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        let declared = try await host.call("runtime.capabilities", pluginID: "$runtime")
        XCTAssertTrue(Set((declared["operations"].array ?? []).compactMap(\.string)).isSuperset(of: AyuBridgeWindowOperations.operations))
    }

    func testMetricsDescribeTheApplicationsWindow() async throws {
        let (host, _) = try await self.makeHost()
        let metrics = try await host.call("window.metrics")
        XCTAssertEqual(Set(metrics.object?.keys.map { $0 } ?? []), ["width", "height", "insets", "visible", "rotation", "refresh_rate", "density", "font_scale"])
        XCTAssertEqual(metrics["width"], .integer(390))
        XCTAssertEqual(metrics["height"], .integer(844))
        XCTAssertEqual(metrics["insets"], .array([.integer(0), .integer(0), .integer(0), .integer(0)]))
        XCTAssertEqual(metrics["visible"], .array([.integer(0), .integer(0), .integer(390), .integer(844)]))
        XCTAssertEqual(metrics["rotation"], .integer(0))
        XCTAssertEqual(metrics["refresh_rate"].number, 60)
        // The unit model: a pixel is a point, whatever the scale of this Mac's screen is.
        XCTAssertEqual(metrics["density"].number, 1)
        XCTAssertEqual(metrics["font_scale"].number, AyuBridgeDisplayUnits.fontScale(UIView().traitCollection))
        let extra = await host.failure { try await host.call("window.metrics", ["display": .integer(1)]) }
        XCTAssertEqual(extra, "INVALID_ARGUMENTS")
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    // MARK: Overlays of the window service

    private func overlay(_ changes: [String: AyuBridgeValue]) -> AyuBridgeValue {
        var fields: [String: AyuBridgeValue] = ["width": .integer(-2), "height": .integer(-2), "gravity": .integer(51), "x": .integer(0), "y": .integer(0),
                                                "alpha": .number(1), "touchable": .bool(true), "modal": .bool(false), "in_screen": .bool(true),
                                                "clamp": .bool(true), "keep_screen_on": .bool(false)]
        for (key, value) in changes { fields[key] = value }
        return .object(fields)
    }

    func testOverlayViewsArePlacedByTheirWindowParameters() async throws {
        let (host, provider) = try await self.makeHost()
        let window = try XCTUnwrap(provider.window.value)
        let underneath = UIButton(frame: window.bounds)
        window.addSubview(underneath)

        // A racket: a fixed size at an offset from the top-left corner, taking touches.
        let racket = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(racket, "setBackgroundColor", [self.argb(0xFFE5_3935)])
        _ = try await host.invoke(racket, "setOnTouchListener", [try await host.proxy("android.view.View$OnTouchListener", ["onTouch": "touch"])])
        _ = try await host.call("window.overlay.add", ["view": racket, "params": self.overlay(["width": .integer(120), "height": .integer(24), "x": .integer(135), "y": .integer(760)])])
        let container = try XCTUnwrap(AyuBridgeOverlayContainer.existing(in: window))
        self.layout(window)
        XCTAssertEqual(container.overlays.map(\.frame), [CGRect(x: 135, y: 760, width: 120, height: 24)])
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 770), with: nil) is AyuBridgeView)
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 400), with: nil) === underneath)
        ayuExpect(try await host.invoke(racket, "getWidth"), .integer(120))

        // A score: as large as its text, centred at the top, never touched.
        let score = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(score, "setText", [.string("Score: 12")])
        _ = try await host.invoke(score, "setTextColor", [self.argb(0xFFFF_FFFF)])
        _ = try await host.invoke(score, "setBackgroundColor", [self.argb(0xAA00_0000)])
        _ = try await host.invoke(score, "setPadding", [.integer(10), .integer(6), .integer(10), .integer(6)])
        _ = try await host.call("window.overlay.add", ["view": score, "params": self.overlay(["gravity": .integer(49), "y": .integer(60), "touchable": .bool(false)])])
        self.layout(window)
        let scoreFrame = try XCTUnwrap(container.overlays.last?.frame)
        XCTAssertEqual(scoreFrame.midX, 195, accuracy: 1)
        XCTAssertEqual(scoreFrame.minY, 60)
        XCTAssertGreaterThan(scoreFrame.width, 40)
        XCTAssertTrue(window.hitTest(CGPoint(x: scoreFrame.midX, y: scoreFrame.midY), with: nil) === underneath, "FLAG_NOT_TOUCHABLE")
        self.snapshot(window, "window-overlays.png")

        // updateViewLayout moves it; without limits it may leave the screen, with them it is moved back.
        _ = try await host.call("window.overlay.update", ["view": racket, "params": self.overlay(["width": .integer(120), "height": .integer(24), "x": .integer(-60), "y": .integer(900), "clamp": .bool(false)])])
        XCTAssertEqual(container.overlays.first?.frame, CGRect(x: -60, y: 900, width: 120, height: 24))
        _ = try await host.call("window.overlay.update", ["view": racket, "params": self.overlay(["width": .integer(120), "height": .integer(24), "x": .integer(-60), "y": .integer(900)])])
        XCTAssertEqual(container.overlays.first?.frame, CGRect(x: 0, y: 820, width: 120, height: 24))
        // A focusable window that is not touch-modal-free keeps touches from the application.
        _ = try await host.call("window.overlay.update", ["view": racket, "params": self.overlay(["width": .integer(120), "height": .integer(24), "modal": .bool(true), "alpha": .number(0.5)])])
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 400), with: nil) === container)
        XCTAssertEqual(container.overlays.first?.alpha ?? 0, 0.5, accuracy: 0.001)

        // The same view twice, a view with a parent, and a view that is no overlay.
        let twice = await host.failure { try await host.call("window.overlay.add", ["view": racket, "params": self.overlay([:])]) }
        XCTAssertEqual(twice, "INVALID_STATE")
        let frame = try await host.construct("android.widget.FrameLayout")
        let child = try await host.construct("android.view.View")
        _ = try await host.invoke(frame, "addView", [child])
        let parented = await host.failure { try await host.call("window.overlay.add", ["view": child, "params": self.overlay([:])]) }
        XCTAssertEqual(parented, "INVALID_STATE")
        let stranger = await host.failure { try await host.call("window.overlay.remove", ["view": frame]) }
        XCTAssertEqual(stranger, "INVALID_STATE")
        let malformed = await host.failure { try await host.call("window.overlay.update", ["view": racket, "params": .object(["width": .integer(1)])]) }
        XCTAssertEqual(malformed, "INVALID_ARGUMENTS")

        _ = try await host.call("window.overlay.remove", ["view": racket])
        XCTAssertEqual(container.overlays.count, 1)
        XCTAssertTrue(window.hitTest(CGPoint(x: 195, y: 400), with: nil) === underneath)
        // Removed, the view is the plugin's again.
        _ = try await host.invoke(frame, "addView", [racket])
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
        XCTAssertNil(AyuBridgeOverlayContainer.existing(in: window))
    }

    func testOverlaysOutsideTheScreenFlagStayInsideTheBars() throws {
        var parameters = AyuBridgeOverlayParameters()
        parameters.placement.width = -1; parameters.placement.height = 50; parameters.placement.gravity = 48
        let area = CGRect(origin: .zero, size: Self.screen).inset(by: self.notch)
        XCTAssertEqual(parameters.placement.frame(in: area) { _ in .zero }, CGRect(x: 0, y: 47, width: 390, height: 50))
        parameters.placement.gravity = 80
        XCTAssertEqual(parameters.placement.frame(in: area) { _ in .zero }, CGRect(x: 0, y: 760, width: 390, height: 50))
        // WindowManager's default gravity centres a window, unlike a FrameLayout child.
        parameters.placement.gravity = 0; parameters.placement.width = -2; parameters.placement.height = -2
        XCTAssertEqual(parameters.placement.frame(in: area) { _ in CGSize(width: 99.2, height: 40) }, CGRect(x: 145, y: 408, width: 100, height: 40))
        XCTAssertThrowsError(try AyuBridgeOverlayParameters(.object(["width": .integer(1)])))
    }

    // MARK: Audio

    func testTheVolumeIsReadAndAudioFocusFollowsTheSession() throws {
        let active = AyuTestBox(true)
        let interruptions = AyuTestBox<[@Sendable (Bool) -> Void]>([])
        let audio = AyuBridgeAudio(environment: .init(volume: { 0.5 }, activate: { active.value }, observeInterruptions: { report in
            interruptions.update { $0.append(report) }
            return NSObject()
        }))
        let heard = AyuTestBox<[[AyuBridgeValue]]>([])
        let released = AyuTestBox(0)
        let listener: (AyuBridgeValue) throws -> AyuBridgeNativeCallback = { _ in
            AyuBridgeNativeCallback(id: "focus", sink: { arguments in heard.update { $0.append(arguments) } }, release: { released.update { $0 += 1 } })
        }
        XCTAssertEqual(try audio.perform("audio.volume", [:], owner: "alpha", callback: listener), .object(["volume": .number(0.5)]))
        XCTAssertThrowsError(try audio.perform("audio.volume", ["stream": .integer(3)], owner: "alpha", callback: listener))

        XCTAssertEqual(try audio.perform("audio.focus", ["gain": .bool(true), "on_change": .object(["$callback": .string("focus")])], owner: "alpha", callback: listener), .bool(true))
        XCTAssertEqual(interruptions.value.count, 1)
        interruptions.value[0](true)
        interruptions.value[0](false)
        XCTAssertEqual(heard.value, [[.integer(-2)], [.integer(1)]], "a transient loss, then the gain")
        // Abandoned, the listener hears nothing more and its callback is released.
        XCTAssertEqual(try audio.perform("audio.focus", ["gain": .bool(false)], owner: "alpha", callback: listener), .bool(true))
        interruptions.value[0](true)
        XCTAssertEqual(heard.value.count, 2)
        XCTAssertEqual(released.value, 1)
        // A session the system refuses to activate grants nothing.
        active.value = false
        XCTAssertEqual(try audio.perform("audio.focus", ["gain": .bool(true), "on_change": .object(["$callback": .string("focus")])], owner: "alpha", callback: listener), .bool(false))
        XCTAssertEqual(released.value, 2)
        XCTAssertThrowsError(try audio.perform("audio.focus", ["gain": .bool(false), "on_change": .null], owner: "alpha", callback: listener))
        XCTAssertThrowsError(try audio.perform("audio.focus", ["gain": .integer(1)], owner: "alpha", callback: listener))
    }
}
