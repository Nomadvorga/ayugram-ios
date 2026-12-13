"""File-load events of the account NotificationCenter and ``FileLoader.isLoadingFile`` (synthetic host)."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import ayu_bridge as bridge
import client_utils as client
import test_bridge as harness
import test_sdkport_ui as sdk_ui
from test_telegram_host import R, TelegramCase
from _ayu_javalib import android_util, telegram_events as events

CENTER = "org.telegram.messenger.NotificationCenter"
PROGRESS, LOADED, FAILED = 141, 142, 143


class Observer:
    def __init__(self):
        self.seen = []

    def didReceivedNotification(self, id, account, args):
        self.seen.append((id, account, args))


def music(identifier=9):
    document = R.TL_document()
    document.id, document.dc_id, document.mime_type, document.file_reference = identifier, 2, "audio/mpeg", b""
    name = R.TL_documentAttributeFilename()
    name.file_name = "track.mp3"
    document.attributes.add(name)
    return document


class FileEventTests(TelegramCase):
    def setUp(self):
        super().setUp()
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.path = os.path.join(self.folder.name, "store-file")
        self.host.results["telegram.files.path"] = self.path
        self.host.capabilities["classes"].append(CENTER)
        self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][CENTER] = {
            "constructor": False, "fields": [], "writable_fields": [], "methods": ["addObserver", "removeObserver"],
            "results": {"getGlobalInstance": CENTER}, "static_fields": ["activeAccountChanged"],
            "static_methods": ["getGlobalInstance"]}
        self.scope = self.load()

    def timers(self):
        return [item["arguments"] for item in self.host.requests if item["operation"] == "scheduler.schedule"]

    def tick(self):
        result = self.fire(self.scope, self.timers()[-1]["callback"])
        self.assertFalse(isinstance(result, dict) and result.get("error"), result)

    def observe(self, account=2):
        observer = Observer()
        center = events._get_instance(account)
        for event in (PROGRESS, LOADED, FAILED):
            center.addObserver(observer, event)
        return observer

    def test_ids_are_androids(self):
        self.assertEqual({key: value for key, value in events.HOST_MEMBERS[CENTER].items() if key != "getInstance"},
                         {"updateInterfaces": 3, "dialogsNeedReload": 4, "dialogsUnreadCounterChanged": 147, "fileLoadProgressChanged": 141, "fileLoaded": 142,
                          "fileLoadFailed": 143, "recentDocumentsDidLoad": 87})

    def statuses(self):
        return [arguments for name, arguments in self.host.calls if name == "telegram.files.load" and "status" in arguments]

    def test_a_failure_the_host_reports_is_raised_with_reason_zero(self):
        document = music()
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            loader.loadFile(document, None, 1, 0)
        self.host.results["telegram.files.load"] = {"state": "loading", "progress": 0.5}
        self.tick()
        self.assertEqual((observer.seen, self.statuses()), ([], [{"account": 2, "target": document.to_bridge(), "status": True}]))
        self.host.results["telegram.files.load"] = {"state": "failed"}
        self.tick()
        self.assertEqual((observer.seen, len(self.timers())), ([(FAILED, 2, ["2_9.mp3", 0])], 2))
        with bridge.runtime.context(self.scope):
            self.assertFalse(loader.isLoadingFile("2_9.mp3"))

    def test_progress_follows_the_host_and_is_not_repeated(self):
        document = music()
        document.size = 1000
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            loader.loadFile(document, None, 1, 0)
        for progress in (0.25, 0.25, 0.1, 0.5):
            self.host.results["telegram.files.load"] = {"state": "loading", "progress": progress}
            self.tick()
        self.host.results["telegram.files.load"] = {"state": "idle"}
        self.tick()
        self.assertEqual([item[2] for item in observer.seen], [["2_9.mp3", 250, 1000], ["2_9.mp3", 500, 1000]])
        Path(self.path).write_bytes(b"x" * 1000)
        self.tick()
        self.assertEqual([(item[0], item[2][:1] + item[2][1:] * (item[0] == PROGRESS)) for item in observer.seen[2:]],
                         [(PROGRESS, ["2_9.mp3", 1000, 1000]), (LOADED, ["2_9.mp3"])])

    def test_a_host_that_cannot_tell_is_asked_once_and_nothing_follows_removal(self):
        document = music()
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            loader.loadFile(document, None, 1, 0)
        perform = self.host.perform

        def refuse(request):
            if request["operation"] == "telegram.files.load" and "status" in request["arguments"]:
                self.host.calls.append(("telegram.files.load", request["arguments"]))
                raise bridge.BridgeError("UNSUPPORTED_API", "status")
            return perform(request)

        self.host.perform = refuse
        self.tick()
        self.tick()
        self.assertEqual((observer.seen, len(self.statuses())), ([], 1))
        with bridge.runtime.context(self.scope):
            center = events._get_instance(2)
            for event in (PROGRESS, LOADED, FAILED):
                center.removeObserver(observer, event)
        Path(self.path).write_bytes(b"1")
        self.tick()
        self.assertEqual((observer.seen, len(self.timers())), ([], 3))

    def test_load_polls_until_the_file_is_complete(self):
        document = music()
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            stranger = self.observe(account=1)
            loader.loadFile(document, None, loader.PRIORITY_HIGH, 0)
            self.assertEqual(self.timers()[-1]["delay_ms"], 0)
            self.assertTrue(loader.isLoadingFile("2_9.mp3"))
            self.assertFalse(client.get_file_loader(1).isLoadingFile("2_9.mp3"))
            self.assertFalse(loader.isLoadingFile(None))
        self.tick()
        self.assertEqual((observer.seen, self.timers()[-1]["delay_ms"], len(self.timers())), ([], 250, 2))
        Path(self.path).write_bytes(b"12345")
        self.tick()
        self.assertEqual(len(self.timers()), 2)
        (progress, account, values), (loaded, _, done) = observer.seen
        self.assertEqual((progress, account, values), (PROGRESS, 2, ["2_9.mp3", 5, 5]))
        self.assertEqual((loaded, done[0], str(done[1].getAbsolutePath()), done[1].exists()), (LOADED, "2_9.mp3", self.path, True))
        self.assertEqual(stranger.seen, [])
        with bridge.runtime.context(self.scope):
            self.assertFalse(loader.isLoadingFile("2_9.mp3"))

    def test_a_load_started_inside_the_event_keeps_one_timer_running(self):
        Path(self.path).write_bytes(b"1")
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            original = observer.didReceivedNotification

            def chain(id, account, args):
                original(id, account, args)
                if id == LOADED and args[0] == "2_9.mp3":
                    loader.loadFile(music(10), None, 1, 0)

            observer.didReceivedNotification = chain
            loader.loadFile(music(), None, 1, 0)
        self.tick()
        self.assertEqual(([item[0] for item in observer.seen], len(self.timers()), self.timers()[-1]["delay_ms"]),
                         ([PROGRESS, LOADED], 2, 250))
        self.tick()
        self.assertEqual(([item[2][0] for item in observer.seen[2:]], len(self.timers())), (["2_10.mp3", "2_10.mp3"], 2))

    def test_same_file_for_two_plugins_completes_on_each_own_timer(self):
        other = self.load("another")
        with bridge.runtime.context(self.scope):
            first = self.observe()
            client.get_file_loader(2).loadFile(music(), None, 1, 0)
        with bridge.runtime.context(other):
            second = self.observe()
            loader = client.get_file_loader(2)
            self.assertFalse(loader.isLoadingFile("2_9.mp3"))
            loader.loadFile(music(), None, 1, 0)
        a, b = self.timers()
        Path(self.path).write_bytes(b"123")
        self.fire(self.scope, a["callback"])
        self.assertEqual([ev[0] for ev in first.seen], [PROGRESS, LOADED])
        self.assertEqual(second.seen, [])
        with bridge.runtime.context(other):
            self.assertTrue(loader.isLoadingFile("2_9.mp3"))
        self.fire(other, b["callback"])
        self.assertEqual([ev[0] for ev in second.seen], [PROGRESS, LOADED])
        self.assertEqual((len(first.seen), len(self.timers())), (2, 2))

    def test_unload_releases_observer_and_pending_file_before_reload(self):
        import gc
        import weakref
        with bridge.runtime.context(self.scope):
            observer = weakref.ref(self.observe())
            client.get_file_loader(2).loadFile(music(), None, 1, 0)
            self.assertIsNotNone(observer())
        callback = self.timers()[-1]["callback"]
        bridge.unload_plugin(self.scope.plugin_id)
        gc.collect()
        self.assertIsNone(observer())
        with bridge.runtime.context(self.load()):
            self.assertFalse(events._get_instance(2).hasObservers(LOADED))
            self.assertFalse(client.get_file_loader(2).isLoadingFile("2_9.mp3"))
        with self.assertRaises(bridge.DeliveryExpired):
            self.fire(self.scope, callback)

    def test_cancel_posts_reason_one_after_the_call_returns(self):
        document = music()
        with bridge.runtime.context(self.scope):
            loader, observer = client.get_file_loader(2), self.observe()
            loader.cancelLoadFile(document)
            self.assertEqual(len(self.timers()), 0)
            loader.loadFile(document, None, 1, 0)
            loader.cancelLoadFile(document)
            self.assertEqual((observer.seen, loader.isLoadingFile("2_9.mp3")), ([], False))
        self.tick()
        self.assertEqual(observer.seen, [(FAILED, 2, ["2_9.mp3", 1])])
        self.fire(self.scope, self.timers()[0]["callback"])
        self.assertEqual((len(observer.seen), len(self.timers())), (1, 2))

    def test_client_centre_routes_account_ids_to_the_selected_account(self):
        class Global:
            def __init__(self):
                self.calls = []

            def addObserver(self, observer, id):
                self.calls.append(("add", id))

            def removeObserver(self, observer, id):
                self.calls.append(("remove", id))

        host, observer = Global(), Observer()
        with bridge.runtime.context(self.scope):
            center = events.SelectedNotificationCenter(2, host)
            for event in (LOADED, PROGRESS, 1):
                center.addObserver(observer, event)
        self.assertEqual(host.calls, [("add", 1)])
        Path(self.path).write_bytes(b"12")
        with bridge.runtime.context(self.scope):
            client.get_file_loader(2).loadFile(music(), None, 1, 0)
        self.tick()
        self.assertEqual([item[0] for item in observer.seen], [PROGRESS, LOADED])
        with bridge.runtime.context(self.scope):
            center.removeObserver(observer, LOADED)
            center.removeObserver(observer, 1)
            self.assertEqual((host.calls[-1], events._get_instance(2).hasObservers(LOADED)), (("remove", 1), False))

    def test_androidx_long_sparse_array(self):
        import hook_utils
        with bridge.runtime.context(self.scope):
            array = hook_utils.find_class("androidx.collection.LongSparseArray")()
        self.assertIsInstance(array, android_util.LongSparseArray)
        self.assertTrue(array.isEmpty())
        array.put(2 ** 40, "b")
        array.put(-3, "a")
        self.assertEqual((array.size(), array.keyAt(0), array.valueAt(1), array.get(2 ** 40), array.indexOfKey(5) < 0,
                          array.containsKey(-3), array.containsValue("b"), array.putIfAbsent(-3, "c"), array.isEmpty()),
                         (2, -3, "b", "b", True, True, True, "a", False))
        array.remove(-3)
        array.clear()
        self.assertEqual(array.size(), 0)

    def blockers(self, body):
        imports = "from org.telegram.messenger import NotificationCenter, FileLoader\nfrom hook_utils import find_class\n"
        report = json.loads(bridge.preflight_plugin_json(harness.source("file_events_fixture", body, imports)))
        return {str(item.get("detail")) for item in report["blockers"]}

    def test_preflight_serves_the_three_events(self):
        served = ("    def on_plugin_load(self):\n"
                  "        center = NotificationCenter.getInstance(0)\n"
                  "        ids = (NotificationCenter.fileLoaded, NotificationCenter.fileLoadProgressChanged,\n"
                  "               NotificationCenter.fileLoadFailed)\n"
                  "        busy = FileLoader.getInstance(0).isLoadingFile('1_2.mp3')\n"
                  "        users = find_class('androidx.collection.LongSparseArray')()\n")
        self.assertEqual(self.blockers(served), set())
        unserved = ("    def on_plugin_load(self):\n"
                    "        return NotificationCenter.filePreparingStarted\n")
        self.assertIn(CENTER + ".filePreparingStarted", self.blockers(unserved))


class DialogHost(sdk_ui.UIHost):
    LIVE = ("setProgress", "setMessage", "setTitle")

    def __init__(self):
        super().__init__()
        self.calls = []

    def perform(self, request):
        operation, arguments = request["operation"], request["arguments"]
        if operation == "java.member" and arguments["name"] in self.LIVE:
            return {"kind": "method"}
        if operation == "java.invoke" and arguments["name"] in self.LIVE:
            self.calls.append((arguments["name"], arguments["args"]))
            return None
        return super().perform(request)


class LoadingDialogTextTests(sdk_ui.Case):
    def setUp(self):
        super().setUp()
        self.host = DialogHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_the_dialog_object_redraws_title_and_message_of_a_loading_dialog(self):
        from ui.alert import AlertDialogBuilder
        scope = self.load()
        with bridge.runtime.context(scope):
            builder = AlertDialogBuilder(None, AlertDialogBuilder.ALERT_TYPE_LOADING)
            builder.set_title("Playlist").set_message("Scanning")
            dialog = builder.create().get_dialog()
            dialog.setMessage("before show")
            builder.show()
            dialog.setTitle("Playlist")
            dialog.setMessage("Track 1 / 3")
            dialog.setMessage("Track 1 / 3")
            dialog.setProgress(40)
            dialog.setTitle("Other")
            dialog.setMessage(None)
            plain = AlertDialogBuilder(None).set_title("a").create()
            plain.get_dialog().setMessage("stored")
            plain.show()
            with self.assertRaises(bridge.UnsupportedAPI):
                plain.get_dialog().setMessage("on screen")
        first, second = self.host.presented()[:2]
        self.assertEqual((first["title"], first["message"], second["message"]), ("Playlist", "before show", "stored"))
        self.assertEqual(self.host.calls, [("setMessage", ["Track 1 / 3"]), ("setProgress", [40]), ("setTitle", ["Other"]),
                                           ("setMessage", [None])])

    def test_reflection_reads_the_account_of_an_sdk_controller(self):
        import hook_utils
        from _ayu_javalib import telegram_messenger
        scope = self.load()
        with bridge.runtime.context(scope):
            loader = telegram_messenger.FileLoader(3)
            self.assertEqual(hook_utils.get_private_field(loader, "currentAccount"), 3)
            with self.assertRaises(bridge.UnsupportedAPI):
                hook_utils.get_private_field(loader, "loadOperationPaths")


class WakeHost(harness.FakeHost):
    def __init__(self):
        super().__init__()
        self.capabilities["operations"] += ["window.keep_screen_on"]
        self.kept = []

    def perform(self, request):
        if request["operation"] == "window.keep_screen_on":
            self.kept.append(request["arguments"])
            return None
        return super().perform(request)


class WakeLockTests(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host = WakeHost()
        sys.modules["_ayu_host"].dispatch = self.host.dispatch
        self.scope = self.load()

    def timers(self):
        return [item["arguments"] for item in self.host.requests if item["operation"] == "scheduler.schedule"]

    def test_wake_locks_count_like_android_and_share_one_hold(self):
        from _ayu_javalib import android_compose, android_os, java_lang
        with bridge.runtime.context(self.scope):
            power = android_compose._system_service("power")
            self.assertIs(power, android_compose._system_service("power"))
            first = power.newWakeLock(android_os.PowerManager.PARTIAL_WAKE_LOCK, "a")
            second = power.newWakeLock(android_os.PowerManager.SCREEN_BRIGHT_WAKE_LOCK | android_os.PowerManager.ON_AFTER_RELEASE, "b")
            first.acquire()
            first.acquire()
            second.acquire()
            self.assertEqual((first.isHeld(), self.host.kept), (True, [{"on": True}]))
            first.release()
            self.assertTrue(first.isHeld())
            first.release()
            self.assertEqual((first.isHeld(), second.isHeld(), self.host.kept), (False, True, [{"on": True}]))
            with self.assertRaisesRegex(java_lang.RuntimeException, "WakeLock under-locked a"):
                first.release()
            second.release()
            self.assertEqual(self.host.kept, [{"on": True}, {"on": False}])
            single = power.newWakeLock(1, "c")
            single.setReferenceCounted(False)
            single.acquire()
            single.acquire()
            single.release()
            self.assertFalse(single.isHeld())
            single.release()
            for level, tag in ((0, "t"), (32, "t"), (1, None)):
                with self.assertRaises(ValueError):
                    power.newWakeLock(level, tag)
            with self.assertRaises(bridge.UnsupportedAPI):
                android_os.PowerManager()

    def test_a_timed_acquire_releases_itself_unless_released_first(self):
        from _ayu_javalib import android_compose
        with bridge.runtime.context(self.scope):
            power = android_compose._system_service("power")
            lock = power.newWakeLock(1, "timed")
            lock.acquire(3 * 60 * 60 * 1000)
            self.assertEqual(self.timers()[-1]["delay_ms"], 10_800_000)
        bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": self.scope.plugin_id,
                                                "callback_id": self.timers()[-1]["callback"]["$callback"], "arguments": []}))
        with bridge.runtime.context(self.scope):
            self.assertEqual((lock.isHeld(), self.host.kept), (False, [{"on": True}, {"on": False}]))
            lock.acquire(5000)
            lock.release()
            cancelled = [item for item in self.host.requests if item["operation"] == "scheduler.cancel"]
            self.assertEqual((lock.isHeld(), len(cancelled), self.host.kept[2:]), (False, 1, [{"on": True}, {"on": False}]))

    def test_the_wifi_lock_is_state_only(self):
        from _ayu_javalib import android_compose, android_os, java_lang
        with bridge.runtime.context(self.scope):
            wifi = android_compose._system_service("wifi")
            lock = wifi.createWifiLock(android_os.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "w")
            lock.acquire()
            self.assertTrue(lock.isHeld())
            lock.release()
            self.assertFalse(wifi.createWifiLock("tag only").isHeld())
            with self.assertRaisesRegex(java_lang.RuntimeException, "WifiLock under-locked w"):
                lock.release()
        self.assertEqual(self.host.kept, [])

    def test_the_power_service_needs_the_host_operation(self):
        from _ayu_javalib import android_compose
        import _ayu_operations
        self.assertEqual(_ayu_operations.SERVICES["getSystemService(power)"], (("window.keep_screen_on",),))
        self.assertIn("wifi", android_compose.PROVIDED_SERVICES)
        self.assertIn("power", android_compose.GATED_SERVICES)


class TypingTests(TelegramCase):
    """``MessagesController.sendTyping``/``cancelTyping``: Android's rules over ``messages.setTyping``."""

    def setUp(self):
        super().setUp()
        from test_telegram_host import user
        self.user = user
        self.host.results.update({"telegram.request": 11, "telegram.connection": {
            "time_ms": 1_700_000_000_000, "time_difference": 0, "state": 3, "datacenter_id": 2}})
        self.scope = self.load()

    def peer(self, kind, identifier, value):
        self.host.peers[(kind, identifier)] = value.to_bridge()

    def person(self, identifier, status=None, expires=0, by_me=False):
        value = self.user(identifier)
        if status is not None:
            value.status = getattr(R, "TL_userStatus" + status)()
            value.status.expires, value.status.by_me = expires, by_me
            if by_me:
                value.status.flags |= 1
            value.flags |= 1 << 6
        self.peer("user", identifier, value)

    def sent(self):
        return [arguments for name, arguments in self.host.calls if name == "telegram.request"]

    def test_record_audio_is_messages_set_typing_and_one_request_at_a_time(self):
        self.person(42, "Online", 1_700_000_100)
        with bridge.runtime.context(self.scope):
            controller = client.get_messages_controller(0)
            self.assertIs(controller.sendTyping(42, 0, 1, 0), True)
            expected = R.TL_messages_setTyping()
            expected.peer, expected.action = controller.getInputPeer(42), R.TL_sendMessageRecordAudioAction()
            # Android sends nothing while the previous request of this action, dialog and thread is in flight.
            self.assertIs(controller.sendTyping(42, 0, 1, 0), False)
            self.assertIs(controller.sendTyping(42, 7, 1, 0), True)
        first, thread = self.sent()
        self.assertEqual((first["request"], first["flags"], first["account"]), (expected.to_bridge(), 2, 0))
        expected.top_msg_id, expected.flags = 7, 1
        self.assertEqual(thread["request"], expected.to_bridge())
        # The answer releases the slot, as Android's completion block calls cancelTyping.
        self.fire(self.scope, first["callback"], R.TL_boolTrue().to_bridge(), None)
        with bridge.runtime.context(self.scope):
            self.assertIs(controller.sendTyping(42, 0, 1, 0), True)
            self.assertIs(controller.sendTyping(42, 0, 1, 0), False)
            controller.cancelTyping(1, 42, 0)
            controller.cancelTyping(1, 42, 99)
            controller.cancelTyping(5, 1, 0)
            self.assertIs(controller.sendTyping(42, 0, 1, 0), True)
        self.assertEqual(len(self.sent()), 4)

    def test_every_action_maps_to_androids_constructor(self):
        self.person(42, "Recently")
        names = ("Typing", "RecordAudio", "Cancel", "UploadDocument", "UploadPhoto", "UploadVideo", "GamePlay",
                 "RecordRound", "UploadRound", "UploadAudio", "ChooseSticker")
        with bridge.runtime.context(self.scope):
            controller = client.get_messages_controller(0)
            for action in range(11):
                self.assertIs(controller.sendTyping(42, 0, action, 0), True)
            self.assertIs(controller.sendTyping(42, 0, 11, "\U0001f44d", 0), True)
            self.assertEqual((controller.sendTyping(42, 0, 12, 0), controller.sendTyping(42, 0, -1, 0),
                              controller.sendTyping(0, 0, 1, 0)), (False, False, False))
            with self.assertRaises(TypeError):
                controller.sendTyping(42, 0, 1)
            peer = controller.getInputPeer(42)
        for action, arguments in enumerate(self.sent()[:11]):
            expected = R.TL_messages_setTyping()
            expected.peer, expected.action = peer, getattr(R, "TL_sendMessage" + names[action] + "Action")()
            self.assertEqual(arguments["request"], expected.to_bridge(), names[action])
        seen = R.TL_messages_setTyping()
        seen.peer, seen.action = peer, R.TL_sendMessageEmojiInteractionSeen()
        seen.action.emoticon = "\U0001f44d"
        self.assertEqual(self.sent()[11]["request"], seen.to_bridge())

    def test_a_bool_answer_and_a_double_duration_are_androids(self):
        from _ayu_javalib import telegram_tl as tl
        import base64
        request = R.TL_messages_setTyping()
        for answer in (R.TL_boolTrue, R.TL_boolFalse):
            data = base64.b64decode(answer().to_bridge()["tl"])
            self.assertIsInstance(tl.decode_response(request, data), answer)
            stream = tl.SerializedData(data)
            self.assertIsInstance(request.deserializeResponse(stream, stream.readInt32(True), True), answer)
        with self.assertRaises(tl.TLParseException):
            tl.decode_response(request, base64.b64decode(R.TL_inputPeerSelf().to_bridge()["tl"]))
        # ``DocumentAttribute.duration`` is a Java double; the audio layout writes ``(int) duration``.
        audio = R.TL_documentAttributeAudio()
        self.assertEqual(tl.from_bridge(audio.to_bridge()).duration, 0.0)
        audio.voice, audio.duration, audio.waveform = True, 2.9, bytes(63)
        audio.flags |= 4
        back = tl.from_bridge(audio.to_bridge())
        self.assertEqual((back.duration, type(back.duration), back.voice, back.waveform), (2.0, float, True, bytes(63)))
        audio.duration = float("nan")
        self.assertEqual(tl.from_bridge(audio.to_bridge()).duration, 0.0)
        audio.duration = 7
        self.assertEqual(tl.from_bridge(audio.to_bridge()).duration, 7.0)
        video = R.TL_documentAttributeVideo()
        video.duration = 1.5
        self.assertEqual(tl.from_bridge(video.to_bridge()).duration, 1.5)
        # A Java int field still refuses a float.
        video.w = 1.5
        with self.assertRaises(TypeError):
            video.to_bridge()

    def test_nothing_is_sent_where_android_sends_nothing(self):
        now = 1_700_000_000
        self.person(100)
        self.person(1, "Offline", now - 31)
        self.person(2, "Offline", now - 10)
        self.person(3, "Online", now - 30)
        self.person(4, "LastWeek")
        self.person(5, "Recently", by_me=True)
        self.person(6, "Empty")
        self.person(7)
        broadcast, group = R.TL_channel(), R.TL_channel()
        for identifier, chat, mega in ((70, broadcast, False), (71, group, True)):
            chat.id, chat.access_hash, chat.title, chat.megagroup, chat.broadcast = identifier, 5, "c", mega, not mega
            chat.signatures = True
            chat.photo = R.TL_chatPhotoEmpty()
            chat.flags |= 1 << 13
            self.peer("chat", identifier, chat)
        unsigned = R.TL_channel()
        unsigned.id, unsigned.access_hash, unsigned.title, unsigned.broadcast = 72, 5, "c", True
        unsigned.photo = R.TL_chatPhotoEmpty()
        unsigned.flags |= 1 << 13
        self.peer("chat", 72, unsigned)
        with bridge.runtime.context(self.scope):
            controller = client.get_messages_controller(0)
            answers = [controller.sendTyping(dialog, 0, 1, 0) for dialog in (100, 1, 2, 3, 4, 5, 6, 7, -70, -71, -72, -8)]
            # A secret chat: only the typing action exists there, and that one needs its own request.
            secret = 0x4000000000000000 | 5
            self.assertIs(controller.sendTyping(secret, 0, 1, 0), False)
            with self.assertRaises(bridge.UnsupportedAPI):
                controller.sendTyping(secret, 0, 0, 0)
        # self, long offline, just offline, expired online, last week, recently-by-me, empty, no status,
        # broadcast with signatures (refused at the megagroup check), megagroup, anonymous broadcast, basic group
        self.assertEqual(answers, [False, False, True, False, False, False, False, True, False, True, False, True])
        self.assertEqual(len(self.sent()), 4)


