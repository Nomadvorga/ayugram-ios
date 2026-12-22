"""Cross-check the View hook surface against the compiled host's source tables."""
import re
import sys
import unittest
from pathlib import Path

BRIDGE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(BRIDGE / "Python"))
from _ayu_ui_view import SIGNATURES


class ViewCatalogTests(unittest.TestCase):
    def test_host_arity_and_native_paths(self):
        host = (BRIDGE / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        ui = (BRIDGE / "Sources/AyuBridgeUI.swift").read_text(encoding="utf-8")
        reads = re.search(r'let readMethods: Set<String> = \[(.*?)\]', host, re.S).group(1)
        writes = re.search(r'let writeMethods: \[String: Int\] = \[(.*?)\]', host, re.S).group(1)
        arity = dict.fromkeys(re.findall(r'"(\w+)"', reads), 0)
        arity.update({name: int(n) for name, n in re.findall(r'"(\w+)":\s*(\d+)', writes)})
        for owner, method, params, result in SIGNATURES:
            with self.subTest(method=method):
                self.assertEqual(owner, "android.view.View")
                self.assertIsInstance(params, tuple)
                self.assertEqual(arity.get(method), len(params))
                self.assertEqual(result == "void", method.startswith("set"))
                if method in ("setBackground", "getBackground"):
                    self.assertIn(f'if method == "{method}"', host)
                else:
                    self.assertIn(f'case "{method}":', ui)

    def test_android_types_not_wire_representations(self):
        methods = {method: (params, result) for _, method, params, result in SIGNATURES}
        self.assertEqual(len(methods), len(SIGNATURES), "No alternate overloads on this surface")
        for prop in ("Alpha", "TranslationX", "TranslationY", "ScaleX", "ScaleY", "Rotation",
                     "RotationX", "RotationY", "PivotX", "PivotY", "CameraDistance"):
            self.assertEqual(methods["set" + prop], (("float",), "void"))
            self.assertEqual(methods["get" + prop], ((), "float"))
        for prop, java_type in (("ContentDescription", "java.lang.CharSequence"),
                                ("Background", "android.graphics.drawable.Drawable"), ("Visibility", "int")):
            self.assertEqual(methods["set" + prop], ((java_type,), "void"))
            self.assertEqual(methods["get" + prop], ((), java_type))
        self.assertEqual(methods["setBackgroundColor"], (("int",), "void"))
        self.assertEqual(methods["setPadding"], (("int",) * 4, "void"))
        for edge in ("Left", "Top", "Right", "Bottom"):
            self.assertEqual(methods["getPadding" + edge], ((), "int"))
