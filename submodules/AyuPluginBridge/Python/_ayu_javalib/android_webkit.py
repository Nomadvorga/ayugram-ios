"""``android.webkit``: the SDK half of the host's ``WebView``.

The view is a host view class over ``WKWebView`` (``Sources/AyuBridgeWebView.swift``). Loading,
history and the view members are the host's. Served here, because main never waits for Python and
the objects involved are the plugin's own:

- ``getSettings()``: a ``WebSettings`` bound to the view. A setting WebKit cannot follow is refused
  when it is set; the few Android only treats as hints are kept and read back.
- ``evaluateJavascript(script, callback)``: the result comes back as an event carrying a token.
- ``setWebViewClient(client)``: the methods a subclass overrides are delivered as events; a
  navigation waits for the answer of ``shouldOverrideUrlLoading`` and is cancelled without one.
- ``setWebChromeClient(client)``: main-frame console calls use the same event channel.
- ``addJavascriptInterface(object, name)``: calls from the page arrive as events. A page gets
  ``undefined`` from every method, so a method that returns a value is refused when it does.

One callback per plugin generation carries all of these (``setWebSource``).
"""
from __future__ import annotations

import inspect
import json

from . import java_lang as _l
from . import returns, with_receiver

_VIEW = "android.webkit.WebView"
_unsupported = _l.unsupported
_MAX_PENDING_RESULTS = 256
_MAX_INTERFACE_METHODS = 64
_NO_TOKEN = object()
# ``WebViewClient`` methods the host reports; a subclass that overrides another one cannot be served.
_DELIVERED = ("onPageStarted", "onPageFinished", "onReceivedError", "shouldOverrideUrlLoading")
_UNDELIVERED = ("onLoadResource", "onPageCommitVisible", "shouldInterceptRequest", "onTooManyRedirects",
                "onReceivedHttpError", "onFormResubmission", "doUpdateVisitedHistory", "onReceivedSslError",
                "onReceivedClientCertRequest", "onReceivedHttpAuthRequest", "shouldOverrideKeyEvent",
                "onUnhandledKeyEvent", "onScaleChanged", "onReceivedLoginRequest", "onRenderProcessGone",
                "onSafeBrowsingHit")
_CHROME_UNDELIVERED = ("onProgressChanged", "onReceivedTitle", "onReceivedIcon", "onReceivedTouchIconUrl",
                       "onShowCustomView", "onHideCustomView", "onCreateWindow", "onRequestFocus", "onCloseWindow",
                       "onJsAlert", "onJsConfirm", "onJsPrompt", "onJsBeforeUnload", "onExceededDatabaseQuota",
                       "onReachedMaxAppCacheSize", "onGeolocationPermissionsShowPrompt", "onGeolocationPermissionsHidePrompt",
                       "onPermissionRequest", "onPermissionRequestCanceled", "onJsTimeout", "getDefaultVideoPoster",
                       "getVideoLoadingProgressView", "getVisitedHistory", "onShowFileChooser")


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _invoke(view, name, *arguments):
    """A member of the host's view in one dispatch (an attribute read would ask the host for the member first)."""
    return _runtime().call("java.invoke", {"target": view, "name": name, "args": list(arguments), "kwargs": {}})


def _flag(value, what):
    value = _l.unbox(value)
    if type(value) is not bool:
        raise TypeError(f"{what} takes a boolean")
    return value


def _int(value, what):
    if not _l.is_int(value) or not _l.fits_int(value):
        raise TypeError(f"{what} takes an int")
    return int(value)


class _ViewState:
    """What the SDK keeps for one web view of the current plugin generation."""

    def __init__(self):
        self.settings = None
        self.client = None
        self.chrome = None
        self.sourced = False
        self.pending = {}
        self.token = 0
        self.interfaces = {}


def _views():
    return _l.scoped_store("webkit").setdefault("views", {})


def _state(view):
    from ayu_bridge import RemoteObject
    if not isinstance(view, RemoteObject) or view._class_name != _VIEW:
        raise TypeError("Expected an android.webkit.WebView")
    return _views().setdefault(view._handle, _ViewState())


def _ensure_source(view, state):
    """Gives the view the plugin's event callback (one per plugin generation)."""
    if state.sourced:
        return
    runtime = _runtime()
    scope = runtime.require()
    store = _l.scoped_store("webkit")
    reference = store.get("source")
    if reference is None or reference.callback_id not in scope.callbacks:
        reference = store["source"] = runtime.callback(_event)
    _invoke(view, "setWebSource", reference)
    state.sourced = True