class WaveformTests(TelegramCase):
    """``MediaController.getWaveform``: 63 bytes or null from ``telegram.media.waveform``."""
    operations = tuple(TelegramCase.operations) + ("telegram.media.waveform",)

    def setUp(self):
        super().setUp()
        inner = self.host.perform

        def perform(request):
            if request["operation"] != "telegram.media.waveform":
                return inner(request)
            self.host.calls.append((request["operation"], request["arguments"]))
            return self.host.results.get(request["operation"])
        self.host.perform = perform

    def test_the_bytes_or_null_as_android(self):
        import base64
        from _ayu_javalib import telegram_messenger as messenger
        import _ayu_operations
        scope = self.load()
        wave = bytes(range(63))
        with bridge.runtime.context(scope):
            controller = bridge.runtime.jclass("org.telegram.messenger.MediaController")
            self.assertIs(controller, messenger.MediaController)
            self.host.results["telegram.media.waveform"] = base64.b64encode(wave).decode()
            self.assertEqual(controller.getWaveform("/tmp/voice.ogg"), wave)
            self.assertEqual(self.host.last("telegram.media.waveform"), {"path": "/tmp/voice.ogg"})
            # The attribute takes it as it takes Android's byte[].
            audio = R.TL_documentAttributeAudio()
            audio.voice, audio.waveform = True, controller.getWaveform("/tmp/voice.ogg")
            audio.flags |= 4
            from _ayu_javalib import telegram_tl as tl
            self.assertEqual(tl.from_bridge(audio.to_bridge()).waveform, wave)
            self.host.results["telegram.media.waveform"] = None
            self.assertIsNone(controller.getWaveform("/tmp/song.mp3"))
            with self.assertRaises(TypeError):
                controller.getWaveform(None)
            for invalid in (base64.b64encode(bytes(62)).decode(), "not base64!", 5):
                self.host.results["telegram.media.waveform"] = invalid
                with self.assertRaises(Exception) as raised:
                    controller.getWaveform("/tmp/voice.ogg")
                self.assertIn("invalid waveform", str(raised.exception))
        self.assertEqual(_ayu_operations.METHODS["getWaveform"], (("telegram.media.waveform",),))


