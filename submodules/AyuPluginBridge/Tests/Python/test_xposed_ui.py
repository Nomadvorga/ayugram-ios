"""Exercise the same bound methods and wire conversion as an authored plugin."""
from pymembers_fixtures import HostCase, entry
import ayu_bridge as bridge
import _ayu_xposed as hooks
import _ayu_xposed_ui as ui
from _ayu_javalib import java_lang


LOCAL = '__ayu_hook_scope__ = "python_local"\n'
VIEW = 'android.view.View'
TEXT = 'android.widget.TextView'


class OwnedUIHooks(HostCase):
    def setUp(self):
        super().setUp()
        self.calls = []
        for owner, names in ((VIEW, ['setAlpha', 'getAlpha']), (TEXT, ['setAlpha', 'setText', 'setTextSize'])):
            def method(name):
                def invoke(target, args):
                    self.calls.append((target['$handle'], name, args))
                    return 0.5 if name == 'getAlpha' else None
                return invoke
            self.declare(owner, {name: method(name) for name in names}, entry(methods=names))

    def test_all_bound_calls_select_their_exact_overload_before_wire_conversion(self):
        cases = []
        members = {}
        for owner, name, params, _ in ui.SIGNATURES:
            for kind in params:
                if kind.startswith('android.'):
                    self.declare(kind)
            cls = {'android.view.ViewGroup': 'android.widget.FrameLayout',
                   'android.widget.CompoundButton': 'android.widget.Switch'}.get(owner, owner)
            if owner == TEXT and name in ('setInputType', 'setImeOptions', 'setCursorVisible',
                                          'isCursorVisible', 'getSelectionStart', 'getSelectionEnd'):
                cls = 'android.widget.EditText'
            for declared in (owner, cls):
                members.setdefault(declared, set()).add(name)
            cases.append((owner, name, params, cls))
        for cls, names in members.items():
            self.declare(cls, {n: lambda *_: self.fail('suppressed call reached host') for n in names},
                         entry(methods=sorted(names)))
        self.assertEqual(len(cases), 140)
        scope = self.load(imports=LOCAL)
        values = {'int': 1, 'float': .75, 'boolean': True, 'java.lang.String': 'url',
                  'java.lang.CharSequence': 'title'}
        seen = []
        with bridge.runtime.context(scope):
            for owner, name, params, _ in cases:
                def intercept(p, key=(owner, name, params)):
                    seen.append((key, p.thisObject, tuple(p.args)))
                    p.setResult(None)
                scope.instance.hook_method(hooks.method_of(hooks.overload(owner, name, params)), before=intercept)
            for owner, name, params, cls in cases:
                with self.subTest(owner=owner, method=name, params=params):
                    receiver = self.reference(cls, cls)
                    args = tuple(values[t] if t in values else self.reference(t, t) for t in params)
                    seen.clear()
                    getattr(receiver, name)(*args)
                    self.assertEqual(seen, [((owner, name, params), receiver, args)])

    def test_inherited_call_mutates_once_and_releases(self):
        scope = self.load(imports=LOCAL)
        seen = []
        with bridge.runtime.context(scope):
            label = self.reference(TEXT)
            def edit(p):
                seen.append((p.thisObject is label, p.method.getDeclaringClass().getName()))
                p.args[0] = .25
            token, = scope.instance.hook_all_methods(bridge.runtime.jclass(VIEW), 'setAlpha', before=edit)
            label.setAlpha(.75)
            token.unhook()
            label.setAlpha(.9)
        self.assertEqual(seen, [(True, VIEW)])
        self.assertEqual(self.calls, [('object', 'setAlpha', [.25]), ('object', 'setAlpha', [.9])])

    def test_served_and_reflected_text_dispatch_before_conversion(self):
        scope = self.load(imports=LOCAL)
        seen = []
        with bridge.runtime.context(scope):
            label = self.reference(TEXT)
            saved = label.setText
            def edit(p):
                seen.append(p.args[0])
                p.args[0] += '!'
            scope.instance.hook_all_methods(bridge.runtime.jclass(TEXT), 'setText', before=edit)
            saved('direct')
            method = hooks.method_of(hooks.overload(TEXT, 'setText', ('java.lang.CharSequence',)))
            method.invoke(label, 'reflected')
            with self.assertRaises(java_lang.IllegalArgumentException):
                method.invoke(label, 10)
        self.assertEqual(seen, ['direct', 'reflected'])
        self.assertEqual(self.calls, [('object', 'setText', ['direct!']), ('object', 'setText', ['reflected!'])])

    def test_overload_suppression_and_return_replacement(self):
        scope = self.load(imports=LOCAL)
        with bridge.runtime.context(scope):
            label = self.reference(TEXT)
            method = hooks.method_of(hooks.overload(TEXT, 'setTextSize', ('int', 'float')))
            scope.instance.hook_method(method, before=lambda p: p.setResult(None))
            label.setTextSize(1, 20.)
            label.setTextSize(17.)
            scope.instance.hook_all_methods(bridge.runtime.jclass(VIEW), 'getAlpha', after=lambda p: p.setResult(.8))
            self.assertEqual(self.reference(VIEW, 'v').getAlpha(), .8)
        self.assertEqual(self.calls, [('object', 'setTextSize', [17.]), ('v', 'getAlpha', [])])

    def test_no_global_interception_or_foreign_receiver(self):
        first = self.load(imports=LOCAL)
        with bridge.runtime.context(first):
            saved = self.reference(VIEW).setAlpha
            first.instance.hook_all_methods(bridge.runtime.jclass(VIEW), 'setAlpha', before=lambda p: p.setResult(None))
        other = self.load(plugin_id='other')
        with bridge.runtime.context(other):
            with self.assertRaises(bridge.UnsupportedAPI):
                other.instance.hook_all_methods(bridge.runtime.jclass(VIEW), 'setAlpha', before=lambda p: None)
            self.reference(VIEW, 'other').setAlpha(.7)
            with self.assertRaises(bridge.BridgeError):
                saved(.5)
        self.assertEqual(self.calls, [('other', 'setAlpha', [.7])])

    def test_reflection_cannot_fake_editing_on_a_label(self):
        scope = self.load(imports=LOCAL)
        with bridge.runtime.context(scope):
            method = hooks.method_of(hooks.overload(TEXT, 'getSelectionStart', ()))
            scope.instance.hook_method(method, before=lambda p: p.setResult(42))
            with self.assertRaises(java_lang.IllegalArgumentException):
                method.invoke(self.reference(TEXT))
        self.assertEqual(self.calls, [])
