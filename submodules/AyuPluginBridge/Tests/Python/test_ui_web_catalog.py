"""Check the WebView hook surface against the native worker's actual arities."""
from pathlib import Path
import re
import runpy
import unittest


BRIDGE = Path(__file__).resolve().parents[2]
SIGNATURES = runpy.run_path(str(BRIDGE / "Python/_ayu_ui_web.py"))["SIGNATURES"]


class WebCatalogTests(unittest.TestCase):
    def test_only_native_android_members_with_exact_arity(self):
        source = (BRIDGE / "Sources/AyuBridgeWebView.swift").read_text(encoding="utf-8")
        table = source.split("static let members: [String: Int] = [", 1)[1].split("]", 1)[0]
        arities = dict(re.findall(r'"(\w+)":\s*(\d+)', table))
        self.assertEqual(len({name for _, name, _, _ in SIGNATURES}), len(SIGNATURES))
        for owner, name, params, _ in SIGNATURES:
            self.assertEqual(owner, "android.webkit.WebView")
            self.assertIsInstance(params, tuple)
            self.assertEqual(arities.get(name), str(len(params)), name)

    def test_android_types_exclude_transports_facades_and_no_ops(self):
        string = "java.lang.String"
        methods = {name: (params, result) for _, name, params, result in SIGNATURES}
        self.assertEqual(methods, {
            "loadUrl": ((string,), "void"),
            "loadData": ((string,) * 3, "void"),
            "loadDataWithBaseURL": ((string,) * 5, "void"),
            "clearCache": (("boolean",), "void"),
            "setBackgroundColor": (("int",), "void"),
            "getUrl": ((), string), "getTitle": ((), string), "getProgress": ((), "int"),
            "canGoBack": ((), "boolean"), "canGoForward": ((), "boolean"),
            **dict.fromkeys(("goBack", "goForward", "clearHistory", "stopLoading", "reload",
                             "onPause", "onResume"), ((), "void")),
        })
