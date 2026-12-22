"""Check the widget catalog against the SDK hierarchy and native slider arities."""
import re
import sys
import unittest
from pathlib import Path

BRIDGE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(BRIDGE / "Python"))
from _ayu_javalib import ANDROID_SUPERCLASSES
from _ayu_ui_widgets import SIGNATURES


def signatures(widget, method):
    receiver = "android.widget." + widget
    owners = (receiver,) + ANDROID_SUPERCLASSES.get(receiver, ())
    return {(params, result) for owner, name, params, result in SIGNATURES
            if owner in owners and name == method}


class WidgetCatalogTests(unittest.TestCase):
    def test_unique_android_methods_only(self):
        keys = {(owner, name, params) for owner, name, params, _ in SIGNATURES}
        self.assertEqual(len(keys), len(SIGNATURES))
        self.assertEqual({owner for owner, _, _ in keys}, {
            "android.widget." + name for name in ("ImageView", "CompoundButton", "ProgressBar", "SeekBar")
        })
        for _, method, _ in keys:
            self.assertNotIn(method, {"setImageBase64", "setImageIcon", "setImageAnimation", "clearImage",
                                      "setProgressTintColor", "setButtonTintColor", "setText", "setVisibility"})

    def test_filter_overloads_use_declared_types_not_concrete_handles(self):
        self.assertEqual(signatures("ImageButton", "setColorFilter"), {
            (("int",), "void"), (("int", "android.graphics.PorterDuff$Mode"), "void"),
            (("android.graphics.ColorFilter",), "void"),
        })
        self.assertEqual(signatures("ImageView", "getColorFilter"), {((), "android.graphics.ColorFilter")})
        self.assertEqual(signatures("ImageView", "setImageDrawable"), {(("android.graphics.drawable.Drawable",), "void")})

    def test_compound_listener_is_shared_not_a_switch_specific_proxy(self):
        for receiver in ("CheckBox", "Switch"):
            self.assertEqual(signatures(receiver, "setOnCheckedChangeListener"), {
                (("android.widget.CompoundButton$OnCheckedChangeListener",), "void")
            })
            self.assertEqual(signatures(receiver, "setChecked"), {(("boolean",), "void")})
            self.assertEqual(signatures(receiver, "isChecked"), {((), "boolean")})
            self.assertFalse(signatures(receiver, "setThumbTintList"))

    def test_seek_bar_including_inherited_overloads_matches_native_arities(self):
        source = (BRIDGE / "Sources" / "AyuBridgeSeekBar.swift").read_text(encoding="utf-8")
        arities = re.findall(r'"(\w+)": (\d+)\.\.\.(\d+)', source)
        self.assertTrue(arities)
        for name, low, high in arities:
            with self.subTest(name=name):
                self.assertEqual({len(params) for params, _ in signatures("SeekBar", name)},
                                 set(range(int(low), int(high) + 1)))
        self.assertEqual(signatures("ProgressBar", "setProgress"), {(("int",), "void")})
        self.assertIn((("int", "boolean"), "void"), signatures("SeekBar", "setProgress"))
        self.assertFalse(signatures("ProgressBar", "setMin"))
        self.assertFalse(signatures("ProgressBar", "setOnSeekBarChangeListener"))