class ProgressBulletinTests(TelegramCase):
    """``Bulletin.make`` with a ``Bulletin$LottieLayout``: a named ``ui.present`` bulletin, retitled and hidden by name."""
    BULLETIN = "org.telegram.ui.Components.Bulletin"

    def setUp(self):
        super().setUp()
        self.host.capabilities["classes"].append(self.BULLETIN)
        self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][self.BULLETIN] = {
            "constructor": False, "fields": [], "writable_fields": [], "methods": ["isShowing", "setDuration", "show"],
            "results": {}, "static_fields": [], "static_methods": []}
        self.host.results["telegram.screen"] = {"kind": "chat", "account": 0, "dialog_id": 42}
        self.scope = self.load()
        self.refuse = None
        inner = self.host.perform

        def perform(request):
            if request["operation"] != "ui.present":
                return inner(request)
            if self.refuse:
                raise bridge.BridgeError(self.refuse, "synthetic")
            return None
        self.host.perform = perform

    def presented(self):
        return [item["arguments"]["config"] for item in self.host.requests if item["operation"] == "ui.present"]

    def build(self, ran):
        jclass = bridge.runtime.jclass
        fragment = client.get_last_fragment()
        self.assertIsNone(fragment.getResourceProvider())
        layout = jclass(self.BULLETIN + "$LottieLayout")(fragment.getParentActivity(), None)
        layout.textView.setText("Voicing")
        layout.imageView.setVisibility(4)
        spinner = jclass("org.telegram.ui.Components.RadialProgressView")(None, None)
        spinner.setSize(22)
        spinner.setStrokeWidth(2.5)
        spinner.setProgressColor(layout.textView.getCurrentTextColor())
        layout.addView(spinner, object())

        class Run:
            def run(self):
                ran.append("undo")
        button = jclass(self.BULLETIN + "$UndoButton")(None, True, None)
        self.assertIs(button.setText("Cancel").setUndoAction(Run()), button)
        layout.setButton(button)
        return fragment, layout

    def test_show_retitle_and_hide_go_by_the_bulletins_name(self):
        ran = []
        with bridge.runtime.context(self.scope):
            fragment, layout = self.build(ran)
            host_class = bridge.runtime.jclass(self.BULLETIN)
            self.assertEqual((host_class.DURATION_SHORT, host_class.DURATION_LONG, host_class.DURATION_PROLONG), (1500, 2750, 5000))
            self.assertIs(host_class.LottieLayout, type(layout))
            bulletin = host_class.make(fragment, layout, 3600 * 1000)
            self.assertIs(bulletin.getLayout(), layout)
            # Nothing reaches the host before show(): a hide or a new text of a bulletin never shown is local.
            bulletin.hide()
            layout.textView.setText("Voicing…")
            self.assertEqual(self.presented(), [])
            self.assertIs(bulletin.show(), bulletin)
            shown = self.presented()[0]
            name, callback = shown["id"], shown["button"]["on_click"]
            self.assertEqual({key: value for key, value in shown.items() if key not in ("fragment", "button")},
                             {"style": "simple", "text": "Voicing…", "id": name, "duration_ms": 3_600_000, "progress": True})
            self.assertEqual((shown["button"]["text"], shown["fragment"]["$handle"]), ("Cancel", "fragment"))
            layout.textView.setText("Step 2")
            # Still up: Android's show() of a showing bulletin does nothing, and the button keeps its callback.
            self.refuse = "invalid_state"
            self.assertIs(bulletin.show(), bulletin)
            self.refuse = None
        self.fire(self.scope, callback)
        self.assertEqual(ran, ["undo"])
        with bridge.runtime.context(self.scope):
            bulletin.hide()
            self.refuse = "screen_unavailable"
            with self.assertRaises(bridge.BridgeError):
                bulletin.show()
        self.assertEqual(self.presented()[1], {"id": name, "text": "Step 2"})
        self.assertEqual(self.presented()[3], {"id": name, "hide": True})
        self.assertEqual(len(self.presented()), 5)

    def test_what_the_host_cannot_draw_is_refused(self):
        with bridge.runtime.context(self.scope):
            fragment, layout = self.build([])
            jclass = bridge.runtime.jclass
            make = jclass(self.BULLETIN).make
            for call in (lambda: jclass(self.BULLETIN + "$UndoButton")(None, False, None), lambda: layout.addView(object()),
                         lambda: layout.setButton(object()), lambda: make(fragment, object(), 1500),
                         lambda: make(object(), layout, 1500), lambda: make(fragment, layout, 3_600_001),
                         lambda: make(fragment, layout, 0), lambda: make(fragment, layout)):
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
            with self.assertRaises(TypeError):
                make(fragment, layout, 1.5)
            empty = jclass(self.BULLETIN + "$LottieLayout")(None, None)
            with self.assertRaises(bridge.UnsupportedAPI):
                make(fragment, empty, 1500).show()
            # Without a spinner and an icon the bulletin is its text and nothing else.
            empty.textView.setText("Done")
            make(None, empty, 1500).setDuration(2750).show()
        last = self.presented()[-1]
        self.assertEqual({key: value for key, value in last.items() if key != "id"},
                         {"style": "simple", "text": "Done", "duration_ms": 2750})


