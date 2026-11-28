import Foundation
import UIKit

/// What a view with an `OnTouchListener` remembers between the touches of one gesture.
@MainActor final class AyuBridgeTouchState {
    /// A MOVE that was handed to the plugin and that Python has not finished.
    var moveInFlight = false
    /// The newest MOVE that arrived meanwhile. It replaces an older waiting one, as Android batches the
    /// samples between two frames into one event, so a slow listener costs positions, never a growing queue.
    var pendingMove: AyuBridgeValue?
    /// `MotionEvent.getDownTime()` of the gesture in progress.
    var downTime: Int64 = 0
}

/// Android touch delivery: the `MotionEvent` a touch becomes, the bound on MOVE events waiting for the
/// plugin, and `ViewParent.requestDisallowInterceptTouchEvent`.
enum AyuBridgeTouch {
    /// The wire tag of a touch event in callback arguments; the SDK turns it into its `MotionEvent`.
    static let wireTag = "$motion_event"
    static let wireKeys: Set<String> = ["action", "x", "y", "raw_x", "raw_y", "time", "down_time", "tool"]

    /// Coordinates are in the unit of `View.getX`/`getLocationOnScreen` (the bridge's density is 1);
    /// times are milliseconds of the uptime clock, the base of `SystemClock.uptimeMillis()`.
    static func event(action: Int, local: CGPoint, screen: CGPoint, time: Int64, downTime: Int64, tool: Int) -> AyuBridgeValue {
        .object([self.wireTag: .object([
            "action": .integer(Int64(action)), "x": .number(Double(local.x)), "y": .number(Double(local.y)),
            "raw_x": .number(Double(screen.x)), "raw_y": .number(Double(screen.y)),
            "time": .integer(time), "down_time": .integer(downTime), "tool": .integer(Int64(tool)),
        ])])
    }

    /// Whether `value` is a touch event exactly as `event` builds it.
    static func isEvent(_ value: [String: AyuBridgeValue]) -> Bool {
        guard value.count == 1, let fields = value[self.wireTag]?.object, Set(fields.keys) == self.wireKeys else { return false }
        return fields.allSatisfy { key, item in
            ["action", "time", "down_time", "tool"].contains(key) ? item.integer != nil : item.number?.isFinite == true
        }
    }

    /// The point `View.getLocationOnScreen` measures from: the screen, or the root of a detached hierarchy.
    @MainActor static func screenPoint(of touch: UITouch, in view: UIView) -> CGPoint {
        var root: UIView = view
        while let parent = root.superview { root = parent }
        var point = touch.location(in: root)
        if let window = root as? UIWindow { point = window.convert(point, to: window.screen.coordinateSpace) }
        return point
    }

    /// `MotionEvent.TOOL_TYPE_*`.
    private static func tool(_ touch: UITouch) -> Int {
        switch touch.type {
        case .direct: return 1
        case .pencil: return 2
        case .indirectPointer: return 3
        default: return 0
        }
    }

    /// Hands one touch phase to the view's listener. DOWN, UP and CANCEL are always delivered, in order;
    /// at most one MOVE is with the plugin and one waits (see `AyuBridgeTouchState`).
    @MainActor static func deliver(_ touches: Set<UITouch>, action: Int, to view: AyuBridgeView) {
        guard view.bridgeEnabled, let id = view.touchCallback, let touch = touches.first else { return }
        let state = view.touchState
        let time = Int64((touch.timestamp * 1_000).rounded(.down))
        if action == 0 { state.downTime = time; state.pendingMove = nil }
        let event = self.event(action: action, local: touch.location(in: view), screen: self.screenPoint(of: touch, in: view),
                               time: time, downTime: state.downTime, tool: self.tool(touch))
        if action == 2 {
            if state.moveInFlight { state.pendingMove = event } else { self.sendMove(event, id: id, view: view) }
            return
        }
        // The end of a gesture comes after the last position the finger reported.
        if let pending = state.pendingMove {
            state.pendingMove = nil
            view.callback?(id, [pending])
        }
        view.callback?(id, [event])
    }

    @MainActor private static func sendMove(_ event: AyuBridgeValue, id: String, view: AyuBridgeView) {
        guard let tracked = view.trackedCallback else { view.callback?(id, [event]); return }
        view.touchState.moveInFlight = true
        tracked(id, [event]) { [weak view] in
            DispatchQueue.main.async {
                guard let view else { return }
                let state = view.touchState
                state.moveInFlight = false
                guard let pending = state.pendingMove, let id = view.touchCallback else { state.pendingMove = nil; return }
                state.pendingMove = nil
                self.sendMove(pending, id: id, view: view)
            }
        }
    }

    /// Android hands a child its DOWN at once and lets a scrolling parent take the gesture later;
    /// UIKit's scroll views hold the touch back first. A view that listens to touches gets Android's order.
    @MainActor static func prepareAncestors(of view: UIView) {
        var current = view.superview
        while let node = current {
            if let scrolling = node as? UIScrollView, scrolling.delaysContentTouches { scrolling.delaysContentTouches = false }
            current = node.superview
        }
    }

    /// `requestDisallowInterceptTouchEvent(true)` on `view`: neither it nor any ancestor may take over the
    /// touches that are down now (a scroll, a sheet or page swipe, the back swipe). Switching an enabled
    /// recognizer off and on removes it from the current touches only, so the next gesture is intercepted
    /// again, which is when Android clears the flag. Returns how many recognizers were taken out.
    @MainActor @discardableResult static func disallowIntercept(from view: UIView) -> Int {
        var count = 0
        func release(_ node: UIView) {
            for recognizer in node.gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer && recognizer.isEnabled {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
                count += 1
            }
        }
        // A bridge ScrollView scrolls in an inner view that is not among its ancestors.
        if let scrolling = (view as? AyuBridgeView)?.scrollingView { release(scrolling) }
        var current: UIView? = view
        while let node = current {
            release(node)
            current = node.superview
        }
        return count
    }
}
