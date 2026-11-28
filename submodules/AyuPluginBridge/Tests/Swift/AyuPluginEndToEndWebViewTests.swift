import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.webkit` through the real SDK and interpreter: a plugin builds a web view the way the
/// corpus plugins do (settings, a page from a string, polling it with `evaluateJavascript`), and
/// one with a client subclass and a JavaScript interface. The pages are local strings. The
/// plugin passes the member-aware preflight against the host's own tables before it runs.
@MainActor
final class AyuPluginEndToEndWebViewTests: XCTestCase {
    override func setUp() async throws {
        AyuBridgeWebView.persistsWebsiteData = false
    }

    func testAPluginLoadsAPageAndTalksToIt() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_web_view", """
        import json

        from android.graphics import Color
        from android.webkit import CookieManager, WebView, WebViewClient
        from android.widget import FrameLayout
        from android_utils import run_on_ui_thread
        from base_plugin import BasePlugin
        from hook_utils import find_class
        from java import dynamic_proxy

        \(AyuEndToEnd.recorder)

        PAGE = ("<html><head><meta name='viewport' content='width=device-width, initial-scale=1'></head><body><script>"
                "window.queue = ['ready:' + location.host]; var total = 0;"
                "function add(n) { total += n; window.queue.push('total:' + total); }"
                "</script></body></html>")
        TALKING = ("<html><body><script>"
                   "window.answer = String(Host.post('hello', 2, true));"
                   "</script></body></html>")


        class WebPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                holder = FrameLayout(None)
                web = WebView(None)
                settings = web.getSettings()
                self.record("settings", lambda: [settings.setJavaScriptEnabled(True), settings.setDomStorageEnabled(True),
                                                 settings.setUseWideViewPort(False), settings.setDatabasePath("/nowhere"),
                                                 settings.setMediaPlaybackRequiresUserGesture(False),
                                                 settings.getJavaScriptEnabled(), settings.getUseWideViewPort(), web.getSettings() is settings])
                # Spelled indirectly so the refusal is seen at run time.
                self.record("file_access", lambda: getattr(settings, "setAllow" + "FileAccess")(True))
                self.record("cookies", lambda: CookieManager.getInstance().setAcceptThirdPartyCookies(web, False))
                self.record("view", lambda: [web.setBackgroundColor(Color.parseColor("#FF101014")),
                                             web.setLayerType(WebView.LAYER_TYPE_HARDWARE, None),
                                             web.setVerticalScrollBarEnabled(False), web.setHorizontalScrollBarEnabled(False),
                                             web.setWebViewClient(find_class("android.webkit.WebViewClient")()),
                                             hasattr(web, "evaluateJavascript"), web.getUrl()])
                self.record("load", lambda: [web.loadDataWithBaseURL("https://localhost/", PAGE, "text/html", "utf-8", None), web.getUrl()])
                self.record("layout", lambda: [web.setLayoutParams(FrameLayout.LayoutParams(-1, -1)), holder.addView(web),
                                               holder.getChildCount(), web.getParent() is holder])
                # Preflight reports a literal file URL; these are built at run time to see the host's own refusal.
                files = "file" + ":///"
                self.record("blocked", lambda: web.loadUrl(files + "etc/hosts"))
                self.record("blocked_base", lambda: web.loadDataWithBaseURL(files + "android_asset/", PAGE, "text/html", "utf-8", None))
                self.web, self.seen, self.polls = web, [], 0
                plugin = self

                class Drain(dynamic_proxy(find_class("android.webkit.ValueCallback"))):
                    def onReceiveValue(self, value):
                        plugin.drained(value)

                self.drain = Drain
                run_on_ui_thread(self.poll, 30)
                self.talk()

            def poll(self):
                self.polls += 1
                self.web.evaluateJavascript("window.queue ? JSON.stringify(window.queue.splice(0)) : '[]'", self.drain())

            def drained(self, value):
                # The value is the JSON text of a string that holds JSON.
                events = json.loads(json.loads(value))
                self.seen.extend(events)
                if "ready:localhost" in events:
                    self.web.evaluateJavascript("add(2); add(3);", None)
                if "total:5" in self.seen:
                    self.set_setting("polled", self.seen)
                    self.record("destroyed", lambda: [self.web.destroy(), self.web.getUrl(), self.web.loadUrl("about:blank")])
                elif self.polls < 400:
                    run_on_ui_thread(self.poll, 30)

            def talk(self):
                plugin = self

                class Client(WebViewClient):
                    def onPageFinished(self, view, url):
                        plugin.set_setting("finished", [url, view is plugin.second])
                        view.evaluateJavascript("window.answer", lambda value: plugin.set_setting("answer", value))

                class Host:
                    def post(self, text, number, flag):
                        plugin.set_setting("posted", [text, number, flag])

                second = WebView(None)
                self.second = second
                second.getSettings().setJavaScriptEnabled(True)
                self.record("second", lambda: [second.setWebViewClient(Client()), second.addJavascriptInterface(Host(), "Host"),
                                               second.loadDataWithBaseURL(None, TALKING, "text/html", "utf-8", None)])
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("settings"), .array([.null, .null, .null, .null, .null, .bool(true), .bool(false), .bool(true)]))
        XCTAssertEqual(stored("file_access").string?.hasPrefix("!BridgeError: UNSUPPORTED_API"), true, "\(stored("file_access"))")
        XCTAssertEqual(stored("cookies"), .null)
        XCTAssertEqual(stored("view"), .array([.null, .null, .null, .null, .null, .bool(true), .null]))
        XCTAssertEqual(stored("load"), .array([.null, .string("about:blank")]))
        XCTAssertEqual(stored("layout"), .array([.null, .null, .integer(1), .bool(true)]))
        XCTAssertEqual(stored("blocked").string?.hasPrefix("!BridgeError: UNSUPPORTED_API"), true, "\(stored("blocked"))")
        XCTAssertEqual(stored("blocked_base").string?.hasPrefix("!BridgeError: UNSUPPORTED_API"), true, "\(stored("blocked_base"))")
        XCTAssertEqual(stored("second"), .array([.null, .null, .null]))

        // The page is polled until it reports the calls the plugin made into it.
        let polled = await stack.waitForStored(id, "polled", timeout: 30)
        XCTAssertEqual(polled, .array([.string("ready:localhost"), .string("total:2"), .string("total:5")]))
        let destroyed = await stack.waitForStored(id, "destroyed", timeout: 10)
        XCTAssertEqual(destroyed, .array([.null, .null, .null]))

        // The client subclass hears the page finish; the page's call reaches the interface object and gets undefined.
        let finished = await stack.waitForStored(id, "finished", timeout: 30)
        XCTAssertEqual(finished, .array([.string("about:blank"), .bool(true)]))
        let posted = await stack.waitForStored(id, "posted", timeout: 10)
        XCTAssertEqual(posted, .array([.string("hello"), .integer(2), .bool(true)]))
        let answer = await stack.waitForStored(id, "answer", timeout: 10)
        XCTAssertEqual(answer, .string("\"undefined\""))

        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: id), 1, "The destroyed view is gone, the second one lives")
        await stack.remove(id)
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: id), 0, "Removing the plugin tears its pages down")
    }
}