if __name__ == "__main__":
    unittest.main()


import test_intents_launch as _intents


class PublicFileTests(_intents.IntentCase):
    """``MediaScannerConnection.scanFile``: one ``intents.launch`` ``publish`` per path ("Public files")."""

    def test_each_path_is_one_publish_launch_and_the_listener_gets_a_uri_or_none(self):
        import _ayu_operations
        scope = self.load(imports=_intents.IMPORTS)
        seen = []

        class Done:
            def onScanCompleted(self, path, uri):
                seen.append((path, None if uri is None else uri.toString()))

        with bridge.runtime.context(scope):
            scanner = bridge.runtime.jclass("android.media.MediaScannerConnection")
            context = self.context()
            image = os.path.join(context.getFilesDir().getPath(), "wallpaper_77.jpg")
            with open(image, "wb") as stream:
                stream.write(b"\xff\xd8\xff\xe0" + bytes(2048))
            # The call of download_chat_wallpaper.
            scanner.scanFile(context, [image], None, None)
            callbacks = len(scope.callbacks)
            scanner.scanFile(context, [image, image], ["image/JPEG", None], Done())
            self.assertEqual(len(scope.callbacks), callbacks + 2)
            with self.assertRaises(Exception):
                scanner.scanFile(context, None, None, None)
            with self.assertRaises(TypeError):
                scanner.scanFile(context, [5], None, None)
        reference = {"$handle": "context", "$class": _intents.CONTEXT}
        real = os.path.realpath(image)
        plain, typed, untyped = self.launches
        self.assertEqual(plain, {"kind": "publish", "context": reference, "path": real})
        self.assertEqual({key: value for key, value in typed.items() if key != "callback"},
                         {"kind": "publish", "context": reference, "path": real, "mime_type": "image/jpeg"})
        self.assertEqual(set(untyped), {"kind", "context", "path", "callback"})
        self.answer(scope, "ph://ASSET-1", launch=1)
        self.answer(scope, None, launch=2)
        self.assertEqual(seen, [(image, "ph://ASSET-1"), (image, None)])
        self.assertEqual(_ayu_operations.METHODS["scanFile"], (("intents.launch",),))


