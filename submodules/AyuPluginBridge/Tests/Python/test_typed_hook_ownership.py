"""Synthetic callbacks only. No plugin files are loaded."""
import ast
from unittest import mock

import test_telegram_host as telegram
import test_url_open_route as urls
import _ayu_xposed as points
import ayu_bridge as bridge


BODY = '''    def on_plugin_load(self):
        helper = find_class("org.telegram.messenger.SendMessagesHelper")
        params = find_class("org.telegram.messenger.SendMessagesHelper$SendMessageParams")
        member = helper.getClass().getDeclaredMethod("sendMessage", params.getClass())
        self.handle = self.hook_method(member, before=self.before_send)
    def before_send(self, param):
        value = param.args[0]
        if value.message == "stop":
            param.setResult(None)
        else:
            value.message += str(param.thisObject.currentAccount)
    def on_send_message_hook(self, account, params):
        params.message += "!"
'''


class TypedHookTests(telegram.TelegramCase):
    def test_exact_send_signature_only(self):
        def inspect(body):
            return points.static_targets(ast.parse('from hook_utils import find_class\nclass P:\n' + body))

        self.assertEqual(inspect(BODY), {"hook_method": [points.SEND_MESSAGE.label]})
        self.assertIsNone(inspect(BODY.replace('params.getClass()', 'helper.getClass()'))['hook_method'])
        self.assertIsNone(inspect(BODY.replace('hook_method(member,', 'hook_all_methods(helper, "sendMessage",'))['hook_all_methods'])
        label, = inspect(BODY.replace('before=self.', 'after=self.'))['hook_method']
        self.assertEqual(points.requirement(label), (("hooks.java_method",),))

    def test_send_method_and_event_share_one_delivery(self):
        scope = self.load(imports="from hook_utils import find_class\n", body=BODY)

        def send(text):
            route = max((item for _, item in self.host.tokens.values()), key=lambda item: item['priority'])
            return self.fire(scope, route['callback'], 2, {'peer': 2**55 + 1, 'message': text})

        self.assertEqual(send('go')['params']['message'], 'go2')
        self.assertEqual(send('stop'), {'strategy': 1, 'params': None})
        with bridge.runtime.context(scope):
            event = scope.instance.add_on_send_message_hook(90)
        self.assertEqual(send('go')['params']['message'], 'go2!')
        with bridge.runtime.context(scope):
            scope.instance.handle.unhook()
        self.assertEqual(send('go')['params']['message'], 'go!')
        with bridge.runtime.context(scope):
            event.cancel()
        self.assertFalse(self.host.tokens)

    def test_failed_registration_retry_and_stale_handle(self):
        scope = self.load()
        plugin = scope.instance
        name = 'TL_messages_sendMessage'
        failure = bridge.BridgeError('RESOURCE_LIMIT', 'busy')
        with bridge.runtime.context(scope):
            previous = set(scope.callbacks)
            with mock.patch.object(bridge.runtime, 'call', side_effect=failure), self.assertRaises(bridge.BridgeError):
                plugin.add_hook(name)
            self.assertEqual(set(scope.callbacks), previous)
            old = plugin.add_hook(name)
            plugin.remove_hook(name)
            new = plugin.add_hook(name, priority=31)
            old.cancel()
            self.assertEqual(self.host.last('telegram.hooks.set')['requests'][0][1], 31)
            with mock.patch.object(bridge.runtime, 'call', side_effect=failure), self.assertRaises(bridge.BridgeError):
                new.cancel()
            new.cancel()
            self.assertEqual(self.host.last('telegram.hooks.set')['requests'], [])


class PointTests(urls.HostCase):
    def test_last_unhook_retires_callback_before_next_subscription(self):
        self.operations('hooks.url_open')
        self.declare(urls.BROWSER, {}, urls.entry(static_methods=['openUrl']))
        perform = self.host.perform
        self.routes = []

        def route(request):
            if request['operation'] == 'hooks.url_open':
                self.routes.append(request['arguments'])
                return None
            return perform(request)

        self.host.perform = route
        scope = self.load(imports=urls.IMPORTS, body=urls.BODY)
        with bridge.runtime.context(scope):
            browser = scope.module.find_class(urls.BROWSER)
            old, = scope.instance.hook_all_methods(browser, 'openUrl', before=scope.instance.note('old'))
            callback = self.routes[-1]['callback']['$callback']
            old.unhook()
            self.assertIsNone(self.routes[-1]['priority'])
            scope.instance.hook_all_methods(browser, 'openUrl', before=scope.instance.note('new'))
            self.assertNotIn(callback, scope.callbacks)
            self.assertIn(self.routes[-1]['callback']['$callback'], scope.callbacks)
