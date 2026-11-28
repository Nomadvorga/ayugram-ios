import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// A finger at a point of the hierarchy's root, at a time the test chooses.
final class AyuTestTouch: UITouch {
    var point = CGPoint.zero
    var time: TimeInterval = 0
    weak var root: UIView?

    init(root: UIView, point: CGPoint, time: TimeInterval) {
        self.root = root; self.point = point; self.time = time
        super.init()
    }

    override func location(in view: UIView?) -> CGPoint {
        guard let view, let root = self.root else { return self.point }
        return root.convert(self.point, to: view)
    }
    override var timestamp: TimeInterval { self.time }
    override var type: UITouch.TouchType { .direct }
}

/// A pan that records every change of `isEnabled`.
final class AyuTestRecordingPan: UIPanGestureRecognizer {
    var changes: [Bool] = []
    override var isEnabled: Bool { didSet { self.changes.append(self.isEnabled) } }
}

/// `View.OnTouchListener` delivery, `MotionEvent` coordinates and `requestDisallowInterceptTouchEvent` on the host.
@MainActor
final class AyuTouchTests: XCTestCase {
    private let frameLayout = "android.widget.FrameLayout"
    private let listener = "android.view.View$OnTouchListener"

    private func root(of view: UIView) -> UIView {
        var root = view
        while let parent = root.superview { root = parent }
        return root
    }

    /// A frame with one 40 x 30 child at (12, 34) that has a touch listener; returns the session and both native views.
    private func touchable(delivery: AyuPluginNativeHost.DeliverySink? = nil) async throws -> (AyuMemberTestHost, AyuBridgeValue, AyuBridgeView, AyuBridgeView) {
        let session = try await AyuMemberTestHost(delivery: delivery)
        let frame = try await session.construct(self.frameLayout)
        let child = try await session.construct("android.view.View")
        let params = try await session.construct("android.widget.FrameLayout$LayoutParams", [.integer(40), .integer(30)])
        _ = try await session.invoke(params, "setMargins", [.integer(12), .integer(34), .integer(0), .integer(0)])
        _ = try await session.invoke(frame, "addView", [child, params])
        _ = try await session.invoke(child, "setOnTouchListener", [try await session.proxy(self.listener, ["onTouch": "touch-1"])])
        let native = try await session.mount(frame)
        return (session, child, native, try XCTUnwrap(native.bridgeChildren.first))
    }

    private func fields(_ arguments: [AyuBridgeValue]) throws -> [String: AyuBridgeValue] {
        XCTAssertEqual(arguments.count, 2)
        XCTAssertEqual(arguments.first?["$class"].string, "android.view.View")
        let event = try XCTUnwrap(arguments.last?.object)
        XCTAssertEqual(Array(event.keys), ["$motion_event"])
        return try XCTUnwrap(event["$motion_event"]?.object)
    }

