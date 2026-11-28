import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// The unit model ("Units" in `Python/protocol.md`): one Android pixel is one point and the density is 1, in
/// every source of a length at once. Nothing here depends on the scale of the screen the tests run on: the
/// model never reads it, and every expectation is a fixed number of points.
@MainActor
final class AyuBridgeDisplayUnitsTests: XCTestCase {
    /// An iPhone whose screen is 393 x 852 points at 3x (1179 x 2556 physical pixels, 480 dpi on Android).
    private nonisolated static let phone = CGSize(width: 393, height: 852)
    private static let utilities = "org.telegram.messenger.AndroidUtilities"

    private final class WindowProvider: AyuPluginHostProvider, AyuPluginOverlayHost, @unchecked Sendable {
        let window = AyuTestBox<UIView?>(nil)
        var capabilities: [String] { [] }
        func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
            throw AyuBridgeFailure.unsupported(operation)
        }
        func detach(pluginID: String) {}
        @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { self.window.value }
    }

    /// A host with the application's class tables and a plain view of the phone's size as its window.
    private func makeHost() async throws -> AyuMemberTestHost {
        let provider = WindowProvider()
        provider.window.value = UIView(frame: CGRect(origin: .zero, size: Self.phone))
        return try await AyuMemberTestHost(provider: provider, registry: try AyuPluginApplicationBridge().classRegistry())
    }

    // MARK: The model itself

    func testTheModelIsPointsAtADensityOfOne() {
        XCTAssertEqual(AyuBridgeDisplayUnits.density, 1)
        XCTAssertEqual(AyuBridgeDisplayUnits.dpi, 160)
        XCTAssertEqual(AyuBridgeDisplayUnits.dp(10), 10)
        XCTAssertEqual(AyuBridgeDisplayUnits.dp(10.2), 11, "Android rounds dp up")
        XCTAssertEqual(AyuBridgeDisplayUnits.dp(-4), -4)
        XCTAssertEqual(AyuBridgeDisplayUnits.dpf2(7.5), 7.5)
    }

    /// The window of a 3x phone, with a keyboard and without: points, the same on every screen scale. At a density
    /// equal to the screen scale these would read 1179 x 2556 and `dp(10)` would have to be 30.
    func testAWindowIsMeasuredInPointsOnAThreeTimesScreen() {
        let safe = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let window = AyuBridgeDisplayUnits.Window(size: Self.phone, safeArea: safe, keyboard: 0, rotation: 0, refreshRate: 120, fontScale: 1)
        XCTAssertEqual([window.width, window.height], [393, 852])
        XCTAssertEqual(window.insets, [0, 59, 0, 34])
        XCTAssertEqual(window.visible, [0, 59, 393, 818])
        XCTAssertEqual([window.screenWidthDp, window.screenHeightDp, window.densityDpi], [393, 759, 160])
        XCTAssertEqual(window.wire, .object([
            "width": .integer(393), "height": .integer(852), "insets": .array([.integer(0), .integer(59), .integer(0), .integer(34)]),
            "visible": .array([.integer(0), .integer(59), .integer(393), .integer(818)]), "rotation": .integer(0),
            "refresh_rate": .number(120), "density": .number(1), "font_scale": .number(1),
        ]))
        let typing = AyuBridgeDisplayUnits.Window(size: Self.phone, safeArea: safe, keyboard: 336, rotation: 1, refreshRate: 60, fontScale: 1.25)
        XCTAssertEqual(typing.visible, [0, 59, 393, 516])
        XCTAssertEqual(typing.wire["font_scale"].number, 1.25)
        XCTAssertEqual(typing.wire["density"].number, 1, "the font scale changes sp, never dp")
    }

    func testTextSizesFollowApplyDimension() {
        typealias Units = AyuBridgeDisplayUnits
        XCTAssertEqual(Units.textSize(unit: 0, value: 20), .pixels(20), "COMPLEX_UNIT_PX is taken as it is")
        XCTAssertEqual(Units.textSize(unit: 1, value: 20), .pixels(20))
        XCTAssertEqual(Units.textSize(unit: 2, value: 20), .scaled(20))
        XCTAssertEqual(Units.textSize(unit: 3, value: 72), .pixels(160))
        XCTAssertEqual(Units.textSize(unit: 4, value: 1), .pixels(160))
        XCTAssertEqual(Units.textSize(unit: 5, value: 25.4), .pixels(160))
        XCTAssertNil(Units.textSize(unit: 6, value: 1))
        XCTAssertNil(Units.textSize(unit: -1, value: 1))
        XCTAssertEqual(Units.pixels(.pixels(20), fontScale: 1.5), 20)
        XCTAssertEqual(Units.pixels(.scaled(20), fontScale: 1.5), 30)
        XCTAssertEqual(Units.pixels(.scaled(20), fontScale: 1), 20)
        // Dynamic Type's default size is a font scale of 1 (Mac Catalyst, where these tests run, never scales:
        // a larger size is checked on a device).
        XCTAssertEqual(Units.fontScale(UITraitCollection(preferredContentSizeCategory: .large)), 1, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(Units.fontScale(UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)), 1)
    }

    // MARK: The real host

    /// `window.metrics`, `AndroidUtilities.dp`, a full-width view, layout parameters, pixel margins and text sizes
    /// agree with one another on one host.
    func testEverySourceOfALengthAgreesOnTheHost() async throws {
        let host = try await self.makeHost()
        let metrics = try await host.call("window.metrics")
        XCTAssertEqual(metrics["width"], .integer(393))
        XCTAssertEqual(metrics["height"], .integer(852))
        XCTAssertEqual(metrics["density"].number, 1)
        let fontScale = try XCTUnwrap(metrics["font_scale"].number)

        ayuExpect(try await host.invokeStatic(Self.utilities, "dp", [.integer(10)]), .integer(10))
        ayuExpect(try await host.invokeStatic(Self.utilities, "dp", [.number(10.5)]), .integer(11))
        ayuExpect(try await host.invokeStatic(Self.utilities, "dpf2", [.number(7.5)]), .number(7.5))
        ayuExpect(try await host.invokeStatic(Self.utilities, "dpRatio"), .number(1))

        // A root as wide as the window, with a full-width row, a board sized from the display width and a cell
        // placed with a pixel margin.
        let root = try await host.construct("android.widget.FrameLayout")
        let row = try await host.construct("android.view.View")
        _ = try await host.invoke(root, "addView", [row, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(40)])])
        let width = try XCTUnwrap(metrics["width"].integer)
        let board = try await host.construct("android.widget.FrameLayout")
        _ = try await host.invoke(root, "addView", [board, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(width), .integer(width)])])
        let cell = try await host.construct("android.widget.TextView")
        let placed = try await host.call("ui.layout_params", ["kind": .string("frame"), "width": .integer(width / 8), "height": .integer(width / 8),
                                                             "margins": .array([.integer(7), .integer(9), .integer(0), .integer(0)]),
                                                             "margins_in_pixels": .bool(true)])
        _ = try await host.invoke(board, "addView", [cell, placed])
        let native = try await host.mount(root, size: Self.phone)

        ayuExpect(try await host.invoke(root, "getWidth"), .integer(393))
        ayuExpect(try await host.invoke(row, "getWidth"), metrics["width"], "a full-width view is as wide as the display metrics say")
        ayuExpect(try await host.invoke(board, "getWidth"), .integer(393))
        ayuExpect(try await host.invoke(board, "getHeight"), .integer(393))
        XCTAssertEqual(native.bridgeChildren[1].frame.width, 393, "the board is as wide as the screen, not wider")
        XCTAssertEqual(native.bridgeChildren[1].frame.maxX, native.bounds.maxX)
        // The pixel margin is 7 by 9 points: it was 7/3 by 3 on a 3x screen once.
        XCTAssertEqual(native.bridgeChildren[1].bridgeChildren[0].frame, CGRect(x: 7, y: 9, width: 49, height: 49))
        ayuExpect(try await host.invoke(cell, "getX"), .number(7))

        // Text sizes: pixels are points; the default unit is sp.
        _ = try await host.invoke(cell, "setTextSize", [.integer(0), .number(20)])
        ayuExpect(try await host.invoke(cell, "getTextSize"), .number(20))
        XCTAssertEqual((native.bridgeChildren[1].bridgeChildren[0].label?.font.pointSize).map(Double.init), 20)
        _ = try await host.invoke(cell, "setTextSize", [.integer(1), .number(20)])
        ayuExpect(try await host.invoke(cell, "getTextSize"), .number(20))
        _ = try await host.invoke(cell, "setTextSize", [.number(20)])
        let scaled = try await host.invoke(cell, "getTextSize")
        XCTAssertEqual(scaled.number ?? 0, 20 * fontScale, accuracy: 0.001, "setTextSize(size) is sp: applyDimension(SP, size, metrics)")
        _ = try await host.invoke(cell, "setTextSize", [.integer(2), .number(20)])
        ayuExpect(try await host.invoke(cell, "getTextSize"), scaled)
        // A chess piece sized to its cell, as `setTextSize(COMPLEX_UNIT_PX, cell * 0.72)`.
        _ = try await host.invoke(cell, "setTextSize", [.integer(0), .number(49 * 0.72)])
        let piece = try await host.invoke(cell, "getTextSize")
        XCTAssertEqual(piece.number ?? 0, 35.28, accuracy: 0.001)
        XCTAssertLessThan(piece.number ?? 100, 49, "the glyph fits its cell")

        // A view that is no text view has no text size.
        let refused = await host.failure { try await host.invoke(row, "getTextSize") }
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }

    /// The host has one metrics source. A second, pixel-based `DisplayMetrics`/`TypedValue` pair (density = screen
    /// scale) must not come back: the SDK's own classes are filled from `window.metrics`.
    func testTheHostDeclaresNoDisplayMetricsOfItsOwn() async throws {
        let registry = try AyuPluginApplicationBridge().classRegistry()
        XCTAssertNil(registry.adapters["android.util.DisplayMetrics"])
        XCTAssertNil(registry.adapters["android.util.TypedValue"])
        let resources = try XCTUnwrap(registry.adapters["android.content.res.Resources"])
        XCTAssertEqual(Set(resources.methods.keys), ["getConfiguration"])
        let configuration = try XCTUnwrap(registry.adapters["android.content.res.Configuration"])
        XCTAssertEqual(configuration.readableFields, ["orientation", "screenWidthDp", "screenHeightDp", "smallestScreenWidthDp", "densityDpi", "fontScale"])
        let host = try await self.makeHost()
        let capabilities = try await host.call("runtime.capabilities", pluginID: "$runtime")
        let classes = Set((capabilities["classes"].array ?? []).compactMap(\.string))
        XCTAssertTrue(classes.isDisjoint(with: ["android.util.DisplayMetrics", "android.util.TypedValue"]))
        XCTAssertTrue((capabilities["operations"].array ?? []).contains(.string("window.metrics")))
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
    }
}