class StagedDownloadTests(_intents.IntentCase):
    """``MediaStore.Downloads``: a staged file, published when its stream is closed and it is not pending."""

    def setUp(self):
        super().setUp()
        self.declare("org.telegram.messenger.ApplicationLoader", {"applicationContext": {"$handle": "context", "$class": _intents.CONTEXT}},
                     _intents.entry(static_fields=["applicationContext"], results={"applicationContext": _intents.CONTEXT}))

    def test_the_flow_of_convert_anything_publishes_once_after_pending_is_cleared(self):
        scope = self.load(imports=_intents.IMPORTS)
        with bridge.runtime.context(scope):
            jclass = bridge.runtime.jclass
            values = jclass("android.content.ContentValues")()
            columns, downloads = jclass("android.provider.MediaStore$MediaColumns"), jclass("android.provider.MediaStore$Downloads")
            values.put(columns.DISPLAY_NAME, "report_ab12cd.pdf")
            values.put(columns.MIME_TYPE, "application/pdf")
            values.put(columns.RELATIVE_PATH, "Download/Convert Anything")
            values.put(columns.IS_PENDING, 1)
            resolver = self.context().getContentResolver()
            uri = resolver.insert(downloads.EXTERNAL_CONTENT_URI, values)
            self.assertRegex(uri.toString(), r"^content://media/external/downloads/\d+$")
            stream = resolver.openOutputStream(uri)
            stream.write(b"%PDF-1.4 synthetic")
            stream.flush()
            stream.close()
            self.assertEqual(self.launches, [])
            values.clear()
            values.put(columns.IS_PENDING, 0)
            self.assertEqual(resolver.update(uri, values, None, None), 1)
            self.assertEqual(resolver.update(uri, values, None, None), 1)
            self.assertEqual(resolver.getType(uri), "application/pdf")
            # The same name again gets Android's numbered name; without IS_PENDING closing the stream publishes.
            values.clear()
            values.put(columns.DISPLAY_NAME, "report_ab12cd.pdf")
            second = resolver.insert(downloads.EXTERNAL_CONTENT_URI, values)
            with resolver.openOutputStream(second) as stream:
                stream.write(b"again")
            # An empty row that is deleted is never published, and its file goes.
            third = resolver.insert(downloads.EXTERNAL_CONTENT_URI, values)
            self.assertEqual(resolver.delete(third, None, None), 1)
            self.assertEqual(resolver.delete(third, None, None), 0)
            values.put(columns.RELATIVE_PATH, "Pictures/x")
            with self.assertRaises(Exception) as refused:
                resolver.insert(downloads.EXTERNAL_CONTENT_URI, values)
            self.assertIn("allowed directories are [Download]", str(refused.exception))
            with self.assertRaises(bridge.UnsupportedAPI):
                resolver.insert(bridge.runtime.jclass("android.net.Uri").parse("content://media/external/images/media"), values)
        self.assertEqual([launch["kind"] for launch in self.launches], ["publish", "publish"])
        first, again = self.launches
        self.assertTrue(first["path"].endswith("/Download/Convert Anything/report_ab12cd.pdf"))
        self.assertEqual(first["mime_type"], "application/pdf")
        with open(first["path"], "rb") as stream:
            self.assertEqual(stream.read(), b"%PDF-1.4 synthetic")
        self.assertTrue(again["path"].endswith("/Download/report_ab12cd.pdf") or again["path"].endswith("/Download/report_ab12cd (1).pdf"))
        self.assertNotIn("mime_type", again)


