"""Real network payload contracts over an authored, synthetic host only."""
import json
import textwrap
from unittest import mock

import test_telegram_host as telegram
import _ayu_hooks as hooks
import _ayu_xposed as xposed
import ayu_bridge as bridge
import client_utils as client
from _ayu_javalib import telegram_tl as tl

R = tl.TLRPC
LARGE_ACCOUNT = 2 ** 53 + 7
IMPORTS = (telegram.HOOK_IMPORTS + "from org.telegram.tgnet import TLRPC\n"
           "from client_utils import get_hook_account\n")


def request(text="original"):
    value = R.TL_messages_sendMessage()
    value.peer, value.message, value.random_id = R.TL_inputPeerSelf(), text, 1
    return value


def update():
    value = tl.classes_named("TL_updateNewMessage")[0]()
    value.message = telegram.text_message()
    value.pts, value.pts_count = 11, 1
    return value


class NetworkTests(telegram.TelegramCase):
    def subscribe(self, method="pre_request_hook", parameters="name, account, request", code="pass",
                  event="TL_messages_sendMessage", owner="sample", priority=0):
        body = ("    def on_plugin_load(self):\n        self.seen = []\n"
                f"    def {method}(self, {parameters}):\n" + textwrap.indent(textwrap.dedent(code), "        "))
        scope = self.load(owner, imports=IMPORTS, body=body)
        with bridge.runtime.context(scope):
            scope.instance.add_hook(event, priority=priority)
        return scope, self.host.last(hooks.HOOKS)

    def test_inexact_android_methods_remain_unmapped(self):
        for class_name, methods in (
                ("org.telegram.tgnet.ConnectionsManager", ("sendRequest", "onRequestComplete", "onUnparsedMessageReceived")),
                ("org.telegram.tgnet.RequestDelegate", ("run",)),
                ("org.telegram.tgnet.RequestDelegateTimestamp", ("run",)),
                ("org.telegram.messenger.MessagesController", ("processUpdates", "processUpdateArray")),
                ("com.exteragram.messenger.plugins.PluginsController",
                 ("executePreRequestHook", "executePostRequestHook", "executeUpdateHook", "executeUpdatesHook"))):
            for method in methods:
                with self.subTest(class_name=class_name, method=method):
                    self.assertIsNone(xposed.mapped(class_name, method))

    def test_typed_stream_capability_does_not_authorize_send_request_xposed(self):
        scope = self.load()
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(bridge.runtime.jclass("org.telegram.tgnet.ConnectionsManager"),
                                            "sendRequest", before=lambda param: None)
        source = telegram.harness.source("blocked", imports="from org.telegram.tgnet import ConnectionsManager\n",
            body=("    def on_plugin_load(self):\n"
                  "        self.hook_all_methods(ConnectionsManager, 'sendRequest', before=self.observed)\n"
                  "    def observed(self, param):\n        pass\n"))
        report = json.loads(bridge.preflight_plugin_json(source))
        self.assertTrue(any(item["code"] == "OPERATION" and "hooks.java_method" in item["detail"]
                            for item in report["blockers"]), report["blockers"])

    def test_request_edits_survive_default_missing_bad_results_and_ordinary_errors(self):
        scope, config = self.subscribe(code='''
            self.seen.append((name, account, get_hook_account()))
            request.message += "!"
            if account == 1:
                return HookResult()
            if account == 2:
                return HookResult(HookStrategy.MODIFY)
            if account == 3:
                return HookResult(HookStrategy.MODIFY_FINAL, request="bad")
            if account == 4:
                raise ValueError("synthetic")
            if account == 5:
                class BadResult:
                    @property
                    def strategy(self):
                        raise ValueError("synthetic")
                return BadResult()
        ''')
        for account, strategy in zip((0, 1, 2, 3, 4, 5, LARGE_ACCOUNT), (2, 2, 2, 3, 2, 2, 2)):
            with self.subTest(account=account):
                result = self.fire(scope, config["on_request"], account, request().to_bridge())
                self.assertEqual(result["strategy"], strategy)
                self.assertEqual(tl.from_bridge(result["request"]).message, "original!")
                self.assertEqual(scope.instance.seen[-1], ("TL_messages_sendMessage", account, account))
        with bridge.runtime.context(scope):
            self.assertIsNone(client.get_hook_account())

    def test_request_cancel_discards_even_an_unserializable_edit(self):
        scope, config = self.subscribe(code='''
            request.peer = None
            return HookResult(HookStrategy.CANCEL)
        ''')
        self.assertEqual(self.fire(scope, config["on_request"], 0, request().to_bridge()),
                         {"strategy": 1, "request": None})

    def test_explicit_request_wins_and_refused_requests_do_not_escape(self):
        scope, config = self.subscribe(code='''
            request.message = "in place"
            replacement = TLRPC.TL_messages_sendMessage()
            replacement.peer, replacement.message, replacement.random_id = TLRPC.TL_inputPeerSelf(), "explicit", 2
            if account == 1:
                replacement = TLRPC.TL_inputPeerSelf()
            if account == 2:
                replacement = TLRPC.TL_auth_logOut()
            return HookResult(HookStrategy.MODIFY_FINAL, request=replacement)
        ''')
        for account, expected in enumerate(("explicit", "in place", "in place")):
            result = self.fire(scope, config["on_request"], account, request().to_bridge())
            self.assertEqual((result["strategy"], tl.from_bridge(result["request"]).message), (3, expected))

    def test_untouched_restored_and_non_wire_edits_do_not_generate_tl_changes(self):
        scope, config = self.subscribe(code='''
            request.message += "!"
            request.message = request.message[:-1]
            request.networkType = 1
            if account:
                return HookResult(HookStrategy.MODIFY_FINAL)
        ''')
        for account, strategy in ((0, 0), (1, 3)):
            self.assertEqual(self.fire(scope, config["on_request"], account, request().to_bridge()),
                             {"strategy": strategy, "request": None})

    def test_nested_update_edits_and_container_vectors_survive_none(self):
        for method, parameters, event, callback, field, value, code in (
                ("on_update_hook", "name, account, update", "TL_updateNewMessage", "on_update", "update", update(),
                 'update.message.message = "nested"'),
                ("on_updates_hook", "name, account, updates", "TL_updates", "on_updates", "updates", R.TL_updates(),
                 'updates.users.add(TLRPC.TL_userEmpty())\nupdates.users[0].id = 42')):
            with self.subTest(method=method):
                scope, config = self.subscribe(method, parameters, code, event, owner=method)
                answer = self.fire(scope, config[callback], LARGE_ACCOUNT, value.to_bridge())
                self.assertEqual(answer["strategy"], 2)
                decoded = tl.from_bridge(answer[field])
                if field == "update":
                    self.assertEqual((decoded.message.message, decoded.pts, decoded.pts_count), ("nested", 11, 1))
                else:
                    self.assertEqual([user.id for user in decoded.users], [42])

    def test_update_and_container_final_bad_replacements_keep_edits_and_cancel_drops_them(self):
        for method, parameters, event, callback, field, value in (
                ("on_update_hook", "name, account, update", "TL_updateNewMessage", "on_update", "update", update()),
                ("on_updates_hook", "name, account, updates", "TL_updates", "on_updates", "updates", R.TL_updates())):
            with self.subTest(method=method):
                edit = 'update.message.message = "edited"' if field == "update" else 'updates.date = 123'
                code = (edit + '\n'
                        f'return HookResult(HookStrategy.MODIFY_FINAL if account else HookStrategy.CANCEL, {field}="bad")')
                scope, config = self.subscribe(method, parameters, code, event, owner=method)
                self.assertEqual(self.fire(scope, config[callback], 0, value.to_bridge()), {"strategy": 1, field: None})
                answer = self.fire(scope, config[callback], 1, value.to_bridge())
                self.assertEqual(answer["strategy"], 3)
                decoded = tl.from_bridge(answer[field])
                self.assertEqual(decoded.message.message if field == "update" else decoded.date,
                                 "edited" if field == "update" else 123)

    def test_post_edits_response_and_error_independently_and_ignores_cancel(self):
        scope, config = self.subscribe("post_request_hook", "name, account, response, error", '''
            if response is not None:
                response.id = 99
            if error is not None:
                error.text = "edited"
            return HookResult(HookStrategy.CANCEL)
        ''')
        failure = R.TL_error()
        failure.code, failure.text = 400, "original"
        for response, error in ((R.TL_updateShortSentMessage().to_bridge(), failure.to_bridge()), (None, failure.to_bridge()),
                                (R.TL_updateShortSentMessage().to_bridge(), None), (None, None)):
            answer = self.fire(scope, config["on_response"], 0, R.TL_messages_sendMessage.constructor & 0xffffffff,
                               response, error)
            self.assertEqual(answer["strategy"], 2 if response is not None or error is not None else 0)
            self.assertEqual(None if answer["response"] is None else tl.from_bridge(answer["response"]).id,
                             None if response is None else 99)
            self.assertEqual(None if answer["error"] is None else tl.from_bridge(answer["error"]).text,
                             None if error is None else "edited")

    def test_post_vector_response_preserves_nested_edits(self):
        scope, config = self.subscribe("post_request_hook", "name, account, response, error",
                                       'response.objects[0].first_name = "changed"', "TL_users_getUsers")
        response = tl.Vector()
        response.objects.add(telegram.user())
        answer = self.fire(scope, config["on_response"], 0, R.TL_users_getUsers.constructor & 0xffffffff,
                           response.to_bridge(), None)
        decoded = tl.response_from_bridge(R.TL_users_getUsers, answer["response"])
        self.assertEqual((answer["strategy"], decoded.objects[0].first_name, answer["error"]), (2, "changed", None))

    def test_failure_reading_post_error_retains_already_selected_response(self):
        scope, config = self.subscribe("post_request_hook", "name, account, response, error", '''
            class BadResult:
                strategy = HookStrategy.MODIFY_FINAL
                response = TLRPC.TL_boolTrue()
                @property
                def error(self):
                    raise ValueError("synthetic")
            return BadResult()
        ''', "TL_contacts_block")
        answer = self.fire(scope, config["on_response"], 0, R.TL_contacts_block.constructor & 0xffffffff,
                           None, None)
        self.assertEqual(answer, {"strategy": 2, "response": R.TL_boolTrue().to_bridge(), "error": None})

    def test_bridge_errors_and_invalid_edits_still_fail_the_callback(self):
        scope, config = self.subscribe(code='request.message = object()')
        with self.assertRaises((TypeError, ValueError)):
            self.fire(scope, config["on_request"], 0, request().to_bridge())

        def timeout(*args):
            raise bridge.BridgeError("EXECUTION_TIMEOUT", "synthetic")

        scope.instance.pre_request_hook = timeout
        with self.assertRaises(bridge.BridgeError) as error:
            self.fire(scope, config["on_request"], 0, request().to_bridge())
        self.assertEqual(error.exception.code, "EXECUTION_TIMEOUT")

    def test_changed_constructor_from_earlier_plugin_is_accepted_in_selected_stream(self):
        scope, config = self.subscribe(code='self.seen.append(name)')
        self.assertEqual(self.fire(scope, config["on_request"], 0, R.TL_help_getConfig().to_bridge()),
                         {"strategy": 0, "request": None})
        self.assertEqual(scope.instance.seen, ["TL_help_getConfig"])
        # Responses identify the function actually sent and require its subscription.
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, config["on_response"], 0, R.TL_help_getConfig.constructor & 0xffffffff, None, None)

    def test_invalid_accounts_and_constructors_never_reach_plugin(self):
        scope, config = self.subscribe(code='self.seen.append(account)')
        for account in (True, -1, 2 ** 63):
            with self.subTest(account=account), self.assertRaises(bridge.ProtocolError):
                self.fire(scope, config["on_request"], account, request().to_bridge())
        for constructor in (True, -1, 2 ** 32, 1):
            with self.subTest(constructor=constructor), self.assertRaises(bridge.ProtocolError):
                self.fire(scope, config["on_response"], 0, constructor, None, None)
        self.assertEqual(scope.instance.seen, [])

    def test_removed_and_old_generation_callbacks_cannot_deliver(self):
        scope, config = self.subscribe(code='self.seen.append(account)')
        with bridge.runtime.context(scope):
            scope.instance.remove_hook("TL_messages_sendMessage")
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(scope, config["on_request"], 0, request().to_bridge())
        self.assertEqual(scope.instance.seen, [])
        bridge.unload_plugin(scope.plugin_id)
        fresh = self.load()
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(fresh, config["on_request"], 0, request().to_bridge())

    def test_atomic_host_refusal_preserves_subscriptions_and_callback_references(self):
        scope, config = self.subscribe(code='request.message += "!"')
        before = dict(scope.callbacks)
        perform = self.host.perform

        def refuse(request):
            if request["operation"] == hooks.HOOKS:
                raise bridge.BridgeError("RESOURCE_LIMIT", "synthetic")
            return perform(request)

        with mock.patch.object(self.host, "perform", side_effect=refuse), bridge.runtime.context(scope):
            with self.assertRaises(bridge.BridgeError):
                scope.instance.add_hook("TL_help_getConfig")
            with self.assertRaises(bridge.BridgeError):
                scope.instance.remove_hook("TL_messages_sendMessage")
        self.assertEqual(scope.callbacks, before)
        answer = self.fire(scope, config["on_request"], 0, request().to_bridge())
        self.assertEqual(tl.from_bridge(answer["request"]).message, "original!")
        state = hooks._state(scope.instance)
        self.assertEqual(set(state.events), {("TL_messages_sendMessage", False)})

    def test_initial_host_refusal_releases_all_four_callback_references(self):
        scope = self.load()
        before = dict(scope.callbacks)
        perform = self.host.perform

        def refuse(request):
            if request["operation"] == hooks.HOOKS:
                raise bridge.BridgeError("RESOURCE_LIMIT", "synthetic")
            return perform(request)

        with mock.patch.object(self.host, "perform", side_effect=refuse), bridge.runtime.context(scope):
            with self.assertRaises(bridge.BridgeError):
                scope.instance.add_hook("TL_messages_sendMessage")
        self.assertEqual(scope.callbacks, before)
        self.assertEqual(hooks._state(scope.instance).events, {})
