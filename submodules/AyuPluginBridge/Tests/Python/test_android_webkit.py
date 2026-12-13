"""``android.webkit``: the SDK half of the host's ``WebView``; fake host and synthetic sources only."""
from __future__ import annotations

import json
import sys

import test_sdkport_ui as ui

import ayu_bridge as bridge

WEB = "android.webkit.WebView"
HOST_METHODS = ["loadUrl", "loadData", "loadDataWithBaseURL", "getUrl", "stopLoading", "clearCache", "clearHistory", "onPause",
                "setBackgroundColor", "setLayerType", "requestFocus", "removeAllViews", "evaluateScript", "setWebSource",
                "applyWebSetting", "readWebSetting", "setWebClient", "answerNavigation", "addWebInterface", "removeWebInterface",
                "setWebConsole", "destroyWebView"]


class WebHost(ui.UIHost):
    """The fake UI host with the web view class: it records the member calls and keeps the settings."""

    def __init__(self):
        super().__init__()
        self.capabilities["classes"] += [WEB, "android.net.Uri"]
        self.web_calls = []
        self.settings_seen = {}
        self.fail = None

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        target = arguments.get("target", {}) if isinstance(arguments, dict) else {}
        if target.get("$class") == WEB:
            if operation == "java.member" and arguments["name"] in HOST_METHODS:
                return {"kind": "method"}
            if operation == "java.invoke":
                name, args = arguments["name"], arguments["args"]
                self.web_calls.append((name, args))
                if self.fail == name:
                    raise bridge.UnsupportedAPI("refused by the fake host")
                if name == "applyWebSetting":
                    if args[0].startswith("allow") and args[1] is True:
                        raise bridge.UnsupportedAPI("WebSettings." + args[0] + " = true")
                    self.settings_seen[args[0]] = args[1]
                if name == "readWebSetting":
                    return self.settings_seen.get(args[0], False)
                return None
        return super().perform(request)

    def calls(self, name):
        return [args for called, args in self.web_calls if called == name]


class Case(ui.Case):
    def setUp(self):
        super().setUp()
        self.host = WebHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def event(self, view, *payload):
        """What the host sends through the plugin's web callback: the view, then the event."""
        (source,), = self.host.calls("setWebSource")
        return ui.invoke("sample", source, [{"$handle": view._handle, "$class": WEB}, *payload])


