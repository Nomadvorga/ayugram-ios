import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// Host object lifetimes through the real SDK: what a plugin drops is freed, what the host still shows stays.
@MainActor
final class AyuPluginEndToEndLifetimeTests: XCTestCase {
    /// The grid every editor-like plugin builds: rows of buttons, each with its own `LayoutParams` and touch listener.
    static let grid = """
    class CellTouch(dynamic_proxy(View.OnTouchListener)):
        def __init__(self, plugin, x, y, button):
            super().__init__()
            self.plugin, self.x, self.y, self.button = plugin, x, y, button

        def onTouch(self, v, event):
            self.plugin.touched.append((self.x, self.y))
            self.button.setText("x")
            return True


    def build_grid(plugin, context, size):
        root = LinearLayout(context)
        root.setOrientation(LinearLayout.VERTICAL)
        cells = []
        for y in range(size):
            row = LinearLayout(context)
            row.setOrientation(LinearLayout.HORIZONTAL)
            for x in range(size):
                button = Button(context)
                button.setText(".")
                button.setTextSize(14)
                button.setPadding(0, 0, 0, 0)
                button.setBackgroundColor(Color.argb(255, 40, 40, 55))
                params = LinearLayout.LayoutParams(20, 20)
                params.setMargins(1, 1, 1, 1)
                button.setLayoutParams(params)
                button.setOnTouchListener(CellTouch(plugin, x, y, button))
                cells.append(button)
                row.addView(button)
            root.addView(row)
        return root, cells
    """

    static let imports = """
    import time
    from android.graphics import Color
    from android.view import View
    from android.widget import Button, LinearLayout
    from base_plugin import BasePlugin
    from java import dynamic_proxy
    from org.telegram.messenger import ApplicationLoader
    """

    /// Not an assertion about speed: prints what a member call, a returned reference and a grid cell cost, so a
    /// change to the transport can be compared before and after (`run_swift_tests.py --optimize`).
    func testHotPathTiming() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_lifetime_timing", """
        \(Self.imports)

        \(AyuEndToEnd.recorder)

        \(Self.grid)


        class TimingPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.touched = []
                context = ApplicationLoader.applicationContext
                started, cpu = time.perf_counter(), time.thread_time()
                self.root, self.cells = build_grid(self, context, 6)
                built, cpu = time.perf_counter(), time.thread_time() - cpu
                for index in range(3000):
                    self.cells[index % 36].setText("a")
                called = time.perf_counter()
                row = self.root.getChildAt(0)
                for index in range(1000):
                    row.getChildAt(index % 6)
                answered = time.perf_counter()
                self.set_setting("timing", [round((built - started) * 1e6 / 36, 1), round((called - built) * 1e6 / 3000, 2),
                                            round((answered - called) * 1e6 / 1000, 2)])
                self.set_setting("cpu", round(cpu * 1e6 / 36, 1))
        """))
        let timing = stack.stored(id, "timing")
        print("LIFETIME TIMING us per grid cell / member call / returned reference:", timing, "interpreter CPU us per grid cell:", stack.stored(id, "cpu"))
        XCTAssertEqual(timing.array?.count, 3, "\(stack.record(id)?.error ?? "-")")
        await stack.remove(id)
    }

    private struct Counts: Equatable {
        var objects: Int64, views: Int64, callbacks: Int64, held: Int64
    }

    private func counts(_ stack: AyuEndToEnd, _ id: String) async throws -> Counts {
        let metrics = try await stack.host(id, "host.metrics")
        return Counts(objects: metrics["objects"].integer ?? -1, views: metrics["views"].integer ?? -1,
                      callbacks: metrics["callbacks"].integer ?? -1, held: metrics["held"].integer ?? -1)
    }

    /// The application leaves the foreground, which is when the SDK collects across both sides.
    private func pause(_ stack: AyuEndToEnd) {
        stack.service.applicationDidChange(inForeground: true, isActive: true)
        stack.service.applicationDidChange(inForeground: true, isActive: false)
    }

    private func eventually(_ stack: AyuEndToEnd, _ id: String, timeout: TimeInterval = 10, _ accepted: (Counts) -> Bool) async throws -> Counts {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let counts = try await self.counts(stack, id)
            if accepted(counts) || Date() >= deadline { return counts }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// An editor plugin opened and closed again and again: every round builds a 16x16 grid of buttons, each with
    /// its own layout parameters and a touch listener that refers back to its button, and then lets go of it.
    /// Six rounds are 4,700 objects and 1,500 callbacks, many times what a plugin could ever make before.
    func testAGridBuiltAndDiscardedManyTimesLeavesNothingBehind() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_lifetime_grid", """
        \(Self.imports)
        from android_utils import run_on_ui_thread

