import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// Who keeps a host object alive (`objects.sync`): the plugin's Python side is one owner, the host's own
/// structure the other. These tests play the Python side by hand: every answer that names an object makes it
/// held, `released` drops it.
@MainActor
final class AyuBridgeLifetimeTests: XCTestCase {
    private final class DialogProvider: AyuPluginHostProvider, AyuPluginDialogHost, @unchecked Sendable {
        let presented = AyuTestBox<[UIViewController]>([])
        let dismissed = AyuTestBox<[String]>([])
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

    private struct Counts: Equatable {
        var objects: Int64, views: Int64, callbacks: Int64, held: Int64
    }

    private func counts(_ host: AyuMemberTestHost) async throws -> Counts {
        let metrics = try await host.call("host.metrics")
        return Counts(objects: metrics["objects"].integer ?? -1, views: metrics["views"].integer ?? -1,
                      callbacks: metrics["callbacks"].integer ?? -1, held: metrics["held"].integer ?? -1)
    }

    /// What the SDK sends when Python dropped `released`; `collect` frees at once what nothing holds.
    @discardableResult
    private func drop(_ host: AyuMemberTestHost, _ released: [AyuBridgeValue], retained: [AyuBridgeValue] = [], mode: String = "collect") async throws -> AyuBridgeValue {
        try await host.call("objects.sync", ["released": .array(released.map { $0["$handle"] }), "retained": .array(retained.map { $0["$handle"] }),
                                             "mode": .string(mode)])
    }

    /// `XCTAssertEqual` whose first argument may be awaited.
    private func equal<Value: Equatable>(_ value: Value, _ expected: Value, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(value, expected, message, file: file, line: line)
    }

    private func strings(_ value: AyuBridgeValue) -> Set<String> { Set(value.array?.compactMap(\.string) ?? []) }

    private func settle() async { try? await Task.sleep(nanoseconds: 30_000_000) }

    func testAnAttachedViewSurvivesThePluginAndIsFreedOnceRemoved() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        let native = try await host.mount(root)
        let baseline = try await self.counts(host)
        XCTAssertEqual(baseline, Counts(objects: 1, views: 1, callbacks: 0, held: 1))

        let child = try await host.construct("android.widget.TextView")
        let listener = try await host.proxy("android.view.View$OnClickListener", ["onClick": "click"])
        _ = try await host.invoke(child, "setText", [.string("kept")])
        _ = try await host.invoke(child, "setOnClickListener", [listener])
        _ = try await host.invoke(root, "addView", [child])

        // The plugin keeps neither the view nor its listener: the parent keeps the one, the view's slot the other.
        var answer = try await self.drop(host, [child, listener])
        XCTAssertEqual(answer["forgotten"], .array([]))
        self.equal(try await self.counts(host).objects, Int64(3))
        self.equal(try await self.counts(host).held, Int64(1), "only the root is the plugin's")
        self.equal(try await self.counts(host).callbacks, Int64(1))

        // Asked for again, it is the same object under the same handle, and the plugin's once more.
        ayuExpect(try await host.invoke(root, "getChildAt", [.integer(0)]), child)
        self.equal(try await self.counts(host).held, Int64(2))
        ayuExpect(try await host.invoke(child, "getText"), .string("kept"))
        try await self.drop(host, [child])

        // Its click still reaches the plugin, with the view.
        try await host.flush(root)
        let nativeChild = try XCTUnwrap(native.bridgeChildren.first)
        nativeChild.callback?("click", [])
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.first?.id, "click")
        XCTAssertEqual(delivered.first?.arguments.first, child)
        await self.settle()