class SettingsTests(Case):
    def test_settings_are_one_object_per_view_and_reach_the_host_by_name(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            web_class = bridge.runtime.jclass(WEB)
            view = web_class(None)
            settings = view.getSettings()
            self.assertIs(view.getSettings(), settings)
            self.assertIsInstance(settings, bridge.runtime.jclass("android.webkit.WebSettings"))
            self.assertIsNot(web_class(None).getSettings(), settings)
            settings.setJavaScriptEnabled(True)
            settings.setDomStorageEnabled(True)
            settings.setUseWideViewPort(True)
            settings.setLoadWithOverviewMode(True)
            settings.setBuiltInZoomControls(True)
            settings.setDisplayZoomControls(False)
            settings.setMediaPlaybackRequiresUserGesture(False)
            settings.setCacheMode(settings.LOAD_CACHE_ELSE_NETWORK)
            settings.setMixedContentMode(type(settings).MIXED_CONTENT_COMPATIBILITY_MODE)
            settings.setUserAgentString("Agent/1")
            settings.setAllowFileAccess(False)
            self.assertEqual(self.host.calls("applyWebSetting"), [
                ["javaScriptEnabled", True], ["domStorageEnabled", True], ["useWideViewPort", True], ["loadWithOverviewMode", True],
                ["builtInZoomControls", True], ["displayZoomControls", False], ["mediaPlaybackRequiresUserGesture", False],
                ["cacheMode", 1], ["mixedContentMode", 2], ["userAgentString", "Agent/1"], ["allowFileAccess", False]])
            self.assertIs(settings.getJavaScriptEnabled(), True)
            self.assertEqual(settings.getCacheMode(), 1)
            self.assertIs(settings.getAllowFileAccess(), False)
            self.assertFalse(settings.getBlockNetworkLoads())
            settings.setBlockNetworkLoads(True)
            self.assertIs(settings.getBlockNetworkLoads(), True)
            self.assertEqual(self.host.calls("applyWebSetting")[-1], ["blockNetworkLoads", True])
            with self.assertRaises(TypeError):
                settings.setBlockNetworkLoads(1)

            # Deprecated on Android since API 19 and without effect there: nothing is sent.
            before = len(self.host.web_calls)
            settings.setDatabasePath("/data/anything")
            self.assertEqual(len(self.host.web_calls), before)

            # A switch the host cannot turn on fails where it is set, so the rest of a setup does not run on a lie.
            with self.assertRaises(bridge.BridgeError) as refused:
                settings.setAllowFileAccess(True)
            self.assertEqual(refused.exception.code, "UNSUPPORTED_API")
            for call in (lambda: settings.setJavaScriptEnabled(1), lambda: settings.setCacheMode(True),
                         lambda: settings.setUserAgentString(5), lambda: settings.setDatabasePath(5)):
                with self.assertRaises(TypeError):
                    call()
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass("android.webkit.WebSettings")(view)
            with self.assertRaises(AttributeError):
                settings.setGeolocationEnabled(True)

    def test_inherited_constants_and_the_singletons(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            web_class = bridge.runtime.jclass(WEB)
            self.assertEqual((web_class.LAYER_TYPE_NONE, web_class.LAYER_TYPE_SOFTWARE, web_class.LAYER_TYPE_HARDWARE), (0, 1, 2))
            view = web_class(None)
            cookies_class = bridge.runtime.jclass("android.webkit.CookieManager")
            cookies = cookies_class.getInstance()
            self.assertIs(cookies_class.getInstance(), cookies)
            # WebKit's state: first-party cookies accepted, third-party ones blocked.
            self.assertIsNone(cookies.setAcceptThirdPartyCookies(view, False))
            self.assertIs(cookies.acceptThirdPartyCookies(view), False)
            self.assertIsNone(cookies.setAcceptCookie(True))
            self.assertIs(cookies.acceptCookie(), True)
            with self.assertRaises(bridge.UnsupportedAPI):
                cookies.setAcceptThirdPartyCookies(view, True)
            with self.assertRaises(bridge.UnsupportedAPI):
                cookies.setAcceptCookie(False)
            with self.assertRaises(TypeError):
                cookies.setAcceptThirdPartyCookies(object(), False)
            with self.assertRaises(AttributeError):
                cookies.removeAllCookies(None)
            storage_class = bridge.runtime.jclass("android.webkit.WebStorage")
            self.assertIs(storage_class.getInstance(), storage_class.getInstance())
            with self.assertRaises(AttributeError):
                storage_class.getInstance().deleteAllData()
            for cls in (cookies_class, storage_class):
                with self.assertRaises(bridge.UnsupportedAPI):
                    cls()


class ScriptTests(Case):
    def test_a_result_comes_back_to_the_callback_of_its_call(self):
        scope = self.load()
        from java import dynamic_proxy
        received = []
        with bridge.runtime.context(scope):
            view = bridge.runtime.jclass(WEB)(None)
            callback_class = bridge.runtime.jclass("android.webkit.ValueCallback")

            class Receiver(dynamic_proxy(callback_class)):
                def __init__(self, tag):
                    super().__init__()
                    self.tag = tag

                def onReceiveValue(self, value):
                    received.append((self.tag, value))

            before = len(scope.callbacks)
            # Without a callback nothing is registered and the host is told to drop the result.
            self.assertIsNone(view.evaluateJavascript("window.a = 1", None))
            self.assertEqual(self.host.calls("evaluateScript"), [["window.a = 1", 0]])
            self.assertEqual((len(scope.callbacks), self.host.calls("setWebSource")), (before, []))

            self.assertTrue(hasattr(view, "evaluateJavascript"))
            view.evaluateJavascript("1 + 1", Receiver("first"))
            view.evaluateJavascript("'x'", Receiver("second"))
            view.evaluateJavascript("3", lambda value: received.append(("plain", value)))
            # One callback for the plugin, however many results are asked for: polling registers nothing new.
            self.assertEqual((len(scope.callbacks), len(self.host.calls("setWebSource"))), (before + 1, 1))
            tokens = [args[1] for args in self.host.calls("evaluateScript")[1:]]
            self.assertEqual(len(set(tokens)), 3)
            self.assertNotIn(0, tokens)
            self.event(view, "value", tokens[1], '"x"')
            self.event(view, "value", tokens[0], "2")
            self.event(view, "value", tokens[0], "2")
            self.assertEqual(received, [("second", '"x"'), ("first", "2")])
            # Too large for the bridge: reported, never replaced by a made-up value.
            self.event(view, "value", tokens[2], None)
            self.assertEqual(len(received), 2)
            self.assertTrue(any("too large" in line for line in self.host.logged()))

            # Another view of the plugin shares the callback and keeps its own results.
            other = bridge.runtime.jclass(WEB)(None)
            other.evaluateJavascript("4", lambda value: received.append(("other", value)))
            self.assertEqual(len(scope.callbacks), before + 1)
            (source,), _ = self.host.calls("setWebSource")
            ui.invoke("sample", source, [{"$handle": other._handle, "$class": WEB}, "value", self.host.calls("evaluateScript")[-1][1], "4"])
            self.assertEqual(received[-1], ("other", "4"))

            for bad in (5, "text", callback_class):
                with self.assertRaises(TypeError):
                    view.evaluateJavascript("1", bad)
            with self.assertRaises(TypeError):
                view.evaluateJavascript(None, None)
            # A call the host refuses leaves no result waiting.
            self.host.fail = "evaluateScript"
            with self.assertRaises(bridge.BridgeError):
                view.evaluateJavascript("5", lambda value: received.append(value))
            self.host.fail = None
            import _ayu_javalib.android_webkit as webkit
            self.assertEqual(webkit._state(view).pending, {})

    def test_destroy_reaches_the_host_and_drops_what_the_sdk_kept(self):
        scope = self.load()
        received = []
        with bridge.runtime.context(scope):
            view = bridge.runtime.jclass(WEB)(None)
            view.evaluateJavascript("1", received.append)
            token = self.host.calls("evaluateScript")[-1][1]
            self.assertIsNone(view.destroy())
            self.assertEqual(self.host.calls("destroyWebView"), [[]])
            self.event(view, "value", token, "1")
            self.assertEqual(received, [])


class ClientTests(Case):
    def test_console_overloads_share_the_listener_and_stop_after_removal(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            view = bridge.runtime.jclass(WEB)(None)
            chrome = bridge.runtime.jclass("android.webkit.WebChromeClient")
            message = bridge.runtime.jclass("android.webkit.ConsoleMessage")
            events = []

            class Modern(chrome):
                def onConsoleMessage(self, msg):
                    events.append((msg.message(), msg.sourceId(), msg.lineNumber(), msg.messageLevel()))
                    return True

            class Legacy(chrome):
                def onConsoleMessage(self, text, line, source):
                    events.append((text, line, source))

            class Unsupported(chrome):
                def onJsAlert(self, *args):
                    raise AssertionError

            self.assertIsNone(view.getWebChromeClient())
            listener = Modern()
            view.setWebChromeClient(listener)
            self.assertIs(view.getWebChromeClient(), listener)
            with self.assertRaises(bridge.UnsupportedAPI):
                view.setWebChromeClient(Unsupported())
            with self.assertRaises(TypeError):
                view.setWebChromeClient(object())
            self.event(view, "console", "привет", "page", 81, "WARNING")
            view.setWebChromeClient(Legacy())
            self.event(view, "console", "two", "source", 82, "LOG")
            view.setWebChromeClient(None)
            self.event(view, "console", "late", "source", 83, "DEBUG")
            self.assertEqual(events, [("привет", "page", 81, message.MessageLevel.WARNING), ("two", 82, "source")])
            self.assertEqual(self.host.calls("setWebConsole"), [[True], [True], [False]])
            self.assertEqual(len(self.host.calls("setWebSource")), 1)

    def test_the_base_client_costs_no_callback_and_overrides_are_delivered(self):
        scope = self.load()
        events = []
        with bridge.runtime.context(scope):
            view = bridge.runtime.jclass(WEB)(None)
            client_class = bridge.runtime.jclass("android.webkit.WebViewClient")
            before = len(scope.callbacks)
            base = client_class()
            self.assertIsNone(view.setWebViewClient(base))
            self.assertIs(view.getWebViewClient(), base)
            self.assertEqual((self.host.calls("setWebClient"), len(scope.callbacks)), ([[True, []]], before))
            self.assertIs(base.shouldOverrideUrlLoading(view, "https://example.invalid/"), False)

            class Client(client_class):
                def onPageStarted(self, web, url, favicon):
                    events.append(("started", web is view, url, favicon))

                def onPageFinished(self, web, url):
                    events.append(("finished", web is view, url))

                def onReceivedError(self, web, code, description, failing):
                    events.append(("error", code, description, failing))

                def shouldOverrideUrlLoading(self, web, request):
                    events.append(("navigate", str(request), request.startswith("https://"), request.hasGesture(), request.isRedirect(),
                                   request.isForMainFrame(), request.getMethod()))
                    if "boom" in request:
                        raise RuntimeError("client failed")
                    return "blocked" in request

            view.setWebViewClient(Client())
            self.assertEqual(self.host.calls("setWebClient")[-1],
                             [True, ["onPageStarted", "onPageFinished", "onReceivedError", "shouldOverrideUrlLoading"]])
            self.assertEqual(len(scope.callbacks), before + 1)
            self.event(view, "page", "onPageStarted", "https://example.invalid/a")
            self.event(view, "page", "onPageFinished", "https://example.invalid/a")
            self.event(view, "error", client_class.ERROR_HOST_LOOKUP, "no host", "https://example.invalid/b")
            self.event(view, "navigate", 7, "https://example.invalid/blocked", True, False)
            self.event(view, "navigate", 8, "https://example.invalid/open", False, True)
            self.assertEqual(events, [
                ("started", True, "https://example.invalid/a", None), ("finished", True, "https://example.invalid/a"),
                ("error", -2, "no host", "https://example.invalid/b"),
                ("navigate", "https://example.invalid/blocked", True, True, False, True, "GET"),
                ("navigate", "https://example.invalid/open", True, False, True, True, "GET")])
            self.assertEqual(self.host.calls("answerNavigation"), [[7, True], [8, False]])
            # A client that raises did not allow the load.
            with self.assertRaises(RuntimeError):
                self.event(view, "navigate", 9, "https://example.invalid/boom", False, False)
            self.assertEqual(self.host.calls("answerNavigation")[-1], [9, True])

            # The API 23 form of onReceivedError gets a request and an error object.
            class Modern(client_class):
                def onReceivedError(self, web, request, error):
                    events.append((str(request), error.getErrorCode(), error.getDescription()))

            view.setWebViewClient(Modern())
            self.assertEqual(self.host.calls("setWebClient")[-1], [True, ["onReceivedError"]])
            self.event(view, "error", -8, "timed out", "https://example.invalid/c")
            self.assertEqual(events[-1], ("https://example.invalid/c", -8, "timed out"))

            # A method nothing reports cannot be honoured, so the client is refused and the previous one stays.
            class Interceptor(client_class):
                def shouldInterceptRequest(self, web, request):
                    return None

            with self.assertRaises(bridge.UnsupportedAPI):
                view.setWebViewClient(Interceptor())
            self.assertIsInstance(view.getWebViewClient(), Modern)
            with self.assertRaises(TypeError):
                view.setWebViewClient(object())
            view.setWebViewClient(None)
            self.assertEqual(self.host.calls("setWebClient")[-1], [False, []])
            self.assertIs(type(view.getWebViewClient()), client_class)


class InterfaceTests(Case):
    def test_a_page_call_reaches_the_object_and_a_returned_value_is_refused(self):
        scope = self.load()
        calls = []

        class Bridge:
            def __init__(self):
                self.secret = 1

            def post(self, *values):
                calls.append(values)

            def total(self, a, b):
                return a + b

            def _hidden(self):
                calls.append("hidden")

        with bridge.runtime.context(scope):
            view = bridge.runtime.jclass(WEB)(None)
            self.assertIsNone(view.addJavascriptInterface(Bridge(), "Android"))
            self.assertEqual(self.host.calls("addWebInterface"), [["Android", ["post", "total"]]])
            self.event(view, "js", "Android", "post", json.dumps([1, 2.5, "x", True, None, {"a": 1}, [1]]))
            # Numbers, booleans and strings arrive; any other JavaScript value is null, as for a Java method.
            self.assertEqual(calls, [(1, 2.5, "x", True, None, None, None)])
            # Names outside the interface never run, whatever the page sends.
            self.event(view, "js", "Android", "_hidden", "[]")
            self.event(view, "js", "Other", "post", "[]")
            self.assertEqual(len(calls), 1)
            # The page already got undefined: a value has nowhere to go and is not passed off as delivered.
            with self.assertRaises(bridge.BridgeError) as raised:
                self.event(view, "js", "Android", "total", "[1, 2]")
            self.assertIn("returned a value", str(raised.exception))
            self.assertIsNone(view.addJavascriptInterface(None, "Nothing"))
            for bad in (5, "text", Bridge, len):
                with self.assertRaises(TypeError):
                    view.addJavascriptInterface(bad, "Android")
            with self.assertRaises(bridge.UnsupportedAPI):
                view.addJavascriptInterface(object(), "Empty")
            self.assertIsNone(view.removeJavascriptInterface("Android"))
            self.assertEqual(self.host.calls("removeWebInterface"), [["Android"]])
            self.event(view, "js", "Android", "post", "[]")
            self.assertEqual(len(calls), 1)


class PreflightTests(Case):
    BODY = ("    def on_plugin_load(self):\n"
            "        from java import dynamic_proxy\n"
            "        from android.webkit import WebView, WebViewClient, WebChromeClient, ValueCallback, CookieManager, WebStorage\n"
            "        class Result(dynamic_proxy(ValueCallback)):\n"
            "            def onReceiveValue(self, value):\n"
            "                pass\n"
            "        web = WebView(None)\n"
            "        settings = web.getSettings()\n"
            "        settings.setJavaScriptEnabled(True)\n"
            "        settings.setBlockNetworkLoads(True)\n"
            "        settings.setDomStorageEnabled(True)\n"
            "        settings.setDatabasePath('x')\n"
            "        CookieManager.getInstance().setAcceptThirdPartyCookies(web, False)\n"
            "        WebStorage.getInstance()\n"
            "        web.setWebViewClient(WebViewClient())\n"
            "        web.setWebChromeClient(WebChromeClient())\n"
            "        web.setLayerType(WebView.LAYER_TYPE_HARDWARE, None)\n"
            "        web.setBackgroundColor(0)\n"
            "        web.loadDataWithBaseURL('https://localhost/', '<p>x</p>', 'text/html', 'utf-8', None)\n"
            "        web.evaluateJavascript('1', Result())\n"
            "        web.loadUrl('about:blank')\n"
            "        web.destroy()\n")

    def test_preflight_knows_the_served_members_and_the_local_classes(self):
        self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][WEB] = {
            "constructor": True, "methods": HOST_METHODS, "fields": [], "writable_fields": [], "static_methods": [],
            "static_fields": ["VISIBLE"], "results": {}}
        report = json.loads(bridge.preflight_plugin_json(ui.fixtures.source(body=self.BODY)))
        self.assertEqual(report["blockers"], [])
        refused = self.BODY.replace("settings.setDomStorageEnabled(True)", "settings.setGeolocationEnabled(True)").replace(
            "web.setBackgroundColor(0)", "web.zoomIn()").replace("WebStorage.getInstance()", "WebStorage.getInstance().deleteAllData()")
        report = json.loads(bridge.preflight_plugin_json(ui.fixtures.source(body=refused)))
        self.assertEqual(sorted(item["detail"] for item in report["blockers"] if item["code"] == "MEMBER"),
                         ["android.webkit.WebSettings.setGeolocationEnabled", "android.webkit.WebStorage.deleteAllData",
                          "android.webkit.WebView.zoomIn"])

    def test_preflight_reports_the_calls_the_host_would_refuse(self):
        self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][WEB] = {
            "constructor": True, "methods": HOST_METHODS, "fields": [], "writable_fields": [], "static_methods": [],
            "static_fields": ["VISIBLE"], "results": {}}
        # Inside the plugin's own try block the refusal would only leave the page empty: preflight says it first.
        refused = self.BODY.replace("settings.setDomStorageEnabled(True)", (
            "try:\n"
            "            settings.setAllowFileAccess(True)\n"
            "            settings.setAllowContentAccess(False)\n"
            "            settings.setMixedContentMode(0)\n"
            "            settings.setCacheMode(settings.LOAD_CACHE_ONLY)\n"
            "            settings.setCacheMode(1)\n"
            "            web.loadDataWithBaseURL('file:///android_asset/', '<p>x</p>', 'text/html', 'utf-8', None)\n"
            "            web.loadUrl('http://example.invalid/')\n"
            "            web.loadUrl('javascript:void(0)')\n"
            "        except Exception:\n"
            "            pass"))
        report = json.loads(bridge.preflight_plugin_json(ui.fixtures.source(body=refused)))
        self.assertEqual(sorted(item["detail"] for item in report["blockers"]), [
            "sdk.unprovided_member (WebSettings.setAllowFileAccess(true))",
            "sdk.unprovided_member (WebSettings.setCacheMode(LOAD_CACHE_ONLY))",
            "sdk.unprovided_member (WebSettings.setMixedContentMode(MIXED_CONTENT_ALWAYS_ALLOW))",
            "sdk.unprovided_member (WebView.loadDataWithBaseURL(file: URL))",
            "sdk.unprovided_member (WebView.loadUrl(http: URL))"])

    def test_the_swift_table_names_only_host_members(self):
        # A name the SDK serves must not be in the host's table, or the host's answer would win.
        import _ayu_javalib.android_webkit as webkit
        from pathlib import Path
        root = Path(__file__).resolve().parents[2] / "Sources"
        engine = (root / "AyuBridgeWebView.swift").read_text(encoding="utf-8")
        host = (root / "AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        table = engine.split("static let members: [String: Int] = [", 1)[1].split("]", 1)[0]
        names = {item.split('"')[1] for item in table.split(",") if '"' in item}
        self.assertTrue({"loadUrl", "evaluateScript", "destroyWebView", "setWebSource"} <= names)
        self.assertEqual(names & set(webkit.HOST_MEMBERS[WEB]), set())
        literal = host.split("let webMethods: Set<String> = [", 1)[1].split("]", 1)[0]
        self.assertEqual({item.split('"')[1] for item in literal.split(",") if '"' in item}, names)
        self.assertIn('"android.webkit.WebView"', host.split("private static let viewClasses", 1)[1].split("\n", 1)[0])
