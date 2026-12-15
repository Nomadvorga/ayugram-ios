"""Synthetic SDK forms exercised through the presentation and settings wire."""
from types import SimpleNamespace

import test_sdkport_ui as fixtures
import ayu_bridge as bridge
from _ayu_javalib.telegram_sheets import BottomSheet
from _ayu_javalib.telegram_ui import AlertDialog, BaseFragment
from ui.bulletin import BulletinHelper
from ui.settings import Input, Text


class SDKFormsTests(fixtures.Case):
    def test_partial_registration_releases_only_the_new_callbacks(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            for _ in range(4095 - len(scope.callbacks)):
                bridge.runtime.callback(lambda: None)
            before = set(scope.callbacks)
            row = Text('Action', on_click=lambda view: None, on_long_click=lambda view: None)
            with self.assertRaisesRegex(bridge.BridgeError, 'RESOURCE_LIMIT'):
                row.to_bridge()
            self.assertEqual(set(scope.callbacks), before)

    def test_read_only_input_and_positional_fields(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            row = Input('a', '', 'value', '', enabled=False)
            wire = row.to_bridge()
            self.assertIs(wire['enabled'], False)
            self.assertEqual(wire['default'], 'value')
            row.enabled = True
            self.assertNotIn('enabled', row.to_bridge())

    def test_bulletin_styles_and_alias_conflicts(self):
        with bridge.runtime.context(self.load()):
            BulletinHelper.show('Title\nBody')
            for method in (BulletinHelper.show_info, BulletinHelper.show_success, BulletinHelper.show_error):
                method(text='Title', subtext='Body', fragment=None)
                with self.assertRaises(TypeError):
                    method('Title', text='Other')
                with self.assertRaises(TypeError):
                    method(subtext='Body')
        self.assertEqual(self.host.presented('bulletin'),
                         [{'style': style, 'text': 'Title\nBody'} for style in ('simple', 'simple', 'success', 'error')])

    def test_fragment_presents_original_dialog_and_sheet(self):
        events = []
        with bridge.runtime.context(self.load()):
            fragment = BaseFragment()
            fragment._host = SimpleNamespace(getParentActivity=lambda: object())
            alert = AlertDialog(None, 0)
            alert.setMessage('Details')
            alert.setOnDismissListener(events.append)
            self.assertIs(fragment.showDialog(alert), alert)
            self.assertTrue(alert.isShowing())
            alert.dismiss()
            self.assertEqual(events, [alert])
            sheet = BottomSheet(None, False)
            sheet.setTitle('Choose')
            self.assertIs(fragment.showDialog(sheet), sheet)
            sheet.dismiss()
        self.assertEqual(self.host.presented()[0]['message'], 'Details')
        self.assertEqual(self.host.presented('sheet')[0]['title'], 'Choose')

    def test_detached_fragment_and_unknown_dialog_fail_before_presentation(self):
        with bridge.runtime.context(self.load()):
            fragment = BaseFragment()
            with self.assertRaises(bridge.UnsupportedAPI):
                fragment.showDialog(AlertDialog(None, 0))
            fragment._host = SimpleNamespace(getParentActivity=lambda: object())
            with self.assertRaises(bridge.UnsupportedAPI):
                fragment.showDialog(SimpleNamespace(show=lambda: self.fail('unrecognized dialog')))
        self.assertFalse(self.host.presented())