def _log(message):
    try:
        _runtime().call("log.write", {"level": "warning", "message": message})
    except Exception:
        pass


class WebResourceRequest(str):
    """The request of a navigation: Android's ``WebResourceRequest``, and the URL string itself.

    ``shouldOverrideUrlLoading`` has a ``(view, String url)`` and a ``(view, WebResourceRequest)``
    form and a Python method is one definition, so the one argument answers as both.
    """
    def __new__(cls, url, gesture=False, redirect=False):
        self = super().__new__(cls, url)
        self._gesture, self._redirect = bool(gesture), bool(redirect)
        return self

    def getUrl(self):
        return _runtime().jclass("android.net.Uri").parse(str(self))

    def isForMainFrame(self):
        return True

    def hasGesture(self):
        return self._gesture

    def isRedirect(self):
        return self._redirect

    def getMethod(self):
        return "GET"


class WebResourceError(_l.Object):
    """``WebResourceError`` of ``onReceivedError(view, request, error)``."""

    def __init__(self, code, description):
        self._code, self._description = code, description

    @staticmethod
    def __ayu_constructs__(arguments):
        return False

    def getErrorCode(self):
        return self._code

    def getDescription(self):
        return self._description


def _positional(function):
    """How many positional arguments a callable takes, or None when it takes any number."""
    try:
        parameters = list(inspect.signature(function).parameters.values())
    except (TypeError, ValueError):
        return None
    if any(item.kind is item.VAR_POSITIONAL for item in parameters):
        return None
    return sum(1 for item in parameters if item.kind in (item.POSITIONAL_ONLY, item.POSITIONAL_OR_KEYWORD))


def _event(view, kind, *payload):
    """One event of a web view: a script result, a client call, a navigation to decide or a page's call."""
    state = _views().get(view._handle)
    if state is None:
        return
    if kind == "value":
        token, text = payload
        function = state.pending.pop(token, None)
        if function is None:
            return
        if text is None:
            # No made-up value: Android would have delivered the whole result.
            _log("WebView.evaluateJavascript: the result is too large for the bridge and was not delivered")
            return
        function(text)
    elif kind == "console":
        client = state.chrome
        if client is None:
            return
        text, source, line, level = payload
        if _positional(client.onConsoleMessage) == 3:
            client.onConsoleMessage(text, line, source)
        else:
            client.onConsoleMessage(ConsoleMessage(text, source, line, _MessageLevel.valueOf(level)))
    elif kind == "page":
        method, url = payload
        client = state.client
        if client is None:
            return
        if method == "onPageStarted":
            client.onPageStarted(view, url, None)
        else:
            client.onPageFinished(view, url)
    elif kind == "error":
        code, description, url = payload
        client = state.client
        if client is None:
            return
        # ``(view, request, error)`` since API 23, ``(view, errorCode, description, failingUrl)`` before.
        if _positional(client.onReceivedError) == 3:
            client.onReceivedError(view, WebResourceRequest(url), WebResourceError(code, description))
        else:
            client.onReceivedError(view, code, description, url)
    elif kind == "navigate":
        token, url, gesture, redirect = payload
        override = True
        try:
            client = state.client
            override = bool(client.shouldOverrideUrlLoading(view, WebResourceRequest(url, gesture, redirect))) if client is not None else False
        finally:
            # A client that raised did not allow the load.
            _invoke(view, "answerNavigation", token, override)
    elif kind == "js":
        name, method, arguments = payload
        target = state.interfaces.get(name)
        if target is None or method not in target[1]:
            return
        values = json.loads(arguments)
        if not isinstance(values, list):
            return
        # Android hands a Java method numbers, booleans and strings; any other JavaScript value arrives as null.
        values = [item if item is None or type(item) in (bool, int, float, str) else None for item in values]
        result = getattr(target[0], method)(*values)
        if result is not None:
            raise _unsupported(f"JavaScript interface method {name}.{method} returned a value: a page gets undefined "
                               "from every interface method on iOS")


class ValueCallback(_l.Object):
    """``ValueCallback<T>``: ``void onReceiveValue(T value)``."""

    def onReceiveValue(self, value):
        raise _l.missing_member(type(self), "onReceiveValue")


class _MessageLevel(_l.Enum):
    pass


_l.enum_constants(_MessageLevel, "TIP", "LOG", "WARNING", "ERROR", "DEBUG")