class AnimatedDrawableTests(TelegramCase):
    """``ImageDecoder.decodeDrawable`` of an animated file and the drawable's ``image.animation`` calls."""
    from _ayu_javalib import android_bitmap as _bitmap
    operations = tuple(TelegramCase.operations) + tuple(_bitmap._REQUIRES) + ("image.animation",)

    def setUp(self):
        super().setUp()
        inner = self.host.perform
        self.sent = []

        def perform(request):
            if request["operation"] != "image.animation":
                return inner(request)
            arguments = request["arguments"]
            self.sent.append(arguments)
            if "open" in arguments:
                return {"animation": "A-1", "frames": 232, "width": 576, "height": 1024, "repeat": -1, "duration_ms": 7733}
            return True if "running" in arguments else None
        self.host.perform = perform

    def test_the_drawable_is_a_handle_and_python_hears_of_runs_only(self):
        scope = self.load()
        heard = []

        class Listener:
            def onAnimationStart(self, drawable):
                heard.append(("start", drawable))

            def onAnimationEnd(self, drawable):
                heard.append(("end", drawable))

        with tempfile.TemporaryDirectory() as folder, bridge.runtime.context(scope):
            path = os.path.join(folder, "tomato.gif")
            with open(path, "wb") as stream:
                stream.write(b"GIF89a")
            jclass = bridge.runtime.jclass
            decoder, File = jclass("android.graphics.ImageDecoder"), jclass("java.io.File")
            drawable = decoder.decodeDrawable(decoder.createSource(File(path)))
            self.assertIs(type(drawable), jclass("android.graphics.drawable.AnimatedImageDrawable"))
            self.assertEqual((drawable.getIntrinsicWidth(), drawable.getIntrinsicHeight(), drawable.getRepeatCount()), (576, 1024, -1))
            self.assertEqual(drawable.to_bridge(), {"animation": "A-1"})
            drawable.setRepeatCount(0)
            drawable.start()
            self.assertTrue(drawable.isRunning())
            drawable.stop()
            with self.assertRaises(Exception):
                drawable.setRepeatCount(-2)
            listener = Listener()
            drawable.registerAnimationCallback(listener)
            drawable.registerAnimationCallback(Listener())
            self.assertTrue(drawable.unregisterAnimationCallback(listener))
            self.assertFalse(drawable.unregisterAnimationCallback(listener))
            with self.assertRaises(bridge.UnsupportedAPI):
                decoder.createSource(path)
            with self.assertRaises(Exception) as missing:
                decoder.decodeDrawable(decoder.createSource(File(path + ".absent")))
            self.assertIn("ENOENT", str(missing.exception))
            with self.assertRaises(bridge.UnsupportedAPI):
                decoder.decodeDrawable(decoder.createSource(File(path)), object())
        opened, repeat, start, running, stop, callbacks = self.sent
        self.assertEqual(opened, {"open": os.path.realpath(path)})
        self.assertEqual((repeat, start, running, stop), ({"animation": "A-1", "repeat": 0}, {"animation": "A-1", "start": True},
                                                          {"animation": "A-1", "running": True}, {"animation": "A-1", "stop": True}))
        # One pair of callbacks however many listeners: the host calls them once per run.
        self.assertEqual(set(callbacks["callbacks"]), {"start", "end"})
        for name in ("start", "end"):
            bridge.invoke_callback_json(json.dumps({"version": 1, "plugin_id": scope.plugin_id, "arguments": [],
                                                    "callback_id": callbacks["callbacks"][name]["$callback"]}))
        self.assertEqual([(name, item is drawable) for name, item in heard], [("start", True), ("end", True)])


