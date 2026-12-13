import Foundation
import UIKit
import WebKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `android.webkit.WebView` on a real `WKWebView`: pages are local strings, nothing is fetched
/// (the navigations that would leave the page go to the reserved `.invalid` domain).
@MainActor final class AyuWebViewTests: XCTestCase {
    private static let web = "android.webkit.WebView"
    private static let source: AyuBridgeValue = .object(["$callback": .string("events")])

    override func setUp() async throws {
        // Website data stays in memory: the runner is not an app with a container of its own.
        AyuBridgeWebView.persistsWebsiteData = false
        AyuBridgeWebView.navigationAnswerTimeout = 2
    }

    /// The events of the plugin's web callback, read in order.
    private final class Events {
        let host: AyuMemberTestHost
        private var cursor = 0
        init(_ host: AyuMemberTestHost) { self.host = host }

        /// The next event (without the view it starts with) that matches, or nil after `timeout`.
        func next(timeout: TimeInterval = 20, where matches: ([AyuBridgeValue]) -> Bool) async -> [AyuBridgeValue]? {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                let all = self.host.callbacks.value
                while self.cursor < all.count {
                    let item = all[self.cursor]
                    self.cursor += 1
                    let payload = Array(item.arguments.dropFirst())
                    if item.id == "events", matches(payload) { return payload }
                }
                if Date() >= deadline { return nil }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        func page(_ method: String, timeout: TimeInterval = 20) async -> String? {
            await self.next(timeout: timeout) { $0.first == .string("page") && $0.dropFirst().first == .string(method) }?.last?.string
        }
    }

    private struct Page {
        let host: AyuMemberTestHost
        let view: AyuBridgeValue
        let events: Events
        private let tokens = AyuTestBox(100)

        @discardableResult func call(_ method: String, _ args: [AyuBridgeValue] = []) async throws -> AyuBridgeValue {
            try await self.host.invoke(self.view, method, args)
        }

        func set(_ name: String, _ value: AyuBridgeValue) async throws { try await self.call("applyWebSetting", [.string(name), value]) }

        /// The JSON text `ValueCallback.onReceiveValue` would get, or nil when nothing came.
        func evaluate(_ script: String, timeout: TimeInterval = 20) async throws -> AyuBridgeValue? {
            self.tokens.update { $0 += 1 }
            let token = AyuBridgeValue.integer(Int64(self.tokens.value))
            try await self.call("evaluateScript", [.string(script), token])
            return await self.events.next(timeout: timeout) { $0.first == .string("value") && $0.dropFirst().first == token }?.last
        }

        @discardableResult func load(_ html: String, base: AyuBridgeValue = .string("https://example.invalid/")) async throws -> AyuBridgeValue {
            try await self.call("loadDataWithBaseURL", [base, .string(html), .string("text/html"), .string("UTF-8"), .null])
        }
    }

    /// A web view with JavaScript on, the event callback and a client that reports page starts and ends.
    private func page(_ host: AyuMemberTestHost, client: [String] = ["onPageStarted", "onPageFinished"]) async throws -> Page {
        let page = Page(host: host, view: try await host.construct(Self.web, [.null]), events: Events(host))
        try await page.call("setWebSource", [Self.source])
        try await page.set("javaScriptEnabled", .bool(true))
        try await page.call("setWebClient", [.bool(true), .array(client.map(AyuBridgeValue.string))])
        return page
    }

    /// The engine of the plugin's `index`-th loaded web view.
    private func engine(_ index: Int = 0) throws -> AyuBridgeWebView {
        let live = AyuBridgeWebView.liveViews(owner: "alpha")
        return try XCTUnwrap(index < live.count ? live[index] : nil)
    }

    func testAPageLoadsFromAStringAndAnswersScripts() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        ayuExpect(try await page.call("getUrl"), .null)
        ayuExpect(try await page.call("getProgress"), .integer(100))
        ayuExpect(try await page.call("canGoBack"), .bool(false))
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 0, "An unused WebView object holds no WKWebView")

