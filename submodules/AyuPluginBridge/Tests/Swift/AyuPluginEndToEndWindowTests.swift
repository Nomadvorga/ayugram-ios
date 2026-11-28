import Foundation
import XCTest
@testable import AyuPluginBridge

/// Dialog windows, the application's window, the window service and the audio service through the real
/// SDK and interpreter. Each plugin passes the member-aware preflight against the host's own tables
/// before it runs. This runner has no window, so whatever needs the screen goes as far as the host's
/// own check for it: the host must accept the whole description and fail only for the missing screen.
@MainActor
final class AyuPluginEndToEndWindowTests: XCTestCase {
    func testAGameDialogIsBuiltAsThePluginsBuildItAndStopsOnlyAtTheScreen() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_window_dialog", """
        from android.graphics import Color
        from android.graphics.drawable import ColorDrawable
        from android.media import AudioManager
        from android.view import Gravity, ViewGroup, Window, WindowManager
        from android.widget import FrameLayout, TextView
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from hook_utils import find_class
        from java import dynamic_proxy

        \(AyuEndToEnd.recorder)


        class DialogPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                classes = {
                    "Dialog": find_class("android.app.Dialog"),
                    "OnDismiss": find_class("android.content.DialogInterface$OnDismissListener"),
                    "OnKey": find_class("android.content.DialogInterface$OnKeyListener"),
                    "SysUi": find_class("android.view.View$OnSystemUiVisibilityChangeListener"),
                }
                act = get_last_fragment().getParentActivity()
                self.record("activity", lambda: [act.getVolumeControlStream(), act.setVolumeControlStream(AudioManager.STREAM_MUSIC),
                                                 act.getVolumeControlStream(), act.getRequestedOrientation(), act.setRequestedOrientation(0),
                                                 act.getRequestedOrientation()])
                layout = FrameLayout(act)
                layout.setBackgroundColor(Color.parseColor("#70c5ce"))
                button = TextView(act)
                button.setText("x")
                params = FrameLayout.LayoutParams(-2, -2)
                params.gravity = Gravity.TOP | Gravity.RIGHT
                layout.addView(button, params)

                dialog = classes["Dialog"](act, 16974122)
                dialog.setContentView(layout)
                window = dialog.getWindow()
                keys = []

                class SysListener(dynamic_proxy(classes["SysUi"])):
                    def onSystemUiVisibilityChange(self, visibility):
                        keys.append(visibility)

                class KeyListener(dynamic_proxy(classes["OnKey"])):
                    def onKey(self, shown, code, event):
                        return code == 4 and event.getAction() == 1

                class Dismiss(dynamic_proxy(classes["OnDismiss"])):
                    def onDismiss(self, shown):
                        act.setRequestedOrientation(-1)

                def configure():
                    window.setLayout(-1, -1)
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    decor = window.getDecorView()
                    decor.setSystemUiVisibility(5894)
                    decor.setOnSystemUiVisibilityChangeListener(SysListener())
                    dialog.setOnKeyListener(KeyListener())
                    dialog.setOnDismissListener(Dismiss())
                    attributes = window.getAttributes()
                    return [isinstance(decor, ViewGroup), decor.getSystemUiVisibility(), attributes.width, attributes.height,
                            attributes.flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON, layout.getParent() is not None,
                            dialog.isShowing()]
                self.record("configured", configure)
                self.record("show", dialog.show)
                self.record("showing", dialog.isShowing)
                self.record("dismiss", dialog.dismiss)