class ConsoleMessage(_l.Object):
    MessageLevel = _MessageLevel

    def __init__(self, message, sourceId, lineNumber, msgLevel):
        if not isinstance(message, str) or not isinstance(sourceId, str) or not isinstance(msgLevel, _MessageLevel):
            raise TypeError("Expected ConsoleMessage(String, String, int, MessageLevel)")
        self._message, self._source, self._level = message, sourceId, msgLevel
        self._line = _int(lineNumber, "ConsoleMessage.lineNumber")

    def message(self):
        return self._message

    def sourceId(self):
        return self._source

    def lineNumber(self):
        return self._line

    def messageLevel(self):
        return self._level


class WebChromeClient(_l.Object):
    """Only the console callback can be delivered. The page keeps its own console output."""

    def onConsoleMessage(self, message, *legacy):
        return False if not legacy else None


class WebViewClient(_l.Object):
    """``WebViewClient``. With one set, the view loads the pages a page navigates to (Android hands
    them to another app otherwise; this host then loads nothing). A subclass may override the four
    methods defined here."""
    ERROR_UNKNOWN = -1
    ERROR_HOST_LOOKUP = -2
    ERROR_UNSUPPORTED_AUTH_SCHEME = -3
    ERROR_AUTHENTICATION = -4
    ERROR_PROXY_AUTHENTICATION = -5
    ERROR_CONNECT = -6
    ERROR_IO = -7
    ERROR_TIMEOUT = -8
    ERROR_REDIRECT_LOOP = -9
    ERROR_UNSUPPORTED_SCHEME = -10
    ERROR_FAILED_SSL_HANDSHAKE = -11
    ERROR_BAD_URL = -12
    ERROR_FILE = -13
    ERROR_FILE_NOT_FOUND = -14
    ERROR_TOO_MANY_REQUESTS = -15
    ERROR_UNSAFE_RESOURCE = -16

    def shouldOverrideUrlLoading(self, view, request):
        return False

    def onPageStarted(self, view, url, favicon):
        return None

    def onPageFinished(self, view, url):
        return None

    def onReceivedError(self, view, *arguments):
        return None


def _overrides(client):
    """The delivered methods a client's class overrides; refuses a class that overrides one nothing reports."""
    found = []
    for name in _DELIVERED + _UNDELIVERED:
        base = getattr(WebViewClient, name, None) if name in _DELIVERED else None
        own = getattr(type(client), name, None)
        if own is None or own is base:
            continue
        if name in _UNDELIVERED:
            raise _unsupported(f"WebViewClient.{name} is never called by the host; the client cannot be set")
        found.append(name)
    return found


def _switch(method, key):
    def setter(self, value):
        _invoke(self._view, "applyWebSetting", key, _flag(value, "WebSettings." + method))

    setter.__name__ = method
    return setter


def _reader(key):
    def getter(self):
        return _invoke(self._view, "readWebSetting", key)

    return getter