        try await page.load("<html><head><title>T</title></head><body><script>var answer = 40 + 2;</script></body></html>",
                            base: .string("https://example.invalid/dir/?q=7"))
        // Android shows the history URL (null: about:blank) for a data load, in getUrl and to the client.
        ayuExpect(try await page.call("getUrl"), .string("about:blank"))
        let started = await page.events.page("onPageStarted")
        XCTAssertEqual(started, "about:blank")
        let finished = await page.events.page("onPageFinished")
        XCTAssertEqual(finished, "about:blank")
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 1)
        ayuExpect(try await page.call("getTitle"), .string("T"))

        // The result is the JSON text of the value; the base URL is the page's own address.
        let number = try await page.evaluate("answer")
        XCTAssertEqual(number, .string("42"))
        let text = try await page.evaluate("location.search + '|' + location.host")
        XCTAssertEqual(text, .string("\"?q=7|example.invalid\""))
        let object = try await page.evaluate("({a: [1, 'x', null]})")
        XCTAssertEqual(object, .string("{\"a\":[1,\"x\",null]}"))
        let nothing = try await page.evaluate("void 0")
        XCTAssertEqual(nothing, .string("null"))
        let thrown = try await page.evaluate("throw new Error('no')")
        XCTAssertEqual(thrown, .string("null"))
        // Token 0 is a call without a ValueCallback: it runs and reports nothing.
        try await page.call("evaluateScript", [.string("answer = 7"), .integer(0)])
        let changed = try await page.evaluate("answer")
        XCTAssertEqual(changed, .string("7"))
        // Scripts share the page's global scope, as on Android.
        try await page.call("evaluateScript", [.string("var later = 5; function twice(x) { return 2 * x }"), .integer(0)])
        let global = try await page.evaluate("twice(later)")
        XCTAssertEqual(global, .string("10"))

        // A result too large for the bridge is reported as such, never cut or replaced.
        let large = try await page.evaluate("'x'.repeat(\(AyuBridgeWebView.maximumResultBytes))")
        XCTAssertEqual(large, .null)

        // `javascript:` URLs run in the page.
        try await page.call("loadUrl", [.string("javascript:window.flag%20=%20'set'")])
        let flag = try await page.evaluate("window.flag")
        XCTAssertEqual(flag, .string("\"set\""))

        // JavaScript off: scripts do not run and the callback gets "null".
        try await page.set("javaScriptEnabled", .bool(false))
        let disabled = try await page.evaluate("1 + 1")
        XCTAssertEqual(disabled, .string("null"))
    }

    func testLoadDataIsADataUrlWithItsOwnEncoding() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        try await page.call("loadData", [.string("<p id='a'>caf%C3%A9 %23one</p>"), .string("text/html; charset=utf-8"), .null])
        let finished = await page.events.page("onPageFinished")
        XCTAssertEqual(finished?.hasPrefix("data:text/html;charset=utf-8;base64,"), true)
        let text = try await page.evaluate("document.getElementById('a').textContent")
        XCTAssertEqual(text, .string("\"caf\u{e9} #one\""))
        // A data URL has an opaque origin.
        let origin = try await page.evaluate("location.origin")
        XCTAssertEqual(origin, .string("\"null\""))

        try await page.call("loadData", [.string(Data("<p id='b'>two</p>".utf8).base64EncodedString()), .null, .string("base64")])
        _ = await page.events.page("onPageFinished")
        let second = try await page.evaluate("document.getElementById('b').textContent")
        XCTAssertEqual(second, .string("\"two\""))
        // A `data:` base URL is the same thing, as Android documents.
        try await page.call("loadDataWithBaseURL", [.string("data:text/html,"), .string("<p id='c'>three</p>"), .string("text/html"), .null, .string("https://example.invalid/h")])
        let third = await page.events.page("onPageFinished")
        XCTAssertEqual(third?.hasPrefix("data:text/html;base64,"), true)

        XCTAssertEqual(AyuBridgeWebView.dataBytes("a%20b%zz#tail", encoding: nil), Data("a b%zz".utf8))
        XCTAssertEqual(AyuBridgeWebView.dataBytes("YWI=", encoding: "BASE64"), Data("ab".utf8))
    }

    func testAJavaScriptInterfaceDeliversThePagesCalls() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        try await page.call("addWebInterface", [.string("Android"), .array([.string("post"), .string("close")])])
        try await page.load("""
        <html><body><script>
        window.returned = String(Android.post(1, 'x', true, null, {a: 1}));
        window.names = Object.keys(Android).sort().join();
        Android.close();
        </script></body></html>
        """)
        let post = await page.events.next { $0.first == .string("js") }
        XCTAssertEqual(post, [.string("js"), .string("Android"), .string("post"), .string("[1,\"x\",true,null,{\"a\":1}]")])
        let close = await page.events.next { $0.first == .string("js") }
        XCTAssertEqual(close, [.string("js"), .string("Android"), .string("close"), .string("[]")])
        // The page gets undefined at once, like from a void Java method, and sees exactly the declared methods.
        let returned = try await page.evaluate("window.returned + '|' + window.names")
        XCTAssertEqual(returned, .string("\"undefined|close,post\""))

        // A message that names anything else, or is too large, never reaches the plugin.
        try await page.call("evaluateScript", [.string("""
        webkit.messageHandlers.ayuBridge.postMessage({i: 'Android', m: 'secret', a: '[]'});
        webkit.messageHandlers.ayuBridge.postMessage({i: 'Other', m: 'post', a: '[]'});
        webkit.messageHandlers.ayuBridge.postMessage('text');
        Android.post('x'.repeat(\(AyuBridgeWebView.maximumMessageBytes)));
        Android.post('last');
        """), .integer(0)])
        let last = await page.events.next { $0.first == .string("js") }
        XCTAssertEqual(last?.last, .string("[\"last\"]"))

        // Removed interfaces are gone from the next page; the handler ignores what is still sent.
        try await page.call("removeWebInterface", [.string("Android")])
        try await page.load("<html><body><script>window.kind = typeof window.Android;</script></body></html>")
        _ = await page.events.page("onPageFinished")
        let kind = try await page.evaluate("window.kind")
        XCTAssertEqual(kind, .string("\"undefined\""))

        let invalid = await host.failure { try await page.call("addWebInterface", [.string("not a name"), .array([.string("post")])]) }
        XCTAssertEqual(invalid, "INVALID_ARGUMENTS")
        let badMethod = await host.failure { try await page.call("addWebInterface", [.string("A"), .array([.string("a-b")])]) }
        XCTAssertEqual(badMethod, "INVALID_ARGUMENTS")
    }

    func testOnlyHttpsAboutBlankAndPassedDataLoad() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        for url in ["file:///etc/hosts", "http://example.invalid/", "content://media/1", "intent://scan/#Intent;end", "tg://resolve?domain=x",
                    "about:config", "ftp://example.invalid/"] {
            let refused = await host.failure { try await page.call("loadUrl", [.string(url)]) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", url)
        }
        for base in ["file:///android_asset/", "http://example.invalid/", "content://x/", "https:"] {
            let refused = await host.failure { try await page.load("<p>x</p>", base: .string(base)) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", base)
        }
        let empty = await host.failure { try await page.call("loadUrl", [.string("")]) }
        XCTAssertEqual(empty, "INVALID_ARGUMENTS")
        let null = await host.failure { try await page.call("loadUrl", [.null]) }
        XCTAssertEqual(null, "INVALID_ARGUMENTS")
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 0, "A refused load creates nothing")

        // The page itself cannot leave for a file or another app either: the navigation is cancelled.
        try await page.load("<html><body><script>window.marker = 'here';</script><iframe id='f' src='about:blank'></iframe></body></html>")
        _ = await page.events.page("onPageFinished")
        for target in ["file:///etc/hosts", "tel:112", "itms-apps://itunes.apple.com/app/id1", "http://example.invalid/"] {
            try await page.call("evaluateScript", [.string("location.href = '" + target + "'"), .integer(0)])
            try await page.call("evaluateScript", [.string("document.getElementById('f').src = '" + target + "'"), .integer(0)])
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let marker = try await page.evaluate("window.marker + '|' + location.href")
        XCTAssertEqual(marker, .string("\"here|https://example.invalid/\""))
        ayuExpect(try await page.call("getUrl"), .string("about:blank"))
    }

    func testOfflineRulesPrecedeTheLocalPageAndPreserveItsOrigin() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        ayuExpect(try await page.call("readWebSetting", [.string("blockNetworkLoads")]), .bool(false))
        try await page.set("blockNetworkLoads", .bool(true))
        let denied = await host.failure { try await page.call("loadUrl", [.string("https://remote.invalid/")]) }
        XCTAssertEqual(denied, "UNSUPPORTED_API")
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 0)
        try await page.load("<title>Offline</title><script>window.answer=42</script>")
        let finished = await page.events.page("onPageFinished")
        XCTAssertEqual(finished, "about:blank")
        let result = try await page.evaluate("location.hostname + ':' + answer")
        XCTAssertEqual(result, .string("\"example.invalid:42\""))
        try await page.set("blockNetworkLoads", .bool(true))
        let late = await host.failure { try await page.call("applyWebSetting", [.string("blockNetworkLoads"), .bool(false)]) }
        XCTAssertEqual(late, "UNSUPPORTED_API")
        ayuExpect(try await page.call("readWebSetting", [.string("blockNetworkLoads")]), .bool(true))
        let independent = try await self.page(host)
        ayuExpect(try await independent.call("readWebSetting", [.string("blockNetworkLoads")]), .bool(false))
    }

    func testConsoleAtDocumentStartAndAfterDetaching() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        try await page.call("setWebConsole", [.bool(true)])
        try await page.load("<script>console.warn('ready', 7)</script>")
        let first = await page.events.next { $0.first == .string("console") }
        XCTAssertEqual(first?.count, 5)
        XCTAssertEqual(first?.dropFirst().first, .string("ready 7"))
        XCTAssertEqual(first?.last, .string("WARNING"))
        _ = await page.events.page("onPageFinished")
        try await page.call("setWebConsole", [.bool(false)])
        try await page.call("evaluateScript", [.string("console.log('ignored')"), .integer(0)])
        try await page.call("setWebConsole", [.bool(true)])
        try await page.call("evaluateScript", [.string("console.log('again')"), .integer(0)])
        let second = await page.events.next { $0.first == .string("console") }
        XCTAssertEqual(second?.dropFirst().first, .string("again"))
    }

    func testSettingsFollowAndroidOrAreRefused() async throws {
        let host = try await AyuMemberTestHost()
        let view = try await host.construct(Self.web, [.null])
        func read(_ name: String) async throws -> AyuBridgeValue { try await host.invoke(view, "readWebSetting", [.string(name)]) }
        func apply(_ name: String, _ value: AyuBridgeValue) async -> String? { await host.failure { try await host.invoke(view, "applyWebSetting", [.string(name), value]) } }
        // Android's defaults.
        for (name, value) in [("javaScriptEnabled", false), ("domStorageEnabled", false), ("databaseEnabled", false), ("useWideViewPort", false),
                              ("loadWithOverviewMode", false), ("supportZoom", true), ("builtInZoomControls", false), ("displayZoomControls", true),
                              ("mediaPlaybackRequiresUserGesture", true), ("javaScriptCanOpenWindowsAutomatically", false),
                              ("allowFileAccess", false), ("allowContentAccess", false), ("supportMultipleWindows", false)] {
            ayuExpect(try await read(name), .bool(value), name)
        }
        ayuExpect(try await read("cacheMode"), .integer(-1))
        ayuExpect(try await read("mixedContentMode"), .integer(1))
        ayuExpect(try await read("userAgentString"), .null)
        for name in AyuBridgeWebMembers.booleanSettings {
            let applied = await apply(name, .bool(true))
            XCTAssertNil(applied, name)
            ayuExpect(try await read(name), .bool(true), name)
        }
        // What WebKit cannot do is refused, whatever the order of a plugin's setup.
        for name in AyuBridgeWebMembers.offOnlySettings {
            let off = await apply(name, .bool(false))
            XCTAssertNil(off, name)
            let on = await apply(name, .bool(true))
            XCTAssertEqual(on, "UNSUPPORTED_API", name)
        }
        for (name, value, code) in [("cacheMode", AyuBridgeValue.integer(3), "UNSUPPORTED_API"), ("cacheMode", .bool(true), "INVALID_ARGUMENTS"),
                                    ("mixedContentMode", .integer(0), "UNSUPPORTED_API"), ("javaScriptEnabled", .integer(1), "INVALID_ARGUMENTS"),
                                    ("userAgentString", .string("a\nb"), "INVALID_ARGUMENTS"), ("geolocationEnabled", .bool(true), "UNSUPPORTED_API")] {
            let refused = await apply(name, value)
            XCTAssertEqual(refused, code, name)
        }
        for (name, value) in [("cacheMode", AyuBridgeValue.integer(1)), ("mixedContentMode", .integer(2)), ("userAgentString", .string("Agent/7"))] {
            let applied = await apply(name, value)
            XCTAssertNil(applied, name)
            ayuExpect(try await read(name), value, name)
        }
        let unknown = await host.failure { try await read("geolocationEnabled") }
        XCTAssertEqual(unknown, "UNSUPPORTED_API")

        // A wide viewport that is not fitted to the view cannot be shown: the load says so.
        _ = await apply("loadWithOverviewMode", .bool(false))
        let wide = await host.failure { try await host.invoke(view, "loadUrl", [.string("about:blank")]) }
        XCTAssertEqual(wide, "UNSUPPORTED_API")
        _ = await apply("loadWithOverviewMode", .bool(true))
        _ = await apply("mediaPlaybackRequiresUserGesture", .bool(false))
        ayuExpect(try await host.invoke(view, "loadUrl", [.string("about:blank")]), .null)

        let engine = try self.engine()
        let webView = try XCTUnwrap(engine.webView)
        XCTAssertEqual(webView.customUserAgent, "Agent/7")
        XCTAssertEqual(webView.configuration.mediaTypesRequiringUserActionForPlayback, [])
        XCTAssertTrue(webView.configuration.allowsInlineMediaPlayback)
        XCTAssertTrue(webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        // The store is the plugin's own and, here, in memory: never the app's.
        XCTAssertFalse(webView.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(webView.configuration.websiteDataStore === WKWebsiteDataStore.default())
        XCTAssertFalse(webView.allowsLinkPreview)
        // WebKit reads the media setting when the view is created.
        let late = await apply("mediaPlaybackRequiresUserGesture", .bool(true))
        XCTAssertEqual(late, "UNSUPPORTED_API")
        let same = await apply("mediaPlaybackRequiresUserGesture", .bool(false))
        XCTAssertNil(same)
        let agent = await apply("userAgentString", .string(""))
        XCTAssertNil(agent)
        XCTAssertEqual(webView.customUserAgent ?? "", "")

        XCTAssertNil(AyuBridgeWebView.viewportScript(wide: true, zoom: true))
        XCTAssertEqual(AyuBridgeWebView.viewportScript(wide: false, zoom: true)?.contains("width=device-width"), true)
        XCTAssertEqual(AyuBridgeWebView.viewportScript(wide: false, zoom: true)?.contains("user-scalable"), false)
        XCTAssertEqual(AyuBridgeWebView.viewportScript(wide: true, zoom: false)?.contains("user-scalable=no"), true)
        let first = AyuBridgeWebView.storeIdentifier(owner: "alpha")
        XCTAssertEqual(first, AyuBridgeWebView.storeIdentifier(owner: "alpha"))
        XCTAssertNotEqual(first, AyuBridgeWebView.storeIdentifier(owner: "beta"))
    }

    func testThePageGetsTheViewportOfItsSettings() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host)
        // Android's defaults: the layout width is the view's, and nothing zooms.
        try await page.load("<html><head></head><body>x</body></html>")
        _ = await page.events.page("onPageFinished")
        let narrow = try await page.evaluate("document.querySelector('meta[name=viewport]').content")
        XCTAssertEqual(narrow, .string("\"width=device-width, initial-scale=1, user-scalable=no\""))
        // A page that declares its viewport keeps it; zoom is still off.
        try await page.load("<html><head><meta name='viewport' content='width=320'></head><body>x</body></html>")
        _ = await page.events.page("onPageFinished")
        let declared = try await page.evaluate("document.querySelector('meta[name=viewport]').content")
        XCTAssertEqual(declared, .string("\"width=320, user-scalable=no\""))
        // Wide, fitted and zoomable is what WebKit does by itself.
        for name in ["useWideViewPort", "loadWithOverviewMode", "builtInZoomControls"] { try await page.set(name, .bool(true)) }
        try await page.load("<html><head></head><body>x</body></html>")
        _ = await page.events.page("onPageFinished")
        let wide = try await page.evaluate("document.querySelector('meta[name=viewport]') === null")
        XCTAssertEqual(wide, .string("true"))
    }

    func testNavigationsFollowTheClient() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host, client: ["onPageFinished"])
        let html = "<html><body><script>window.marker = 'first';</script></body></html>"

        // No client: Android hands a page's navigation to another app; here it simply does not load.
        try await page.call("setWebClient", [.bool(false), .array([])])
        try await page.load(html)
        try await Task.sleep(nanoseconds: 500_000_000)
        try await page.call("evaluateScript", [.string("location.href = 'https://example.invalid/next'"), .integer(0)])
        try await Task.sleep(nanoseconds: 300_000_000)
        let stayed = try await page.evaluate("window.marker + '|' + location.pathname")
        XCTAssertEqual(stayed, .string("\"first|/\""))
        // A move inside the document is not a load.
        try await page.call("evaluateScript", [.string("location.hash = 'part'"), .integer(0)])
        let hash = try await page.evaluate("location.hash")
        XCTAssertEqual(hash, .string("\"#part\""))

        // The plugin's shouldOverrideUrlLoading decides, and the navigation waits for it.
        try await page.call("setWebClient", [.bool(true), .array([.string("shouldOverrideUrlLoading"), .string("onReceivedError"), .string("onPageFinished")])])
        try await page.call("evaluateScript", [.string("location.href = 'https://example.invalid/blocked?x=1'"), .integer(0)])
        let askedEvent = await page.events.next { $0.first == .string("navigate") }
        let asked = try XCTUnwrap(askedEvent)
        XCTAssertEqual(Array(asked.dropFirst(2)), [.string("https://example.invalid/blocked?x=1"), .bool(false), .bool(false)])
        try await page.call("answerNavigation", [asked[1], .bool(true)])
        try await Task.sleep(nanoseconds: 200_000_000)
        let overridden = try await page.evaluate("window.marker")
        XCTAssertEqual(overridden, .string("\"first\""))

        // No answer in time cancels; the late answer finds nothing to decide.
        AyuBridgeWebView.navigationAnswerTimeout = 0.2
        try await page.call("evaluateScript", [.string("location.href = 'https://example.invalid/slow'"), .integer(0)])
        let slowEvent = await page.events.next { $0.first == .string("navigate") }
        let slow = try XCTUnwrap(slowEvent)
        try await Task.sleep(nanoseconds: 500_000_000)
        try await page.call("answerNavigation", [slow[1], .bool(false)])
        let waited = try await page.evaluate("window.marker")
        XCTAssertEqual(waited, .string("\"first\""))
        AyuBridgeWebView.navigationAnswerTimeout = 2

        // Allowed: the view starts the load. The reserved domain cannot resolve, so the client hears the error.
        try await page.call("evaluateScript", [.string("location.href = 'https://example.invalid/open'"), .integer(0)])
        let openEvent = await page.events.next { $0.first == .string("navigate") }
        let open = try XCTUnwrap(openEvent)
        try await page.call("answerNavigation", [open[1], .bool(false)])
        let failureEvent = await page.events.next(timeout: 60) { $0.first == .string("error") }
        let failure = try XCTUnwrap(failureEvent)
        XCTAssertTrue([AyuBridgeValue.integer(-2), .integer(-6), .integer(-8), .integer(-1)].contains(failure[1]), "\(failure)")
        XCTAssertEqual(failure[3], .string("https://example.invalid/open"), "\(failure)")

        XCTAssertEqual(AyuBridgeWebView.androidError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)), -2)
        XCTAssertEqual(AyuBridgeWebView.androidError(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)), -8)
        XCTAssertEqual(AyuBridgeWebView.androidError(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)), -11)
        XCTAssertEqual(AyuBridgeWebView.androidError(NSError(domain: "other", code: 1)), -1)
        let override = await host.failure { try await page.call("setWebClient", [.bool(true), .array([.string("shouldInterceptRequest")])]) }
        XCTAssertEqual(override, "UNSUPPORTED_API")
    }

    /// The pages of this suite come from strings and `about:blank`, for which WebKit keeps no
    /// history entries here: the steps themselves (and `clearHistory` between them) are not exercised.
    func testHistoryAndHousekeepingMembersAnswerOnAPageWithoutHistory() async throws {
        let host = try await AyuMemberTestHost()
        let page = try await self.page(host, client: ["onPageFinished"])
        try await page.call("loadUrl", [.string("about:blank")])
        let finished = await page.events.page("onPageFinished")
        XCTAssertEqual(finished, "about:blank")
        // A move inside an about:blank document stays allowed.
        try await page.call("evaluateScript", [.string("location.hash = 'part'"), .integer(0)])
        let hash = try await page.evaluate("location.hash")
        XCTAssertEqual(hash, .string("\"#part\""))
        ayuExpect(try await page.call("canGoBack"), .bool(false))
        ayuExpect(try await page.call("canGoForward"), .bool(false))
        for method in ["goBack", "goForward", "clearHistory", "clearFormData", "onPause", "onResume", "stopLoading", "removeAllViews"] {
            ayuExpect(try await page.call(method), .null, method)
        }
        ayuExpect(try await page.call("clearCache", [.bool(true)]), .null)
        ayuExpect(try await page.call("clearCache", [.bool(false)]), .null)
        ayuExpect(try await page.call("canGoBack"), .bool(false))
        ayuExpect(try await page.call("reload"), .null)
        let reloaded = await page.events.page("onPageFinished")
        XCTAssertNotNil(reloaded)
        let alive = try await page.evaluate("1 + 1")
        XCTAssertEqual(alive, .string("2"))
    }

    func testTheViewTakesItsPlaceInALayoutAndItsViewMembers() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout", [.null])
        let view = try await host.construct(Self.web, [.null])
        let parameters = try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(120)])
        _ = try await host.invoke(view, "setLayoutParams", [parameters])
        _ = try await host.invoke(root, "addView", [view])
        let mounted = try await host.mount(root, size: CGSize(width: 300, height: 200))
        let engine = try XCTUnwrap(mounted.bridgeChildren.first?.web)
        XCTAssertTrue(engine.superview?.superview === mounted)
        XCTAssertEqual(engine.superview?.frame, CGRect(x: 0, y: 0, width: 300, height: 120))
        XCTAssertEqual(engine.frame, CGRect(x: 0, y: 0, width: 300, height: 120))
        XCTAssertEqual(engine.backgroundColor, .white, "The base colour of an Android WebView")

        ayuExpect(try await host.invoke(view, "setBackgroundColor", [.integer(0)]), .null)
        XCTAssertEqual(engine.backgroundColor?.cgColor.alpha, 0)
        ayuExpect(try await host.invoke(view, "setBackgroundColor", [.integer(-15_461_864)]), .null)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(engine.backgroundColor?.getRed(&red, green: &green, blue: &blue, alpha: &alpha) == true)
        XCTAssertEqual([red, green, blue, alpha].map { Int(($0 * 255).rounded()) }, [0x14, 0x12, 0x18, 0xFF])

        for (method, args) in [("setVerticalScrollBarEnabled", [AyuBridgeValue.bool(false)]), ("setHorizontalScrollBarEnabled", [.bool(false)]),
                               ("setLayerType", [.integer(2), .null]), ("setLayerType", [.integer(0), .null]), ("setFocusableInTouchMode", [.bool(true)]),
                               ("setFocusable", [.bool(true)]), ("setAlpha", [.number(0.5)]), ("setVisibility", [.integer(0)])] {
            ayuExpect(try await host.invoke(view, method, args), .null, method)
        }
        // No window in this runner: the focus cannot be taken, and the answer says so.
        ayuExpect(try await host.invoke(view, "requestFocus"), .bool(false))
        for (method, args, code) in [("setLayerType", [AyuBridgeValue.integer(1), .null], "UNSUPPORTED_API"), ("setFocusableInTouchMode", [.bool(false)], "UNSUPPORTED_API"),
                                     ("setBackgroundColor", [.string("red")], "INVALID_ARGUMENTS"), ("loadUrl", [], "INVALID_ARGUMENTS"),
                                     ("loadUrl", [.string("about:blank"), .object([:])], "INVALID_ARGUMENTS"), ("evaluateScript", [.string("1"), .integer(-1)], "INVALID_ARGUMENTS"),
                                     ("setWebSource", [.null], "INVALID_ARGUMENTS"), ("zoomIn", [], "UNSUPPORTED_API"), ("addView", [root], "UNSUPPORTED_API"),
                                     ("evaluateJavascript", [.string("1"), .null], "UNSUPPORTED_API"), ("getSettings", [], "UNSUPPORTED_API")] {
            let refused = await host.failure { try await host.invoke(view, method, args) }
            XCTAssertEqual(refused, code, method)
        }
        ayuExpect(try await host.field(Self.web, "VISIBLE"), .integer(0))

        ayuExpect(try await host.invoke(view, "loadUrl", [.string("about:blank")]), .null)
        let webView = try XCTUnwrap(engine.webView)
        XCTAssertEqual(webView.frame, engine.bounds)
        XCTAssertFalse(webView.isOpaque)
        XCTAssertFalse(webView.scrollView.showsVerticalScrollIndicator)
        XCTAssertFalse(webView.scrollView.showsHorizontalScrollIndicator)
        XCTAssertFalse(webView.scrollView.bounces)
    }

    func testWebViewsAreBoundedAndGoWithThePlugin() async throws {
        let host = try await AyuMemberTestHost()
        var views: [AyuBridgeValue] = []
        for _ in 0..<AyuBridgeWebView.maximumLivePerPlugin {
            let view = try await host.construct(Self.web, [.null])
            ayuExpect(try await host.invoke(view, "loadUrl", [.string("about:blank")]), .null)
            views.append(view)
        }
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), AyuBridgeWebView.maximumLivePerPlugin)
        // Objects are free; pages are not.
        let extra = try await host.construct(Self.web, [.null])
        let refused = await host.failure { try await host.invoke(extra, "loadUrl", [.string("about:blank")]) }
        XCTAssertEqual(refused, "RESOURCE_LIMIT")
        let script = await host.failure { try await host.invoke(extra, "evaluateScript", [.string("1"), .integer(0)]) }
        XCTAssertEqual(script, "RESOURCE_LIMIT")

        let first = try self.engine(0), second = try self.engine(1), third = try self.engine(2)
        ayuExpect(try await host.invoke(views[0], "destroyWebView"), .null)
        XCTAssertTrue(first.destroyed)
        XCTAssertNil(first.webView)
        XCTAssertEqual(first.subviews.count, 0)
        // Android ignores a destroyed WebView.
        ayuExpect(try await host.invoke(views[0], "loadUrl", [.string("about:blank")]), .null)
        ayuExpect(try await host.invoke(views[0], "getUrl"), .null)
        ayuExpect(try await host.invoke(views[0], "canGoBack"), .bool(false))
        XCTAssertNil(first.webView)
        ayuExpect(try await host.invoke(extra, "loadUrl", [.string("about:blank")]), .null)

        // Releasing the handle destroys the page with the view.
        _ = try await host.call("java.release", ["target": views[1]])
        XCTAssertTrue(second.destroyed)
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), AyuBridgeWebView.maximumLivePerPlugin - 1)

        // Unloading the plugin leaves nothing behind.
        _ = try await host.call("plugin.deactivate", ["generation": .string("g1")])
        XCTAssertTrue(third.destroyed)
        XCTAssertNil(third.webView)
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 0)
    }

    func testThePersistentStoreIsThePluginsOwnAndIsRemovedWithIt() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Per-plugin persistent stores need iOS 17") }
        AyuBridgeWebView.persistsWebsiteData = true
        defer { AyuBridgeWebView.persistsWebsiteData = false }
        let identifier = AyuBridgeWebView.storeIdentifier(owner: "alpha")
        let host = try await AyuMemberTestHost()
        do {
            let page = try await self.page(host, client: ["onPageFinished"])
            try await page.load("<html><body><script>localStorage.setItem('k', 'kept');</script></body></html>")
            _ = await page.events.page("onPageFinished")
            let store = try XCTUnwrap(try self.engine().webView).configuration.websiteDataStore
            XCTAssertTrue(store.isPersistent)
            XCTAssertEqual(store.identifier, identifier)
            XCTAssertFalse(store === WKWebsiteDataStore.default())
            // Another web view of the plugin, on the same origin, finds what the first one stored.
            let other = try await self.page(host, client: ["onPageFinished"])
            try await other.load("<html><body>second</body></html>")
            _ = await other.events.page("onPageFinished")
            let own = try await page.evaluate("localStorage.getItem('k')")
            XCTAssertEqual(own, .string("\"kept\""))
            var found: AyuBridgeValue?
            for _ in 0..<100 {
                found = try await other.evaluate("localStorage.getItem('k')")
                if found == .string("\"kept\"") { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertEqual(found, .string("\"kept\""))
        }
        // Deleting the plugin destroys its pages and removes the store.
        let removed = self.expectation(description: "store removed")
        let failure = AyuTestBox<String?>(nil)
        AyuBridgeWebView.removeWebsiteData(owner: "alpha") { error in
            failure.value = error.map { "\($0)" }
            removed.fulfill()
        }
        await self.fulfillment(of: [removed], timeout: 30)
        XCTAssertNil(failure.value)
        XCTAssertEqual(AyuBridgeWebView.liveCount(owner: "alpha"), 0)
        let left = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(left.contains(identifier))
        // A plugin that never opened a page: nothing to remove, and nothing goes wrong.
        let nothing = self.expectation(description: "nothing to remove")
        AyuBridgeWebView.removeWebsiteData(owner: "ayu-webview-never-used") { error in
            XCTAssertNil(error)
            nothing.fulfill()
        }
        await self.fulfillment(of: [nothing], timeout: 30)
    }

    func testArgumentsAreCheckedBeforeMain() throws {
        func prepare(_ method: String, _ args: [AyuBridgeValue]) throws -> AyuBridgeWebMembers.Call {
            try AyuBridgeWebMembers.prepare(method: method, args: args) { _ in "id" }
        }
        XCTAssertEqual(try prepare("setWebSource", [Self.source]).callbackID, "id")
        XCTAssertEqual(try prepare("setBackgroundColor", [.integer(-1)]).arguments, [.integer(0xFFFF_FFFF)])
        XCTAssertEqual(try prepare("setBackgroundColor", [.integer(0xFF10_1014)]).arguments, [.integer(0xFF10_1014)])
        for (method, args) in [("loadData", [AyuBridgeValue.null, .null, .null]), ("loadDataWithBaseURL", [.null, .null, .null, .null, .null]),
                               ("clearCache", [.integer(1)]), ("setWebClient", [.bool(true), .string("x")]), ("answerNavigation", [.string("1"), .bool(true)]),
                               ("applyWebSetting", [.integer(1), .bool(true)]), ("setLayerType", [.string("x"), .null])] {
            XCTAssertThrowsError(try prepare(method, args), method) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "INVALID_ARGUMENTS", method) }
        }
        XCTAssertThrowsError(try prepare("getSettings", [])) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "UNSUPPORTED_API") }
        XCTAssertEqual(AyuBridgeWebView.wrappedScript("a\"b\n"), "(function(){var r=(0,eval)(\"a\\\"b\\n\");var t=JSON.stringify(r);return t===undefined?'null':t})()")
        XCTAssertEqual(AyuBridgeWebView.resultText(nil), "null")
        XCTAssertEqual(AyuBridgeWebView.resultText(NSNull()), "null")
        XCTAssertEqual(AyuBridgeWebView.resultText("{\"a\":1}"), "{\"a\":1}")
        XCTAssertTrue(AyuBridgeWebView.interfaceScript(name: "Android", methods: ["post"]).contains("[\"post\"]"))
    }
}
