import CryptoKit
import Foundation
import UIKit
import WebKit

/// `android.webkit.WebSettings` as the bridge keeps it, with Android's defaults for an app that
/// targets API 30 or later.
struct AyuBridgeWebSettings: Equatable {
    var javaScriptEnabled = false
    var blockNetworkLoads = false
    var domStorageEnabled = false
    var databaseEnabled = false
    var useWideViewPort = false
    var loadWithOverviewMode = false
    var supportZoom = true
    var builtInZoomControls = false
    var displayZoomControls = true
    var mediaPlaybackRequiresUserGesture = true
    var javaScriptCanOpenWindowsAutomatically = false
    var cacheMode = -1
    var mixedContentMode = 1
    var userAgent: String?

    /// Pinch zoom, as Android allows it: zoom supported and the built-in mechanisms on.
    var allowsZoom: Bool { self.supportZoom && self.builtInZoomControls }
}

/// The member table of `android.webkit.WebView` and the worker half of its calls.
///
/// The view is a host view class: it takes every member a plain `View` has, and the members
/// below run on main while the host worker waits. The names Android does not have
/// (`evaluateScript`, `setWebSource`, `applyWebSetting`, `readWebSetting`, `setWebClient`,
/// `answerNavigation`, `addWebInterface`, `removeWebInterface`, `destroyWebView`) are the transport
/// of the SDK's `evaluateJavascript`, `getSettings`, `setWebViewClient`, `addJavascriptInterface` and `destroy`
/// (`Python/_ayu_javalib/android_webkit.py`): main never waits for Python, so results, client
/// events and JavaScript interface calls go out through one callback per plugin.
enum AyuBridgeWebMembers {
    static let className = "android.webkit.WebView"

    /// Member name to argument count.
    static let members: [String: Int] = [
        "loadUrl": 1, "loadData": 3, "loadDataWithBaseURL": 5, "getUrl": 0, "getTitle": 0, "getProgress": 0,
        "stopLoading": 0, "reload": 0, "canGoBack": 0, "goBack": 0, "canGoForward": 0, "goForward": 0,
        "clearCache": 1, "clearHistory": 0, "clearFormData": 0, "onPause": 0, "onResume": 0, "destroyWebView": 0,
        "setBackgroundColor": 1, "setVerticalScrollBarEnabled": 1, "setHorizontalScrollBarEnabled": 1,
        "setLayerType": 2, "setFocusableInTouchMode": 1, "requestFocus": 0, "removeAllViews": 0,
        "evaluateScript": 2, "setWebSource": 1, "applyWebSetting": 2, "readWebSetting": 1,
        "setWebClient": 2, "setWebConsole": 1, "answerNavigation": 2, "addWebInterface": 2, "removeWebInterface": 1,
    ]

    /// `WebViewClient` methods a plugin's subclass may override; only those are delivered.
    static let clientMethods: Set<String> = ["onPageStarted", "onPageFinished", "onReceivedError", "shouldOverrideUrlLoading"]

    static let booleanSettings: Set<String> = [
        "javaScriptEnabled", "domStorageEnabled", "databaseEnabled", "useWideViewPort", "loadWithOverviewMode",
        "supportZoom", "builtInZoomControls", "displayZoomControls", "mediaPlaybackRequiresUserGesture",
        "javaScriptCanOpenWindowsAutomatically", "blockNetworkLoads",
    ]
    /// Switches this host cannot turn on: files and `content:` are never readable from a page,
    /// and a second window is never created.
    static let offOnlySettings: Set<String> = [
        "allowFileAccess", "allowContentAccess", "allowFileAccessFromFileURLs", "allowUniversalAccessFromFileURLs",
        "supportMultipleWindows",
    ]
    static let otherSettings: Set<String> = ["cacheMode", "mixedContentMode", "userAgentString"]

    static let maximumUserAgentBytes = 1024
    static let maximumInterfaces = 8
    static let maximumInterfaceMethods = 64

    /// One validated call, ready for main.
    struct Call: Sendable {
        let method: String
        var arguments: [AyuBridgeValue] = []
        var callbackID: String?
    }

    private static func identifier(_ text: String) -> Bool {
        guard (1...64).contains(text.utf8.count), let first = text.unicodeScalars.first else { return false }
        func letter(_ scalar: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || scalar == "_" || scalar == "$"
        }
        return letter(first) && text.unicodeScalars.allSatisfy { letter($0) || ("0"..."9").contains($0) }
    }

    private static func checkSetting(_ name: String, _ value: AyuBridgeValue) throws {
        if self.booleanSettings.contains(name) {
            guard value.bool != nil else { throw AyuBridgeFailure("invalid_arguments", "WebSettings." + name + " takes a boolean") }
        } else if self.offOnlySettings.contains(name) {
            guard let flag = value.bool else { throw AyuBridgeFailure("invalid_arguments", "WebSettings." + name + " takes a boolean") }
            guard !flag else { throw AyuBridgeFailure.unsupported("WebSettings." + name + " = true") }
        } else if name == "cacheMode" {
            guard case let .integer(mode) = value else { throw AyuBridgeFailure("invalid_arguments", "WebSettings.setCacheMode takes an int") }
            // LOAD_CACHE_ONLY (3) would have to keep every request of a page off the network.
            guard (-1...2).contains(mode) else { throw AyuBridgeFailure.unsupported("WebSettings.setCacheMode(\(mode))") }
        } else if name == "mixedContentMode" {
            guard case let .integer(mode) = value else { throw AyuBridgeFailure("invalid_arguments", "WebSettings.setMixedContentMode takes an int") }
            // MIXED_CONTENT_ALWAYS_ALLOW (0): WebKit has no switch that loads insecure content into a secure page.
            guard mode == 1 || mode == 2 else { throw AyuBridgeFailure.unsupported("WebSettings.setMixedContentMode(\(mode))") }
        } else if name == "userAgentString" {
            guard value == .null || (value.string.map { $0.utf8.count <= self.maximumUserAgentBytes && !$0.contains("\n") && !$0.contains("\r") } ?? false) else {
                throw AyuBridgeFailure("invalid_arguments", "WebSettings.setUserAgentString takes a one-line string of at most \(self.maximumUserAgentBytes) bytes")
            }
        } else {
            throw AyuBridgeFailure.unsupported("WebSettings." + name)
        }
    }

