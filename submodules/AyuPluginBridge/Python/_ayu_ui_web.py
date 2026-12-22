"""Android WebView instance calls reaching NativeMethod and AyuBridgeWebView.perform.

WebSettings and getSettings() are local to _ayu_javalib.android_webkit. Its
private transports (including applyWebSetting) are not Android methods.
"""

_WEB = "android.webkit.WebView"
_STRING = "java.lang.String"

SIGNATURES = (
    # WKWebView request, data URL and document loads, with the host's URL policy.
    (_WEB, "loadUrl", (_STRING,), "void"),
    (_WEB, "loadData", (_STRING, _STRING, _STRING), "void"),
    (_WEB, "loadDataWithBaseURL", (_STRING, _STRING, _STRING, _STRING, _STRING), "void"),
    (_WEB, "getUrl", (), _STRING),
    (_WEB, "getTitle", (), _STRING),
    (_WEB, "getProgress", (), "int"),
    (_WEB, "stopLoading", (), "void"),
    (_WEB, "reload", (), "void"),
    # WKBackForwardList, limited by the bridge's clearHistory boundary.
    (_WEB, "canGoBack", (), "boolean"),
    (_WEB, "goBack", (), "void"),
    (_WEB, "canGoForward", (), "boolean"),
    (_WEB, "goForward", (), "void"),
    (_WEB, "clearHistory", (), "void"),
    # Owner's WKWebsiteDataStore, media suspension and the WebView base colour.
    (_WEB, "clearCache", ("boolean",), "void"),
    (_WEB, "onPause", (), "void"),
    (_WEB, "onResume", (), "void"),
    (_WEB, "setBackgroundColor", ("int",), "void"),
)