class WebSettings(_l.Object):
    """``WebSettings`` of one web view, with Android's defaults (JavaScript, DOM storage and file access off)."""
    LOAD_DEFAULT = -1
    LOAD_NORMAL = 0
    LOAD_CACHE_ELSE_NETWORK = 1
    LOAD_NO_CACHE = 2
    LOAD_CACHE_ONLY = 3
    MIXED_CONTENT_ALWAYS_ALLOW = 0
    MIXED_CONTENT_NEVER_ALLOW = 1
    MIXED_CONTENT_COMPATIBILITY_MODE = 2

    def __init__(self, view, token=None):
        if token is not _NO_TOKEN:
            raise _unsupported("WebSettings comes from WebView.getSettings()")
        self._view = view

    @staticmethod
    def __ayu_constructs__(arguments):
        return False

    setJavaScriptEnabled = _switch("setJavaScriptEnabled", "javaScriptEnabled")
    getJavaScriptEnabled = _reader("javaScriptEnabled")
    setBlockNetworkLoads = _switch("setBlockNetworkLoads", "blockNetworkLoads")
    getBlockNetworkLoads = _reader("blockNetworkLoads")
    # WebKit has no switch for DOM storage: the value is kept, storage stays available to the page.
    setDomStorageEnabled = _switch("setDomStorageEnabled", "domStorageEnabled")
    getDomStorageEnabled = _reader("domStorageEnabled")
    # WebSQL: gone from Android's WebView and from WebKit alike.
    setDatabaseEnabled = _switch("setDatabaseEnabled", "databaseEnabled")
    getDatabaseEnabled = _reader("databaseEnabled")
    setUseWideViewPort = _switch("setUseWideViewPort", "useWideViewPort")
    getUseWideViewPort = _reader("useWideViewPort")
    setLoadWithOverviewMode = _switch("setLoadWithOverviewMode", "loadWithOverviewMode")
    getLoadWithOverviewMode = _reader("loadWithOverviewMode")
    setSupportZoom = _switch("setSupportZoom", "supportZoom")
    supportZoom = _reader("supportZoom")
    setBuiltInZoomControls = _switch("setBuiltInZoomControls", "builtInZoomControls")
    getBuiltInZoomControls = _reader("builtInZoomControls")
    # iOS draws no zoom buttons: the value is kept.
    setDisplayZoomControls = _switch("setDisplayZoomControls", "displayZoomControls")
    getDisplayZoomControls = _reader("displayZoomControls")
    setMediaPlaybackRequiresUserGesture = _switch("setMediaPlaybackRequiresUserGesture", "mediaPlaybackRequiresUserGesture")
    getMediaPlaybackRequiresUserGesture = _reader("mediaPlaybackRequiresUserGesture")
    setJavaScriptCanOpenWindowsAutomatically = _switch("setJavaScriptCanOpenWindowsAutomatically", "javaScriptCanOpenWindowsAutomatically")
    getJavaScriptCanOpenWindowsAutomatically = _reader("javaScriptCanOpenWindowsAutomatically")
    # Only ever off here: the host refuses ``True``.
    setAllowFileAccess = _switch("setAllowFileAccess", "allowFileAccess")
    getAllowFileAccess = _reader("allowFileAccess")
    setAllowContentAccess = _switch("setAllowContentAccess", "allowContentAccess")
    getAllowContentAccess = _reader("allowContentAccess")
    setAllowFileAccessFromFileURLs = _switch("setAllowFileAccessFromFileURLs", "allowFileAccessFromFileURLs")
    getAllowFileAccessFromFileURLs = _reader("allowFileAccessFromFileURLs")
    setAllowUniversalAccessFromFileURLs = _switch("setAllowUniversalAccessFromFileURLs", "allowUniversalAccessFromFileURLs")
    getAllowUniversalAccessFromFileURLs = _reader("allowUniversalAccessFromFileURLs")
    setSupportMultipleWindows = _switch("setSupportMultipleWindows", "supportMultipleWindows")
    supportMultipleWindows = _reader("supportMultipleWindows")
    getCacheMode = _reader("cacheMode")
    getMixedContentMode = _reader("mixedContentMode")

    def setCacheMode(self, mode):
        _invoke(self._view, "applyWebSetting", "cacheMode", _int(mode, "WebSettings.setCacheMode"))

    def setMixedContentMode(self, mode):
        _invoke(self._view, "applyWebSetting", "mixedContentMode", _int(mode, "WebSettings.setMixedContentMode"))

    def setUserAgentString(self, ua):
        if ua is not None and not isinstance(ua, str):
            raise TypeError("WebSettings.setUserAgentString takes a String")
        _invoke(self._view, "applyWebSetting", "userAgentString", ua)

    def setDatabasePath(self, databasePath):
        """Deprecated in API 19: the engine manages its database paths and the call has no effect."""
        if databasePath is not None and not isinstance(databasePath, str):
            raise TypeError("WebSettings.setDatabasePath takes a String")


@with_receiver
@returns(WebSettings)
def _get_settings(view):
    state = _state(view)
    if state.settings is None:
        state.settings = WebSettings(view, _NO_TOKEN)
    return state.settings


def _receiver(callback):
    """The function a ``ValueCallback`` argument calls: its ``onReceiveValue``, or a plain callable."""
    method = getattr(callback, "onReceiveValue", None) if not isinstance(callback, type) else None
    if callable(method):
        return method
    if callable(callback) and not isinstance(callback, type):
        return callback
    raise TypeError("WebView.evaluateJavascript takes a ValueCallback or null")