READ_BODY = '''
    def on_plugin_load(self):
        self.log = []
        for update in ("TL_updateNewMessage", "TL_updateNewChannelMessage", "TL_updateShortMessage", "TL_updateShortChatMessage",
                       "TL_updateMessageReactions", "TL_updates", "TL_updatesCombined"):
            self.add_hook(update)

    def on_update_hook(self, update_name, account, update):
        msg = update.message
        dialog_id, msg_id = msg.peer_id.user_id, msg.id
        run_on_ui_thread(lambda: self._mark_read(account, dialog_id, msg_id))
        return HookResult()

    def _ghost(self, account):
        try:
            from com.radolyn.ayugram.controllers import AyuGhostController
            return AyuGhostController.getInstance(account)
        except Exception:
            return None

    def _mark_read(self, account, dialog_id, msg_id):
        mc = get_messages_controller()
        gc = self._ghost(account)
        self.log.append(("ghost", None if gc is None else bool(gc.isGhostModeActive())))
        self.log.append(("dialogs", hasattr(mc, "dialogs")))
        mc.markDialogAsRead(dialog_id, msg_id, msg_id, 0, False, 0, 0, True, 0)
        nc = NotificationCenter.getInstance(mc.currentAccount)
        nc.postNotificationName(NotificationCenter.dialogsUnreadCounterChanged)
        nc.postNotificationName(NotificationCenter.dialogsNeedReload)
        req = TLRPC.TL_messages_readHistory()
        req.peer = mc.getInputPeer(dialog_id)
        req.max_id = msg_id
        send_request(req, RequestCallback(lambda r, e: None))
        mc.markReactionsAsRead(dialog_id, 0)
        mc.getMessagesStorage().markMessageReactionsAsRead(dialog_id, 0, msg_id)
        req = TLRPC.TL_messages_readReactions()
        req.peer = mc.getInputPeer(dialog_id)
        req.flags |= 1
        req.top_msg_id = msg_id
        send_request(req, RequestCallback(lambda r, e: None))
        mc.getStoriesController().markStoriesAsReadFromServer(dialog_id, 999999999)
        cls = find_class("org.telegram.tgnet.tl.TL_stories$TL_stories_readStories")
        req = cls()
        req.peer = mc.getInputPeer(dialog_id)
        req.max_id = 999999999
        send_request(req, RequestCallback(lambda r, e: None))
        self.log.append("done")
'''
READ_IMPORTS = ("from base_plugin import HookResult\n"
                "from client_utils import get_messages_controller, send_request, RequestCallback\n"
                "from android_utils import run_on_ui_thread\nfrom org.telegram.tgnet import TLRPC\n"
                "from org.telegram.messenger import NotificationCenter\nfrom hook_utils import find_class\n")
