import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// The widgets of `chat_stats` through the real SDK and host: the radio group of its set-up dialog, the layered
/// progress drawable animated with `ObjectAnimator.ofInt`, and the divider of its result.
@MainActor
final class AyuWave9SmallEndToEndTests: XCTestCase {
    func testTheChoiceTheProgressBarAndTheDividerOfAStatisticsPlugin() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_stats", """
        from android.animation import ObjectAnimator
        from android.graphics.drawable import GradientDrawable, ClipDrawable, LayerDrawable
        from android.view import Gravity
        from android.view.animation import DecelerateInterpolator
        from android.widget import TextView, LinearLayout, RadioGroup, RadioButton, ProgressBar
        from base_plugin import BasePlugin
        from org.telegram.messenger import ApplicationLoader

        \(AyuEndToEnd.recorder)


        def md3(track_color, indicator_color, radius_px):
            track = GradientDrawable()
            track.setShape(GradientDrawable.RECTANGLE)
            track.setCornerRadius(float(radius_px))
            track.setColor(track_color)
            fill = GradientDrawable()
            fill.setShape(GradientDrawable.RECTANGLE)
            fill.setCornerRadius(float(radius_px))
            fill.setColor(indicator_color)
            clip = ClipDrawable(fill, Gravity.START, ClipDrawable.HORIZONTAL)
            layers = LayerDrawable([track, clip])
            layers.setId(0, 0x01020000)
            layers.setId(1, 0x0102000d)
            return layers


        class StatsPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                act = ApplicationLoader.applicationContext
                container = LinearLayout(act)
                container.setOrientation(LinearLayout.VERTICAL)
                heard, buttons = [], []

                def choose():
                    rg = RadioGroup(act)
                    rg.setOrientation(LinearLayout.VERTICAL)
                    for idx, lbl in enumerate(["500", "1 000", "5 000"]):
                        rb = RadioButton(act)
                        rb.setId(idx)
                        rb.setText(lbl)
                        rb.setTextSize(14.0)
                        rb.setTextColor(-14737633)
                        rg.addView(rb)
                        buttons.append(rb)
                    rg.setOnCheckedChangeListener(lambda group, checked: heard.append(checked))
                    rg.check(1)
                    container.addView(rg)
                    first = [rg.getCheckedRadioButtonId(), [rb.isChecked() for rb in buttons], list(heard)]
                    buttons[2].performClick()
                    return first + [rg.getCheckedRadioButtonId(), [rb.isChecked() for rb in buttons], container.getChildCount()]

                self.record("choice", choose)