    /// Validates a member call on the host worker. `callback` registers the plugin's event callback.
    static func prepare(method: String, args: [AyuBridgeValue], callback: (AyuBridgeValue) throws -> String) throws -> Call {
        guard let arity = self.members[method] else { throw AyuBridgeFailure.unsupported(self.className + "." + method) }
        guard args.count == arity else { throw AyuBridgeFailure("invalid_arguments", "WebView." + method + " takes \(arity) argument(s)") }
        func text(_ index: Int, nullable: Bool = false) throws {
            if nullable, args[index] == .null { return }
            guard args[index].string != nil else { throw AyuBridgeFailure("invalid_arguments", "WebView." + method + " takes a string") }
        }
        func flag(_ index: Int) throws -> Bool {
            guard let value = args[index].bool else { throw AyuBridgeFailure("invalid_arguments", "WebView." + method + " takes a boolean") }
            return value
        }
        func names(_ index: Int, limit: Int) throws -> [String] {
            guard let items = args[index].array, items.count <= limit else { throw AyuBridgeFailure("invalid_arguments", "WebView." + method + " takes a short list of names") }
            return try items.map { item in
                guard let name = item.string, self.identifier(name) else { throw AyuBridgeFailure("invalid_arguments", "WebView." + method + " takes JavaScript identifiers") }
                return name
            }
        }
        switch method {
        case "loadUrl":
            try text(0)
        case "loadData":
            try text(0); try text(1, nullable: true); try text(2, nullable: true)
        case "loadDataWithBaseURL":
            try text(0, nullable: true); try text(1); try text(2, nullable: true); try text(3, nullable: true); try text(4, nullable: true)
        case "clearCache", "setVerticalScrollBarEnabled", "setHorizontalScrollBarEnabled", "setWebConsole":
            _ = try flag(0)
        case "setFocusableInTouchMode":
            // A web view takes the focus when it is touched; there is nothing to switch off.
            guard try flag(0) else { throw AyuBridgeFailure.unsupported("WebView.setFocusableInTouchMode(false)") }
        case "setBackgroundColor":
            guard let color = args[0].integer, Int32(exactly: color) != nil || UInt32(exactly: color) != nil else {
                throw AyuBridgeFailure("invalid_arguments", "WebView.setBackgroundColor takes a colour")
            }
            return Call(method: method, arguments: [.integer(Int64(UInt32(truncatingIfNeeded: color)))])
        case "setLayerType":
            // A rendering hint: WebKit always composites on the GPU. A software layer (no WebGL on Android) and a layer Paint are not honoured.
            guard case let .integer(type) = args[0] else { throw AyuBridgeFailure("invalid_arguments", "WebView.setLayerType takes a layer type") }
            guard type == 0 || type == 2, args[1] == .null else { throw AyuBridgeFailure.unsupported("WebView.setLayerType(\(type)) or a layer Paint") }
        case "evaluateScript":
            try text(0)
            guard case let .integer(token) = args[1], (0...Int64(Int32.max)).contains(token) else {
                throw AyuBridgeFailure("invalid_arguments", "WebView.evaluateScript takes a result token")
            }
        case "setWebSource":
            guard args[0]["$callback"].string != nil else { throw AyuBridgeFailure("invalid_arguments", "WebView.setWebSource takes a callback") }
            return Call(method: method, callbackID: try callback(args[0]))
        case "applyWebSetting":
            guard let name = args[0].string else { throw AyuBridgeFailure("invalid_arguments", "WebView.applyWebSetting takes a setting name") }
            try self.checkSetting(name, args[1])
        case "readWebSetting":
            guard let name = args[0].string, self.booleanSettings.contains(name) || self.offOnlySettings.contains(name) || self.otherSettings.contains(name) else {
                throw AyuBridgeFailure.unsupported("WebSettings." + (args[0].string ?? "?"))
            }
        case "setWebClient":
            _ = try flag(0)
            guard Set(try names(1, limit: self.clientMethods.count)).isSubset(of: self.clientMethods) else {
                throw AyuBridgeFailure.unsupported("WebViewClient override")
            }
        case "answerNavigation":
            guard case .integer = args[0] else { throw AyuBridgeFailure("invalid_arguments", "WebView.answerNavigation takes a token") }
            _ = try flag(1)
        case "addWebInterface":
            guard let name = args[0].string, self.identifier(name) else { throw AyuBridgeFailure("invalid_arguments", "A JavaScript interface name is a JavaScript identifier") }
            _ = try names(1, limit: self.maximumInterfaceMethods)
        case "removeWebInterface":
            try text(0)
        default:
            break
        }
        return Call(method: method, arguments: args)
    }

    /// Runs a prepared call on the web view of `view`.
    @MainActor static func perform(_ call: Call, on view: AyuBridgeView) throws -> AyuBridgeValue {
        guard let web = view.web else { throw AyuBridgeFailure.unsupported(view.className + "." + call.method) }
        return try web.perform(call)
    }
}

extension AyuBridgeView {
    /// The engine of an `android.webkit.WebView`.
    @MainActor var web: AyuBridgeWebView? {
        for case let web as AyuBridgeWebView in self.subviews { return web }
        return nil
    }
}

/// Navigation decisions waiting for the plugin's `shouldOverrideUrlLoading`. WebKit requires every
/// decision handler to be called once, also when the view goes away, so the handlers left are
/// answered with a cancel when this is released.
private final class AyuBridgeWebDecisions {
    private var pending: [Int: (Bool) -> Void] = [:]
    var count: Int { self.pending.count }