    func testATouchIsAMotionEventWithLocalAndScreenCoordinates() async throws {
        let (session, child, native, nativeChild) = try await self.touchable()
        let root = self.root(of: native)
        let touch = AyuTestTouch(root: root, point: CGPoint(x: 20.5, y: 40.25), time: 12.3456)
        nativeChild.touchesBegan([touch], with: nil)
        touch.point = CGPoint(x: 31, y: 52); touch.time = 12.5
        nativeChild.touchesMoved([touch], with: nil)
        touch.time = 12.75
        nativeChild.touchesEnded([touch], with: nil)
        touch.time = 13
        nativeChild.touchesCancelled([touch], with: nil)

        let delivered = await session.deliveredCallbacks(count: 4)
        XCTAssertEqual(delivered.map(\.id), ["touch-1", "touch-1", "touch-1", "touch-1"])
        let events = try delivered.map { try self.fields($0.arguments) }
        XCTAssertEqual(events.map { $0["action"] }, [.integer(0), .integer(2), .integer(1), .integer(3)])
        XCTAssertEqual(Set(events[0].keys), AyuBridgeTouch.wireKeys)
        // Local to the view that listens, raw in what getLocationOnScreen measures from.
        ayuExpect(events[0]["x"] ?? .null, .number(8.5)); ayuExpect(events[0]["y"] ?? .null, .number(6.25))
        ayuExpect(events[0]["raw_x"] ?? .null, .number(20.5)); ayuExpect(events[0]["raw_y"] ?? .null, .number(40.25))
        ayuExpect(events[1]["x"] ?? .null, .number(19)); ayuExpect(events[1]["raw_y"] ?? .null, .number(52))
        let location = try await session.invoke(child, "getLocationOnScreen", [.array([.integer(0), .integer(0)])])
        XCTAssertEqual(location, .array([.integer(12), .integer(34)]))
        for event in events {
            XCTAssertEqual((event["raw_x"]?.number ?? 0) - (event["x"]?.number ?? 0), 12, accuracy: 1e-9)
            XCTAssertEqual((event["raw_y"]?.number ?? 0) - (event["y"]?.number ?? 0), 34, accuracy: 1e-9)
        }
        // Milliseconds of the uptime clock; every event of the gesture names the time of its DOWN.
        XCTAssertEqual(events.map { $0["time"] }, [.integer(12_345), .integer(12_500), .integer(12_750), .integer(13_000)])
        XCTAssertEqual(events.map { $0["down_time"] }, Array(repeating: .integer(12_345), count: 4))
        XCTAssertEqual(events.map { $0["tool"] }, Array(repeating: .integer(1), count: 4))

        // The next gesture has its own down time; a disabled view and a removed listener hear nothing.
        touch.time = 20
        nativeChild.touchesBegan([touch], with: nil)
        let next = await session.deliveredCallbacks(count: 5)
        XCTAssertEqual(try self.fields(next[4].arguments)["down_time"], .integer(20_000))
        _ = try await session.invoke(child, "setEnabled", [.bool(false)])
        try await session.flush(child)
        nativeChild.touchesBegan([touch], with: nil)
        _ = try await session.invoke(child, "setEnabled", [.bool(true)])
        _ = try await session.invoke(child, "setOnTouchListener", [.null])
        try await session.flush(child)
        nativeChild.touchesBegan([touch], with: nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.callbacks.value.count, 5)
    }

    func testOnlyTheNewestMoveWaitsWhileThePluginIsBusy() async throws {
        let pending = AyuTestBox<[AyuPluginNativeHost.Delivery]>([])
        let (session, _, native, nativeChild) = try await self.touchable(delivery: { delivery in pending.update { $0.append(delivery) } })
        defer { withExtendedLifetime(session) {} }  // the views deliver through the host only while it lives
        let root = self.root(of: native)
        func wait(_ count: Int) async -> [AyuPluginNativeHost.Delivery] {
            let deadline = Date().addingTimeInterval(2)
            while pending.value.count < count, Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
            try? await Task.sleep(nanoseconds: 50_000_000)
            return pending.value
        }
        func rawX(_ delivery: AyuPluginNativeHost.Delivery) -> Double? { delivery.arguments.last?["$motion_event"]["raw_x"].number }
        func action(_ delivery: AyuPluginNativeHost.Delivery) -> Int64? { delivery.arguments.last?["$motion_event"]["action"].integer }

        let touch = AyuTestTouch(root: root, point: CGPoint(x: 20, y: 40), time: 1)
        nativeChild.touchesBegan([touch], with: nil)
        // Twenty positions while the first MOVE is still with the plugin: one is in flight, one waits.
        for step in 1...20 {
            touch.point.x = 20 + CGFloat(step); touch.time += 0.008
            nativeChild.touchesMoved([touch], with: nil)
        }
        var deliveries = await wait(2)
        XCTAssertEqual(deliveries.map(action), [0, 2])
        XCTAssertEqual(rawX(deliveries[1]), 21)
        XCTAssertTrue(nativeChild.touchState.moveInFlight)

        // The plugin finishes the MOVE: the newest position follows, the eighteen between are gone.
        deliveries[1].completion()
        deliveries = await wait(3)
        XCTAssertEqual(deliveries.map(action), [0, 2, 2])
        XCTAssertEqual(rawX(deliveries[2]), 40)

        // The finger lifts while that MOVE runs: the last position it reported comes first, then the UP.
        touch.point.x = 50; nativeChild.touchesMoved([touch], with: nil)
        touch.point.x = 51; nativeChild.touchesMoved([touch], with: nil)
        touch.point.x = 52; nativeChild.touchesEnded([touch], with: nil)
        deliveries = await wait(5)
        XCTAssertEqual(deliveries.map(action), [0, 2, 2, 2, 1])
        XCTAssertEqual(deliveries.suffix(2).map(rawX), [51, 52])
        XCTAssertNil(nativeChild.touchState.pendingMove)

        // Completions of the old gesture free the next one.
        for delivery in deliveries { delivery.completion() }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(nativeChild.touchState.moveInFlight)
        touch.point.x = 60; nativeChild.touchesBegan([touch], with: nil)
        touch.point.x = 61; nativeChild.touchesMoved([touch], with: nil)
        deliveries = await wait(7)
        XCTAssertEqual(deliveries.suffix(2).map(action), [0, 2])
        for delivery in deliveries.suffix(2) { delivery.completion() }
    }