@with_receiver
def _evaluate_javascript(view, script, resultCallback):
    """``evaluateJavascript(script, resultCallback)``: the callback gets the result as JSON text, later."""
    if not isinstance(script, str):
        raise TypeError("WebView.evaluateJavascript takes a String script")
    if resultCallback is None:
        _invoke(view, "evaluateScript", script, 0)
        return None
    function = _receiver(resultCallback)
    state = _state(view)
    if len(state.pending) >= _MAX_PENDING_RESULTS:
        from ayu_bridge import BridgeError
        raise BridgeError("RESOURCE_LIMIT", "Too many evaluateJavascript results are pending")
    _ensure_source(view, state)
    state.token = state.token % 0x7FFFFFFF + 1
    token = state.token
    state.pending[token] = function
    try:
        _invoke(view, "evaluateScript", script, token)
    except BaseException:
        state.pending.pop(token, None)
        raise
    return None


@with_receiver
def _set_web_view_client(view, client):
    """``setWebViewClient(client)``: null restores the view's own behaviour."""
    if client is not None and not isinstance(client, WebViewClient):
        raise TypeError("WebView.setWebViewClient takes a WebViewClient")
    state = _state(view)
    overrides = _overrides(client) if client is not None else []
    if overrides:
        _ensure_source(view, state)
    _invoke(view, "setWebClient", client is not None, overrides)
    state.client = client


@with_receiver
def _get_web_view_client(view):
    """``getWebViewClient()``: the client set, else a default one, as on Android."""
    state = _state(view)
    return state.client if state.client is not None else WebViewClient()


@with_receiver
def _set_web_chrome_client(view, client):
    if client is not None and not isinstance(client, WebChromeClient):
        raise TypeError("WebView.setWebChromeClient takes a WebChromeClient")
    state = _state(view)
    if client is not None:
        for name in _CHROME_UNDELIVERED:
            if getattr(type(client), name, None) is not None:
                raise _unsupported(f"WebChromeClient.{name} is not delivered by the host")
    enabled = client is not None and type(client).onConsoleMessage is not WebChromeClient.onConsoleMessage
    if enabled:
        _ensure_source(view, state)
    _invoke(view, "setWebConsole", enabled)
    state.chrome = client


@with_receiver
@returns(WebChromeClient)
def _get_web_chrome_client(view):
    return _state(view).chrome


def _interface_methods(target):
    names = []
    for name in dir(type(target)):
        if name.startswith("_") or name in _OBJECT_MEMBERS:
            continue
        if callable(getattr(target, name, None)):
            names.append(name)
    return names


_OBJECT_MEMBERS = frozenset(name for name in dir(_l.Object) if not name.startswith("_"))


@with_receiver
def _add_javascript_interface(view, object, name):
    """``addJavascriptInterface(object, name)``: the public methods of ``object`` become ``window.<name>``
    in the pages loaded afterwards. Calls are delivered after the page's call has returned."""
    if not isinstance(name, str):
        raise TypeError("WebView.addJavascriptInterface takes a String name")
    state = _state(view)
    if object is None:
        # Android ignores a null object.
        return None
    if type(object) in (bool, int, float, str) or isinstance(object, type) or inspect.isroutine(object):
        raise TypeError("WebView.addJavascriptInterface takes an object with methods")
    methods = _interface_methods(object)
    if not methods or len(methods) > _MAX_INTERFACE_METHODS:
        raise _unsupported(f"A JavaScript interface has 1 to {_MAX_INTERFACE_METHODS} public methods")
    _ensure_source(view, state)
    _invoke(view, "addWebInterface", name, methods)
    state.interfaces[name] = (object, frozenset(methods))
    return None


@with_receiver
def _remove_javascript_interface(view, name):
    if not isinstance(name, str):
        raise TypeError("WebView.removeJavascriptInterface takes a String name")
    _invoke(view, "removeWebInterface", name)
    _state(view).interfaces.pop(name, None)
    return None


class CookieManager(_l.Object):
    """``CookieManager`` over the plugin's own website data store.

    WebKit accepts first-party cookies and blocks third-party ones, with no switch for either;
    the setters accept that state and refuse the other. Reading, writing and removing cookies
    are not provided.
    """

    def __init__(self, token=None):
        if token is not _NO_TOKEN:
            raise _unsupported("CookieManager comes from CookieManager.getInstance()")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False

    @staticmethod
    def getInstance():
        store = _l.scoped_store("webkit")
        if "cookies" not in store:
            store["cookies"] = CookieManager(_NO_TOKEN)
        return store["cookies"]

    def setAcceptCookie(self, accept):
        if not _flag(accept, "CookieManager.setAcceptCookie"):
            raise _unsupported("CookieManager.setAcceptCookie(false)")

    def acceptCookie(self):
        return True

    def setAcceptThirdPartyCookies(self, webview, accept):
        _state(webview)
        if _flag(accept, "CookieManager.setAcceptThirdPartyCookies"):
            raise _unsupported("CookieManager.setAcceptThirdPartyCookies(view, true)")

    def acceptThirdPartyCookies(self, webview):
        _state(webview)
        return False