READ_OPERATIONS = ("telegram.action.read_dialog", "telegram.action.read_reactions", "telegram.action.read_stories", "telegram.ghost_mode")


class AutoReadTests(TelegramCase):
    """The reads of an "auto read" plugin, from the update hook to the host calls (synthetic plugin)."""
    operations = tuple(TelegramCase.operations) + READ_OPERATIONS

    def setUp(self):
        super().setUp()
        inner = self.host.perform

        def perform(request):
            if request["operation"] not in READ_OPERATIONS:
                return inner(request)
            self.host.calls.append((request["operation"], request["arguments"]))
            return self.host.results.get(request["operation"])
        self.host.perform = perform
        self.host.capabilities["classes"].append(CENTER)
        self.host.capabilities.setdefault("members", {"version": 1, "classes": {}})["classes"][CENTER] = {
            "constructor": False, "fields": [], "writable_fields": [], "methods": ["addObserver", "removeObserver"],
            "results": {"getGlobalInstance": CENTER}, "static_fields": ["activeAccountChanged"],
            "static_methods": ["getGlobalInstance"]}

    def test_an_incoming_message_is_read_through_the_narrow_actions(self):
        import _ayu_javalib
        from test_telegram_host import text_message, user
        from _ayu_javalib import telegram_tl as tl
        self.host.peers[("user", 42)] = user().to_bridge()
        self.host.results["telegram.ghost_mode"] = True
        self.host.results["telegram.request"] = 7
        scope = self.load(body=READ_BODY, imports=READ_IMPORTS)
        config = self.host.last("telegram.hooks.set")
        self.assertEqual((len(config["updates"]), len(config["containers"])), (3, 4))
        update = _ayu_javalib.local_class("org.telegram.tgnet.tl.TL_update$TL_updateNewMessage")()
        update.message = text_message(message_id=77, text="incoming")
        self.assertEqual(self.fire(scope, config["on_update"], 0, update.to_bridge()), {"strategy": 0, "update": None})
        timers = [item["arguments"] for item in self.host.requests if item["operation"] == "scheduler.schedule"]
        self.assertEqual((timers[-1]["queue"], timers[-1]["delay_ms"]), ("main", 0))
        del self.host.calls[:]
        result = self.fire(scope, timers[-1]["callback"])
        self.assertFalse(isinstance(result, dict) and result.get("error"), result)
        self.assertEqual(scope.instance.log, [("ghost", True), ("dialogs", False), "done"])
        calls = [(name, arguments) for name, arguments in self.host.calls if name in READ_OPERATIONS or name == "telegram.request"]
        self.assertEqual([name for name, _ in calls], [
            "telegram.ghost_mode", "telegram.action.read_dialog", "telegram.request", "telegram.action.read_reactions",
            "telegram.action.read_reactions", "telegram.request", "telegram.action.read_stories", "telegram.request"])
        self.assertEqual(calls[0][1], {})
        self.assertEqual(calls[1][1], {"account": 0, "dialog_id": 42, "max_id": 77})
        self.assertEqual(calls[3][1], {"account": 0, "dialog_id": 42, "message_id": 0})
        self.assertEqual(calls[4][1], {"account": 0, "dialog_id": 42, "message_id": 77})
        self.assertEqual(calls[6][1], {"account": 0, "dialog_id": 42, "max_id": 999999999})
        sent = [type(tl.from_bridge(arguments["request"])).__name__ for name, arguments in calls if name == "telegram.request"]
        self.assertEqual(sent, ["TL_messages_readHistory", "TL_messages_readReactions", "TL_stories_readStories"])

    def test_refusals_and_what_sends_nothing(self):
        from _ayu_javalib import telegram_messenger as messenger
        import _ayu_operations
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = client.get_messages_controller()
            storage, stories = controller.getMessagesStorage(), controller.getStoriesController()
            self.assertIs(type(storage), messenger.MessagesStorage)
            del self.host.calls[:]
            storage.markMessageReactionsAsRead(42, 0, 0)       # no such row on Android
            stories.markStoriesAsReadFromServer(42, 0)         # Math.max keeps what is stored
            self.assertEqual([name for name, _ in self.host.calls if name in READ_OPERATIONS], [])
            for call in (lambda: controller.markReactionsAsRead(-1001, 5), lambda: storage.markMessageReactionsAsRead(-1001, 5, 9)):
                with self.assertRaises(bridge.UnsupportedAPI) as raised:
                    call()
                self.assertIn("topic", str(raised.exception))
            ghost = bridge.runtime.jclass("com.radolyn.ayugram.controllers.AyuGhostController")
            self.assertIs(ghost, messenger.AyuGhostController)
            self.host.results["telegram.ghost_mode"] = False
            self.assertIs(ghost.getInstance(0).isGhostModeActive(), False)
            self.host.results["telegram.ghost_mode"] = "yes"
            with self.assertRaises(bridge.ProtocolError):
                ghost.getInstance(0).isGhostModeActive()
            # A host without the setting is a client that is not AyuGram: the plugin's guard takes over.
            bridge.runtime.capabilities["operations"].remove("telegram.ghost_mode")
            with self.assertRaises(bridge.UnsupportedAPI):
                ghost.getInstance(0)
            for operation, call in (("telegram.action.read_reactions", lambda: controller.markReactionsAsRead(42, 0)),
                                    ("telegram.action.read_stories", lambda: stories.markStoriesAsReadFromServer(42, 5))):
                bridge.runtime.capabilities["operations"].remove(operation)
                with self.assertRaises(bridge.UnsupportedAPI):
                    call()
        self.assertEqual(_ayu_operations.METHODS["markReactionsAsRead"], (("telegram.action.read_reactions",),))
        self.assertEqual(_ayu_operations.METHODS["isGhostModeActive"], (("telegram.ghost_mode",),))
