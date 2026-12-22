"""Authored SDK fixtures over synthetic host deliveries only."""
import json
from unittest import mock

import test_telegram_host as telegram
import test_chat_lifecycle as chat
from pymembers_fixtures import HostCase, entry
import ayu_bridge as bridge
from base_plugin import HookFilter


CENTER = 'org.telegram.messenger.NotificationCenter'
DELEGATE = CENTER + '$NotificationCenterDelegate'
IMPORTS = '''from org.telegram.messenger import NotificationCenter
from base_plugin import HookFilter
from client_utils import get_hook_account
'''
BODY = '''    def on_plugin_load(self):
        self.seen = []
        self.handle, = self.hook_all_methods(NotificationCenter, 'postNotificationName', after=self.record,
            after_filters=[HookFilter.ArgumentEqual(0, NotificationCenter.activeAccountChanged)])
    def record(self, param):
        self.seen.append((get_hook_account(), param.method.getName(), param.args[0], param.args[1]))
'''
LARGE = 2**53 + 7


class AccountObserverTests(HostCase):
    def setUp(self):
        super().setUp()
        self.observers = {}
        self.proxies = {}
        self.reject = None
        self.declare(CENTER, {
            'getGlobalInstance': lambda target, args: {'$class': CENTER, '$handle': 'global'},
            'activeAccountChanged': 1,
            'addObserver': self.add, 'removeObserver': self.remove,
        }, entry(methods=['addObserver', 'removeObserver'], static_methods=['getGlobalInstance'],
                 static_fields=['activeAccountChanged'], results={'getGlobalInstance': CENTER}))
        self.declare(DELEGATE, {}, entry())
        self.host.capabilities['proxy_interfaces'][DELEGATE] = ['didReceivedNotification']
        perform = self.host.perform

        def dispatch(request):
            if request['operation'] != 'java.proxy':
                return perform(request)
            args = request['arguments']
            self.assertEqual(args['interfaces'], [DELEGATE])
            handle = 'proxy-' + str(len(self.proxies))
            self.proxies[handle] = args['callbacks']['didReceivedNotification']['$callback']
            return {'$class': DELEGATE, '$handle': handle}

        self.host.perform = dispatch

    def add(self, target, args):
        self.assertEqual((target['$handle'], args[1]), ('global', 1))
        if self.reject == 'add':
            raise bridge.BridgeError('RESOURCE_LIMIT', 'full')
        handle = args[0]['$handle']
        self.observers[handle] = self.proxies[handle]

    def remove(self, target, args):
        self.assertEqual((target['$handle'], args[1]), ('global', 1))
        if self.reject == 'remove':
            raise bridge.BridgeError('RESOURCE_LIMIT', 'busy')
        del self.observers[args[0]['$handle']]

    def deliver(self, callback, *args):
        return bridge.invoke_callback_json(json.dumps(dict(version=1, plugin_id='sample',
            callback_id=callback, arguments=args)))

    def subscribe(self, scope, callback, event=1):
        return scope.instance.hook_all_methods(bridge.runtime.jclass(CENTER), 'postNotificationName',
            after=callback, priority=1, after_filters=[HookFilter.ArgumentEqual(0, event)])[0]

    def test_shared_proxy_priority_revoke_and_reload(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        plugin = scope.instance
        callback, = self.observers.values()
        with bridge.runtime.context(scope):
            low = self.subscribe(scope, lambda p: plugin.seen.append('low'))
        self.assertEqual(len(self.proxies), 1)
        self.assertEqual(self.deliver(callback, 1, -1, [LARGE]), 'null')
        self.assertEqual(plugin.seen, ['low', (LARGE, 'postNotificationName', 1, [LARGE])])
        with bridge.runtime.context(scope):
            low.unhook()
            self.assertIn(callback, scope.callbacks)
            plugin.handle.unhook()
            self.assertFalse(self.observers)
            self.subscribe(scope, plugin.record)
        with self.assertRaises(bridge.DeliveryExpired):
            self.deliver(callback, 1, -1, [0])
        current, = self.observers.values()
        self.deliver(current, 1, -1, [2**63 - 1])
        self.assertEqual(plugin.seen[-1][0], 2**63 - 1)
        bridge.unload_plugin('sample')
        fresh = self.load(imports=IMPORTS, body=BODY)
        with self.assertRaises(bridge.DeliveryExpired):
            self.deliver(current, 1, -1, [0])
        self.assertEqual(fresh.instance.seen, [])

    def test_refusals_leave_the_previous_subscription_intact(self):
        scope = self.load()
        seen = []
        with bridge.runtime.context(scope):
            self.reject = 'add'
            before = set(scope.callbacks)
            with self.assertRaises(bridge.BridgeError):
                self.subscribe(scope, seen.append)
            self.assertEqual(set(scope.callbacks), before)
            self.reject = 'remove'
            handle = self.subscribe(scope, seen.append)
            with self.assertRaises(bridge.BridgeError):
                handle.unhook()
        callback, = self.observers.values()
        self.deliver(callback, 1, -1, [3])
        self.assertEqual(len(seen), 1)
        with bridge.runtime.context(scope):
            with self.assertRaises(bridge.UnsupportedAPI):
                seen[0].setResult(None)
            self.reject = None
            handle.unhook()
            self.assertEqual(set(scope.callbacks), before)

    def test_event_shape_and_runtime_filter(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        callback, = self.observers.values()
        for args in ((True, -1, [0]), (2, -1, [0]), (1, False, [0]), (1, -1, []), (1, -1, [2**63]),
                     (1, 0, [3]), (1, -1, [-1]), (1, -1, [True]), (1, -1, [0, 1]), (1, 3, [])):
            with self.subTest(args=args), self.assertRaises(bridge.ProtocolError):
                self.deliver(callback, *args)
        self.assertFalse(scope.instance.seen)
        with bridge.runtime.context(scope):
            for event in (True, 2):
                with self.assertRaises(bridge.UnsupportedAPI):
                    self.subscribe(scope, scope.instance.record, event)
            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_all_methods(bridge.runtime.jclass(CENTER), 'postNotificationName', after=scope.instance.record)

    def test_only_explicit_after_observer_passes_preflight(self):
        self.assertEqual(self.blockers(IMPORTS, BODY), [])
        for old, new in [('after=self', 'before=self'), ('activeAccountChanged', 'dialogsNeedReload'),
                         ('NotificationCenter.activeAccountChanged', '1'), ('ArgumentEqual(0', 'ArgumentEqual(1'),
                         ('param.args[1]', 'param.args[2]'), ('param.args[1]', 'param.args[1][0]'),
                         ('param.args[1]', 'param.setResult(None)')]:
            with self.subTest(new=new):
                self.assertTrue(any(item.startswith('hooks.java_method') for item in
                                    self.blockers(IMPORTS, BODY.replace(old, new), 'OPERATION')))
        self.operations(remove=['java.proxy'])
        self.assertTrue(any(item.startswith('java.proxy') for item in self.blockers(IMPORTS, BODY, 'OPERATION')))


class TypedSubscriptionTests(telegram.TelegramCase):
    def test_stable_references_priority_and_replaced_object(self):
        scope = self.load(body='''    def pre_request_hook(self, name, account, request):
        self.seen = (name, account)
''')
        with bridge.runtime.context(scope):
            exact = scope.instance.add_hook('TL_help_getConfig', priority=-3)
            first = self.host.last('telegram.hooks.set')
            broad = scope.instance.add_hook('help_getConfig', True, 15)
            self.assertEqual(self.host.last('telegram.hooks.set')['requests'][0][1], 15)
            broad.cancel()
            self.assertEqual(self.host.last('telegram.hooks.set'), first)
        # Earlier participant replaced the object. The host selected this plugin on getConfig.
        value = telegram.R.TL_help_getNearestDc().to_bridge()
        self.fire(scope, first['on_request'], LARGE, value)
        self.assertEqual(scope.instance.seen, ('TL_help_getNearestDc', LARGE))
        with bridge.runtime.context(scope):
            exact.cancel()
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, first['on_request'], 0, value)
        with bridge.runtime.context(scope):
            scope.instance.add_hook('TL_help_getConfig', priority=-3)
            self.assertEqual(self.host.last('telegram.hooks.set'), first)

    def test_invalid_names_payloads_and_owner(self):
        scope = self.load()
        other = self.load('other')
        with bridge.runtime.context(scope):
            for name in ('unknown_event', 'TL_boolTrue', 'TL_upload_getFile'):
                with self.assertRaises(bridge.UnsupportedAPI):
                    scope.instance.add_hook(name)
            with self.assertRaises(ValueError):
                scope.instance.add_hook('TL_updates', priority=2**31)
            handle = scope.instance.add_hook('TL_updates')
            route = self.host.last('telegram.hooks.set')
        with bridge.runtime.context(other), self.assertRaisesRegex(bridge.BridgeError, 'OWNERSHIP'):
            handle.cancel()
        for bad in (True, -1, 2**32, 2**32 + 0xFEF48F62):
            with self.assertRaises(bridge.ProtocolError):
                self.fire(scope, route['on_response'], 0, bad, None, None)
        for key in ('on_request', 'on_update', 'on_updates'):
            with self.assertRaises(bridge.ProtocolError):
                self.fire(scope, route[key], 0, None)
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, route['on_response'], 0, 0xFEF48F62, None, None)

    def test_send_validation_and_failed_unregistration(self):
        scope = self.load(body='''    def on_send_message_hook(self, account, params):
        self.seen = (account, params.peer)
''')
        with bridge.runtime.context(scope):
            handle = scope.instance.add_on_send_message_hook()
            route = self.host.last('telegram.hooks.send_message')
            with mock.patch.object(bridge.runtime, 'call', side_effect=bridge.BridgeError('RESOURCE_LIMIT', 'busy')):
                with self.assertRaises(bridge.BridgeError):
                    scope.instance.remove_hook('send_message_hook')
            self.assertIs(scope.instance.add_on_send_message_hook(), handle)
        for invalid in ({'peer': 0}, {'peer': True}, {'peer': -2**63}, {'message': 42}, {'notify': 1},
                        {'scheduleDate': 2**31}, {'entities': [None]}, {'effect_id': False}):
            with self.subTest(invalid=invalid), self.assertRaises(bridge.ProtocolError):
                self.fire(scope, route['callback'], 0, {'peer': 8, **invalid})
        for account in (False, -1, 2**63):
            with self.assertRaises(bridge.ProtocolError):
                self.fire(scope, route['callback'], account, {'peer': 1})
        self.fire(scope, route['callback'], LARGE, {'peer': -LARGE, 'message': 'x', 'path': None})
        self.assertEqual(scope.instance.seen, (LARGE, -LARGE))
        with bridge.runtime.context(scope):
            handle.cancel()
            scope.instance.add_on_send_message_hook()
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, route['callback'], 0, {'peer': 8})

    def test_substring_rollback_drops_reserved_callback(self):
        scope = self.load()
        call = bridge.runtime.call

        def reject(operation, arguments):
            if operation == 'telegram.hooks.set':
                raise bridge.BridgeError('RESOURCE_LIMIT', 'busy')
            return call(operation, arguments)

        with bridge.runtime.context(scope):
            previous = set(scope.callbacks)
            with mock.patch.object(bridge.runtime, 'call', reject), self.assertRaises(bridge.BridgeError):
                scope.instance.add_hook('send', True)
            self.assertFalse(self.host.tokens)
            self.assertEqual(set(scope.callbacks), previous)
            handle = scope.instance.add_hook('send', True)
            self.assertEqual(len(self.host.tokens), 1)
            handle.cancel()
            self.assertFalse(self.host.tokens)


class ChatAccountTests(HostCase):
    def test_chat_account_is_exact_and_foreign_handle_is_rejected(self):
        self.operations(chat.OP, 'telegram.screen', 'telegram.navigation.open', 'telegram.peer')
        perform = self.host.perform
        self.host.perform = lambda request: None if request['operation'] == chat.OP else perform(request)
        scope = self.load(imports=chat.IMPORTS, body=chat.BODY)
        other = self.load('other')
        with bridge.runtime.context(other), self.assertRaisesRegex(bridge.BridgeError, 'OWNERSHIP'):
            scope.instance.first.unhook()
        route = next(r['arguments'] for r in self.host.requests if r['operation'] == chat.OP)
        bridge.invoke_callback_json(json.dumps(dict(version=1, plugin_id='sample',
            callback_id=route['callback']['$callback'], arguments=['screen', dict(chat.INFO, account=LARGE)])))
        self.assertEqual(scope.instance.seen[-1][1].getCurrentAccount(), LARGE)