CookieManager.getInstance.__ayu_returns__ = CookieManager


class WebStorage(_l.Object):
    """``WebStorage``: the class and its singleton. The storage of a plugin's pages lives in the
    plugin's own website data store; managing it from here is not provided."""

    def __init__(self, token=None):
        if token is not _NO_TOKEN:
            raise _unsupported("WebStorage comes from WebStorage.getInstance()")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False

    @staticmethod
    def getInstance():
        store = _l.scoped_store("webkit")
        if "storage" not in store:
            store["storage"] = WebStorage(_NO_TOKEN)
        return store["storage"]


WebStorage.getInstance.__ayu_returns__ = WebStorage


@with_receiver
def _destroy(view):
    """``destroy()``: the host tears the page down; the SDK forgets what it kept for the view."""
    try:
        _invoke(view, "destroyWebView")
    finally:
        _views().pop(view._handle, None)
    return None


# Setters the host only accepts ``False`` for, and the URL schemes it never loads.
_OFF_ONLY = ("setAllowFileAccess", "setAllowContentAccess", "setAllowFileAccessFromFileURLs",
             "setAllowUniversalAccessFromFileURLs", "setSupportMultipleWindows")
_REFUSED_MODES = {"setMixedContentMode": (0, "MIXED_CONTENT_ALWAYS_ALLOW"), "setCacheMode": (3, "LOAD_CACHE_ONLY")}
_LOADED_SCHEMES = ("https:", "about:", "data:", "javascript:")


def static_web_uses(tree, calls=None):
    """Web view calls a source spells out that the host refuses when they run, as preflight labels.

    Found from the AST alone, by member name and literal argument: a file or content switch turned
    on, a mode WebKit cannot follow, and a literal URL or base URL of a scheme that is never loaded.
    Plugins make these calls inside ``try`` blocks, where the refusal would only show as a page
    that stays empty.
    """
    import ast
    found = set()
    for node in ast.walk(tree) if calls is None else calls:
        if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute) or not node.args:
            continue
        name, first = node.func.attr, node.args[0]
        literal = first.value if isinstance(first, ast.Constant) else None
        if name in _OFF_ONLY and literal is True:
            found.add(f"WebSettings.{name}(true)")
        elif name in _REFUSED_MODES:
            value, constant = _REFUSED_MODES[name]
            if type(literal) is int and literal == value or getattr(first, "attr", None) == constant:
                found.add(f"WebSettings.{name}({constant})")
        elif name in ("loadUrl", "loadDataWithBaseURL") and isinstance(literal, str) and ":" in literal[:16]:
            if not literal.lower().startswith(_LOADED_SCHEMES):
                found.add(f"WebView.{name}({literal.split(':', 1)[0].lower()[:16]}: URL)")
    return sorted(found)


HOST_MEMBERS = {_VIEW: {
    "getSettings": _get_settings,
    "evaluateJavascript": _evaluate_javascript,
    "setWebViewClient": _set_web_view_client,
    "getWebViewClient": _get_web_view_client,
    "setWebChromeClient": _set_web_chrome_client,
    "getWebChromeClient": _get_web_chrome_client,
    "addJavascriptInterface": _add_javascript_interface,
    "removeJavascriptInterface": _remove_javascript_interface,
    "destroy": _destroy,
    "LAYER_TYPE_NONE": 0, "LAYER_TYPE_SOFTWARE": 1, "LAYER_TYPE_HARDWARE": 2,
}}

CLASSES = {
    "android.webkit.WebSettings": WebSettings,
    "android.webkit.WebViewClient": WebViewClient,
    "android.webkit.WebChromeClient": WebChromeClient,
    "android.webkit.ConsoleMessage": ConsoleMessage,
    "android.webkit.ConsoleMessage$MessageLevel": _MessageLevel,
    "android.webkit.ValueCallback": ValueCallback,
    "android.webkit.CookieManager": CookieManager,
    "android.webkit.WebStorage": WebStorage,
    "android.webkit.WebResourceError": WebResourceError,
}
_l.register(CLASSES)
