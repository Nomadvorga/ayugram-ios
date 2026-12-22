"""Helper wrappers against synthetic calls/hosts; no supplied plugin is executed.

The target factory is installed into a temporary registry here so this provider's
tests also run independently of the parent's central registry integration.
"""
from __future__ import annotations

import ast
from collections import Counter
import json
import unittest
from unittest import mock

from test_telegram_host import TelegramCase, harness
from test_telegram_messenger import audio, document, message, video
import _ayu_javalib
import _ayu_xposed as xposed
import _ayu_xposed_helpers as helpers
import ayu_bridge as bridge
import client_utils as client
from _ayu_javalib import android_text, java_lang, java_reflect, java_util, telegram_messenger as messenger, telegram_tl as tl
from java import LocalArray

R = messenger.TLRPC
M, T = "org.telegram.messenger.", "org.telegram.tgnet.TLRPC$"
MO, TEXT = M + "MessageObject", "android.text.TextUtils"
LOCAL_SCOPE = "__ayu_hook_scope__ = 'python_local'\n"


class Sequence(java_lang.CharSequence):
    """Authored sequence whose accessors work without any string conversion."""
    def __init__(self, text):
        self.chars, self.calls = java_lang.units(text), []

    def length(self):
        self.calls.append(("length",))
        return len(self.chars)

    def charAt(self, index):
        self.calls.append(("charAt", index))
        return self.chars[index]

    def toString(self):
        raise AssertionError("TextUtils must read CharSequence accessors")