    func testDisallowingInterceptionTakesTheAncestorsPansOutOfTheGesture() async throws {
        let session = try await AyuMemberTestHost()
        let frame = try await session.construct(self.frameLayout)
        let row = try await session.construct("android.widget.LinearLayout")
        let piece = try await session.construct(self.frameLayout)
        _ = try await session.invoke(frame, "addView", [row])
        _ = try await session.invoke(row, "addView", [piece])
        let native = try await session.mount(frame)
        // The dialog's scroll view around the plugin's content, with a swipe of its own above it.
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        let card = UIView(frame: scroll.frame)
        card.addSubview(scroll)
        scroll.addSubview(try XCTUnwrap(native.superview))
        let scrolling = AyuTestRecordingPan(), swipe = AyuTestRecordingPan(), disabled = AyuTestRecordingPan(), tap = UITapGestureRecognizer()
        scroll.addGestureRecognizer(scrolling); card.addGestureRecognizer(swipe); card.addGestureRecognizer(disabled); card.addGestureRecognizer(tap)
        disabled.isEnabled = false; disabled.changes = []
        XCTAssertTrue(scroll.delaysContentTouches)

        let parent = try await session.invoke(piece, "getParent")
        XCTAssertEqual(parent["$class"].string, "android.widget.LinearLayout")
        ayuExpect(try await session.invoke(parent, "requestDisallowInterceptTouchEvent", [.bool(false)]), .null)
        try await session.flush(frame)
        XCTAssertEqual(scrolling.changes, [])
        ayuExpect(try await session.invoke(parent, "requestDisallowInterceptTouchEvent", [.bool(true)]), .null)
        try await session.flush(frame)
        // Off and on again: out of the touches that are down, back for the next gesture.
        XCTAssertEqual(scrolling.changes, [false, true])
        XCTAssertEqual(swipe.changes, [false, true])
        XCTAssertEqual(disabled.changes, [])
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertTrue(scrolling.isEnabled && swipe.isEnabled && tap.isEnabled && scroll.panGestureRecognizer.isEnabled)

        // A view that listens to touches gets its DOWN at once, as on Android.
        _ = try await session.invoke(piece, "setOnTouchListener", [try await session.proxy(self.listener, ["onTouch": "touch-2"])])
        try await session.flush(frame)
        XCTAssertFalse(scroll.delaysContentTouches)

        // Only a ViewParent has the member, and it takes a boolean.
        let leaf = try await session.construct("android.view.View")
        var code = await session.failure { try await session.invoke(leaf, "requestDisallowInterceptTouchEvent", [.bool(true)]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        code = await session.failure { try await session.invoke(parent, "requestDisallowInterceptTouchEvent", [.integer(1)]) }
        XCTAssertEqual(code, "INVALID_ARGUMENTS")
        code = await session.failure { try await session.invoke(parent, "requestDisallowInterceptTouchEvent") }
        XCTAssertEqual(code, "INVALID_ARGUMENTS")
    }

    func testAScrollViewThatIsAskedStopsItsOwnScrolling() async throws {
        let session = try await AyuMemberTestHost()
        let scrollView = try await session.construct("android.widget.ScrollView")
        let content = try await session.construct(self.frameLayout)
        _ = try await session.invoke(scrollView, "addView", [content])
        let native = try await session.mount(scrollView)
        let inner = try XCTUnwrap(native.scrollingView)
        let pan = AyuTestRecordingPan()
        inner.addGestureRecognizer(pan)
        ayuExpect(try await session.invoke(scrollView, "requestDisallowInterceptTouchEvent", [.bool(true)]), .null)
        try await session.flush(scrollView)
        XCTAssertEqual(pan.changes, [false, true])
        // Asked from inside, the scroll view is an ancestor like any other.
        pan.changes = []
        ayuExpect(try await session.invoke(content, "requestDisallowInterceptTouchEvent", [.bool(true)]), .null)
        try await session.flush(scrollView)
        XCTAssertEqual(pan.changes, [false, true])
        XCTAssertTrue(inner.panGestureRecognizer.isEnabled)
    }

    func testAPassiveOverlayLetsTouchesThroughToTheViewsBehindIt() async throws {
        let session = try await AyuMemberTestHost()
        let frame = try await session.construct(self.frameLayout)
        let board = try await session.construct(self.frameLayout)
        let button = try await session.construct("android.widget.Button")
        let overlay = try await session.construct(self.frameLayout)
        func place(_ view: AyuBridgeValue, _ x: Int64, _ width: Int64, _ height: Int64) async throws {
            let params = try await session.construct("android.widget.FrameLayout$LayoutParams", [.integer(width), .integer(height)])
            _ = try await session.invoke(params, "setMargins", [.integer(x), .integer(0), .integer(0), .integer(0)])
            _ = try await session.invoke(frame, "addView", [view, params])
        }
        try await place(board, 0, 100, 100)
        try await place(button, 100, 60, 40)
        // The games' drag layer: a full-size frame above everything, with no listener of its own.
        try await place(overlay, 0, -1, -1)
        _ = try await session.invoke(board, "setOnTouchListener", [try await session.proxy(self.listener, ["onTouch": "touch-3"])])
        _ = try await session.invoke(button, "setOnClickListener", [try await session.proxy("android.view.View$OnClickListener", ["onClick": "click-3"])])
        let native = try await session.mount(frame)
        let views = native.bridgeChildren
        XCTAssertEqual(views.count, 3)
        XCTAssertEqual(views[2].frame, native.bounds)
        XCTAssertTrue(native.hitTest(CGPoint(x: 50, y: 50), with: nil) === views[0])
        XCTAssertTrue(native.hitTest(CGPoint(x: 120, y: 20), with: nil) === views[1])
        // Where nothing listens the touch belongs to whatever is behind the plugin's view.
        XCTAssertNil(native.hitTest(CGPoint(x: 200, y: 120), with: nil))
        // An overlay that listens takes the touch, as it would on Android.
        _ = try await session.invoke(overlay, "setOnTouchListener", [try await session.proxy(self.listener, ["onTouch": "touch-4"])])
        try await session.flush(frame)
        XCTAssertTrue(native.hitTest(CGPoint(x: 50, y: 50), with: nil) === views[2])
        _ = try await session.invoke(overlay, "setOnTouchListener", [.null])
        _ = try await session.invoke(overlay, "setClickable", [.bool(true)])
        try await session.flush(frame)
        XCTAssertTrue(native.hitTest(CGPoint(x: 200, y: 120), with: nil) === views[2])
    }

    func testAPluginCannotSupplyATouchEvent() async throws {
        let session = try await AyuMemberTestHost()
        let view = try await session.construct("android.view.View")
        let event = AyuBridgeTouch.event(action: 0, local: .zero, screen: .zero, time: 1, downTime: 1, tool: 1)
        XCTAssertTrue(AyuBridgeTouch.isEvent(try XCTUnwrap(event.object)))
        XCTAssertFalse(AyuBridgeTouch.isEvent(["$motion_event": .object(["action": .integer(0)])]))
        let code = await session.failure { try await session.invoke(view, "setTag", [event]) }
        XCTAssertEqual(code, "INVALID_ARGUMENTS")
    }
}