        \(AyuEndToEnd.recorder)

        \(Self.grid)

        ROUNDS = 6
        SIZE = 16


        class Click(dynamic_proxy(View.OnClickListener)):
            def __init__(self, plugin, index):
                super().__init__()
                self.plugin, self.index = plugin, index

            def onClick(self, v):
                cell = self.plugin.kept[self.index]
                self.plugin.set_setting("clicked", [self.index, v == cell, v is cell, hash(v) == hash(cell), v in self.plugin.kept,
                                                   {cell: "by key"}.get(v), v.getParent().getParent() == self.plugin.kept_root])


        class GridPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.touched = []
                self.context = ApplicationLoader.applicationContext
                self.rounds, self.row, self.root, self.cells, self.checks = 0, 0, None, [], []
                run_on_ui_thread(self.step, 400)

            def step(self):
                try:
                    self.build_row()
                except BaseException as error:
                    self.set_setting("error", type(error).__name__ + ": " + str(error))
                    return
                if self.rounds < ROUNDS:
                    run_on_ui_thread(self.step)
                else:
                    self.keep_one()
                    self.set_setting("done", self.checks)

            def build_row(self):
                if self.row == 0:
                    self.root = LinearLayout(self.context)
                    self.root.setOrientation(LinearLayout.VERTICAL)
                    self.cells = []
                row = LinearLayout(self.context)
                row.setOrientation(LinearLayout.HORIZONTAL)
                for x in range(SIZE):
                    button = Button(self.context)
                    button.setText(".")
                    button.setPadding(0, 0, 0, 0)
                    button.setBackgroundColor(Color.argb(255, 40, 40, 55))
                    params = LinearLayout.LayoutParams(20, 20)
                    params.setMargins(1, 1, 1, 1)
                    button.setLayoutParams(params)
                    button.setOnTouchListener(CellTouch(self, x, self.row, button))
                    self.cells.append(button)
                    row.addView(button)
                self.root.addView(row)
                self.row += 1
                if self.row == SIZE:
                    # What the host hands back is what the plugin made, by identity while it holds it.
                    first = self.root.getChildAt(0).getChildAt(0)
                    self.checks.append([self.root.getChildCount(), first is self.cells[0], first.getParent().getParent() == self.root])
                    # The editor is closed: nothing of it is referenced from here any more.
                    self.root, self.cells, self.row = None, [], 0
                    self.rounds += 1

