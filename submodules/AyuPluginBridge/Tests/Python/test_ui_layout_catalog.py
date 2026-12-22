"""Check the container declarations independently of the central hook dispatcher."""
import re
import runpy
import unittest
from pathlib import Path


BRIDGE = Path(__file__).resolve().parents[2]
SIGNATURES = runpy.run_path(str(BRIDGE / "Python/_ayu_ui_layout.py"))["SIGNATURES"]


class LayoutCatalogTests(unittest.TestCase):
    def test_exact_android_insertions_and_owners(self):
        view = "android.view.View"
        params = "android.view.ViewGroup$LayoutParams"
        expected = {(view,), (view, "int"), (view, params), (view, "int", params)}
        insertions = {(owner, args, result) for owner, name, args, result in SIGNATURES if name == "addView"}
        self.assertEqual(insertions, {(owner, args, "void") for args in expected
                                      for owner in ("android.view.ViewGroup", "android.widget.ScrollView")})
        self.assertEqual(len({row[:3] for row in SIGNATURES}), len(SIGNATURES))
        self.assertIn(("android.view.ViewGroup", "getChildAt", ("int",), view), SIGNATURES)

    def test_property_types_and_asymmetric_support(self):
        for owner, noun, kind in (("android.widget.LinearLayout", "Orientation", "int"),
                                  ("android.widget.LinearLayout", "Gravity", "int"),
                                  ("android.widget.LinearLayout", "WeightSum", "float"),
                                  ("android.view.ViewGroup", "ClipChildren", "boolean"),
                                  ("android.widget.ScrollView", "FillViewport", "boolean")):
            getter = "is" if noun == "FillViewport" else "get"
            self.assertIn((owner, getter + noun, (), kind), SIGNATURES)
            self.assertIn((owner, "set" + noun, (kind,), "void"), SIGNATURES)
        relative = [row[1:] for row in SIGNATURES if row[0] == "android.widget.RelativeLayout"]
        self.assertEqual(relative, [("setGravity", ("int",), "void")])

    def test_each_declaration_has_a_native_path(self):
        def source(name):
            return (BRIDGE / "Sources" / (name + ".swift")).read_text(encoding="utf-8")

        host = source("AyuPluginNativeHost")
        # Child references are read from the host's ordered handles. Weight and
        # touch commands use the member adapter; other commands hit AyuBridgeUI.
        cases = set()
        for name in ("AyuBridgeUI", "AyuBridgeViewMembers"):
            for labels in re.findall(r'^\s*case (.*?):', source(name), re.MULTILINE):
                cases.update(re.findall(r'"(\w+)"', labels))
        for owner, name, args, result in SIGNATURES:
            with self.subTest(owner=owner, method=name, args=args):
                self.assertNotEqual(owner, "android.view.View")
                if name == "getChildAt":
                    self.assertIn('if method == "getChildAt"', host)
                else:
                    self.assertIn(name, cases)
                if result == "void":
                    arity = 1 if name == "addView" else len(args)
                    self.assertIn(f'"{name}": {arity}', host)
                else:
                    self.assertIn(f'"{name}"', host)
