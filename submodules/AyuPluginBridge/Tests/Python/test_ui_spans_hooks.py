"""Synthetic plugin scopes and the actual setText wire path, up to the host boundary."""
import json
import sys

import test_android_window as window
import test_bridge as fixtures
from test_wave9_widgets import EDIT, TEXT, SpannedHost
import ayu_bridge as bridge
from _ayu_javalib import android_text as text


LOCAL = '__ayu_hook_scope__ = "python_local"\n'


class SpanHookTests(window.Case):
    def setUp(self):
        super().setUp()
        self.host = SpannedHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_opt_in_required_at_inspection_and_registration_and_isolated_by_scope(self):
        imports = "from hook_utils import find_class\n"
        body = ("    def on_plugin_load(self):\n"
                "        self.hook_all_methods(find_class('android.text.style.StyleSpan'), 'getStyle', "
                "after=lambda p: p.setResult(3))\n")
        report = json.loads(bridge.preflight_plugin_json(fixtures.source(body=body, imports=imports)))
        self.assertTrue(any('hooks.java_method' in b['detail'] for b in report['blockers']))
        other = self.load('other')
        with bridge.runtime.context(other), self.assertRaises(bridge.UnsupportedAPI):
            other.instance.hook_all_methods(text.StyleSpan, 'getStyle', after=lambda p: p.setResult(2))
        port = self.load(body=body, imports=LOCAL + imports)
        value = text.SpannableString('x')
        value.setSpan(text.StyleSpan(1), 0, 1, 33)
        for scope in (port, other):
            with bridge.runtime.context(scope):
                self.view(TEXT).setText(value)
        self.assertEqual([args[0]['spans'] for _, args in self.host.set], [[[0, 1, 'style', 3]], [[0, 1, 'style', 1]]])

    def test_style_getters_change_each_native_run_once_per_view(self):
        scope = self.load(imports=LOCAL)
        with bridge.runtime.context(scope):
            value = text.SpannableString('a😀')
            seen, expected = [], []
            for span, getter, kind, replacement in (
                    (text.ForegroundColorSpan(-1), 'getForegroundColor', 'foreground', -65536),
                    (text.BackgroundColorSpan(-2), 'getBackgroundColor', 'background', -256),
                    (text.StyleSpan(1), 'getStyle', 'style', 3),
                    (text.TypefaceSpan('serif'), 'getFamily', 'typeface', 'monospace'),
                    (text.RelativeSizeSpan(1.0), 'getSizeChange', 'relative_size', 1.5),
                    (text.AbsoluteSizeSpan(12), 'getSize', 'absolute_size', 24)):
                def after(param, result=replacement):
                    seen.append(param.thisObject)
                    param.setResult(result)

                scope.instance.hook_all_methods(type(span), getter, after=after)
                value.setSpan(span, 1, 3, 33)
                expected.append([1, 3, kind, replacement])
            self.view(TEXT).setText(value)
            self.view(EDIT).setText(value)
            self.assertEqual(seen, value.getSpans(0, 3) * 2)
            self.assertEqual(self.host.set, [(view, [{'$text': 'a😀', 'spans': expected}]) for view in (TEXT, EDIT)])

    def test_edit_arguments_and_cancelled_removals_reach_label(self):
        scope = self.load(imports=LOCAL)
        with bridge.runtime.context(scope):
            hook = scope.instance.hook_all_methods
            builder = text.SpannableStringBuilder
            value = builder()
            for method, types, original, changed in (
                    ('append', ('java.lang.CharSequence',), ['x'], ['😀']),
                    ('insert', ('int', 'java.lang.CharSequence'), [0, 'c'], [0, 'ab']),
                    ('delete', ('int', 'int'), [0, 2], [0, 1]),
                    ('replace', ('int', 'int', 'java.lang.CharSequence'), [0, 1, 'X'], [0, 1, 'A'])):
                def before(param, args=changed):
                    param.args[:] = args

                reflected = builder.getClass().getDeclaredMethod(method, *types)
                scope.instance.hook_method(reflected, before=before)
                self.assertIs(reflected.invoke(value, *original), value)
            self.assertEqual(value.toString(), 'A😀')
            for method in ('clear', 'clearSpans'):
                hook(builder, method, before=lambda p: p.setResult(None))
            for owner, item in ((builder, value), (text.SpannableString, text.SpannableString(value))):
                def shift(param):
                    param.args[1] = 1

                hook(owner, 'setSpan', before=shift)
                hook(owner, 'removeSpan', before=lambda p: p.setResult(None))
                span = text.UnderlineSpan()
                item.setSpan(span, 0, 3, 33)
                item.removeSpan(span)
                if item is value:
                    item.clearSpans()
                    item.clear()
                self.view(TEXT).setText(item)
            self.assertEqual(self.host.set, [(TEXT, [{'$text': 'A😀', 'spans': [[1, 3, 'underline', None]]}])] * 2)

    def test_getter_edit_does_not_mix_new_ranges_with_old_text(self):
        scope = self.load(imports=LOCAL)
        with bridge.runtime.context(scope):
            value = text.SpannableStringBuilder('AB')
            value.setSpan(text.StyleSpan(1), 0, 1, 33)
            value.setSpan(text.UnderlineSpan(), 1, 2, 33)
            scope.instance.hook_all_methods(text.StyleSpan, 'getStyle', after=lambda p: value.insert(0, '!'))
            self.view(TEXT).setText(value)
            self.assertEqual(value.toString(), '!AB')
            self.assertEqual(self.host.set, [(TEXT, [{'$text': 'AB', 'spans': [[0, 1, 'style', 1], [1, 2, 'underline', None]]}])])
