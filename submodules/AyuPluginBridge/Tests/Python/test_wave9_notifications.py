"""Android notifications against a synthetic host: channels, builders and ``NotificationManager`` over ``notifications.*``."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
import _ayu_operations as operations
from _ayu_javalib import android_compose, android_intents, android_notifications as notifications
from _ayu_javalib.java_lang import IllegalArgumentException, NullPointerException

OPERATIONS = list(notifications.OPERATIONS)
Pending = notifications.PendingIntent


class NotificationCase(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        # Channels are kept in the plugin's storage: the application container is a temporary directory.
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        variables = patch.dict(os.environ, {"HOME": self.home.name})
        variables.start()
        self.addCleanup(variables.stop)
        self.host.capabilities["operations"] += OPERATIONS
        self.host.capabilities["classes"] += ["android.content.Context", "org.telegram.messenger.ApplicationLoader"]
        self.calls, self.enabled = [], True
        perform = self.host.perform

        def answering(request):
            operation, arguments = request["operation"], request["arguments"]
            if operation not in OPERATIONS:
                return perform(request)
            self.calls.append((operation.rpartition(".")[2], arguments))
            return self.enabled if operation == "notifications.enabled" else None
        self.host.perform = answering

    def context(self):
        return bridge.runtime.decode({"$handle": "context", "$class": "android.content.Context"})

    def taken(self):
        calls, self.calls[:] = list(self.calls), []
        return calls


class NotificationTests(NotificationCase):
    IMPORTS = ("from java import jclass\nfrom android.content import Context\n"
               "from android.app import NotificationManager, NotificationChannel, Notification, PendingIntent\n"
               "from androidx.core.app import NotificationCompat\n")

    def test_a_reminder_flow_posts_the_big_text_on_its_channel_and_cancels_by_id(self):
        scope = self.load(imports=self.IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            context = self.context()
            self.assertEqual(module.Context.NOTIFICATION_SERVICE, "notification")
            manager = context.getSystemService(context.NOTIFICATION_SERVICE)
            self.assertIsInstance(manager, module.NotificationManager)
            self.assertIs(context.getSystemService("notification"), manager)
            self.assertIsNone(manager.getNotificationChannel("alerts"))
            channel = module.NotificationChannel("alerts", "Alerts", module.NotificationManager.IMPORTANCE_HIGH)
            channel.setDescription("About things")
            channel.enableVibration(True)
            manager.createNotificationChannel(channel)
            # The system's copy: what the plugin does to its own object afterwards changes nothing.
            channel.setDescription("Changed")
            channel = manager.getNotificationChannel("alerts")
            self.assertIsNot(manager.getNotificationChannel("alerts"), channel)
            self.assertEqual((channel.getId(), channel.getName(), channel.getImportance(), channel.getDescription(), channel.shouldVibrate()),
                             ("alerts", "Alerts", 4, "About things", True))
            info = context.getApplicationInfo()
            self.assertEqual((type(info.icon), info.packageName), (int, context.getPackageName()))
            builder = module.NotificationCompat.Builder(context, "alerts")
            self.assertIs(builder.setSmallIcon(info.icon), builder)
            builder.setContentTitle("Title").setContentText("short").setPriority(1).setAutoCancel(True).setDefaults(-1)
            builder.setStyle(module.NotificationCompat.BigTextStyle().bigText("the whole text"))
            launch = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName())
            pending = module.PendingIntent.getActivity(context, 7, launch, Pending.FLAG_UPDATE_CURRENT | Pending.FLAG_IMMUTABLE)
            self.assertIsInstance(pending, module.PendingIntent)
            builder.setContentIntent(pending)
            self.assertEqual(self.taken(), [])
            built = builder.build()
            self.assertIsInstance(built, module.Notification)
            self.assertEqual((built.flags, built.priority, built.defaults, built.getChannelId()), (16, 1, -1, "alerts"))
            manager.notify(9001, built)
            manager.notify("tagged", 2, module.Notification.Builder(context, "alerts").setSmallIcon(17).setContentText("x").setSubText("sub").setGroup("g").build())
            manager.cancel(9001)
            manager.cancel("tagged", 2)
            manager.cancelAll()
            self.assertEqual(self.taken(), [
                ("post", {"id": 9001, "tag": None, "title": "Title", "text": "the whole text", "subtitle": None, "group": None, "sound": True}),
                ("post", {"id": 2, "tag": "tagged", "title": "", "text": "x", "subtitle": "sub", "group": "g", "sound": True}),
                ("cancel", {"id": 9001, "tag": None}), ("cancel", {"id": 2, "tag": "tagged"}), ("cancel_all", {})])
            self.assertIs(manager.areNotificationsEnabled(), True)
            self.enabled = False
            self.assertIs(manager.areNotificationsEnabled(), False)
            self.enabled = "yes"
            with self.assertRaises(bridge.ProtocolError):
                manager.areNotificationsEnabled()

    def test_the_channel_decides_as_on_android_8(self):
        scope = self.load(imports=self.IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            context, manager = self.context(), android_compose._system_service("notification")

            def post(channel_id, silent=False):
                builder = module.NotificationCompat.Builder(context, channel_id).setSmallIcon(17).setContentTitle("t" * 2000).setSilent(silent)
                manager.notify(1, builder.build())
                return self.taken()
            # No channel, a channel that does not exist, a blocked one: Android drops the notification.
            manager.notify(1, module.NotificationCompat.Builder(context).setSmallIcon(17).setContentTitle("t").build())
            self.assertEqual(self.taken() + post("none"), [])
            for name, importance in (("blocked", 0), ("low", 2), ("default", 3), ("quiet", 4)):
                channel = module.NotificationChannel(name, name, importance)
                if name == "quiet":
                    channel.setSound(None, None)
                manager.createNotificationChannel(channel)
            self.assertEqual(post("blocked"), [])
            # Without a small icon Android does not show the notification; 0 is no icon.
            for unset in (module.NotificationCompat.Builder(context, "default"), module.Notification.Builder(context, "default").setSmallIcon(0)):
                manager.notify(1, unset.setContentTitle("t").build())
            self.assertEqual(self.taken(), [])
            (_, low), = post("low")
            self.assertEqual((low["sound"], len(low["title"])), (False, 1024))
            self.assertEqual([post(name, silent)[0][1]["sound"] for name, silent in (("default", False), ("default", True), ("quiet", False))],
                             [True, False, False])
            # An existing channel keeps its importance; only its name and description follow.
            again = module.NotificationChannel("low", "Renamed", 4)
            manager.createNotificationChannel(again)
            self.assertEqual((manager.getNotificationChannel("low").getName(), manager.getNotificationChannel("low").getImportance()), ("Renamed", 2))
            manager.createNotificationChannel(module.NotificationChannel("default", "default", 1))
            self.assertEqual(post("default")[0][1]["sound"], False)
            self.assertEqual(len(manager.getNotificationChannels()), 4)
            manager.deleteNotificationChannel("low")
            self.assertEqual(post("low"), [])
            with self.assertRaises(IllegalArgumentException):
                manager.createNotificationChannel(module.NotificationChannel("bad", "bad", 9))
            with self.assertRaises(NullPointerException):
                manager.createNotificationChannel(None)
            with self.assertRaises(TypeError):
                manager.notify(1 << 40, module.NotificationCompat.Builder(context, "default").build())
            with self.assertRaises(bridge.UnsupportedAPI):
                module.NotificationManager()
            for name in ("getActiveNotifications", "notifyAsPackage", "setInterruptionFilter"):
                self.assertFalse(hasattr(manager, name), name)
            for name in ("addAction", "setLargeIcon", "setProgress", "setOngoing", "setCustomContentView"):
                self.assertFalse(hasattr(module.NotificationCompat.Builder, name), name)

    def test_a_channel_made_in_an_earlier_run_is_still_there(self):
        scope = self.load(imports=self.IMPORTS)
        with bridge.runtime.context(scope):
            manager = android_compose._system_service("notification")
            first = scope.module.NotificationChannel("kept", "Kept", 3)
            first.setDescription("d")
            first.enableLights(True)
            manager.createNotificationChannels([first, scope.module.NotificationChannel("gone", "Gone", 4)])
            manager.deleteNotificationChannel("gone")
        other = self.load("other", imports=self.IMPORTS)
        with bridge.runtime.context(other):
            self.assertEqual(android_compose._system_service("notification").getNotificationChannels(), [])
        bridge.unload_plugin("sample")
        scope = self.load(imports=self.IMPORTS)
        with bridge.runtime.context(scope):
            manager = android_compose._system_service("notification")
            self.assertEqual([channel.getId() for channel in manager.getNotificationChannels()], ["kept"])
            kept = manager.getNotificationChannel("kept")
            self.assertEqual((kept.getName(), kept.getImportance(), kept.getDescription(), kept.shouldShowLights(), kept.shouldVibrate()),
                             ("Kept", 3, "d", True, False))
            manager.notify(5, scope.module.Notification.Builder(self.context(), "kept").setSmallIcon(17).setContentTitle("t").build())
            self.assertEqual([name for name, _ in self.taken()], ["post"])
            # A file that is not a list of channels is no channels.
            path = notifications.NotificationManager._channels_file()
        bridge.unload_plugin("sample")
        Path(path).write_text('[{"_id": 1}, "x"]', encoding="utf-8")
        scope = self.load(imports=self.IMPORTS)
        with bridge.runtime.context(scope):
            self.assertEqual(android_compose._system_service("notification").getNotificationChannels(), [])

    def test_a_pending_intent_follows_android_12_and_opens_only_the_application(self):
        scope = self.load(imports=self.IMPORTS)
        module = scope.module
        with bridge.runtime.context(scope):
            context = self.context()
            launch = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName())
            # Neither mutability flag: an error for an application that targets Android 12.
            for flags in (0, Pending.FLAG_UPDATE_CURRENT, Pending.FLAG_UPDATE_CURRENT | Pending.FLAG_NO_CREATE, Pending.FLAG_IMMUTABLE | Pending.FLAG_MUTABLE):
                with self.assertRaises(IllegalArgumentException):
                    module.PendingIntent.getActivity(context, 1, launch, flags)
            self.assertIsNone(module.PendingIntent.getActivity(context, 1, launch, Pending.FLAG_NO_CREATE | Pending.FLAG_IMMUTABLE))
            made = module.PendingIntent.getActivity(context, 1, launch, Pending.FLAG_IMMUTABLE)
            self.assertTrue(made.isImmutable())
            self.assertIsNotNone(module.PendingIntent.getActivity(context, 1, launch, Pending.FLAG_NO_CREATE | Pending.FLAG_MUTABLE))
            made.cancel()
            self.assertIsNone(module.PendingIntent.getActivity(context, 1, launch, Pending.FLAG_NO_CREATE | Pending.FLAG_IMMUTABLE))
            with self.assertRaises(NullPointerException):
                module.PendingIntent.getActivity(context, 1, None, Pending.FLAG_IMMUTABLE)
            with self.assertRaises(bridge.UnsupportedAPI):
                module.PendingIntent.getActivity(context, 1, android_intents.Intent(android_intents.Intent.ACTION_VIEW), Pending.FLAG_IMMUTABLE)
            for name in ("getBroadcast", "getService", "getActivities", "send"):
                self.assertFalse(hasattr(module.PendingIntent, name), name)


class NotificationPreflightTests(NotificationCase):
    IMPORTS = "from java import jclass\nfrom org.telegram.messenger import ApplicationLoader\n"
    BODY = ("    def on_plugin_load(self):\n"
            "        ctx = ApplicationLoader.applicationContext\n"
            "        nm = ctx.getSystemService(ctx.NOTIFICATION_SERVICE)\n"
            "        NotificationManager = jclass('android.app.NotificationManager')\n"
            "        NotificationChannel = jclass('android.app.NotificationChannel')\n"
            "        nm.createNotificationChannel(NotificationChannel('c', 'C', NotificationManager.IMPORTANCE_HIGH))\n"
            "        NotificationCompat = jclass('androidx.core.app.NotificationCompat')\n"
            "        PendingIntent = jclass('android.app.PendingIntent')\n"
            "        b = NotificationCompat.Builder(ctx, 'c')\n"
            "        b.setSmallIcon(ctx.getApplicationInfo().icon)\n"
            "        b.setStyle(NotificationCompat.BigTextStyle().bigText('text'))\n"
            "        b.setContentIntent(PendingIntent.getActivity(ctx, 1, ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName()), 0x04000000))\n"
            "        ctx.getSystemService(ctx.NOTIFICATION_SERVICE).notify(1, b.build())\n{}")

    def blockers(self, extra=""):
        text = harness.source("notes", imports=self.IMPORTS, body=self.BODY.format(extra))
        return sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_the_classes_and_the_service_need_the_notification_operations(self):
        self.assertEqual(self.blockers(), [])
        self.assertEqual(self.blockers("        jclass('android.app.PendingIntent').getBroadcast(ctx, 1, None, 0)\n"),
                         [("MEMBER", "android.app.PendingIntent.getBroadcast")])
        self.host.capabilities["operations"].remove("notifications.post")
        self.assertEqual(self.blockers(), [
            ("CLASS", "android.app.NotificationChannel"), ("CLASS", "android.app.NotificationManager"), ("CLASS", "android.app.PendingIntent"),
            ("CLASS", "androidx.core.app.NotificationCompat"), ("OPERATION", "notifications.post (getSystemService(notification))")])
        self.assertEqual(javalib.missing_operations("android.app.NotificationManager", []), tuple(OPERATIONS))

    def test_saving_the_user_config_has_nothing_to_write(self):
        self.host.capabilities["classes"] += ["org.telegram.messenger.UserConfig"]
        text = harness.source("saver", imports="from org.telegram.messenger import UserConfig\n",
                              body="    def on_plugin_load(self):\n        UserConfig.getInstance(0).saveConfig(True)\n")
        self.assertNotIn(("MEMBER", "org.telegram.messenger.UserConfig.saveConfig"),
                         [(entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"]])
        from _ayu_javalib import telegram_messenger
        save = telegram_messenger.HOST_MEMBERS["org.telegram.messenger.UserConfig"]["saveConfig"]
        with bridge.runtime.context(self.load()):
            self.assertIsNone(save(True))
            for arguments in ((), (1,), (True, None)):
                with self.assertRaises(TypeError):
                    save(*arguments)

    def test_the_service_request_is_a_requirement_of_the_notification_operations(self):
        self.assertEqual(operations.NOTIFICATIONS, (tuple(OPERATIONS),))
        self.assertIs(operations.SERVICES["getSystemService(notification)"], operations.NOTIFICATIONS)
        self.assertIn("notification", android_compose.GATED_SERVICES)
        with bridge.runtime.context(self.load()):
            bridge.runtime.capabilities["operations"].remove("notifications.cancel")
            with self.assertRaises(bridge.UnsupportedAPI):
                android_compose._system_service("notification")


class NotificationWiringTests(unittest.TestCase):
    """The Swift side serves exactly the operations the classes need, on every layer a call passes."""

    def test_the_host_declares_and_routes_the_notification_operations(self):
        root = Path(__file__).resolve().parents[2]
        names = ", ".join(f'"{name}"' for name in OPERATIONS)
        provider = (root / "Integration/AyuPluginNotifications.swift").read_text(encoding="utf-8")
        self.assertIn(f"public static let operations = [{names}]", provider)
        self.assertIn(f"static let maximumTextLength = {notifications._MAX_TEXT}\n", provider)
        self.assertIn(f"static let maximumNameLength = {notifications._MAX_NAME}\n", provider)
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn(f"             {names},\n", host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.notifications.capabilities ", composite)
        self.assertIn('if operation.hasPrefix("notifications.") { return try self.notifications.prepareCall(', composite)
        # A posted notification outlives its plugin, as on Android.
        self.assertNotIn("self.notifications.detach", composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        for name in OPERATIONS:
            self.assertIn("| `" + name + "` |", contract)
        # The application's notification delegate shows a plugin's notification in the foreground and leaves its tap alone.
        delegate = (root.parent / "TelegramUI/Sources/AppDelegate.swift").read_text(encoding="utf-8")
        self.assertIn('public static let userInfoKey = "ayuPluginNotification"', provider)
        self.assertEqual(delegate.count('userInfo["ayuPluginNotification"] != nil {'), 2)
        self.assertIn('''        if notification.request.content.userInfo["ayuPluginNotification"] != nil {
            completionHandler([.banner, .list, .sound])
            return
''', delegate)
        self.assertIn("static let maximumActive = 50\n", provider)


if __name__ == "__main__":
    unittest.main()