    func add(_ token: Int, _ answer: @escaping (Bool) -> Void) { self.pending[token] = answer }
    func take(_ token: Int) -> ((Bool) -> Void)? { self.pending.removeValue(forKey: token) }
    func cancelAll() {
        let answers = self.pending.values
        self.pending.removeAll()
        for answer in answers { answer(true) }
    }
    deinit { for answer in self.pending.values { answer(true) } }
}

/// The content controller retains its message handlers; this one does not retain the web view.
private final class AyuBridgeWebMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: AyuBridgeWebView?
    init(_ target: AyuBridgeWebView) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        self.target?.receive(message)
    }
}

/// `android.webkit.WebView` over `WKWebView`, inside the bridge view of the plugin's handle.
///
/// What a page may do is narrower than on Android, because plugins and the pages they open are
/// not trusted with the app:
/// - website data (cookies, storage, caches) lives in a store of the plugin alone, never the app's;
/// - a page loads from `https`, `about:blank` or a `data:` URL the plugin passed; `file:`,
///   `content:`, cleartext `http:` and every other scheme are refused, as is a base URL of them;
/// - camera and microphone requests are denied, link previews and context menus are off, a new
///   window loads in the same view, nothing is handed to another app;
/// - a plugin has at most `maximumLivePerPlugin` loaded web views; results and messages from
///   JavaScript are bounded; everything is torn down with the plugin.
@MainActor
final class AyuBridgeWebView: UIView, WKNavigationDelegate, WKUIDelegate {
    static let maximumLivePerPlugin = 8
    /// An `evaluateJavascript` result longer than this is reported as too large instead of delivered.
    static let maximumResultBytes = 131_072
    /// Arguments of one JavaScript interface call, as JSON text.
    static let maximumMessageBytes = 65_536
    static let maximumMessagesPerSecond = 120
    static let maximumPendingNavigations = 8
    /// How long a navigation waits for the plugin's `shouldOverrideUrlLoading`; then it is cancelled.
    static var navigationAnswerTimeout: TimeInterval = 2
    static let messageHandlerName = "ayuBridge"
    /// False keeps website data in memory (tests); it is in memory before iOS 17 in any case.
    static var persistsWebsiteData = true

    let owner: String
    private(set) var settings = AyuBridgeWebSettings()
    private(set) var webView: WKWebView?
    private(set) var destroyed = false
    /// Sends a callback of the owning view (the view reference is prepended by the owner).
    var send: ((String, [AyuBridgeValue]) -> Void)?
    private var sourceID: String?
    private(set) var hasClient = false
    private var clientOverrides: Set<String> = []
    private var reportsConsole = false
    private(set) var interfaces: [String: [String]] = [:]
    /// Loads the plugin started whose navigation decision is still to come.
    private var appLoads = 0
    private var provisional = false
    /// Android shows the history URL (default `about:blank`), not the base URL, for a data load.
    private var dataLoad: (base: URL, history: String)?
    private var verticalScrollBar = true
    private var horizontalScrollBar = true
    private var paused = false
    private let decisions = AyuBridgeWebDecisions()
    private var nextDecision = 0
    /// `clearHistory()`: the entry that became the oldest one, and the forward entries hidden with it.
    private weak var historyFloor: WKBackForwardListItem?
    private var hiddenForward: [WKBackForwardListItem] = []
    private var messageSecond = 0
    private var messagesThisSecond = 0

    init(owner: String) {
        self.owner = owner
        super.init(frame: .zero)
        // The base colour of an Android WebView; `setBackgroundColor` replaces it and shows through a transparent page.
        self.backgroundColor = .white
        self.clipsToBounds = true
    }
    required init?(coder: NSCoder) { return nil }

    /// Gives the bridge view of a `WebView` handle its engine.
    static func attach(to host: AyuBridgeView) {
        let web = AyuBridgeWebView(owner: host.owner)
        web.frame = host.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.send = { [weak host] callbackID, arguments in host?.callback?(callbackID, arguments) }
        host.addSubview(web)
    }

    // MARK: Per-plugin state

    private final class Weak { weak var view: AyuBridgeWebView?; init(_ view: AyuBridgeWebView) { self.view = view } }
    private static var live: [String: [Weak]] = [:]
    private static var sessionStores: [String: WKWebsiteDataStore] = [:]

    /// The plugin's loaded web views, oldest first.
    static func liveViews(owner: String) -> [AyuBridgeWebView] {
        self.live[owner] = self.live[owner]?.filter { $0.view != nil }
        return self.live[owner]?.compactMap(\.view) ?? []
    }

    static func liveCount(owner: String) -> Int { self.liveViews(owner: owner).count }

    /// The identifier of the plugin's own persistent website data store.
    nonisolated static func storeIdentifier(owner: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("AyuPluginBridge.WebView." + owner).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Never the app's default store: a plugin's pages see only what they stored themselves.
    static func dataStore(owner: String) -> WKWebsiteDataStore {
        if self.persistsWebsiteData, #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: self.storeIdentifier(owner: owner))
        }
        if let store = self.sessionStores[owner] { return store }
        let store = WKWebsiteDataStore.nonPersistent()
        self.sessionStores[owner] = store
        return store
    }

    /// The plugin was unloaded: every web view it loaded is destroyed and its in-memory data dropped.
    static func tearDown(owner: String) {
        for entry in self.live.removeValue(forKey: owner) ?? [] { entry.view?.destroy() }
        self.sessionStores.removeValue(forKey: owner)
    }

    /// The plugin was deleted: its stored website data goes with it. `completion` gets the error
    /// WebKit reports when the store is still there afterwards (a web view still used it).
    static func removeWebsiteData(owner: String, completion: @escaping @MainActor (Error?) -> Void = { _ in }) {
        self.tearDown(owner: owner)
        guard self.persistsWebsiteData, #available(iOS 17.0, *) else { completion(nil); return }
        // WebKit has to be running before it is asked about stores: the call crashes in a process
        // that never made a data store. Creating one object starts it.
        _ = WKWebsiteDataStore.nonPersistent()
        let identifier = self.storeIdentifier(owner: owner)
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { identifiers in
            Task { @MainActor in
                // Most plugins never opened a page: nothing to remove.
                guard identifiers.contains(identifier) else { completion(nil); return }
                self.removeStore(identifier, attempts: 3, completion: completion)
            }
        }
    }

