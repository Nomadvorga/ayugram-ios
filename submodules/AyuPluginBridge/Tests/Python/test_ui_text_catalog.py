"""Contract of the Android declarations, independent of dispatch and host state."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

from _ayu_javalib import ANDROID_SUPERCLASSES
from _ayu_ui_text import SIGNATURES


class TextCatalogTests(unittest.TestCase):
    def test_exact_overloads_before_native_conversion(self):
        def overloads(name):
            return {(params, result) for _, method, params, result in SIGNATURES if method == name}

        # No resource-id, BufferType, char-array, ColorStateList or range overloads.
        self.assertEqual(overloads("setText"), {(("java.lang.CharSequence",), "void")})
        self.assertEqual(overloads("getText"), {((), "java.lang.CharSequence")})
        self.assertEqual(overloads("setTextColor"), {(("int",), "void")})
        self.assertEqual(overloads("setSingleLine"), {(("boolean",), "void")})
        self.assertEqual(overloads("setSelection"), {(("int",), "void")})
        self.assertEqual(overloads("setTextSize"), {(("float",), "void"), (("int", "float"), "void")})
        face = "android.graphics.Typeface"
        self.assertEqual(overloads("setTypeface"), {((face,), "void"), ((face, "int"), "void")})
        self.assertEqual(overloads("getTypeface"), {((), face)})

    def test_one_declaration_per_inherited_call(self):
        text, edit = "android.widget.TextView", "android.widget.EditText"
        for receiver in (edit, "android.widget.Button", "android.widget.CheckBox", "android.widget.Switch",
                         "org.telegram.ui.Components.EditTextBoldCursor"):
            self.assertIn(text, ANDROID_SUPERCLASSES[receiver])
        self.assertIn(edit, ANDROID_SUPERCLASSES["org.telegram.ui.Components.EditTextBoldCursor"])
        seen = set()
        for owner, name, params, result in SIGNATURES:
            self.assertEqual(owner, edit if name == "setSelection" else text, name)
            self.assertNotIn((name, params), seen)
            seen.add((name, params))
            if name.startswith("set"):
                self.assertEqual(result, "void", name)
            else:
                self.assertEqual(params, (), name)
                self.assertNotEqual(result, "void", name)

    def test_metrics_keep_java_units_and_types(self):
        methods = {name: (params, result) for _, name, params, result in SIGNATURES}
        self.assertEqual(methods["setLineSpacing"], (("float", "float"), "void"))
        for metric in ("LineSpacingExtra", "LineSpacingMultiplier", "LetterSpacing", "TextSize"):
            self.assertEqual(methods["get" + metric], ((), "float"))
        for metric in ("MinHeight", "MinWidth", "Gravity", "SelectionStart", "SelectionEnd"):
            self.assertEqual(methods["get" + metric], ((), "int"))
        for flag in ("CursorVisible", "AllCaps"):
            self.assertEqual(methods["is" + flag], ((), "boolean"))
            self.assertEqual(methods["set" + flag], (("boolean",), "void"))
        self.assertTrue(methods.keys().isdisjoint({"setMinimumWidth", "setMinimumHeight", "setTextAlignment",
                                                   "setTextSizeSP", "setTypefaceStyle", "setIncludeFontPadding"}))