                # A floating card: a fixed size in the middle on a transparent window.
                card = classes["Dialog"](act)
                self.record("card", lambda: [card.requestWindowFeature(Window.FEATURE_NO_TITLE), card.setContentView(FrameLayout(act)),
                                             card.setCancelable(True), card.getWindow().setLayout(320, 480),
                                             card.getWindow().setGravity(Gravity.CENTER),
                                             card.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE),
                                             card.getWindow().setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT)),
                                             card.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND),
                                             card.getWindow().getAttributes().width])
                self.record("card_show", card.show)
                self.record("late_feature", lambda: card.requestWindowFeature(Window.FEATURE_NO_TITLE))
                self.record("unknown_theme", lambda: classes["Dialog"](act, 12345))
                self.record("secure", lambda: window.addFlags(getattr(WindowManager.LayoutParams, "FLAG_" + "SECURE")))
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("activity"), .array([.integer(-2_147_483_648), .null, .integer(3), .integer(-1), .null, .integer(0)]))
        XCTAssertEqual(stored("configured"), .array([.bool(true), .integer(5894), .integer(-1), .integer(-1), .integer(0x80), .bool(true), .bool(false)]))
        // The host took the whole window description and stopped at the presenter.
        XCTAssertEqual(stored("show").string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(stored("show"))")
        XCTAssertEqual(stored("showing"), .bool(false))
        XCTAssertEqual(stored("dismiss"), .null)
        XCTAssertEqual(stored("card"), .array([.bool(true), .null, .null, .null, .null, .null, .null, .null, .integer(320)]))
        XCTAssertEqual(stored("card_show").string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(stored("card_show"))")
        XCTAssertEqual(stored("late_feature").string?.hasPrefix("!AndroidRuntimeException"), true, "\(stored("late_feature"))")
        XCTAssertEqual(stored("unknown_theme").string?.hasPrefix("!UnsupportedAPI"), true, "\(stored("unknown_theme"))")
        XCTAssertEqual(stored("secure").string?.contains("FLAG_SECURE"), true, "\(stored("secure"))")
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }

    func testTheApplicationsWindowTheWindowServiceAndAudio() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let saved = AyuBridgeScreenWake.environment
        defer { AyuBridgeScreenWake.environment = saved }
        let disabled = AyuTestBox<[Bool]>([])
        AyuBridgeScreenWake.environment = .init(isDisabled: { false }, setDisabled: { value in disabled.update { $0.append(value) } })
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_window_service", """
        from android.content import Context
        from android.graphics import PixelFormat
        from android.media import AudioManager
        from android.view import Gravity, ViewGroup, WindowManager
        from android.widget import FrameLayout, TextView
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from org.telegram.messenger import ApplicationLoader

        \(AyuEndToEnd.recorder)


        class WindowPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                act = get_last_fragment().getParentActivity()
                window = act.getWindow()
                self.record("keep", lambda: [window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON),
                                             window.getAttributes().flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                                             window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON), window is act.getWindow()])
                # Refused members are spelled indirectly so preflight lets the probes run.
                self.record("restyle", lambda: getattr(window, "set" + "Layout")(-1, -1))
                self.record("decor", lambda: window.getDecorView())

                manager = ApplicationLoader.applicationContext.getSystemService(Context.WINDOW_SERVICE)
                self.record("display", lambda: manager.getDefaultDisplay().getRotation())
                panel = TextView(act)
                params = WindowManager.LayoutParams()
                params.width, params.height = 260, WindowManager.LayoutParams.WRAP_CONTENT
                params.flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                params.format = PixelFormat.TRANSLUCENT
                params.gravity = Gravity.TOP | Gravity.LEFT
                params.type = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                self.record("overlay", lambda: manager.addView(panel, params))
                self.record("not_attached", lambda: manager.removeView(panel))
                params.flags |= getattr(WindowManager.LayoutParams, "FLAG_" + "WATCH_OUTSIDE_TOUCH")
                self.record("outside_flag", lambda: manager.addView(panel, params))

                audio = act.getSystemService(Context.AUDIO_SERVICE)
                heard = []
                self.record("audio", lambda: [audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC), 0 <= audio.getStreamVolume(AudioManager.STREAM_MUSIC) <= 16,
                                              audio.abandonAudioFocus(None), isinstance(audio, AudioManager)])
                self.record("ring", lambda: audio.getStreamVolume(AudioManager.STREAM_RING))
                self.record("set_volume", lambda: getattr(audio, "set" + "StreamVolume")(3, 1, 0))
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("keep"), .array([.null, .integer(0x80), .null, .bool(true)]))
        XCTAssertEqual(disabled.value, [true, false], "FLAG_KEEP_SCREEN_ON of the activity is the idle timer")
        XCTAssertEqual(stored("restyle").string?.hasPrefix("!UnsupportedAPI"), true, "\(stored("restyle"))")
        // No window in this runner: the application's decor view, the display and an overlay all stop at the screen.
        for key in ["decor", "display", "overlay"] {
            XCTAssertEqual(stored(key).string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(key): \(stored(key))")
        }
        XCTAssertEqual(stored("not_attached").string?.hasPrefix("!IllegalArgumentException"), true, "\(stored("not_attached"))")
        XCTAssertEqual(stored("outside_flag").string?.contains("FLAG_WATCH_OUTSIDE_TOUCH"), true, "\(stored("outside_flag"))")
        XCTAssertEqual(stored("audio"), .array([.integer(16), .bool(true), .integer(1), .bool(true)]))
        XCTAssertEqual(stored("ring").string?.hasPrefix("!UnsupportedAPI"), true, "\(stored("ring"))")
        XCTAssertEqual(stored("set_volume").string?.hasPrefix("!"), true, "\(stored("set_volume"))")
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }

    func testWalkingTheApplicationsViewsIsAPreflightBlocker() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let record = try await stack.install(AyuEndToEnd.source(id: "e2e_window_walk", """
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment


        class WalkPlugin(BasePlugin):
            def on_plugin_load(self):
                root = get_last_fragment().getParentActivity().getWindow().getDecorView()
                self.walk(root)

            def walk(self, view):
                for index in range(view.getChildCount()):
                    self.walk(view.getChildAt(index))
        """))
        XCTAssertEqual(record.blockers.sorted(), ["OPERATION: sdk.unprovided_member (getDecorView().getChildAt)",
                                                  "OPERATION: sdk.unprovided_member (getDecorView().getChildCount)"], "\(record.blockers)")
        await stack.remove(record.id)
    }
}