/// The same through the real SDK and interpreter: a plugin that lays a square board out from
/// `getDisplayMetrics().widthPixels`, as the corpus chess game does, gets a board as wide as the screen.
@MainActor
final class AyuPluginEndToEndDisplayUnitsTests: XCTestCase {
    func testABoardSizedFromTheDisplayMetricsIsAsWideAsTheScreen() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        // The runner has no window scene, so a plain view of the phone's size stands for the application's window.
        stack.application.windowStandIn = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        self.addTeardownBlock { @MainActor in stack.application.windowStandIn = nil }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_display_units", """
        from android.graphics import Point
        from android.util import DisplayMetrics, TypedValue
        from android.view import Gravity
        from android.widget import FrameLayout, LinearLayout, TextView
        from base_plugin import BasePlugin
        from org.telegram.messenger import AndroidUtilities, ApplicationLoader
        from org.telegram.ui.Components import LayoutHelper

        \(AyuEndToEnd.recorder)


        class BoardPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                resources = context.getResources()
                metrics = resources.getDisplayMetrics()
                self.record("metrics", lambda: [type(metrics).__name__, metrics.widthPixels, metrics.heightPixels, metrics.density,
                                                metrics.scaledDensity, metrics.densityDpi, metrics.xdpi, metrics.ydpi])
                display = context.getSystemService(context.WINDOW_SERVICE).getDefaultDisplay()
                size, filled = Point(), DisplayMetrics()
                display.getSize(size)
                display.getMetrics(filled)
                shared = AndroidUtilities.displayMetrics
                self.record("sources", lambda: [size.x, size.y, filled.widthPixels, filled.heightPixels, shared.widthPixels,
                                                shared.heightPixels, AndroidUtilities.displaySize.x, AndroidUtilities.displaySize.y,
                                                display.getWidth(), filled.equals(metrics), shared.equals(metrics)])
                configuration = resources.getConfiguration()
                self.record("configuration", lambda: [configuration.screenWidthDp, configuration.screenHeightDp, configuration.densityDpi,
                                                      configuration.smallestScreenWidthDp, configuration.fontScale == metrics.scaledDensity])
                self.record("dimension", lambda: [TypedValue.applyDimension(unit, 10, metrics) for unit in range(3)]
                            + [AndroidUtilities.dp(10), AndroidUtilities.density, AndroidUtilities.dpf2(2.5),
                               round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_IN, 1, metrics), 3),
                               round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_PT, 72, metrics), 3)])

                # A square board across the display, eight cells to a row, a piece sized to its cell in pixels.
                width = int(metrics.widthPixels)
                cell = width // 8
                self.root = FrameLayout(context)
                board = LinearLayout(context)
                board.setOrientation(LinearLayout.HORIZONTAL)
                self.root.addView(board, FrameLayout.LayoutParams(width, width))
                self.cells = []
                for index in range(8):
                    piece = TextView(context)
                    piece.setText("N")
                    piece.setGravity(Gravity.CENTER)
                    piece.setTextSize(TypedValue.COMPLEX_UNIT_PX, float(cell * 0.72))
                    board.addView(piece, LinearLayout.LayoutParams(cell, cell))
                    self.cells.append(piece)
                label = TextView(context)
                label.setTextSize(15)
                margin = int(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, 20, metrics))
                self.root.addView(label, LayoutHelper.createFrameMarginPx(-2, -2, Gravity.BOTTOM | Gravity.LEFT, margin, 0, 0, margin))
                self.record("text", lambda: [self.cells[0].getTextSize(), cell * 0.72,
                                             label.getTextSize() == TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 15, metrics)])
                self.board, self.label = board, label
                self.set_setting("views", [[view._handle, view._class_name] for view in (self.root, board, self.cells[7], label)])
                self.set_setting("plan", [width, cell, margin])
        """))
        self.addTeardownBlock { await stack.remove(id) }

        // Points at a density of 1: the stand-in window is 393 x 852 with no safe area.
        XCTAssertEqual(stack.stored(id, "metrics"), .array([.string("DisplayMetrics"), .integer(393), .integer(852), .number(1), .number(1),
                                                             .integer(160), .number(160), .number(160)]))
        XCTAssertEqual(stack.stored(id, "sources"), .array([.integer(393), .integer(852), .integer(393), .integer(852), .integer(393), .integer(852),
                                                             .integer(393), .integer(852), .integer(393), .bool(true), .bool(true)]))
        XCTAssertEqual(stack.stored(id, "configuration"), .array([.integer(393), .integer(852), .integer(160), .integer(393), .bool(true)]))
        XCTAssertEqual(stack.stored(id, "dimension"), .array([.number(10), .number(10), .number(10), .integer(10), .number(1), .number(2.5),
                                                               .number(160), .number(160)]))
        XCTAssertEqual(stack.stored(id, "plan"), .array([.integer(393), .integer(49), .integer(20)]))
        XCTAssertEqual(stack.stored(id, "text"), .array([.number(35.28), .number(35.28), .bool(true)]))

        // Mounted in a container of the screen's size, the board is as wide as the screen and its last cell ends inside it.
        let references = try XCTUnwrap(stack.stored(id, "views").array).map { item -> AyuBridgeValue in
            .object(["$handle": item.array?[0] ?? .null, "$class": item.array?[1] ?? .null])
        }
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": references[0]])
        func read(_ view: Int, _ name: String) async throws -> AyuBridgeValue {
            try await stack.host(id, "java.invoke", ["target": references[view], "name": .string(name), "args": .array([])])
        }
        ayuExpect(try await read(0, "getWidth"), .integer(393))
        ayuExpect(try await read(1, "getWidth"), .integer(393), "the board is as wide as the screen, not three screens")
        ayuExpect(try await read(1, "getHeight"), .integer(393))
        ayuExpect(try await read(2, "getWidth"), .integer(49))
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let board = try XCTUnwrap(native.bridgeChildren.first)
        XCTAssertEqual(board.frame, CGRect(x: 0, y: 0, width: 393, height: 393))
        XCTAssertLessThanOrEqual(board.frame.maxX, container.bounds.maxX)
        let last = try XCTUnwrap(board.bridgeChildren.last)
        XCTAssertEqual(last.frame, CGRect(x: 343, y: 0, width: 49, height: 49))
        XCTAssertEqual(Double(try XCTUnwrap(last.label?.font.pointSize)), 35.28, accuracy: 0.001)
        // The pixel margin of 20 keeps the label 20 points from the left and bottom edges.
        let label = try XCTUnwrap(native.bridgeChildren.last)
        XCTAssertEqual(label.frame.minX, 20)
        XCTAssertEqual(label.frame.maxY, 832)
    }
}