            def keep_one(self):
                # A small layout that stays, whose rows and listeners the plugin does not hold itself.
                self.kept_root = LinearLayout(self.context)
                self.kept = []
                for index in range(4):
                    cell = Button(self.context)
                    cell.setText(str(index))
                    cell.setOnClickListener(Click(self, index))
                    holder = LinearLayout(self.context)
                    holder.addView(cell)
                    self.kept_root.addView(holder)
                    self.kept.append(cell)
                self.set_setting("root", [self.kept_root._handle, self.kept_root._class_name])
        """))
        let baseline = try await self.counts(stack, id)
        XCTAssertLessThan(baseline.objects, 8, "\(baseline)")
        let done = await stack.waitForStored(id, "done", timeout: 120)
        XCTAssertEqual(stack.stored(id, "error"), .null)
        XCTAssertEqual(done, .array(Array(repeating: .array([.integer(16), .bool(true), .bool(true)]), count: 6)), "\(stack.record(id)?.error ?? "-")")

        // What is left when the last round ended depends on when the SDK last collected; the limits were never hit.
        let finished = try await self.counts(stack, id)
        XCTAssertLessThan(finished.objects, 4096, "\(finished)")
        XCTAssertLessThan(finished.callbacks, 1100, "\(finished)")

        self.pause(stack)
        // Kept: the root, four holders and four buttons, with four listener proxies and their callbacks.
        let kept = try await self.eventually(stack, id) { $0.objects <= baseline.objects + 13 }
        XCTAssertEqual(kept.objects, baseline.objects + 13, "\(kept) after \(finished), from \(baseline)")
        XCTAssertEqual(kept.views, baseline.views + 9)
        XCTAssertEqual(kept.callbacks, 4, "one per listener that stayed; the 1,536 of the discarded grids are forgotten")
        XCTAssertEqual(kept.held, baseline.held + 9, "the root, the buttons and the listeners' own proxies are the plugin's")
        let nativeViews = stack.service.host.nativeViewCount(owner: id)
        XCTAssertEqual(Int64(nativeViews), kept.views, "no view outlives its table entry")

        // The layout that stayed still works: a click reaches the listener with the very button the plugin holds.
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])])
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let cell = try XCTUnwrap(native.bridgeChildren.dropFirst(2).first?.bridgeChildren.first)
        cell.callback?(try XCTUnwrap(cell.clickCallback), [])
        let clicked = await stack.waitForStored(id, "clicked")
        XCTAssertEqual(clicked, .array([.integer(2), .bool(true), .bool(true), .bool(true), .bool(true), .string("by key"), .bool(true)]))

        await stack.remove(id)
    }

    /// A drawing loop: thousands of `Paint`, `RectF` and `Path` objects that live for one iteration each.
    func testShortLivedObjectsAreFreedAsTheLoopRuns() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_lifetime_loop", """
        from android.graphics import Paint, Path, RectF
        from android_utils import run_on_ui_thread
        from base_plugin import BasePlugin

        \(AyuEndToEnd.recorder)

        FRAMES = 60
        PER_FRAME = 100


        class LoopPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.frames, self.widths = 0, 0
                self.set_setting("kinds", [type(Paint()).__name__, type(RectF()).__name__, type(Path()).__name__])
                run_on_ui_thread(self.frame, 400)

            def frame(self):
                try:
                    for index in range(PER_FRAME):
                        paint = Paint()
                        paint.setColor(-1)
                        paint.setStrokeWidth(2.0 + index)
                        rect = RectF(0.0, 0.0, 10.0 + index, 10.0)
                        path = Path()
                        path.moveTo(0.0, 0.0)
                        path.lineTo(rect.width(), paint.getStrokeWidth())
                        self.widths += int(rect.width())
                except BaseException as error:
                    self.set_setting("error", type(error).__name__ + ": " + str(error))
                    return
                self.frames += 1
                if self.frames < FRAMES:
                    run_on_ui_thread(self.frame)
                else:
                    self.set_setting("done", [self.frames, self.widths])
        """))
        let kinds = stack.stored(id, "kinds").array ?? []
        XCTAssertEqual([kinds.first, kinds.last], [.string("RemoteObject"), .string("RemoteObject")], "a Paint and a Path are host objects (a RectF is a Python value)")
        let baseline = try await self.counts(stack, id)
        let done = await stack.waitForStored(id, "done", timeout: 120)
        XCTAssertEqual(stack.stored(id, "error"), .null, "\(stack.record(id)?.error ?? "-")")
        XCTAssertEqual(done, .array([.integer(60), .integer(60 * (100 * 10 + 4950))]))
        // 12,000 objects were made, more than the table holds at once; no reference cycle, so no collection across
        // both sides is needed: the batches of dropped references are enough.
        let after = try await self.counts(stack, id)
        XCTAssertLessThan(after.objects, baseline.objects + 400, "\(after) from \(baseline)")
        self.pause(stack)
        // The plugin keeps no host object at all, so nothing is left, not even what the first frame started with.
        let settled = try await self.eventually(stack, id) { $0.objects == 0 }
        XCTAssertEqual(settled, Counts(objects: 0, views: 0, callbacks: 0, held: 0), "from \(baseline)")
        await stack.remove(id)
    }
}