class HelperHookTests(TelegramCase):
    def load(self, plugin_id="sample", body="    pass\n", imports=""):
        return super().load(plugin_id, body, LOCAL_SCOPE + imports)

    def setUp(self):
        super().setUp()
        locale_controller = M + "LocaleController"
        self.host.capabilities["classes"] += [locale_controller, "java.util.Locale"]
        perform = self.host.perform

        def helper_host(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation == "java.member":
                if arguments["name"] == "selectedAccount":
                    return {"kind": "field", "value": 0}
                if arguments["name"] in ("getInstance", "getCurrentLocale", "getLanguage"):
                    return {"kind": "method"}
            if operation == "java.invoke":
                if arguments["name"] == "getInstance":
                    return {"$handle": "locale_controller", "$class": locale_controller}
                if arguments["name"] == "getCurrentLocale":
                    return {"$handle": "locale", "$class": "java.util.Locale"}
                if arguments["name"] == "getLanguage":
                    return "en"
            return perform(request)

        self.host.perform = helper_host
        # This fixture supplies MessageObject/TL/TextUtils inputs. Drawing, spans and
        # dialog helpers have their own receiver and wire-behaviour suites.
        self.targets = tuple(t for t in helpers.targets(xposed.Target, xposed.HookPoint, xposed.Contract)
                             if t.class_name.startswith(M) or t.class_name == TEXT)
        target_map = {}
        for target in self.targets:
            key = (target.class_name, target.method)
            target_map[key] = target_map.get(key, ()) + (target,)
        patcher = mock.patch.dict(xposed.TARGETS, target_map)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.scope = self.load()

    def hook(self, owner, name, **phases):
        return self.scope.instance.hook_all_methods(_ayu_javalib.local_class(owner), name, **phases)

    def test_table_is_finite_exact_and_local(self):
        self.assertEqual((len(self.targets), len({target.label for target in self.targets})), (90, 63))
        self.assertEqual(Counter(target.class_name for target in self.targets), {
            MO: 54, M + "ChatObject": 12, M + "UserObject": 6, M + "DialogObject": 6,
            M + "FileLoader": 7, TEXT: 5})
        for target in self.targets:
            with self.subTest(target=target):
                self.assertIsNone(target.point.operation)
                self.assertTrue(target.point.name.startswith("python.helper."))
                self.assertIsNone(target.contract, "local callers support the full MethodHookParam contract")
                self.assertIsNotNone(helpers.is_static(target))
        for owner, name, types in (
                (M + "FileLoader", "changePriority", ("int",)),
                (M + "FileLoader", "getClosestPhotoSizeWithSize", ("java.util.ArrayList", "int", "boolean", T + "PhotoSize")),
                (MO, "getMusicTitle", (T + "Document", "boolean")),
                (MO, "isMediaEmpty", ("boolean",)),
                (MO, "isGifDocument", (M + "WebFile",)),
                (MO, "getMedia", (T + "Message", "java.lang.Class")),
                (M + "ChatObject", "isLeftFromChat", (T + "Chat",)),
                (M + "ChatObject", "isNotInChat", (T + "Chat",)),
                (M + "ChatObject", "isKickedFromChat", (T + "Chat",)),
                (M + "ChatObject", "canSendMessages", (T + "Chat",)),
                (M + "ChatObject", "canPinMessages", (T + "Chat",)),
                (TEXT, "join", ("java.lang.String", "java.util.List"))):
            with self.subTest(owner=owner, name=name, types=types):
                self.assertIsNone(xposed.overload(owner, name, types))

    def _arguments(self, target):
        song = document("audio/mpeg", audio(title="Song", performer="Artist"), name="song.mp3")
        owner = message(song)
        chat = R.TL_channelForbidden()
        chat.title = "Channel"
        chat.id, chat.creator, chat.forum, chat.forum_tabs = 77, True, True, True
        user = R.TL_user()
        user.id, user.first_name, user.username = 42, "Ann", "ann"
        peer = R.TL_peerChannel()
        peer.channel_id = 77
        input_peer = R.TL_inputPeerChannel()
        input_peer.channel_id = 77
        dialog = R.TL_dialog()
        dialog.peer = peer
        size = R.TL_photoSize()
        size.w, size.h = 320, 320
        self.host.peers[("chat", 77)] = chat.to_bridge()
        values = {
            "java.lang.CharSequence": "|", "java.lang.String": "png",
            "[Ljava.lang.Object;": ["a", "b"], "java.lang.Iterable": java_util.ArrayList(["a", "b"]),
            "java.util.ArrayList": java_util.ArrayList([size]),
            "org.telegram.tgnet.TLObject": song,
            T + "Document": song, T + "Message": owner, MO: messenger.MessageObject(0, owner),
            T + "MessageMedia": owner.media, T + "Chat": chat, T + "User": user,
            T + "Dialog": dialog, T + "Peer": peer, T + "InputPeer": input_peer, T + "PhotoSize": size,
            "boolean": False, "int": 0, "long": 77,
        }
        return [values[kind] for kind in target.parameters], messenger.MessageObject(0, owner)

    def test_every_declared_signature_has_a_direct_original_and_hook_dispatch_path(self):
        checked = 0
        with bridge.runtime.context(self.scope):
            for target in self.targets:
                with self.subTest(target=target):
                    arguments, instance = self._arguments(target)
                    owner = _ayu_javalib.local_class(target.class_name)
                    static = helpers.is_static(target)
                    function = getattr(owner if static else instance, target.method)
                    expected = function(*arguments)
                    seen = []

                    def after(param):
                        seen.append((param.thisObject, list(param.args), param.getResult(), param.getThrowable(), param.method))

                    reflected = owner.getClass().getDeclaredMethod(target.method, *target.parameters)
                    handle = self.scope.instance.hook_method(reflected, after=after)
                    try:
                        for call in (lambda: function(*arguments),
                                     lambda: helpers.invoke(target, None if static else instance, arguments)):
                            seen.clear()
                            self.assertEqual(call(), expected)
                            self.assertEqual(len(seen), 1, "a declared overload must fire exactly once")
                            receiver, actual_args, result, error, method = seen[0]
                            self.assertIs(receiver, None if static else instance)
                            self.assertEqual(actual_args, arguments)
                            self.assertEqual(result, expected)
                            self.assertIsNone(error)
                            self.assertIsNotNone(method)
                            self.assertEqual((method.getName(), tuple(kind.getName() for kind in method.getParameterTypes()),
                                              method.getReturnType().getName()),
                                             (target.method, target.parameters, target.result))
                    finally:
                        handle.unhook()
                    checked += 1
        self.assertEqual(checked, 90)

    def test_self_user_classification_uses_the_local_flag_and_handles_null(self):
        own, other = R.TL_user(), R.TL_user()
        own.id = other.id = 2 ** 53 + 7
        own.self = True
        with bridge.runtime.context(self.scope):
            self.assertEqual([messenger.UserObject.isUserSelf(value) for value in (None, R.TL_userEmpty(), own, other)],
                             [False, False, True, False])
        self.assertFalse(tl.classes_named("TL_userSelf_old3"))

    def test_self_user_hook_arguments_and_results_feed_a_local_recipient_classification(self):
        own, other = R.TL_user(), R.TL_user()
        own.id, own.self, other.id = 42, True, 77
        seen = []

        def before(param):
            seen.append(("before", param.thisObject, list(param.args)))
            param.args[0] = own

        def after(param):
            seen.append(("after", list(param.args), param.getResult(), param.getThrowable()))

        def classify_recipient(user):
            return "self" if messenger.UserObject.isUserSelf(user) else "other"

        with bridge.runtime.context(self.scope):
            self.assertEqual((classify_recipient(own), classify_recipient(other)), ("self", "other"))
            method = messenger.UserObject.getClass().getDeclaredMethod("isUserSelf", T + "User")
            handle = self.scope.instance.hook_method(method, before=before, after=after)
            self.assertEqual(classify_recipient(other), "self")
            self.assertEqual(seen, [("before", None, [other]), ("after", [own], True, None)])
            handle.unhook()
            handle = self.scope.instance.hook_method(method, after=lambda param: param.setResult(False))
            self.assertEqual(classify_recipient(own), "other")
            handle.unhook()
            self.assertEqual(classify_recipient(own), "self")
        self.assertFalse(other.self)
        self.assertTrue(own.self)

    def test_self_user_original_exceptions_and_hook_throwables_reach_the_caller(self):
        failure = ValueError("authored user field failure")

        class FailingUser(R.TL_user):
            def __getattribute__(self, name):
                if name == "self":
                    raise failure
                return super().__getattribute__(name)

        user, seen = FailingUser(), []

        def observe(param):
            seen.append((param.getResult(), param.getThrowable(), list(param.args)))

        with bridge.runtime.context(self.scope):
            handles = self.hook(M + "UserObject", "isUserSelf", after=observe)
            with self.assertRaises(ValueError) as caught:
                messenger.UserObject.isUserSelf(user)
            self.assertIs(caught.exception, failure)
            self.assertEqual(seen, [(None, failure, [user])])
            for handle in handles:
                handle.unhook()
            handles = self.hook(M + "UserObject", "isUserSelf", after=lambda param: param.setResult(True))
            self.assertTrue(messenger.UserObject.isUserSelf(user))
            for handle in handles:
                handle.unhook()
            handles = self.hook(M + "UserObject", "isUserSelf", before=lambda param: param.setResult(False))
            self.assertFalse(messenger.UserObject.isUserSelf(user))
            for handle in handles:
                handle.unhook()
            self.hook(M + "UserObject", "isUserSelf", before=lambda param: param.setThrowable(failure))
            with self.assertRaises(ValueError) as caught:
                messenger.UserObject.isUserSelf(R.TL_user())
            self.assertIs(caught.exception, failure)

    def test_preflight_classifies_the_self_user_signature_and_refuses_the_chat_candidates(self):
        imports = LOCAL_SCOPE + "from org.telegram.messenger import UserObject, ChatObject\nfrom org.telegram.tgnet import TLRPC\n"

        def source(owner, name, parameters):
            return harness.source("classification", imports=imports, body=(
                "    def on_plugin_load(self):\n"
                f"        method = {owner}.getClass().getDeclaredMethod('{name}'{parameters})\n"
                "        self.hook_method(method, after=self.classify)\n"
                "    def classify(self, param):\n"
                "        param.setResult(False)\n"))

        supported = source("UserObject", "isUserSelf", ", TLRPC.User")
        self.assertEqual(xposed.requirement(M + "UserObject.isUserSelf"), ())
        by_name = supported.replace("self.hook_method(method,", "self.hook_all_methods(UserObject, 'isUserSelf',")
        for api, text in (("hook_method", supported), ("hook_all_methods", by_name)):
            with self.subTest(api=api):
                self.assertEqual(xposed.static_targets(ast.parse(text)), {api: [M + "UserObject.isUserSelf"]})
                self.assertEqual(json.loads(bridge.preflight_plugin_json(text))["blockers"], [])
        for owner, name, parameters in (
                ("UserObject", "isUserSelf", ""),
                ("UserObject", "isUserSelf", ", TLRPC.Chat"),
                ("ChatObject", "isLeftFromChat", ", TLRPC.Chat"),
                ("ChatObject", "isNotInChat", ", TLRPC.Chat"),
                ("ChatObject", "isKickedFromChat", ", TLRPC.Chat"),
                ("ChatObject", "canSendMessages", ", TLRPC.Chat"),
                ("ChatObject", "canPinMessages", ", TLRPC.Chat")):
            with self.subTest(owner=owner, name=name, parameters=parameters):
                blocked = source(owner, name, parameters)
                self.assertEqual(xposed.static_targets(ast.parse(blocked)), {"hook_method": None})
                report = json.loads(bridge.preflight_plugin_json(blocked))
                self.assertTrue(any(item["code"] == "OPERATION" and "hooks.java_method" in item["detail"]
                                    for item in report["blockers"]), report["blockers"])

    def test_unmapped_chat_predicates_keep_their_existing_data_classification(self):
        chat = R.TL_chat()
        chat.kicked = True
        with bridge.runtime.context(self.scope):
            # These are the existing local data rules. Android's save-deleted
            # preference changes them, so they do not advertise exact hooks.
            self.assertEqual((messenger.ChatObject.isLeftFromChat(chat), messenger.ChatObject.isNotInChat(chat),
                              messenger.ChatObject.isKickedFromChat(chat)), (False, True, True))
            chat.kicked, chat.deactivated = False, True
            self.assertTrue(all(getattr(messenger.ChatObject, name)(chat)
                                for name in ("isLeftFromChat", "isNotInChat", "isKickedFromChat")))
            for name in ("isLeftFromChat", "isNotInChat", "isKickedFromChat"):
                with self.subTest(name=name), self.assertRaises(bridge.UnsupportedAPI):
                    self.hook(M + "ChatObject", name, after=lambda param: param.setResult(False))

    def test_text_empty_handles_null_unicode_and_local_char_sequences(self):
        utils = android_text.TextUtils
        factories = (str, java_lang.String, java_lang.StringBuilder, java_lang.StringBuffer,
                     android_text.SpannedString, android_text.SpannableString, android_text.SpannableStringBuilder, Sequence)
        self.assertTrue(utils.isEmpty(None))
        for text, expected in (("", True), ("\0", False), (" \t", False), ("\u200b", False),
                               ("\U0001f600", False), ("\ud800", False)):
            for factory in factories:
                with self.subTest(text=ascii(text), factory=factory):
                    self.assertIs(utils.isEmpty(factory(text)), expected)

    def test_text_equals_compares_utf16_content_without_spans_or_normalization(self):
        utils = android_text.TextUtils
        for first, second, expected in ((None, None, True), (None, "", False), ("", None, False),
                                        ("\U0001f600", "\ud83d\ude00", True), ("\ud800", "\ud800", True),
                                        ("\ud800", "\ud801", False), ("é", "e\u0301", False), ("A", "a", False)):
            with self.subTest(first=ascii(first), second=ascii(second)):
                self.assertIs(utils.equals(first, second), expected)
        factories = (str, java_lang.String, java_lang.StringBuilder, java_lang.StringBuffer,
                     android_text.SpannedString, android_text.SpannableString, android_text.SpannableStringBuilder, Sequence)
        for first in factories:
            for second in factories:
                with self.subTest(first=first, second=second):
                    self.assertTrue(utils.equals(first("x\U0001f600"), second("x\ud83d\ude00")))
        styled = android_text.SpannableString("x\U0001f600")
        span = android_text.StyleSpan(1)
        styled.setSpan(span, 1, 3, android_text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        self.assertTrue(utils.equals(styled, "x\ud83d\ude00"))
        self.assertEqual((styled.getSpanStart(span), styled.getSpanEnd(span)), (1, 3))

    def test_text_trim_counts_utf16_units_and_only_trims_ascii_controls_and_space(self):
        utils = android_text.TextUtils
        for char in map(chr, range(33)):
            for factory in (str, java_lang.StringBuilder, android_text.SpannableString, Sequence):
                with self.subTest(char=ord(char), factory=factory):
                    self.assertEqual(utils.getTrimmedLength(factory(char + "\U0001f600 x" + char)), 4)
                    self.assertEqual(utils.getTrimmedLength(factory(char * 3)), 0)
        for char in ("\x7f", "\x85", "\xa0", "\u1680", "\u2000", "\u200b", "\u2028", "\u2029", "\u202f",
                     "\u205f", "\u3000", "\ufeff", "\ud800"):
            with self.subTest(char=ascii(char)):
                self.assertEqual(utils.getTrimmedLength(Sequence(" \t" + char + "\U0001f600" + char + "\0 ")), 4)
        styled = android_text.SpannableString(" \U0001f600 ")
        span = android_text.StyleSpan(1)
        styled.setSpan(span, 1, 3, android_text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        self.assertEqual(utils.getTrimmedLength(styled), 2)
        self.assertEqual((styled.toString(), styled.getSpanStart(span), styled.getSpanEnd(span)), (" \U0001f600 ", 1, 3))
        self.assertEqual(utils.getTrimmedLength(""), 0)
        with self.assertRaises(java_lang.NullPointerException):
            utils.getTrimmedLength(None)

    def test_text_sequence_access_short_circuits_match_android(self):
        utils = android_text.TextUtils
        value = Sequence("x")
        with mock.patch.object(value, "length", side_effect=AssertionError("identity/null must not read length")):
            self.assertTrue(utils.equals(value, value))
            self.assertFalse(utils.equals(value, None))
            self.assertFalse(utils.equals(None, value))
        self.assertFalse(utils.isEmpty(value))
        self.assertEqual(value.calls, [("length",)])
        value.calls.clear()
        self.assertFalse(utils.equals(value, "different length"))
        self.assertEqual(value.calls, [("length",)])
        value = Sequence(" ab cd ")
        self.assertEqual(utils.getTrimmedLength(value), 5)
        self.assertEqual(value.calls, [("length",), ("charAt", 0), ("charAt", 1), ("charAt", 6), ("charAt", 5)])
        first, second = Sequence("xy"), Sequence("zy")
        self.assertFalse(utils.equals(first, second))
        self.assertEqual(first.calls, [("length",), ("charAt", 0)])
        self.assertEqual(second.calls, [("length",), ("charAt", 0)])

    def test_text_sequence_exceptions_reach_hooks_and_the_caller(self):
        with bridge.runtime.context(self.scope):
            for name, accessor, tail, recovered in (("isEmpty", "length", (), False),
                                                       ("equals", "length", ("x",), False),
                                                       ("equals", "charAt", ("x",), False),
                                                       ("getTrimmedLength", "length", (), 1),
                                                       ("getTrimmedLength", "charAt", (), 1)):
                with self.subTest(name=name, accessor=accessor):
                    value, seen = Sequence("x"), []
                    failure = java_lang.IllegalStateException("authored CharSequence failure")
                    target = xposed.overload(TEXT, name, ("java.lang.CharSequence",) * (1 + len(tail)))
                    method = android_text.TextUtils.getClass().getDeclaredMethod(name, *target.parameters)
                    handle = self.scope.instance.hook_method(method, after=lambda param: seen.append(
                        (param.method, param.getResult(), param.getThrowable())))
                    with mock.patch.object(value, accessor, side_effect=failure):
                        with self.assertRaises(java_lang.IllegalStateException) as caught:
                            getattr(android_text.TextUtils, name)(value, *tail)
                        self.assertIs(caught.exception, failure)
                        with self.assertRaises(java_reflect.InvocationTargetException) as reflected:
                            method.invoke(None, value, *tail)
                        self.assertIs(reflected.exception.getCause(), failure)
                        self.assertEqual(seen, [(method, None, failure)] * 2)
                        handle.unhook()
                        handle = self.scope.instance.hook_method(method, after=lambda param: param.setResult(recovered))
                        self.assertEqual(getattr(android_text.TextUtils, name)(value, *tail), recovered)
                    handle.unhook()
            method = android_text.TextUtils.getClass().getDeclaredMethod("getTrimmedLength", "java.lang.CharSequence")
            with self.assertRaises(java_reflect.InvocationTargetException) as caught:
                method.invoke(None, None)
            self.assertIsInstance(caught.exception.getCause(), java_lang.NullPointerException)

    def test_text_empty_arguments_and_result_drive_an_outgoing_fallback(self):
        def send(text):
            client.send_text(42, "[empty]" if android_text.TextUtils.isEmpty(text) else text, account=0)

        seen = []

        def before(param):
            seen.append((param.thisObject, list(param.args)))
            param.args[0] = None

        with bridge.runtime.context(self.scope):
            send("body")
            self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "body")
            handles = self.hook(TEXT, "isEmpty", before=before, after=lambda param: seen.append(param.getResult()))
            send("body")
            self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "[empty]")
            self.assertEqual(seen, [(None, ["body"]), True])
            for handle in handles:
                handle.unhook()
            self.hook(TEXT, "isEmpty", after=lambda param: param.setResult(False))
            send("body")
            self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "body")

    def test_text_equals_result_drives_a_local_deduplication_before_send(self):
        def send_changed(previous, current):
            if android_text.TextUtils.equals(previous, current):
                return False
            client.send_text(42, current, account=0)
            return True

        with bridge.runtime.context(self.scope):
            self.assertFalse(send_changed("\ud83d\ude00", "\U0001f600"))
            self.assertFalse(any(name == "telegram.send_message" for name, _ in self.host.calls))
            handles = self.hook(TEXT, "equals", after=lambda param: param.setResult(False))
            self.assertTrue(send_changed("\ud83d\ude00", "\U0001f600"))
            self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "\U0001f600")
            for handle in handles:
                handle.unhook()
            self.hook(TEXT, "equals", before=lambda param: param.args.__setitem__(0, param.args[1]))
            self.assertFalse(send_changed("old", "new"))

    def test_text_trim_arguments_and_result_drive_a_utf16_send_limit(self):
        def send_short(text):
            if android_text.TextUtils.getTrimmedLength(text) > 2:
                return False
            client.send_text(42, text, account=0)
            return True

        seen = []
        with bridge.runtime.context(self.scope):
            self.assertFalse(send_short(" \U0001f600x "))
            handles = self.hook(TEXT, "getTrimmedLength", before=lambda param: param.args.__setitem__(0, " \U0001f600 "),
                                after=lambda param: seen.append(param.getResult()))
            self.assertTrue(send_short(" \U0001f600x "))
            self.assertEqual(seen, [2])
            self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], " \U0001f600x ")
            for handle in handles:
                handle.unhook()
            self.hook(TEXT, "getTrimmedLength", after=lambda param: param.setResult(3))
            self.assertFalse(send_short("x"))

    def test_preflight_accepts_only_exact_text_predicate_signatures(self):
        imports = LOCAL_SCOPE + "from android.text import TextUtils\nfrom java.lang import CharSequence, String\n"

        def source(name, parameters):
            return harness.source("text_predicate", imports=imports, body=(
                "    def on_plugin_load(self):\n"
                f"        method = TextUtils.getClass().getDeclaredMethod('{name}'{parameters})\n"
                "        self.hook_method(method, after=self.observe)\n"
                "    def observe(self, param):\n        pass\n"))

        for name, arity in (("isEmpty", 1), ("equals", 2), ("getTrimmedLength", 1)):
            supported = source(name, ", CharSequence" * arity)
            self.assertEqual(xposed.static_targets(ast.parse(supported)), {"hook_method": [TEXT + "." + name]})
            self.assertEqual(json.loads(bridge.preflight_plugin_json(supported))["blockers"], [])
            for parameters in ("", ", String" * arity, ", CharSequence" * (arity + 1)):
                with self.subTest(name=name, parameters=parameters):
                    blocked = source(name, parameters)
                    self.assertEqual(xposed.static_targets(ast.parse(blocked)), {"hook_method": None})
                    report = json.loads(bridge.preflight_plugin_json(blocked))
                    self.assertTrue(any(item["code"] == "OPERATION" and "hooks.java_method" in item["detail"]
                                        for item in report["blockers"]), report["blockers"])

    def test_unmodified_android_helper_hooks_remain_blocked_without_a_literal_local_scope(self):
        source = harness.source("android_scope", imports="from android.text import TextUtils\n", body=(
            "    def on_plugin_load(self):\n"
            "        self.hook_all_methods(TextUtils, 'isEmpty', after=self.observe)\n"
            "    def observe(self, param):\n        pass\n"))
        labels = xposed.static_targets(ast.parse(source))["hook_all_methods"]
        self.assertEqual(len(labels), 1)
        self.assertTrue(labels[0].startswith(TEXT + ".isEmpty: "))
        self.assertIn("python_local", labels[0])
        self.assertEqual(xposed.requirement(labels[0]), (("hooks.java_method",),))
        report = json.loads(bridge.preflight_plugin_json(source))
        self.assertTrue(any(item["code"] == "OPERATION" and "hooks.java_method" in item["detail"]
                            for item in report["blockers"]), report["blockers"])
        scope = TelegramCase.load(self, "no_local_scope")
        with bridge.runtime.context(scope), self.assertRaises(bridge.UnsupportedAPI):
            scope.instance.hook_all_methods(android_text.TextUtils, "isEmpty", after=lambda param: param.setResult(True))
        with bridge.runtime.context(scope):
            self.assertFalse(android_text.TextUtils.isEmpty("plain local use needs no hook opt-in"))

    def test_text_join_mutations_and_after_result_reach_the_send_operation(self):
        seen = []

        def before(param):
            seen.append((param.thisObject, param.getResult(), list(param.args)))
            param.args[0], param.args[1] = " / ", ["one", "two"]

        def after(param):
            seen.append(param.getResult())
            param.setResult("[" + param.getResult() + "]")

        with bridge.runtime.context(self.scope):
            self.hook(TEXT, "join", before=before, after=after)
            client.send_text(42, android_text.TextUtils.join(delimiter=",", tokens=["old"]), account=0)
        self.assertEqual(seen, [(None, None, [",", ["old"]]), "one / two"])
        self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "[one / two]")

    def test_join_array_and_iterable_and_explicit_target_selection(self):
        array = xposed.overload(TEXT, "join", ("java.lang.CharSequence", "[Ljava.lang.Object;"))
        iterable = xposed.overload(TEXT, "join", ("java.lang.CharSequence", "java.lang.Iterable"))
        seen = []
        # Reflection is owned by the parent. A method marker makes this test
        # specifically about the overload the helper wrapper sends to fire().
        with bridge.runtime.context(self.scope), mock.patch.object(xposed, "method_of", side_effect=lambda target: target):
            self.hook(TEXT, "join", before=lambda param: seen.append(param.method))
            for tokens in (["a", "b"], LocalArray(object, ["a", "b"]), java_util.ArrayList(["a", "b"])):
                self.assertEqual(android_text.TextUtils.join("|", tokens), "a|b")
            self.assertEqual(helpers.invoke(iterable, None, ["|", ["a", "b"]]), "a|b")
        self.assertEqual(seen, [array, array, iterable, iterable])

    def test_explicit_target_preserves_an_ambiguous_null_argument(self):
        owner = M + "DialogObject"
        target = xposed.overload(owner, "getPeerDialogId", (T + "InputPeer",))
        seen = []
        with bridge.runtime.context(self.scope):
            self.hook(owner, "getPeerDialogId", before=lambda param: seen.append(
                tuple(kind.getName() for kind in param.method.getParameterTypes())))
            self.assertEqual(helpers.invoke(target, None, [None]), 0)
        self.assertEqual(seen, [(T + "InputPeer",)])

    def test_selected_invocation_rejects_invalid_java_types_before_hooks_or_the_body(self):
        owner = message()
        obj = messenger.MessageObject(0, owner)
        cases = (
            (MO, "getDialogId", (T + "Message",), None, [obj], java_lang.IllegalArgumentException),
            (MO, "getDialogId", (T + "Message",), None, [R.TL_user()], java_lang.IllegalArgumentException),
            (MO, "getDialogId", (T + "Message",), None, [], java_lang.IllegalArgumentException),
            (MO, "getDialogId", (), owner, [], java_lang.IllegalArgumentException),
            (MO, "getDialogId", (), None, [], java_lang.NullPointerException),
            (MO, "getDialogId", (), obj, [owner], java_lang.IllegalArgumentException),
            (TEXT, "equals", ("java.lang.CharSequence",) * 2, None, ["x", 1], java_lang.IllegalArgumentException),
            (TEXT, "join", ("java.lang.CharSequence", "[Ljava.lang.Object;"), None,
             ["|", java_util.ArrayList(["a", "b"])], java_lang.IllegalArgumentException),
            (TEXT, "join", ("java.lang.CharSequence", "java.lang.Iterable"), None,
             ["|", {"a": 1}], java_lang.IllegalArgumentException),
            (TEXT, "join", ("java.lang.CharSequence", "java.lang.Iterable"), None,
             ["|", iter(["a"])], java_lang.IllegalArgumentException),
            (M + "DialogObject", "isEncryptedDialog", ("long",), None, [True], java_lang.IllegalArgumentException),
            (M + "DialogObject", "isEncryptedDialog", ("long",), None, [2 ** 63], java_lang.IllegalArgumentException),
            (M + "DialogObject", "isEncryptedDialog", ("long",), None, [None], java_lang.IllegalArgumentException),
        )
        with bridge.runtime.context(self.scope):
            for class_name, name, parameters, receiver, arguments, error in cases:
                with self.subTest(name=name, parameters=parameters, error=error):
                    target = xposed.overload(class_name, name, parameters)
                    method = _ayu_javalib.local_class(class_name).getClass().getDeclaredMethod(name, *parameters)
                    seen = []
                    handle = self.scope.instance.hook_method(method, before=lambda param: seen.append(param))
                    for call in (lambda: helpers.validate_invocation(target, receiver, arguments),
                                 lambda: helpers.invoke(target, receiver, arguments),
                                 lambda: method.invoke(receiver, *arguments)):
                        with self.assertRaises(error) as caught:
                            call()
                        self.assertNotIsInstance(caught.exception, java_reflect.InvocationTargetException)
                    self.assertEqual(seen, [])
                    handle.unhook()
        self.assertEqual(owner.dialog_id, 0)

    def test_selected_invocation_converts_python_arrays_and_iterables_without_changing_the_signature(self):
        with bridge.runtime.context(self.scope):
            for parameter in ("[Ljava.lang.Object;", "java.lang.Iterable"):
                parameters = ("java.lang.CharSequence", parameter)
                target = xposed.overload(TEXT, "join", parameters)
                method = android_text.TextUtils.getClass().getDeclaredMethod("join", *parameters)
                seen = []
                handle = self.scope.instance.hook_method(method, after=lambda param: seen.append(
                    (param.method, type(param.args[1]), param.getResult())))
                for values in (["a", "b"], ("a", "b")):
                    converted = helpers.validate_invocation(target, object(), ["|", values])
                    self.assertIsInstance(converted[1], LocalArray if parameter.startswith("[") else java_util.ArrayList)
                    self.assertEqual(method.invoke(object(), "|", values), "a|b")
                self.assertEqual(seen, [(method, LocalArray if parameter.startswith("[") else java_util.ArrayList, "a|b")] * 2)
                handle.unhook()
            method = android_text.TextUtils.getClass().getDeclaredMethod("isEmpty", "java.lang.CharSequence")
            self.assertTrue(method.invoke(object(), None))

    def test_valid_selected_nulls_enter_the_target_and_throwables_are_wrapped_only_by_reflection(self):
        with bridge.runtime.context(self.scope):
            for name in ("getMedia", "getDocument", "getPhoto", "getFileName"):
                with self.subTest(name=name):
                    target = xposed.overload(MO, name, (T + "Message",))
                    method = messenger.MessageObject.getClass().getDeclaredMethod(name, T + "Message")
                    self.assertEqual(helpers.validate_invocation(target, None, [None]), [None])
                    seen = []
                    handle = self.scope.instance.hook_method(method, after=lambda param: seen.append(
                        (param.getResult(), param.getThrowable())))
                    with self.assertRaises(java_lang.NullPointerException):
                        helpers.invoke(target, None, [None])
                    with self.assertRaises(java_reflect.InvocationTargetException) as caught:
                        method.invoke(None, None)
                    self.assertIsInstance(caught.exception.getCause(), java_lang.NullPointerException)
                    self.assertEqual(len(seen), 2)
                    self.assertTrue(all(result is None and isinstance(error, java_lang.NullPointerException)
                                        for result, error in seen))
                    handle.unhook()
            method = messenger.MessageObject.getClass().getDeclaredMethod("getMedia", MO)
            self.assertIsNone(method.invoke(None, None))
            obj = messenger.MessageObject(0, message())
            obj.messageOwner = None
            self.assertIsNone(method.invoke(None, obj))
            for kind in ("Document", "MessageMedia"):
                method = messenger.MessageObject.getClass().getDeclaredMethod("getFileName", T + kind)
                self.assertEqual(method.invoke(None, None), "")
            method = android_text.TextUtils.getClass().getDeclaredMethod("isEmpty", "java.lang.CharSequence")
            failure = java_lang.IllegalArgumentException("authored target hook throwable")
            handle = self.scope.instance.hook_method(method, before=lambda param: param.setThrowable(failure))
            with self.assertRaises(java_reflect.InvocationTargetException) as caught:
                method.invoke(None, "valid")
            self.assertIs(caught.exception.getCause(), failure)
            handle.unhook()

    def test_instance_delegates_preserve_order_receivers_and_consume_static_results(self):
        owner = message(document("audio/mpeg", audio(title="Track", performer="Artist")))
        obj = messenger.MessageObject(0, owner)
        replacement_doc = document("video/mp4", video(), name="clip.mp4")
        replacement_photo = R.TL_photo()
        pairs = (("getDialogId", "getDialogId", -101), ("getFromChatId", "getFromChatId", 202),
                 ("getSize", "getMessageSize", 999), ("getDocument", "getDocument", replacement_doc),
                 ("getPhoto", "getPhoto", replacement_photo), ("isMediaEmpty", "isMediaEmpty", True),
                 ("isVoice", "isVoiceMessage", True), ("isVideo", "isVideoMessage", True),
                 ("isGif", "isGifMessage", True), ("isPhoto", "isPhoto", True),
                 ("isForwarded", "isForwardedMessage", True), ("isMusic", "isMusicMessage", False))
        with bridge.runtime.context(self.scope):
            mirror = messenger.MessageObject.getClass()
            for instance_name, static_name, changed in pairs:
                with self.subTest(instance_name=instance_name, static_name=static_name):
                    local = mirror.getDeclaredMethod(instance_name)
                    static = mirror.getDeclaredMethod(static_name, T + "Message")
                    seen = []

                    def before(param):
                        seen.append(("before", param.method, param.thisObject, list(param.args)))

                    def after(param):
                        seen.append(("after", param.method, param.thisObject, param.getResult()))

                    outer = self.scope.instance.hook_method(local, before=before, after=after)
                    inner = self.scope.instance.hook_method(static, before=before, after=lambda param: (
                        param.setResult(changed), after(param)))
                    self.assertEqual(getattr(obj, instance_name)(), changed)
                    self.assertEqual(seen, [("before", local, obj, []), ("before", static, None, [owner]),
                                            ("after", static, None, changed), ("after", local, obj, changed)])
                    outer.unhook()
                    inner.unhook()

    def test_chat_id_instance_reads_its_peer_and_static_calls_through_an_instance_select_the_other_message(self):
        owner, other = message(channel=77), message(channel=88)
        obj, seen = messenger.MessageObject(0, owner), []
        with bridge.runtime.context(self.scope):
            method = messenger.MessageObject.getClass().getDeclaredMethod("getChatId", T + "Message")
            handle = self.scope.instance.hook_method(method, after=lambda param: (
                seen.append((param.thisObject, list(param.args), param.getResult())), param.setResult(99)))
            self.assertEqual(obj.getChatId(), 77)
            self.assertEqual(seen, [])
            self.assertEqual(obj.getChatId(other), 99)
            self.assertEqual(obj.getChatId(message=other), 99)
            self.assertEqual(seen, [(None, [other], 88), (None, [other], 88)])
            handle.unhook()
            for name, expected in (("getDialogId", -88), ("getPhoto", None), ("isPhoto", False)):
                with self.subTest(name=name):
                    method = messenger.MessageObject.getClass().getDeclaredMethod(name, T + "Message")
                    seen.clear()
                    handle = self.scope.instance.hook_method(method, before=lambda param: seen.append(list(param.args)))
                    self.assertEqual(getattr(obj, name)(other), expected)
                    self.assertEqual(seen, [[other]])
                    handle.unhook()

    def test_delegated_dialog_result_is_consumed_in_an_actual_send(self):
        owner = message()
        obj = messenger.MessageObject(0, owner)
        with bridge.runtime.context(self.scope):
            method = messenger.MessageObject.getClass().getDeclaredMethod("getDialogId", T + "Message")
            handle = self.scope.instance.hook_method(method, after=lambda param: param.setResult(42))
            client.send_text(obj.getDialogId(), "routed", account=0)
            handle.unhook()
        self.assertEqual(self.host.last("telegram.send_message")["params"]["peer"], 42)

    def test_round_video_delegates_once_until_its_represented_cache_is_reset(self):
        obj = messenger.MessageObject(0, message(document("video/mp4", video(round_message=True))))
        seen = []
        with bridge.runtime.context(self.scope):
            handles = self.hook(MO, "isRoundVideoMessage", before=lambda param: seen.append(list(param.args)))
            self.assertTrue(obj.isRoundVideo())
            self.assertTrue(obj.isRoundVideo())
            self.assertEqual((len(seen), obj.isRoundVideoCached), (1, 1))
            for handle in handles:
                handle.unhook()
            self.hook(MO, "isRoundVideoMessage", after=lambda param: param.setResult(False))
            self.assertTrue(obj.isRoundVideo())
            obj.isRoundVideoCached = 0
            self.assertFalse(obj.isRoundVideo())

    def test_missing_media_short_circuits_document_classification_hooks(self):
        owner = message()
        with bridge.runtime.context(self.scope):
            for name in ("Voice", "Music", "Video", "RoundVideo"):
                with self.subTest(name=name):
                    seen = []
                    handles = self.hook(MO, "is" + name + "Document", after=lambda param: (
                        seen.append(list(param.args)), param.setResult(True)))
                    self.assertFalse(getattr(messenger.MessageObject, "is" + name + "Message")(owner))
                    self.assertEqual(seen, [])
                    for handle in handles:
                        handle.unhook()

    def test_chat_editable_username_fallback_and_hook_result_are_consumed(self):
        chat = R.TL_channel()
        chat.username = "main"
        utils = messenger.ChatObject
        with bridge.runtime.context(self.scope):
            for usernames in (None, java_util.ArrayList()):
                chat.usernames = usernames
                self.assertEqual(utils.getPublicUsername(chat, True), "main")
            entry = R.TL_username()
            entry.username, entry.active, entry.editable = "active", True, False
            chat.usernames = java_util.ArrayList([None, entry])
            self.assertIsNone(utils.getPublicUsername(chat, True))
            entry.editable = True
            self.assertEqual(utils.getPublicUsername(chat, True), "active")
            chat.usernames.clear()
            method = utils.getClass().getDeclaredMethod("getPublicUsername", T + "Chat", "boolean")
            seen = []
            handle = self.scope.instance.hook_method(method, after=lambda param: (
                seen.append(param.getResult()), param.setResult("changed")))
            client.send_text(42, "https://t.me/" + utils.getPublicUsername(chat, True), account=0)
            handle.unhook()
            self.assertEqual(seen, ["main"])
        self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "https://t.me/changed")

    def test_music_metadata_flag_is_branch_specific_and_localized_branches_stay_explicit(self):
        empty = messenger.MessageObject(0, message())
        no_audio = messenger.MessageObject(0, message(document("application/octet-stream")))
        blank = messenger.MessageObject(0, message(document("audio/mpeg", audio(title="", performer=""))))
        voice = messenger.MessageObject(0, message(document("audio/ogg", audio(voice=True))))
        round_clip = messenger.MessageObject(0, message(document("video/mp4", video(round_message=True))))
        with bridge.runtime.context(self.scope):
            for obj in (empty, no_audio):
                self.assertEqual((obj.getMusicTitle(False), obj.getMusicAuthor(False)), ("Unknown title", "Unknown artist"))
            self.assertEqual((blank.getMusicTitle(False), blank.getMusicAuthor(False)), ("", ""))
            self.assertEqual((blank.getMusicTitle(True), blank.getMusicAuthor(True)), ("Unknown title", "Unknown artist"))
            self.assertEqual((voice.getMusicTitle(False), voice.getMusicAuthor(False)), (None, None))
            for call in (voice.getMusicTitle, voice.getMusicAuthor, round_clip.getMusicTitle,
                         lambda: round_clip.getMusicTitle(False), round_clip.getMusicAuthor):
                with self.subTest(call=call), self.assertRaises(bridge.UnsupportedAPI):
                    call()
            method = messenger.MessageObject.getClass().getDeclaredMethod("getMusicTitle", "boolean")
            seen = []
            handle = self.scope.instance.hook_method(method, after=lambda param: (
                seen.append((list(param.args), param.getResult())), param.setResult("selected")))
            client.send_text(42, empty.getMusicTitle(False), account=0)
            self.assertEqual(empty.getMusicTitle(), "selected")
            self.assertEqual(seen, [([False], "Unknown title"), ([True], "Unknown title")])
            handle.unhook()
        self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "selected")

    def test_join_null_delimiter_and_null_tokens_follow_each_android_overload(self):
        class JavaIterable(java_lang.Iterable):
            def iterator(self):
                return java_util.Iterator(["a", "b"])

        with bridge.runtime.context(self.scope):
            for parameter in ("[Ljava.lang.Object;", "java.lang.Iterable"):
                method = android_text.TextUtils.getClass().getDeclaredMethod("join", "java.lang.CharSequence", parameter)
                for tokens, expected in (([], ""), (["a"], "a"), (["a", "b"], "anullb"), ([None, "b"], "nullnullb")):
                    with self.subTest(parameter=parameter, tokens=tokens):
                        self.assertEqual(method.invoke(None, None, tokens), expected)
                with self.assertRaises(java_reflect.InvocationTargetException) as caught:
                    method.invoke(None, None, None)
                self.assertIsInstance(caught.exception.getCause(), java_lang.NullPointerException)
            self.assertEqual(android_text.TextUtils.join(None, []), "")
            self.assertEqual(android_text.TextUtils.join(None, ["a", "b"]), "anullb")
            delimiter = Sequence("\U0001f600")
            self.assertEqual(android_text.TextUtils.join(delimiter, JavaIterable()), "a\U0001f600b")
            self.assertEqual(delimiter.calls, [("length",), ("charAt", 0), ("charAt", 1)])
            delimiter.calls.clear()
            self.assertEqual(android_text.TextUtils.join(delimiter, []), "")
            self.assertEqual(delimiter.calls, [])
            with self.assertRaises(java_lang.NullPointerException):
                android_text.TextUtils.join(None, None)
            self.hook(TEXT, "join", before=lambda param: param.args.__setitem__(0, None))
            client.send_text(42, android_text.TextUtils.join("|", ["a", "b"]), account=0)
        self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "anullb")

    def test_file_name_empty_photo_and_document_delegation_feed_a_caller(self):
        photo_message = message()
        photo_message.media = R.TL_messageMediaPhoto()
        photo_message.media.photo = R.TL_photo()
        empty_photo = messenger.MessageObject(0, photo_message)
        song = document("audio/mpeg", audio(), name="song.mp3")
        obj = messenger.MessageObject(0, message(song))
        with bridge.runtime.context(self.scope):
            self.assertEqual(empty_photo.getFileName(), "")
            self.assertEqual(messenger.MessageObject.getFileName(photo_message), "")
            self.assertEqual(messenger.MessageObject.getFileName(photo_message.media), "")
            photo_message.media.photo.sizes.add(R.TL_photoSize())
            for value in (empty_photo, photo_message, photo_message.media):
                with self.subTest(value=type(value)), self.assertRaises(bridge.UnsupportedAPI):
                    messenger.MessageObject.getFileName(value)
            method = messenger.MessageObject.getClass().getDeclaredMethod("getFileName", T + "Document")
            seen = []
            handle = self.scope.instance.hook_method(method, after=lambda param: (
                seen.append(list(param.args)), param.setResult("selected.bin")))
            client.send_text(42, obj.getFileName(), account=0)
            self.assertEqual(seen, [[song]])
            handle.unhook()
        self.assertEqual(self.host.last("telegram.send_message")["params"]["message"], "selected.bin")

    def test_hooking_one_reflected_signature_leaves_the_other_join_overload_usable(self):
        with bridge.runtime.context(self.scope):
            method = android_text.TextUtils.getClass().getDeclaredMethod(
                "join", "java.lang.CharSequence", "java.lang.Iterable")
            handle = self.scope.instance.hook_method(method, after=lambda param: param.setResult("iterable only"))
            self.assertEqual(android_text.TextUtils.join("|", ["a", "b"]), "a|b")
            self.assertEqual(android_text.TextUtils.join("|", java_util.ArrayList(["a", "b"])), "iterable only")
            handle.unhook()
            self.assertEqual(android_text.TextUtils.join("|", java_util.ArrayList(["a", "b"])), "a|b")

    def test_python_convenience_arguments_do_not_invent_an_android_overload(self):
        seen = []
        size = R.TL_photoSize()
        size.w, size.h = 320, 320
        with bridge.runtime.context(self.scope):
            self.hook(TEXT, "join", before=lambda param: seen.append("join"))
            for tokens in ({"a": 1, "b": 2}, java_util.HashMap({"a": 1, "b": 2}), iter(["a", "b"])):
                self.assertEqual(android_text.TextUtils.join("|", tokens), "a|b")
            self.hook(M + "FileLoader", "getClosestPhotoSizeWithSize", before=lambda param: seen.append("closest"))
            self.assertIs(messenger.FileLoader.getClosestPhotoSizeWithSize([size], 320, False, None), size)
        self.assertEqual(seen, [])

    def test_message_instance_and_static_aliases_keep_receiver_and_arguments(self):
        owner = message(document("audio/mpeg", audio()))
        obj, seen = messenger.MessageObject(0, owner), []
        with bridge.runtime.context(self.scope):
            self.hook(MO, "getDialogId", after=lambda param: seen.append((param.thisObject, list(param.args), param.getResult())))
            self.assertEqual(obj.getDialogId(), -77)
            self.assertEqual(messenger.MessageObject.getDialogId(owner), -77)
            self.assertEqual(seen, [(None, [owner], -77), (obj, [], -77), (None, [owner], -77)])
            voices = []
            self.hook(MO, "isVoice", before=lambda param: voices.append("instance"))
            self.hook(MO, "isVoiceMessage", before=lambda param: voices.append("static"))
            self.assertFalse(obj.isVoice())
            self.assertFalse(messenger.MessageObject.isVoiceMessage(owner))
            self.assertEqual(voices, ["instance", "static", "static"])

    def test_media_classifier_result_is_consumed_by_message_helper(self):
        obj = messenger.MessageObject(0, message(document("audio/mpeg", audio())))
        with bridge.runtime.context(self.scope):
            self.assertTrue(obj.isMusic())
            self.hook(MO, "isMusicDocument", after=lambda param: param.setResult(False))
            self.assertFalse(obj.isMusic())

    def test_chat_predicate_result_changes_the_input_peer_passed_to_a_request(self):
        chat = R.TL_chatForbidden()
        chat.id, chat.title = 77, "Chat"
        self.host.peers[("chat", 77)] = chat.to_bridge()
        self.host.results["telegram.request"] = 7
        with bridge.runtime.context(self.scope):
            controller = messenger.MessagesController(0)
            self.assertIsInstance(controller.getInputPeer(-77), R.TL_inputPeerChat)
            self.hook(M + "ChatObject", "isChannel", after=lambda param: param.setResult(True))
            request = R.TL_messages_getHistory()
            request.peer = controller.getInputPeer(-77)
            client.send_request(request, lambda *_: None, account=0)
        sent = tl.from_bridge(self.host.last("telegram.request")["request"], R.TL_messages_getHistory).peer
        self.assertIsInstance(sent, R.TL_inputPeerChannel)
        self.assertEqual((sent.channel_id, sent.access_hash), (77, 0))

    def test_file_name_result_is_the_key_of_an_actual_sdk_download(self):
        song = document("audio/mpeg", audio(), name="song.mp3")
        song.file_reference = b""
        with bridge.runtime.context(self.scope):
            self.hook(M + "FileLoader", "getDocumentFileName", after=lambda param: param.setResult("renamed.ogg"))
            loader = messenger.FileLoader(0)
            loader.loadFile(song, None, 1, 0)
            self.assertTrue(loader.isLoadingFile("2_9.ogg"))
            self.assertFalse(loader.isLoadingFile("2_9.mp3"))
        self.assertEqual(self.host.last("telegram.files.load")["target"], song.to_bridge())

    def test_skip_and_throwables_are_returned_to_the_helper_caller(self):
        empty = messenger.MessageObject(0, message())
        voice = messenger.MessageObject(0, message(document("audio/ogg", audio(voice=True))))
        seen = []
        with bridge.runtime.context(self.scope):
            handles = self.hook(MO, "getMusicTitle", after=lambda param: (
                seen.append(param.getThrowable()), param.setResult("Recovered")))
            self.assertEqual(voice.getMusicTitle(), "Recovered")
            self.assertIsInstance(seen[0], bridge.UnsupportedAPI)
            for handle in handles:
                handle.unhook()
            self.hook(MO, "getMusicTitle", before=lambda param: param.setResult("Skipped"))
            self.assertEqual(voice.getMusicTitle(), "Skipped")
            failure = ValueError("caller-visible")
            self.hook(MO, "getId", before=lambda param: param.setThrowable(failure))
            with self.assertRaises(ValueError) as caught:
                empty.getId()
            self.assertIs(caught.exception, failure)

    def test_defaults_keywords_idempotence_and_host_member_capture(self):
        obj = messenger.MessageObject(0, message(document("audio/mpeg", audio(title="Song"))))
        seen = []
        with bridge.runtime.context(self.scope), mock.patch.object(xposed, "method_of", side_effect=lambda target: target):
            original = messenger.MessageObject.getMusicTitle
            helpers.install(messenger.CLASSES)
            helpers.install(messenger.CLASSES)
            self.assertIs(messenger.MessageObject.getMusicTitle, original)
            self.hook(MO, "getMusicTitle", before=lambda param: seen.append(param.method.parameters))
            self.assertEqual((obj.getMusicTitle(), obj.getMusicTitle(unknown=False)), ("Song", "Song"))
            self.assertEqual(seen, [(), ("boolean",), ("boolean",)])
            self.hook(TEXT, "join", after=lambda param: param.setResult("captured"))
            self.assertEqual(android_text.HOST_MEMBERS[TEXT]["join"](",", ["a"]), "captured")

    def test_unhook_unload_and_other_plugin_leave_local_originals_usable(self):
        other = self.load("other")
        with bridge.runtime.context(self.scope):
            handles = self.hook(TEXT, "join", before=lambda param: param.setResult("owned"))
            self.assertEqual(android_text.TextUtils.join(",", ["a", "b"]), "owned")
            for handle in handles:
                handle.unhook()
            self.assertEqual(android_text.TextUtils.join(",", ["a", "b"]), "a,b")
            self.hook(TEXT, "join", before=lambda param: param.setResult("owned"))
        with bridge.runtime.context(other):
            self.assertEqual(android_text.TextUtils.join(",", ["a", "b"]), "a,b")
        bridge.unload_plugin(self.scope.plugin_id)
        with bridge.runtime.context(self.load()):
            self.assertEqual(android_text.TextUtils.join(",", ["a", "b"]), "a,b")
        self.assertEqual(android_text.TextUtils.join(",", ["a", "b"]), "a,b")

    def test_host_snapshots_do_not_fire_or_bypass_the_existing_local_argument_guard(self):
        seen = []
        with bridge.runtime.context(self.scope):
            for owner, name, kind in (("ChatObject", "areTabsEnabled", "Chat"),
                                      ("UserObject", "isUserSelf", "User")):
                with self.subTest(owner=owner, name=name):
                    self.hook(M + owner, name, before=lambda param: (seen.append(1), param.setResult(True)))
                    host_value = bridge.RemoteObject(bridge.runtime, self.scope, kind.lower(), T + kind)
                    with self.assertRaises(bridge.UnsupportedAPI):
                        getattr(getattr(messenger, owner), name)(host_value)
        self.assertEqual(seen, [])

    def test_player_facade_uses_complete_snapshots_and_checks_account_identity(self):
        from test_xposed_player import message as player_message, state

        self.host.results["telegram.player"] = state()
        with bridge.runtime.context(self.scope):
            controller = messenger.MediaController()
            playing = controller.getPlayingMessageObject()
            self.assertEqual((playing.currentAccount, playing.getMusicTitle(), playing.getMusicAuthor(),
                              playing.getDuration(), playing.getDocument().id, playing.audioProgressSec),
                             (2, "Track title", "Artist", 123, 1234567890123456789, 61))
            self.assertTrue(controller.isPlayingMessage(playing))
            self.assertEqual(controller.getProgressMs(playing), 61500)
            other_account = messenger.MessageObject(1, player_message())
            self.assertFalse(controller.isPlayingMessage(other_account))
            self.assertFalse(controller.pauseMessage(other_account))
            self.assertEqual(controller.getProgressMs(other_account), -1)
            self.host.results["telegram.player"] = state(position_ms=True)
            with self.assertRaises(bridge.ProtocolError):
                controller.getPlayingMessageObject()
        self.assertTrue(all(arguments["action"] == "state" for name, arguments in self.host.calls
                            if name == "telegram.player"))


if __name__ == "__main__":
    unittest.main()
