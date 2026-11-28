"""Members the false-pass audit found unserved: ``Resources.getIdentifier``, ``Activity.isFinishing``/``isDestroyed``
and a request sent without a callable delegate.

The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import unittest

from pymembers_fixtures import CONTEXT, RESOURCES, HostCase, entry
import ayu_bridge as bridge
import client_utils as client
import test_telegram_host as telegram
from _ayu_javalib import android_compose, java_lang, java_reflect, telegram_messenger
from _ayu_javalib import telegram_tl as tl

PACKAGE = android_compose.PACKAGE_NAME
MAPPED = {("drawable", "msg_info"), ("drawable", "msg_translate"), ("raw", "info")}


class IdentifierTests(HostCase):
    def setUp(self):
        HostCase.setUp(self)
        self.declare(RESOURCES, table=entry(methods=["getClass", "getConfiguration"]))
        self.operations("resources.resolve")
        self.asked = []
        perform = self.host.perform

        def resolving(request):
            if request["operation"] == "resources.resolve":
                arguments = request["arguments"]
                self.asked.append((arguments["resource"], arguments["name"]))
                return (arguments["resource"], arguments["name"]) in MAPPED
            return perform(request)

        self.host.perform = resolving

    def test_a_name_the_host_maps_is_its_resource_id_and_any_other_is_zero(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            resources = self.reference(RESOURCES, "resources")
            found = resources.getIdentifier("msg_info", "drawable", PACKAGE)
            # The id R.drawable.msg_info would be: a nonzero int that reaches the host by name.
            self.assertIsInstance(found, telegram_messenger.ResourceId)
            self.assertTrue(found != 0 and int(found) > 0)
            self.assertEqual(found, telegram_messenger.R.drawable.msg_info)
            self.assertEqual(bridge.runtime.encode(found), {"resource": "drawable", "name": "msg_info"})
            self.assertEqual(resources.getIdentifier("info", "raw", PACKAGE), telegram_messenger.R.raw.info)
            for name, kind, package in (("ic_fullscreen_white", "drawable", PACKAGE), ("msg_info", "string", PACKAGE),
                                        ("status_bar_height", "dimen", "android"), ("msg_info", "drawable", "org.example"),
                                        ("msg_info", "drawable", None), ("msg_info", None, PACKAGE), ("no such", "drawable", PACKAGE),
                                        ("", "drawable", PACKAGE), ("msg.info", "drawable", PACKAGE)):
                with self.subTest(name=name, kind=kind, package=package):
                    found = resources.getIdentifier(name, kind, package)
                    self.assertTrue(type(found) is int and found == 0)
            # Only a well-formed name of the application's own package is looked up.
            self.assertEqual(self.asked, [("drawable", "msg_info"), ("raw", "info"), ("drawable", "ic_fullscreen_white"), ("string", "msg_info")])

    def test_qualified_names_numbers_and_wrong_calls_follow_android(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            resources = self.reference(RESOURCES, "resources")
            expected = telegram_messenger.R.drawable.msg_translate
            self.assertEqual(resources.getIdentifier(PACKAGE + ":drawable/msg_translate", None, None), expected)
            self.assertEqual(resources.getIdentifier("drawable/msg_translate", "string", PACKAGE), expected)
            self.assertEqual(resources.getIdentifier("android:drawable/msg_translate", None, PACKAGE), 0)
            self.assertEqual(resources.getIdentifier("2131230890", "drawable", PACKAGE), 2131230890)
            with self.assertRaises(Exception) as raised:
                resources.getIdentifier(None, "drawable", PACKAGE)
            self.assertEqual(type(raised.exception).__name__, "NullPointerException")
            for arguments in (("msg_info",), ("msg_info", "drawable"), ("msg_info", 1, PACKAGE), (5, "drawable", PACKAGE)):
                with self.subTest(arguments=arguments), self.assertRaises(TypeError):
                    resources.getIdentifier(*arguments)

    def test_without_the_resolver_the_member_is_absent_and_reported(self):
        self.operations(remove=["resources.resolve"])
        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertFalse(hasattr(self.reference(RESOURCES, "resources"), "getIdentifier"))

    def test_preflight_accepts_the_lookup(self):
        self.declare_application()
        body = ("    def icon(self, activity):\n"
                "        resources = activity.getResources()\n"
                "        return resources.getIdentifier('msg_info', 'drawable', activity.getPackageName())\n")
        self.assertEqual(self.blockers(body=body), [])


class ActivityStateTests(HostCase):
    def test_the_activity_is_neither_finishing_nor_destroyed(self):
        self.declare(CONTEXT, table=entry(methods=["getClass", "getResources"]))
        scope = self.load()
        with bridge.runtime.context(scope):
            activity = self.reference(CONTEXT, "context")
            self.assertIs(activity.isFinishing(), False)
            self.assertIs(activity.isDestroyed(), False)
            self.assertTrue(not activity.isFinishing() and not activity.isDestroyed())
            with self.assertRaises(TypeError):
                activity.isFinishing(True)
            self.assertEqual(self.host_requests(), [])
        # Outside a live plugin generation there is no activity to ask about.
        with self.assertRaises(bridge.BridgeError):
            android_compose._is_finishing()

    def test_a_host_that_answers_them_is_asked(self):
        self.declare(CONTEXT, {"isFinishing": lambda target, args: True}, entry(methods=["isFinishing"]))
        scope = self.load()
        with bridge.runtime.context(scope):
            self.assertIs(self.reference(CONTEXT, "context").isFinishing(), True)

    def test_preflight_accepts_the_liveness_guard(self):
        self.declare(CONTEXT, table=entry(methods=["getClass", "getResources"]))
        body = ("    def alive(self, activity):\n"
                "        return activity is not None and not activity.isFinishing() and not activity.isDestroyed()\n")
        self.assertEqual(self.blockers(body=body), [])


class ClipboardReadTests(HostCase):
    def setUp(self):
        HostCase.setUp(self)
        self.pasteboard, self.asked = "copied text", []
        perform = self.host.perform

        def reading(request):
            arguments = request["arguments"]
            if request["operation"] == "client.call" and arguments["name"] == "read_clipboard":
                self.asked.append(arguments["kwargs"])
                return {"text": self.pasteboard is not None if arguments["kwargs"]["peek"] else self.pasteboard}
            return perform(request)

        self.host.perform = reading

    def test_the_clip_is_the_pasteboards_text(self):
        self.declare(CONTEXT, table=entry(methods=["getClass", "getResources"]))
        scope = self.load(imports="from android.content import Context\n")
        with bridge.runtime.context(scope):
            manager = self.reference(CONTEXT, "context").getSystemService(scope.module.Context.CLIPBOARD_SERVICE)
            self.assertIsInstance(manager, android_compose.ClipboardManager)
            # The shape plugins use: getPrimaryClip, getItemCount, getItemAt(0).getText()/coerceToText(context).
            clip = manager.getPrimaryClip()
            self.assertEqual((clip.getItemCount(), clip.getItemAt(0).getText(), str(clip.getItemAt(0).coerceToText(None))),
                             (1, "copied text", "copied text"))
            self.assertEqual(clip.getDescription().getMimeType(0), "text/plain")
            self.assertEqual(manager.getText(), "copied text")
            self.assertEqual(self.asked, [{"peek": False}, {"peek": False}])
            # Asking whether there is a clip does not read it.
            del self.asked[:]
            self.assertEqual((manager.hasPrimaryClip(), manager.hasText(), manager.getPrimaryClipDescription().hasMimeType("text/plain")),
                             (True, True, True))
            self.assertEqual(self.asked, [{"peek": True}] * 3)
            self.pasteboard = None
            self.assertEqual((manager.getPrimaryClip(), manager.getText(), manager.hasPrimaryClip(), manager.getPrimaryClipDescription()),
                             (None, None, False, None))
            with self.assertRaises(TypeError):
                manager.getPrimaryClip(1)
            for refused in (manager.clearPrimaryClip, lambda: manager.addPrimaryClipChangedListener(None)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    refused()

    def test_a_host_answer_of_the_wrong_shape_is_a_protocol_error(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            manager = android_compose.ClipboardManager._instance()
            self.pasteboard = 5
            with self.assertRaises(bridge.ProtocolError):
                manager.getPrimaryClip()

    def test_preflight_accepts_reading_the_clipboard(self):
        self.declare(CONTEXT, table=entry(methods=["getClass", "getResources"]))
        body = ("    def paste(self, context):\n"
                "        manager = context.getSystemService(Context.CLIPBOARD_SERVICE)\n"
                "        clip = manager.getPrimaryClip()\n"
                "        return '' if clip is None or clip.getItemCount() == 0 else str(clip.getItemAt(0).coerceToText(context))\n")
        self.assertEqual(self.blockers("from android.content import Context\n", body), [])


class ConstructorTests(HostCase):
    def test_a_local_class_is_built_through_its_no_argument_constructor(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            entity = tl.TLRPC.TL_messageEntityTextUrl()
            entity.offset, entity.length, entity.url = 4, 2, "https://example.org"
            constructor = entity.getClass().getConstructor()
            copy = constructor.newInstance()
            # A new, empty object of the same class, as plugins copy entities.
            self.assertIs(type(copy), tl.TLRPC.TL_messageEntityTextUrl)
            self.assertIsNot(copy, entity)
            self.assertEqual((copy.offset, copy.length), (0, 0))
            self.assertEqual((constructor.getParameterCount(), constructor.getParameterTypes(), constructor.getDeclaringClass().getName(),
                              constructor.toString()),
                             (0, [], "org.telegram.tgnet.TLRPC$TL_messageEntityTextUrl",
                              "public org.telegram.tgnet.TLRPC$TL_messageEntityTextUrl()"))
            self.assertEqual(entity.getClass().getDeclaredConstructor(), constructor)
            with self.assertRaises(ValueError):
                constructor.newInstance(1)
            # Which parameter types a class takes is not modelled: asking is refused, not guessed.
            with self.assertRaises(bridge.UnsupportedAPI):
                entity.getClass().getConstructor(java_lang.Class._of("int"))
            with self.assertRaises(java_lang.NoSuchMethodException):
                java_lang.Class._of("int").getConstructor()
            with self.assertRaises(bridge.UnsupportedAPI):
                java_reflect.Constructor()

    def test_preflight_accepts_the_copy(self):
        body = ("    def copy(self, entity):\n"
                "        fresh = entity.getClass().getConstructor().newInstance()\n"
                "        fresh.offset = entity.offset\n"
                "        return fresh\n")
        self.assertEqual(self.blockers(body=body), [])


class RequestWithoutDelegateTests(telegram.TelegramCase):
    def logged(self):
        return [item["arguments"]["message"] for item in self.host.requests if item["operation"] == "log.write"]

    def test_the_request_is_sent_and_the_missing_delegate_is_what_android_makes_of_it(self):
        scope = self.load()
        self.host.results["telegram.request"] = 11
        for delegate, expected in (((), ["RequestDelegate callback failed"]), ("callback", ["RequestDelegate callback failed"]), (None, [])):
            with self.subTest(delegate=delegate):
                before = len(self.logged())
                with bridge.runtime.context(scope):
                    request = tl.TLRPC.TL_help_getConfig()
                    self.assertEqual(client.send_request(request, delegate), 11)
                    self.assertEqual(client.get_client(0).send_request(request, delegate), 11)
                sent = self.host.last("telegram.request")
                # The response arrives; nothing is raised into the plugin's record.
                self.fire(scope, sent["callback"], tl.TLRPC.TL_boolTrue().to_bridge(), None)
                self.assertEqual(self.logged()[before:], expected)


if __name__ == "__main__":
    unittest.main()