        // Removed from its parent, nothing holds it: the view, its listener and the listener's callback go.
        _ = try await host.invoke(root, "removeView", [child])
        try await host.flush(root)
        answer = try await self.drop(host, [])
        XCTAssertEqual(answer["forgotten"], .array([.string("click")]))
        self.equal(try await self.counts(host), baseline, "back to the mounted root alone")
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 1)
        XCTAssertNil(nativeChild.superview)
        let gone = await host.failure { try await host.invoke(child, "getText") }
        XCTAssertEqual(gone, "INVALID_HANDLE")
    }

    func testADetachedTreeThePluginDroppedIsFreedWithEverythingItOwned() async throws {
        let host = try await AyuMemberTestHost()
        let baseline = try await self.counts(host)
        var made: [AyuBridgeValue] = []
        let root = try await host.construct("android.widget.LinearLayout")
        made.append(root)
        for index in 0..<8 {
            let cell = try await host.construct("android.widget.Button")
            let params = try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(20), .integer(20)])
            let background = try await host.construct("android.graphics.drawable.GradientDrawable")
            let listener = try await host.proxy("android.view.View$OnTouchListener", ["onTouch": "touch\(index)"])
            _ = try await host.invoke(cell, "setLayoutParams", [params])
            _ = try await host.invoke(cell, "setBackground", [background])
            _ = try await host.invoke(cell, "setOnTouchListener", [listener])
            _ = try await host.invoke(cell, "setOnClickListener", [.object(["$callback": .string("click\(index)")])])
            _ = try await host.invoke(root, "addView", [cell])
            made.append(contentsOf: [cell, params, background, listener])
        }
        try await host.flush(root)
        let built = try await self.counts(host)
        XCTAssertEqual(built.objects - baseline.objects, 33)
        XCTAssertEqual(built.views - baseline.views, 9)
        XCTAssertEqual(built.callbacks - baseline.callbacks, 16)
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 9)

        // One cell is still the plugin's: its parent, and with it the whole tree, stays as on Android.
        let kept = made[1]
        var answer = try await self.drop(host, made.filter { $0 != kept })
        XCTAssertEqual(answer["forgotten"], .array([]))
        self.equal(try await self.counts(host).objects, Int64(built.objects))

        answer = try await self.drop(host, [kept])
        XCTAssertEqual(self.strings(answer["forgotten"]), Set((0..<8).flatMap { ["touch\($0)", "click\($0)"] }))
        let after = try await self.counts(host)
        XCTAssertEqual(after, baseline, "objects, views and callbacks are back at the baseline")
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 0)
    }

    func testAListenerReplacedInItsSlotIsForgotten() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        _ = try await host.mount(root)
        _ = try await host.invoke(root, "setOnClickListener", [.object(["$callback": .string("first")])])
        _ = try await host.invoke(root, "setOnClickListener", [.object(["$callback": .string("second")])])
        var answer = try await self.drop(host, [])
        XCTAssertEqual(answer["forgotten"], .array([.string("first")]))
        _ = try await host.invoke(root, "setOnClickListener", [.null])
        answer = try await self.drop(host, [])
        XCTAssertEqual(answer["forgotten"], .array([.string("second")]))
        self.equal(try await self.counts(host).callbacks, Int64(0))
    }

    func testADismissedDialogFreesItsTreeItsReferenceAndItsCallbacks() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        host.host.presentationGrace = 0.05
        let baseline = try await self.counts(host)
        let content = try await host.construct("android.widget.LinearLayout")
        let label = try await host.construct("android.widget.TextView")
        let button = try await host.construct("android.widget.Button")
        _ = try await host.invoke(button, "setOnClickListener", [.object(["$callback": .string("tap")])])
        _ = try await host.invoke(content, "addView", [label])
        _ = try await host.invoke(content, "addView", [button])
        let dialog = try await host.call("ui.present", ["kind": .string("alert"), "config": .object([
            "view": content, "positive_button": .object(["text": .string("OK"), "on_click": .object(["$callback": .string("ok")])]),
        ])])
        let controller = try XCTUnwrap(provider.presented.value.first as? AyuBridgeDialogViewController)

        // The plugin built the dialog, showed it and kept nothing: the dialog on screen holds all of it.
        var answer = try await self.drop(host, [content, label, button, dialog])
        XCTAssertEqual(answer["forgotten"], .array([]))
        var counts = try await self.counts(host)
        XCTAssertEqual(counts.objects - baseline.objects, 4, "three views and the dialog reference")
        XCTAssertEqual(counts.callbacks, 2)
        XCTAssertEqual(counts.held, baseline.held)
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 3)

        // It leaves the screen.
        controller.onDismiss?()
        try? await Task.sleep(nanoseconds: 200_000_000)
        answer = try await self.drop(host, [])
        XCTAssertEqual(self.strings(answer["forgotten"]), ["tap", "ok"])
        counts = try await self.counts(host)
        XCTAssertEqual(counts, baseline)
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 0)
    }

    func testWhatAWaitingCallbackNamesStaysUntilItWasDelivered() async throws {
        let pending = AyuTestBox<[AyuPluginNativeHost.Delivery]>([])
        let host = try await AyuMemberTestHost(delivery: { delivery in pending.update { $0.append(delivery) } })
        let root = try await host.construct("android.widget.FrameLayout")
        let native = try await host.mount(root)
        let child = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(child, "setOnClickListener", [.object(["$callback": .string("click")])])
        _ = try await host.invoke(root, "addView", [child])
        try await host.flush(root)
        try XCTUnwrap(native.bridgeChildren.first).callback?("click", [])
        let deadline = Date().addingTimeInterval(2)
        while pending.value.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        let delivery = try XCTUnwrap(pending.value.first)

        // The click waits for the plugin while the view is removed and dropped: the view and its callback wait too.
        _ = try await host.invoke(root, "removeView", [child])
        var answer = try await self.drop(host, [child])
        XCTAssertEqual(answer["forgotten"], .array([]))
        self.equal(try await self.counts(host).objects, Int64(2))
        ayuExpect(try await host.invoke(child, "getText"), .string(""))

        delivery.started()
        delivery.completion()
        await self.settle()
        answer = try await self.drop(host, [child])
        XCTAssertEqual(answer["forgotten"], .array([.string("click")]))
        self.equal(try await self.counts(host).objects, Int64(1))
    }

    func testATimerKeepsTheCallbackOfARunnableThePluginDropped() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        _ = try await host.mount(root)
        let runnable = try await host.proxy("java.lang.Runnable", ["run": "later"])
        ayuExpect(try await host.invoke(root, "postDelayed", [runnable, .integer(60)]), .bool(true))
        var answer = try await self.drop(host, [runnable])
        XCTAssertEqual(answer["forgotten"], .array([]), "the timer will call it")
        self.equal(try await self.counts(host).objects, Int64(1), "the Runnable itself is nobody's")
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["later"])
        await self.settle()
        answer = try await self.drop(host, [])
        XCTAssertEqual(answer["forgotten"], .array([.string("later")]))
        self.equal(try await self.counts(host).callbacks, Int64(0))
    }

    func testARunningAnimationKeepsItsEndAction() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        _ = try await host.mount(root)
        let animator = try await host.invoke(root, "animate")
        let done = try await host.proxy("java.lang.Runnable", ["run": "done"])
        _ = try await host.invoke(animator, "alpha", [.number(0.5)])
        _ = try await host.invoke(animator, "setDuration", [.integer(40)])
        _ = try await host.invoke(animator, "withEndAction", [done])
        // Before it starts the animator holds the action, afterwards the animation does.
        var answer = try await self.drop(host, [done, animator])
        XCTAssertEqual(answer["forgotten"], .array([]))
        self.equal(try await self.counts(host).objects, Int64(3))
        let again = try await host.invoke(root, "animate")
        XCTAssertEqual(again, animator, "a view has one animator")
        _ = try await host.invoke(again, "start")
        answer = try await self.drop(host, [again])
        XCTAssertEqual(answer["forgotten"], .array([]))
        self.equal(try await self.counts(host).objects, Int64(2), "the Runnable left, its callback stays for the animation")
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["done"])
    }

    func testTheTrialNamesTheCallbacksOnlyPythonKeepsAlive() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        _ = try await host.mount(root)
        let shown = try await host.construct("android.widget.Button")
        let shownListener = try await host.proxy("android.view.View$OnClickListener", ["onClick": "shown"])
        _ = try await host.invoke(shown, "setOnClickListener", [shownListener])
        _ = try await host.invoke(root, "addView", [shown])

        // A closed editor: a row with a cell, the cell's listener, and a direct callback on the row.
        let row = try await host.construct("android.widget.LinearLayout")
        let cell = try await host.construct("android.widget.Button")
        let params = try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(20), .integer(20)])
        let listener = try await host.proxy("android.view.View$OnTouchListener", ["onTouch": "cell"])
        _ = try await host.invoke(cell, "setLayoutParams", [params])
        _ = try await host.invoke(cell, "setOnTouchListener", [listener])
        _ = try await host.invoke(row, "addView", [cell])
        _ = try await host.invoke(row, "setOnClickListener", [.object(["$callback": .string("row")])])

        // Python's listener object holds the cell and its own proxy; the row and the parameters it dropped.
        let answer = try await self.drop(host, [row, params], mode: "trial")
        let graph = try XCTUnwrap(answer["graph"].array)
        func node(_ reference: AyuBridgeValue) -> (index: Int, entry: AyuBridgeValue)? {
            graph.enumerated().first { $0.element.array?.first == reference["$handle"] }.map { ($0.offset, $0.element) }
        }
        let cellNode = try XCTUnwrap(node(cell)), listenerNode = try XCTUnwrap(node(listener))
        XCTAssertEqual(listenerNode.entry.array?[2], .array([.string("cell")]))
        XCTAssertEqual(cellNode.entry.array?[2], .array([]))
        let anonymous = graph.enumerated().filter { $0.element.array?.first == .null }
        XCTAssertEqual(anonymous.count, 1, "the row is reachable from the cell and Python holds no reference to it")
        XCTAssertEqual(anonymous.first?.element.array?[2], .array([.string("row")]))
        let cellTargets = Set(cellNode.entry.array?[1].array?.compactMap(\.integer) ?? [])
        XCTAssertEqual(cellTargets, [Int64(listenerNode.index), Int64(anonymous[0].offset)], "the cell leads to its listener and to its parent")
        XCTAssertEqual(graph.count, 3, "layout parameters lead to no callback; what is on screen is not Python's to decide")
        XCTAssertFalse(graph.contains { ($0.array?[2].array ?? []).contains(.string("shown")) })

        // Python's collector found the listener unreachable and dropped its two references.
        let freed = try await self.drop(host, [cell, listener])
        XCTAssertEqual(self.strings(freed["forgotten"]), ["cell", "row"])
        self.equal(try await self.counts(host).objects, Int64(3), "the root, the shown button and its listener")
        self.equal(try await self.counts(host).callbacks, Int64(1))
    }

    func testTheLimitsCountWhatIsAliveAndReportPressure() async throws {
        var limits = AyuPluginBridgeLimits()
        limits.objectsPerPlugin = 8
        let callbacks = AyuTestBox<[String]>([])
        let host = AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuBridgeLifetimeTests." + UUID().uuidString)!, limits: limits,
                                       trustedOwner: { "alpha" }, callback: { _, id, _ in callbacks.update { $0.append(id) } })
        func call(_ operation: String, _ arguments: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
            let body: AyuBridgeValue = .object(["version": .integer(1), "id": .string("3"), "plugin_id": .string("alpha"), "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(decoding: try AyuBridgeJSON.encode(body), as: UTF8.self)
            let answer = await Task.detached { host.dispatch(text, owner: "alpha") }.value
            return try AyuBridgeJSON.decode(Data(answer.utf8))
        }
        _ = try await call("plugin.authorize", ["metadata": .object(["id": .string("alpha")]), "classes": .array([]), "requirements": .array([]), "imports": .array([])])
        _ = try await call("plugin.activate", ["metadata": .object(["id": .string("alpha")]), "generation": .string("g")])
        let layout: [String: AyuBridgeValue] = ["class_name": .string("android.widget.FrameLayout$LayoutParams"), "args": .array([.integer(1), .integer(1)])]
        var made: [AyuBridgeValue] = []
        for _ in 0..<8 { made.append(try await call("java.construct", layout)["result"]["$handle"]) }
        let full = try await call("java.construct", layout)
        XCTAssertEqual(full["error"]["code"], .string("RESOURCE_LIMIT"))
        XCTAssertEqual(full["error"]["message"], .string("Remote object quota exceeded"), "the message the SDK answers by collecting")

        // Asked, the host says it is filling up; told that six were dropped, it has room again.
        var answer = try await call("objects.sync")["result"]
        XCTAssertEqual(answer["objects"], .integer(8))
        XCTAssertEqual(answer["pressure"], .bool(true), "at half of the limit the SDK is asked to collect")
        answer = try await call("objects.sync", ["released": .array(Array(made.prefix(6))), "mode": .string("collect")])["result"]
        XCTAssertEqual(answer["objects"], .integer(2))
        XCTAssertEqual(answer["pressure"], .bool(false))
        let again = try await call("java.construct", layout)
        XCTAssertNotNil(again["result"]["$handle"].string)

        // A handle the host does not know, or one of another plugin, is nothing to drop or to keep.
        let stray = try await call("objects.sync", ["released": .array([.string(UUID().uuidString)]), "retained": .array([.string("nothing")])])
        XCTAssertEqual(stray["result"]["objects"], .integer(3))
        let malformed = try await call("objects.sync", ["released": .array([.integer(1)])])
        XCTAssertEqual(malformed["error"]["code"], .string("INVALID_ARGUMENTS"))
        let unknownMode = try await call("objects.sync", ["mode": .string("everything")])
        XCTAssertEqual(unknownMode["error"]["code"], .string("INVALID_ARGUMENTS"))
    }

    func testAFailedOperationLeavesTheTableAsItWas() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.LinearLayout")
        let child = try await host.construct("android.widget.TextView")
        let before = try await self.counts(host)
        // The second command of the transaction is refused: the first one's bookkeeping is undone with it.
        let failed = await host.failure {
            try await host.call("ui.transaction", ["commands": .array([
                .object(["target": root, "method": .string("addView"), "args": .array([child])]),
                .object(["target": root, "method": .string("setOrientation"), "args": .array([.integer(7)])]),
            ])])
        }
        XCTAssertEqual(failed, "INVALID_ARGUMENTS")
        self.equal(try await self.counts(host), before)
        ayuExpect(try await host.invoke(root, "getChildCount"), .integer(0))
        ayuExpect(try await host.invoke(child, "getParent"), .null)
        // The table still counts and frees correctly afterwards.
        try await self.drop(host, [root, child])
        self.equal(try await self.counts(host).objects, Int64(0))
    }

    func testAGridOfAThousandCellsFitsAndIsFreedInOnePass() async throws {
        let host = try await AyuMemberTestHost()
        let heapBefore = Self.heapInUse()
        var made: [AyuBridgeValue] = []
        let root = try await host.construct("android.widget.LinearLayout")
        made.append(root)
        let started = Date()
        for y in 0..<32 {
            let row = try await host.construct("android.widget.LinearLayout")
            made.append(row)
            var commands: [AyuBridgeValue] = []
            for x in 0..<32 {
                let cell = try await host.construct("android.widget.Button")
                let listener = try await host.proxy("android.view.View$OnTouchListener", ["onTouch": "t\(y)-\(x)"])
                made.append(contentsOf: [cell, listener])
                commands.append(.object(["target": cell, "method": .string("setText"), "args": .array([.string("\u{2B1C}")])]))
                commands.append(.object(["target": cell, "method": .string("setOnTouchListener"), "args": .array([listener])]))
                commands.append(.object(["target": row, "method": .string("addView"), "args": .array([cell])]))
            }
            _ = try await host.call("ui.transaction", ["commands": .array(commands)])
            _ = try await host.invoke(root, "addView", [row])
        }
        try await host.flush(root)
        let built = try await self.counts(host)
        XCTAssertEqual(built, Counts(objects: 2081, views: 1057, callbacks: 1024, held: 2081))
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 1057)
        // Heap only: a view on screen also has a backing store, which the window server sizes by its area.
        print("LIFETIME HEAP bytes per view of a 32x32 grid of buttons (with its table entries and listener):",
              (Self.heapInUse() - heapBefore) / 1057, "built in", Int(Date().timeIntervalSince(started) * 1000), "ms")

        let freeing = Date()
        let answer = try await self.drop(host, made)
        XCTAssertEqual(answer["forgotten"].array?.count, 1024)
        self.equal(try await self.counts(host), Counts(objects: 0, views: 0, callbacks: 0, held: 0))
        XCTAssertEqual(host.host.nativeViewCount(owner: "alpha"), 0)
        print("LIFETIME FREE ms for 2081 objects:", Int(Date().timeIntervalSince(freeing) * 1000))
    }

    /// Not an assertion: what one request costs inside the host, for comparison with the end-to-end timing.
    func testHostRequestTiming() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.LinearLayout")
        var cells: [AyuBridgeValue] = []
        for _ in 0..<36 {
            let cell = try await host.construct("android.widget.Button")
            _ = try await host.invoke(root, "addView", [cell])
            cells.append(cell)
        }
        func request(_ target: AyuBridgeValue, _ name: String, _ args: [AyuBridgeValue]) throws -> String {
            let body: AyuBridgeValue = .object(["version": .integer(1), "id": .string("9"), "plugin_id": .string("alpha"), "operation": .string("java.invoke"),
                                                "arguments": .object(["target": target, "name": .string(name), "args": .array(args), "kwargs": .object([:])])])
            return String(decoding: try AyuBridgeJSON.encode(body), as: UTF8.self)
        }
        let writes = try cells.map { try request($0, "setText", [.string("a")]) }
        let read = try request(root, "getChildAt", [.integer(3)])
        let native = host.host
        let timing = await Task.detached { () -> [Double] in
            var started = DispatchTime.now().uptimeNanoseconds
            for index in 0..<3000 { _ = native.dispatch(writes[index % 36], owner: "alpha") }
            let wrote = Double(DispatchTime.now().uptimeNanoseconds - started) / 3000 / 1000
            started = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<3000 { _ = native.dispatch(read, owner: "alpha") }
            return [wrote, Double(DispatchTime.now().uptimeNanoseconds - started) / 3000 / 1000]
        }.value
        print("LIFETIME HOST us per setText / getChildAt request:", timing.map { ($0 * 10).rounded() / 10 })
    }

    /// Bytes allocated in every malloc zone of this process.
    private static func heapInUse() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