    /// A store whose web views were destroyed a moment ago may still be in use by WebKit's processes.
    @available(iOS 17.0, *)
    private static func removeStore(_ identifier: UUID, attempts: Int, completion: @escaping @MainActor (Error?) -> Void) {
        WKWebsiteDataStore.remove(forIdentifier: identifier) { error in
            Task { @MainActor in
                guard error != nil, attempts > 1 else { completion(error); return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.removeStore(identifier, attempts: attempts - 1, completion: completion)
            }
        }
    }

    // MARK: The WKWebView

    /// Compile one immutable list for every offline view. Only the worker making the first
    /// request waits for WebKit. Main stays free to run the completion and service the UI.
    private static var offlineRules: WKContentRuleList?
    private static var compilingRules: DispatchGroup?

    nonisolated static func prepareOfflineRules() throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let pending = try DispatchQueue.main.sync { try self.beginOfflineRules() }
        if let pending, pending.wait(timeout: .now() + 3) == .timedOut {
            throw AyuBridgeFailure.unsupported("WebKit network rules timed out")
        }
    }

    private static func beginOfflineRules() throws -> DispatchGroup? {
        if self.offlineRules != nil { return nil }
        if let pending = self.compilingRules { return pending }
        guard let store = WKContentRuleListStore.default() else { throw AyuBridgeFailure.unsupported("WebKit network rules") }
        let pending = DispatchGroup()
        pending.enter()
        self.compilingRules = pending
        let rules = #"""
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}]
        """#
        store.compileContentRuleList(forIdentifier: "AyuPluginBridge.Offline.v1", encodedContentRuleList: rules) { list, _ in
            self.offlineRules = list
            self.compilingRules = nil
            pending.leave()
        }
        return pending
    }

    /// The web view, created at the first load or script: an unused `WebView` object costs nothing.
    private func realized() throws -> WKWebView {
        if let webView = self.webView { return webView }
        guard Self.liveCount(owner: self.owner) < Self.maximumLivePerPlugin else {
            throw AyuBridgeFailure("resource_limit", "A plugin has at most \(Self.maximumLivePerPlugin) loaded web views; destroy() one first")
        }
        let configuration = WKWebViewConfiguration()
        if self.settings.blockNetworkLoads {
            guard let list = Self.offlineRules else { throw AyuBridgeFailure.unsupported("WebKit network rules") }
            configuration.userContentController.add(list)
        }
        configuration.websiteDataStore = Self.dataStore(owner: self.owner)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = self.settings.javaScriptEnabled
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = self.settings.mediaPlaybackRequiresUserGesture ? .all : []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = self.settings.javaScriptCanOpenWindowsAutomatically
        configuration.userContentController.add(AyuBridgeWebMessageProxy(self), name: Self.messageHandlerName)
        let webView = WKWebView(frame: self.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.customUserAgent = self.settings.userAgent
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        // The page is drawn over the view's base colour, as on Android.
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // Android shows an edge glow; the content never leaves its place.
        webView.scrollView.bounces = false
        webView.scrollView.showsVerticalScrollIndicator = self.verticalScrollBar
        webView.scrollView.showsHorizontalScrollIndicator = self.horizontalScrollBar
        self.addSubview(webView)
        self.webView = webView
        Self.live[self.owner, default: []].append(Weak(self))
        self.installScripts()
        return webView
    }

    private func installScripts() {
        guard let controller = self.webView?.configuration.userContentController else { return }
        controller.removeAllUserScripts()
        if self.reportsConsole {
            controller.addUserScript(WKUserScript(source: Self.consoleScript(true), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        for name in self.interfaces.keys.sorted() {
            controller.addUserScript(WKUserScript(source: Self.interfaceScript(name: name, methods: self.interfaces[name] ?? []),
                                                  injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if let source = Self.viewportScript(wide: self.settings.useWideViewPort, zoom: self.settings.allowsZoom) {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
    }

    private static func literal(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    /// Public WebKit has no console delegate. Forward explicit console calls and keep the
    /// original method, arguments and return value. The live page can opt in or out too.
    static func consoleScript(_ enabled: Bool) -> String {
        #"""
        (function(enabled) {
            const c = window.console, key = Symbol.for('AyuPluginBridge.console');
            if (!c) return;
            if (!enabled) { if (c[key]) c[key](); return; }
            if (c[key]) return;
            const levels = {log:'LOG',info:'LOG',debug:'DEBUG',warn:'WARNING',error:'ERROR'};
            const restore = [];
            c[key] = function() { restore.forEach(f => f()); delete c[key]; };
            for (const name of Object.keys(levels)) {
                const original = c[name];
                if (typeof original !== 'function') continue;
                const wrapped = function(...args) {
                    const result = original.apply(c, args);
                    try {
                        const text = args.map(String).join(' ');
                        if (text.length > 16384) return result;
                        const caller = (new Error().stack || '').split('\n')[1] || '';
                        const match = /@(.*):(\d+):\d+$/.exec(caller);
                        window.webkit.messageHandlers.\#(Self.messageHandlerName).postMessage({
                            level:levels[name], text, line:match ? Number(match[2]) : 0,
                            source:(match && match[1] || location.href).slice(0, 2048)
                        });
                    } catch (_) {}
                    return result;
                };
                c[name] = wrapped;
                restore.push(() => { if (c[name] === wrapped) c[name] = original; });
            }
        })(\#(enabled ? "true" : "false"));
        """#
    }

    /// The object a page sees for `addJavascriptInterface(object, name)`: each method posts its
    /// arguments to the host and returns `undefined`, as a `void` Java method does.
    static func interfaceScript(name: String, methods: [String]) -> String {
        "(function(){var n=" + self.literal(name) + ",o={};" + self.literal(methods) + ".forEach(function(m){o[m]=function(){var a;"
            + "try{a=JSON.stringify(Array.prototype.slice.call(arguments))}catch(e){a='[]'}"
            + "window.webkit.messageHandlers." + self.messageHandlerName + ".postMessage({i:n,m:m,a:a===undefined?'[]':a});};});"
            + "Object.freeze(o);try{Object.defineProperty(window,n,{value:o,configurable:true})}catch(e){window[n]=o}})();"
    }

    /// WebKit lays a page without a viewport declaration out 980 points wide and fits it, and lets
    /// the user pinch: Android's wide viewport in overview mode with zoom controls. The script
    /// gives the other settings their layout: the view's own width, and no pinch.
    static func viewportScript(wide: Bool, zoom: Bool) -> String? {
        if wide && zoom { return nil }
        return "(function(){var m=document.querySelector('meta[name=\"viewport\" i]');if(!m){"
            + (wide ? "m=document.createElement('meta');m.name='viewport';m.content='';" : "m=document.createElement('meta');m.name='viewport';m.content='width=device-width, initial-scale=1';")
            + "(document.head||document.documentElement).appendChild(m);}"
            + (zoom ? "" : "if(!/user-scalable/i.test(m.content)){m.content=(m.content?m.content+', ':'')+'user-scalable=no';}")
            + "})();"
    }

    // MARK: Settings

    private func apply(setting name: String, _ value: AyuBridgeValue) throws {
        let flag = value.bool ?? false
        switch name {
        case "javaScriptEnabled": self.settings.javaScriptEnabled = flag
        case "blockNetworkLoads":
            guard self.webView == nil || flag == self.settings.blockNetworkLoads else {
                throw AyuBridgeFailure.unsupported("WebSettings.setBlockNetworkLoads after the first load")
            }
            guard !flag || Self.offlineRules != nil else { throw AyuBridgeFailure.unsupported("WebKit network rules") }
            self.settings.blockNetworkLoads = flag
        // WebKit has no switch for DOM storage or WebSQL (which neither engine has any more): the value is kept.
        case "domStorageEnabled": self.settings.domStorageEnabled = flag
        case "databaseEnabled": self.settings.databaseEnabled = flag
        case "useWideViewPort": self.settings.useWideViewPort = flag; self.installScripts()
        case "loadWithOverviewMode": self.settings.loadWithOverviewMode = flag
        case "supportZoom": self.settings.supportZoom = flag; self.installScripts()
        case "builtInZoomControls": self.settings.builtInZoomControls = flag; self.installScripts()
        // iOS has no on-screen zoom buttons; the value is kept.
        case "displayZoomControls": self.settings.displayZoomControls = flag
        case "mediaPlaybackRequiresUserGesture":
            // WebKit reads it when the web view is created.
            guard self.webView == nil || flag == self.settings.mediaPlaybackRequiresUserGesture else {
                throw AyuBridgeFailure.unsupported("WebSettings.setMediaPlaybackRequiresUserGesture after the first load")
            }
            self.settings.mediaPlaybackRequiresUserGesture = flag
        case "javaScriptCanOpenWindowsAutomatically":
            self.settings.javaScriptCanOpenWindowsAutomatically = flag
            self.webView?.configuration.preferences.javaScriptCanOpenWindowsAutomatically = flag
        case "cacheMode": self.settings.cacheMode = Int(value.integer ?? -1)
        case "mixedContentMode": self.settings.mixedContentMode = Int(value.integer ?? 1)
        case "userAgentString":
            // Null or empty restores the system user agent, as on Android.
            let agent = (value.string?.isEmpty ?? true) ? nil : value.string
            self.settings.userAgent = agent
            self.webView?.customUserAgent = agent
        default: break  // The switches that are only ever off.
        }
    }

    private func read(setting name: String) -> AyuBridgeValue {
        switch name {
        case "javaScriptEnabled": return .bool(self.settings.javaScriptEnabled)
        case "blockNetworkLoads": return .bool(self.settings.blockNetworkLoads)
        case "domStorageEnabled": return .bool(self.settings.domStorageEnabled)
        case "databaseEnabled": return .bool(self.settings.databaseEnabled)
        case "useWideViewPort": return .bool(self.settings.useWideViewPort)
        case "loadWithOverviewMode": return .bool(self.settings.loadWithOverviewMode)
        case "supportZoom": return .bool(self.settings.supportZoom)
        case "builtInZoomControls": return .bool(self.settings.builtInZoomControls)
        case "displayZoomControls": return .bool(self.settings.displayZoomControls)
        case "mediaPlaybackRequiresUserGesture": return .bool(self.settings.mediaPlaybackRequiresUserGesture)
        case "javaScriptCanOpenWindowsAutomatically": return .bool(self.settings.javaScriptCanOpenWindowsAutomatically)
        case "cacheMode": return .integer(Int64(self.settings.cacheMode))
        case "mixedContentMode": return .integer(Int64(self.settings.mixedContentMode))
        case "userAgentString": return self.settings.userAgent.map(AyuBridgeValue.string) ?? .null
        default: return .bool(false)
        }
    }

    // MARK: Loading

    /// A wide viewport that is not fitted to the view would show a 980 point page at full size;
    /// WebKit always fits it.
    private func checkViewport() throws {
        guard !self.settings.useWideViewPort || self.settings.loadWithOverviewMode else {
            throw AyuBridgeFailure.unsupported("WebSettings.setUseWideViewPort(true) without setLoadWithOverviewMode(true)")
        }
    }

    private var cachePolicy: URLRequest.CachePolicy {
        switch self.settings.cacheMode {
        case 1: return .returnCacheDataElseLoad
        case 2: return .reloadIgnoringLocalCacheData
        default: return .useProtocolCachePolicy
        }
    }

    func loadUrl(_ text: String) throws {
        if text.lowercased().hasPrefix("javascript:") {
            // Android runs it in the current page. A string result does not replace the document here.
            let code = String(text.dropFirst("javascript:".count))
            let webView = try self.realized()
            if self.settings.javaScriptEnabled { webView.evaluateJavaScript(code.removingPercentEncoding ?? code) { _, _ in } }
            return
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid WebView URL")
        }
        switch scheme {
        case "https":
            guard !self.settings.blockNetworkLoads else { throw AyuBridgeFailure.unsupported("WebView network loads are blocked") }
        case "data": break
        case "about":
            guard text.lowercased() == "about:blank" else { throw AyuBridgeFailure.unsupported("WebView.loadUrl of " + text) }
        case "http": throw AyuBridgeFailure.unsupported("WebView.loadUrl of a cleartext http: URL")
        default: throw AyuBridgeFailure.unsupported("WebView.loadUrl of a " + scheme + ": URL")
        }
        try self.checkViewport()
        let webView = try self.realized()
        var request = URLRequest(url: url)
        request.cachePolicy = self.cachePolicy
        self.appLoads += 1
        self.dataLoad = nil
        webView.load(request)
    }

    /// The bytes of a `loadData` payload: base64, or text whose `%xx` are octets and whose `#` ends it, as in a data URL.
    static func dataBytes(_ data: String, encoding: String?) -> Data {
        if encoding?.lowercased() == "base64" { return Data(base64Encoded: data, options: .ignoreUnknownCharacters) ?? Data() }
        var bytes: [UInt8] = []
        let source = Array(data.utf8)
        var index = 0
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        while index < source.count {
            let byte = source[index]
            if byte == 35 { break }
            if byte == 37, index + 2 < source.count, let high = hex(source[index + 1]), let low = hex(source[index + 2]) {
                bytes.append(high << 4 | low); index += 3
            } else {
                bytes.append(byte); index += 1
            }
        }
        return Data(bytes)
    }

    func loadData(_ data: String, mimeType: String?, encoding: String?) throws {
        try self.checkViewport()
        let webView = try self.realized()
        let type = (mimeType?.isEmpty ?? true) ? "text/html" : mimeType!
        // A real data URL: the page gets its opaque origin, and its charset is the URL's own.
        let text = "data:" + type.replacingOccurrences(of: " ", with: "") + ";base64," + Self.dataBytes(data, encoding: encoding).base64EncodedString()
        guard let url = URL(string: text) else { throw AyuBridgeFailure("invalid_arguments", "Invalid MIME type for WebView.loadData") }
        self.appLoads += 1
        self.dataLoad = nil
        webView.load(URLRequest(url: url))
    }

    func loadDataWithBaseURL(_ baseURL: String?, data: String, mimeType: String?, encoding: String?, historyURL: String?) throws {
        if let baseURL, baseURL.lowercased().hasPrefix("data:") {
            // Android: equivalent to loadData, the history URL is ignored.
            return try self.loadData(data, mimeType: mimeType, encoding: encoding)
        }
        let base: URL
        if let baseURL, !baseURL.isEmpty, baseURL.lowercased() != "about:blank" {
            // The base URL is the origin of the page: only one a page could have come from.
            guard let url = URL(string: baseURL), url.scheme?.lowercased() == "https", url.host != nil else {
                throw AyuBridgeFailure.unsupported("WebView.loadDataWithBaseURL with a base URL that is not https")
            }
            base = url
        } else {
            base = URL(string: "about:blank")!
        }
        try self.checkViewport()
        let webView = try self.realized()
        let type = (mimeType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }).flatMap { $0.isEmpty ? nil : $0 } ?? "text/html"
        self.appLoads += 1
        // The text is a string already; it reaches WebKit as UTF-8 whatever encoding the plugin names.
        webView.load(Data(data.utf8), mimeType: type, characterEncodingName: "utf-8", baseURL: base)
        self.dataLoad = (base, (historyURL?.isEmpty ?? true) ? "about:blank" : historyURL!)
    }

    func getUrl() -> String? {
        guard let webView = self.webView else { return nil }
        if let dataLoad = self.dataLoad, webView.url == nil || webView.url == dataLoad.base { return dataLoad.history }
        return webView.url?.absoluteString
    }

    // MARK: History

    private var canGoBack: Bool {
        guard let webView = self.webView, webView.canGoBack else { return false }
        if let floor = self.historyFloor, webView.backForwardList.currentItem === floor { return false }
        return true
    }

    private var canGoForward: Bool {
        guard let webView = self.webView, webView.canGoForward, let next = webView.backForwardList.forwardItem else { return false }
        return !self.hiddenForward.contains { $0 === next }
    }

    /// WebKit cannot drop entries: the current one becomes the oldest this view goes back to.
    private func clearHistory() {
        guard let list = self.webView?.backForwardList else { return }
        self.historyFloor = list.currentItem
        self.hiddenForward = list.forwardList
    }

    // MARK: Scripts

    /// Indirect eval keeps Android's global scope and completion value; the JSON text is built in the page.
    static func wrappedScript(_ script: String) -> String {
        "(function(){var r=(0,eval)(" + self.literal(script) + ");var t=JSON.stringify(r);return t===undefined?'null':t})()"
    }

    static func resultText(_ value: Any?) -> String {
        guard let text = value as? String, !text.isEmpty else { return "null" }
        return text
    }

    /// `ValueCallback.onReceiveValue` gets the JSON text of the result, `"null"` for undefined,
    /// for a script that throws and while JavaScript is disabled. `token` 0 wants no result.
    func evaluate(_ script: String, token: Int) throws {
        let webView = try self.realized()
        guard self.settings.javaScriptEnabled else {
            if token != 0 { DispatchQueue.main.async { [weak self] in self?.deliver(value: "null", token: token) } }
            return
        }
        webView.evaluateJavaScript(Self.wrappedScript(script)) { [weak self] value, _ in
            if token != 0 { self?.deliver(value: Self.resultText(value), token: token) }
        }
    }

    private func deliver(value: String, token: Int) {
        // Null instead of the text: the SDK reports the result as too large and does not call the plugin with a made-up value.
        self.emit([.string("value"), .integer(Int64(token)), value.utf8.count <= Self.maximumResultBytes ? .string(value) : .null])
    }

    private func emit(_ arguments: [AyuBridgeValue]) {
        guard !self.destroyed, let source = self.sourceID else { return }
        self.send?(source, arguments)
    }

    private func acceptMessage() -> Bool {
        let second = Int(ProcessInfo.processInfo.systemUptime)
        if second != self.messageSecond { self.messageSecond = second; self.messagesThisSecond = 0 }
        guard self.messagesThisSecond < Self.maximumMessagesPerSecond else { return false }
        self.messagesThisSecond += 1
        return true
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard !self.destroyed, message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        if let level = body["level"] as? String {
            guard self.reportsConsole, ["LOG", "DEBUG", "WARNING", "ERROR"].contains(level),
                  let text = body["text"] as? String, text.utf8.count <= 16_384,
                  let source = body["source"] as? String, source.utf8.count <= 8_192,
                  let line = body["line"] as? Int, (0...Int(Int32.max)).contains(line), self.acceptMessage() else { return }
            self.emit([.string("console"), .string(text), .string(source), .integer(Int64(line)), .string(level)])
            return
        }
        guard let interface = body["i"] as? String, let method = body["m"] as? String, let arguments = body["a"] as? String,
              self.interfaces[interface]?.contains(method) == true, arguments.utf8.count <= Self.maximumMessageBytes,
              self.acceptMessage() else { return }
        self.emit([.string("js"), .string(interface), .string(method), .string(arguments)])
    }

    // MARK: Teardown

    func destroy() {
        guard !self.destroyed else { return }
        self.destroyed = true
        self.decisions.cancelAll()
        self.sourceID = nil
        self.interfaces.removeAll()
        if let webView = self.webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.configuration.userContentController.removeAllUserScripts()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
            webView.removeFromSuperview()
            self.webView = nil
        }
        Self.live[self.owner]?.removeAll { $0.view === self || $0.view == nil }
    }

    // MARK: Members

    fileprivate func perform(_ call: AyuBridgeWebMembers.Call) throws -> AyuBridgeValue {
        let args = call.arguments
        if self.destroyed {
            // Android ignores a destroyed WebView; the getters answer as an empty one.
            switch call.method {
            case "canGoBack", "canGoForward", "requestFocus": return .bool(false)
            case "getProgress": return .integer(100)
            case "readWebSetting": return self.read(setting: args[0].string ?? "")
            default: return .null
            }
        }
        switch call.method {
        case "loadUrl": try self.loadUrl(args[0].string ?? "")
        case "loadData": try self.loadData(args[0].string ?? "", mimeType: args[1].string, encoding: args[2].string)
        case "loadDataWithBaseURL":
            try self.loadDataWithBaseURL(args[0].string, data: args[1].string ?? "", mimeType: args[2].string, encoding: args[3].string, historyURL: args[4].string)
        case "getUrl": return self.getUrl().map(AyuBridgeValue.string) ?? .null
        case "getTitle": return (self.webView?.title).flatMap { $0.isEmpty ? nil : AyuBridgeValue.string($0) } ?? .null
        case "getProgress": return .integer(Int64(((self.webView?.estimatedProgress ?? 1) * 100).rounded()))
        case "stopLoading": self.webView?.stopLoading()
        case "reload":
            if let webView = self.webView, webView.url != nil { self.appLoads += 1; webView.reload() }
        case "canGoBack": return .bool(self.canGoBack)
        case "canGoForward": return .bool(self.canGoForward)
        case "goBack": if self.canGoBack { self.appLoads += 1; self.webView?.goBack() }
        case "goForward": if self.canGoForward { self.appLoads += 1; self.webView?.goForward() }
        case "clearCache":
            // The cache belongs to the plugin's store, shared by its web views, as Android's is per application.
            var types: Set<String> = [WKWebsiteDataTypeMemoryCache]
            if args[0].bool == true { types.formUnion([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]) }
            Self.dataStore(owner: self.owner).removeData(ofTypes: types, modifiedSince: .distantPast) {}
        case "clearHistory": self.clearHistory()
        case "clearFormData": break  // Hides an autocomplete popup WebKit does not show.
        case "onPause", "onResume":
            // Best effort on Android too: media stops, JavaScript keeps running.
            self.paused = call.method == "onPause"
            self.webView?.setAllMediaPlaybackSuspended(self.paused) {}
        case "destroyWebView": self.destroy()
        case "setBackgroundColor":
            let bits = UInt32(truncatingIfNeeded: args[0].integer ?? 0)
            self.backgroundColor = UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                                           blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
        case "setVerticalScrollBarEnabled":
            self.verticalScrollBar = args[0].bool ?? true
            self.webView?.scrollView.showsVerticalScrollIndicator = self.verticalScrollBar
        case "setHorizontalScrollBarEnabled":
            self.horizontalScrollBar = args[0].bool ?? true
            self.webView?.scrollView.showsHorizontalScrollIndicator = self.horizontalScrollBar
        case "setLayerType", "setFocusableInTouchMode": break
        case "requestFocus":
            guard let webView = self.webView, webView.window != nil else { return .bool(false) }
            return .bool(webView.becomeFirstResponder())
        case "removeAllViews": break  // A WebView takes no child views here.
        case "evaluateScript": try self.evaluate(args[0].string ?? "", token: Int(args[1].integer ?? 0))
        case "setWebSource": self.sourceID = call.callbackID
        case "applyWebSetting": try self.apply(setting: args[0].string ?? "", args[1])
        case "readWebSetting": return self.read(setting: args[0].string ?? "")
        case "setWebClient":
            self.hasClient = args[0].bool ?? false
            self.clientOverrides = self.hasClient ? Set((args[1].array ?? []).compactMap(\.string)) : []
        case "setWebConsole":
            let enabled = args[0].bool ?? false
            if enabled != self.reportsConsole {
                self.reportsConsole = enabled
                self.installScripts()
                self.webView?.evaluateJavaScript(Self.consoleScript(enabled)) { _, _ in }
            }
        case "answerNavigation": self.decisions.take(Int(args[0].integer ?? -1))?(args[1].bool ?? true)
        case "addWebInterface":
            let name = args[0].string ?? ""
            guard self.interfaces[name] != nil || self.interfaces.count < AyuBridgeWebMembers.maximumInterfaces else {
                throw AyuBridgeFailure("resource_limit", "A WebView has at most \(AyuBridgeWebMembers.maximumInterfaces) JavaScript interfaces")
            }
            // Like Android, the object appears in the pages loaded from now on.
            self.interfaces[name] = (args[1].array ?? []).compactMap(\.string)
            self.installScripts()
        case "removeWebInterface":
            self.interfaces.removeValue(forKey: args[0].string ?? "")
            self.installScripts()
        default: throw AyuBridgeFailure.unsupported(AyuBridgeWebMembers.className + "." + call.method)
        }
        return .null
    }

    // MARK: Navigation policy

    private static func withoutFragment(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.string ?? url.absoluteString
    }

    /// Schemes a page may navigate its own frames to. `data:` and `blob:` stay inside a frame.
    private static func allows(scheme: String, url: URL, mainFrame: Bool) -> Bool {
        switch scheme {
        case "https": return true
        case "about": return ["about:blank", "about:srcdoc"].contains(self.withoutFragment(url).lowercased())
        case "data", "blob": return !mainFrame
        default: return false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = self.settings.javaScriptEnabled
        guard !self.destroyed, let url = navigationAction.request.url else { decisionHandler(.cancel, preferences); return }
        let scheme = (url.scheme ?? "").lowercased()
        if self.settings.blockNetworkLoads, scheme == "https" {
            // A local document supplied to loadDataWithBaseURL has an HTTPS address but its
            // bytes come from the caller. No link, subframe or new window gets this exception.
            guard navigationAction.targetFrame?.isMainFrame == true, navigationAction.navigationType == .other,
                  self.appLoads > 0, self.dataLoad?.base == url else { decisionHandler(.cancel, preferences); return }
        }
        guard let target = navigationAction.targetFrame else {
            // `window.open` and `target=_blank`: Android without multiple windows loads them in this view.
            decisionHandler(.cancel, preferences)
            if scheme == "https" { webView.load(navigationAction.request) }
            return
        }
        guard target.isMainFrame else {
            decisionHandler(Self.allows(scheme: scheme, url: url, mainFrame: false) ? .allow : .cancel, preferences)
            return
        }
        let userAction = [.linkActivated, .formSubmitted, .formResubmitted].contains(navigationAction.navigationType)
        // Android does not ask the client about a load the app itself started; its schemes were checked at the call.
        if self.appLoads > 0, !userAction {
            self.appLoads -= 1
            decisionHandler(.allow, preferences)
            return
        }
        guard Self.allows(scheme: scheme, url: url, mainFrame: true) else { decisionHandler(.cancel, preferences); return }
        // A move inside the document, a reload and the page's own history steps are not new loads to Android's client.
        let sameDocument = url.fragment != nil && webView.url.map { Self.withoutFragment($0) == Self.withoutFragment(url) } == true
        if sameDocument || navigationAction.navigationType == .reload || navigationAction.navigationType == .backForward {
            decisionHandler(.allow, preferences)
            return
        }
        // Without a WebViewClient Android gives the URL to another app and does not load it; nothing is handed over here.
        guard self.hasClient else { decisionHandler(.cancel, preferences); return }
        guard self.clientOverrides.contains("shouldOverrideUrlLoading"), self.sourceID != nil else {
            decisionHandler(.allow, preferences)  // The base client returns false: the view loads it.
            return
        }
        guard self.decisions.count < Self.maximumPendingNavigations else { decisionHandler(.cancel, preferences); return }
        self.nextDecision += 1
        let token = self.nextDecision
        self.decisions.add(token) { override in decisionHandler(override ? .cancel : .allow, preferences) }
        // No answer in time cancels: the plugin may have meant to keep the page from loading.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.navigationAnswerTimeout) { [weak self] in self?.decisions.take(token)?(true) }
        self.emit([.string("navigate"), .integer(Int64(token)), .string(url.absoluteString), .bool(userAction), .bool(self.provisional)])
    }

    private func page(_ method: String) {
        guard self.clientOverrides.contains(method) else { return }
        self.emit([.string("page"), .string(method), .string(self.getUrl() ?? "about:blank")])
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.provisional = true
        self.page("onPageStarted")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        self.provisional = false
        if self.paused { webView.setAllMediaPlaybackSuspended(true) {} }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.provisional = false
        self.page("onPageFinished")
    }

    /// `WebViewClient.ERROR_*` for a URL loading error.
    static func androidError(_ error: NSError) -> Int {
        guard error.domain == NSURLErrorDomain else { return -1 }
        switch error.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return -2
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet: return -6
        case NSURLErrorTimedOut: return -8
        case NSURLErrorHTTPTooManyRedirects: return -9
        case NSURLErrorUnsupportedURL: return -10
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected: return -11
        case NSURLErrorBadURL: return -12
        case NSURLErrorFileDoesNotExist: return -14
        default: return -1
        }
    }

    private func failed(_ error: Error) {
        self.provisional = false
        let error = error as NSError
        // A stopped or refused load is not an error of the page.
        guard self.clientOverrides.contains("onReceivedError"), !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled),
              error.domain != "WebKitErrorDomain" else { return }
        let url = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
            ?? (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? self.getUrl() ?? "about:blank"
        self.emit([.string("error"), .integer(Int64(Self.androidError(error))), .string(String(error.localizedDescription.prefix(512))), .string(url)])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { self.failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { self.failed(error) }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    /// Android denies a page the camera and the microphone unless a WebChromeClient grants them.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }
}