                def progress():
                    bar = ProgressBar(act, None, 0x01010078)
                    bar.setMax(1000)
                    bar.setProgress(0)
                    layers = md3(-2890755, -16033840, 8)
                    bar.setProgressDrawable(layers)
                    container.addView(bar, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 14))
                    self.bar, self.layers = bar, layers
                    return [layers.getNumberOfLayers(), layers.getId(1), bar.getProgress()]

                self.record("progress", progress)

                def animate():
                    anim = ObjectAnimator.ofInt(self.bar, "progress", self.bar.getProgress(), 200)
                    anim.setDuration(260)
                    anim.setInterpolator(DecelerateInterpolator())
                    anim.start()
                    anim.end()
                    return [self.bar.getProgress(), anim.isRunning()]

                self.record("animated", animate)

                def divider():
                    div = TextView(act)
                    div.setHeight(1)
                    div.setBackgroundColor(570425344)
                    container.addView(div)
                    return [div.getMinHeight(), container.getChildCount()]

                self.record("divider", divider)
                self.record("background", lambda: container.setBackground(self.layers))
                self.set_setting("bar", [self.bar._handle, self.bar._class_name])
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        // check(1) is heard twice, as on Android; the click moves the check to the third button.
        XCTAssertEqual(stored("choice"), .array([.integer(1), .array([.bool(false), .bool(true), .bool(false)]), .array([.integer(1), .integer(1)]),
                                                 .integer(2), .array([.bool(false), .bool(false), .bool(true)]), .integer(1)]))
        XCTAssertEqual(stored("progress"), .array([.integer(2), .integer(0x0102_000d), .integer(0)]))
        XCTAssertEqual(stored("animated"), .array([.integer(200), .bool(false)]))
        XCTAssertEqual(stored("divider"), .array([.integer(1), .integer(3)]))
        XCTAssertEqual(stored("background").string?.hasPrefix("!BridgeError: UNSUPPORTED_API"), true, "\(stored("background"))")
        await stack.remove(id)
    }

    /// `link_guard`: its settings row with a wrapping detail, and its self-update handed to the application's
    /// import screen. The runner shows no screen, so the host's answer is that none is visible; a file outside the
    /// plugin storage is refused before that.
    func testADetailRowFallsBackAndADownloadedUpdateIsOfferedToTheImportScreen() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_guard", """
        import os
        import tempfile
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from com.exteragram.messenger.plugins import PluginsController
        from file_utils import get_plugins_dir
        from java.io import File as JavaFile
        from org.telegram.messenger import ApplicationLoader
        from org.telegram.ui.Cells import TextDetailSettingsCell
        from ui.settings import Text, Custom

        \(AyuEndToEnd.recorder)


        class GuardPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.notes = []
                self.record("row", self._row)
                self.record("engine", lambda: [
                    type(PluginsController.getPluginEngine(JavaFile("/x/update.plugin"))).__name__,
                    PluginsController.getPluginEngine(JavaFile("/x/notes.txt")),
                    PluginsController.getInstance().getPluginEngine("no_such_plugin"),
                    type(PluginsController.getInstance().getPluginEngine("e2e_wave9_guard")).__name__])
                self.record("inside", self._launch, os.path.join(get_plugins_dir(), "link_guard_1_8_0.plugin"))
                self.record("outside", self._launch, os.path.join(tempfile.gettempdir(), "link_guard_1_8_0.plugin"))
                self.record("other_kind", self._launch, os.path.join(get_plugins_dir(), "link_guard_1_8_0.txt"))
                self.record("notes", lambda: self.notes)

            def _row(self):
                cell = TextDetailSettingsCell(ApplicationLoader.applicationContext)
                cell.setMultilineDetail(True)
                cell.setTextAndValue("Database", "Updated today, 120 000 domains", False)
                kinds = [cell.getTextView().getClass().getName(), str(cell.getValueTextView().getText())]
                try:
                    rows = [Custom(view=cell, on_click=lambda *args: None)]
                except Exception as e:
                    self.notes.append("row: " + type(e).__name__)
                    rows = [Text(text="Database", subtext="Updated today", on_click=lambda *args: None)]
                return kinds + [type(rows[0]).__name__]

            def _launch(self, path):
                with open(path, "wb") as handle:
                    handle.write(b'__id__ = "link_guard"\\n__version__ = "1.8.0"\\n')
                try:
                    if PluginsController.getPluginEngine(JavaFile(path)) is None:
                        return "no engine"
                    PluginsController.getInstance().showInstallDialog(object(), path, True)
                    return "shown"
                except Exception as e:
                    return str(e).split(":")[0]
                finally:
                    os.remove(path)
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("row"), .array([.string("android.widget.TextView"), .string("Updated today, 120 000 domains"), .string("Text")]))
        XCTAssertEqual(stored("notes"), .array([.string("row: UnsupportedAPI")]))
        XCTAssertEqual(stored("engine"), .array([.string("PluginsEngine"), .null, .null, .string("PluginsEngine")]))
        // The file of the plugin storage is accepted; what is missing in the runner is a screen to show it on.
        XCTAssertEqual(stored("inside"), .string("SCREEN_UNAVAILABLE"))
        XCTAssertEqual(stored("outside"), .string("UNSUPPORTED_API"))
        XCTAssertEqual(stored("other_kind"), .string("no engine"))
        await stack.remove(id)
    }
}
