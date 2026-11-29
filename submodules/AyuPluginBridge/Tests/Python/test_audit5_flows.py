"""Audit 5 (account_stats, genius_lyrics, rpcmd, sql_viewer): what their flows rely on, pinned against Android.

Each expectation was read from the reference (``plugins-pysdk/src/markdown_utils.py``, ``TLRPC.java``); the host is
synthetic and no plugin source is used.
"""
from __future__ import annotations

import time
import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
from test_telegram_host import R


class MarkdownErrorTextTests(telegram.TelegramCase):
    """``parse_markdown`` names every marker left open, as Android does: plugins show ``str(error)`` to the user."""

    def parse(self, text):
        import markdown_utils
        with bridge.runtime.context(self.scope):
            return markdown_utils.parse_markdown(text)

    def setUp(self):
        super().setUp()
        self.scope = self.load()

    def test_unclosed_markers_are_listed_with_their_message_offsets(self):
        # Offsets count characters of the message built so far (not UTF-16 units), in the order the markers opened.
        for text, expected in (
                ("❌ Триггер 'a_b' не найден.", "Found unclosed markdown elements: '_' at message offset 12"),
                ("👤 name: *a*b*", "Found unclosed markdown elements: '*' at message offset 10"),
                ("*b _i* x_", "Found unclosed markdown elements: '*' at message offset 0, '_' at message offset 2, "
                              "'*' at message offset 3, '_' at message offset 5"),
                ("__u_ *b", "Found unclosed markdown elements: '__' at message offset 0, '_' at message offset 1, "
                            "'*' at message offset 2"),
                ("||s| _i", "Found unclosed markdown elements: '||' at message offset 0, '_' at message offset 3")):
            with self.assertRaises(ValueError) as raised:
                self.parse(text)
            self.assertEqual(str(raised.exception), expected, text)

    def test_code_errors_keep_androids_text(self):
        for text, expected in (("a `b", "Unclosed ` opened near offset 2!"), ("```py\ncode", "Unclosed ``` opened near offset 0!")):
            with self.assertRaises(ValueError) as raised:
                self.parse(text)
            self.assertEqual(str(raised.exception), expected)

    def test_a_nested_entity_keeps_its_own_range(self):
        # Deliberate difference: Android's UTF-16 pass assumes entities never overlap and moves a nested entity to
        # the END of the one around it ("*a _b_*" gives italic at 3, past the text). Here it stays on its own text.
        parsed = self.parse("*a _b_*")
        self.assertEqual(parsed.text, "a b")
        with bridge.runtime.context(self.scope):
            entities = [(type(entity.to_tlrpc_object()).__name__, entity.offset, entity.length) for entity in parsed.entities]
        self.assertEqual(entities, [("TL_messageEntityBold", 0, 3), ("TL_messageEntityItalic", 2, 1)])


class UpdateShapeTests(unittest.TestCase):
    """Field defaults of TL objects that plugins probe with ``hasattr`` and ``or`` chains (``TLRPC.java``)."""

    def test_a_short_message_container_has_an_empty_update_list_and_an_update_has_none(self):
        # ``Updates`` declares ``updates = new ArrayList<>()`` for every container, the short ones included.
        short = R.TL_updateShortMessage()
        self.assertTrue(hasattr(short, "updates"))
        self.assertEqual((short.updates.size(), list(short.updates), short.updates is not None), (0, [], True))
        import _ayu_javalib
        update = _ayu_javalib.local_class("org.telegram.tgnet.tl.TL_update$TL_updateNewMessage")()
        self.assertFalse(hasattr(update, "updates"))

    def test_every_peer_has_the_three_ids_and_a_message_has_no_reply_to_msg_id(self):
        for peer in (R.TL_peerUser(), R.TL_peerChat(), R.TL_peerChannel()):
            self.assertEqual((peer.user_id, peer.chat_id, peer.channel_id), (0, 0, 0))
        self.assertFalse(hasattr(R.TL_message(), "reply_to_msg_id"))
        self.assertEqual(getattr(R.TL_message(), "reply_to_msg_id", 0), 0)

    def test_two_empty_input_peers_are_different_objects_to_a_comparison(self):
        # Java ``equals`` is identity for TL objects, so ``!=`` is true even for two of the same kind.
        self.assertTrue(R.TL_inputPeerEmpty() != R.TL_inputPeerEmpty())
        self.assertTrue(R.TL_inputPeerChannel() != R.TL_inputPeerEmpty())


class ScheduledResultTests(telegram.TelegramCase):
    """Round 14 (quote, demotivator, slashvoice, service_cleaner). ``run_on_ui_thread`` and ``run_on_queue`` post a
    Runnable: Android ignores what the callable returns. ``run_on_ui_thread(builder.show)`` returns the builder."""

    def test_the_result_of_a_scheduled_callable_is_dropped(self):
        import client_utils
        import android_utils
        scope = self.load()
        ran = []

        class Builder:
            def show(self):
                ran.append("shown")
                return self

        with bridge.runtime.context(scope):
            android_utils.run_on_ui_thread(Builder().show)
            client_utils.run_on_ui_thread(lambda: ran.append("queued") or object())
        timers = [request["arguments"] for request in self.host.requests if request["operation"] == "scheduler.schedule"]
        self.assertEqual([timer["queue"] for timer in timers], ["main", "main"])
        self.assertEqual([self.fire(scope, timer["callback"]) for timer in timers], [None, None])
        self.assertEqual(ran, ["shown", "queued"])

    def test_a_scheduled_callable_that_raises_still_fails_the_delivery(self):
        import client_utils
        scope = self.load()
        with bridge.runtime.context(scope):
            client_utils.run_on_ui_thread(lambda: 1 / 0)
        timer = [request["arguments"] for request in self.host.requests if request["operation"] == "scheduler.schedule"][-1]
        with self.assertRaises(ZeroDivisionError):
            self.fire(scope, timer["callback"])


class ServiceMessageContextTests(telegram.TelegramCase):
    """Round 15. The app now hands a service message to a message menu as ``TL_messageService`` (it used to leave the
    message out), so a plugin reads the action Android holds: its class, its simple name and its fields."""

    def test_a_menu_context_carries_the_service_message_and_its_action(self):
        import _ayu_hooks
        service = R.TL_messageService()
        service.id, service.date = 11, 100
        service.peer_id = R.TL_peerChannel()
        service.peer_id.channel_id = 500
        service.action = R.TL_messageActionChatAddUser()
        service.action.users.add(7)
        self.host.results["telegram.screen"] = None
        scope = self.load()
        with bridge.runtime.context(scope):
            context = _ayu_hooks._menu_context({"account": 0, "dialog_id": -500, "message": service.to_bridge()})
            owner = context["message"].messageOwner
            self.assertIsInstance(owner, R.TL_messageService)
            self.assertIsInstance(owner.action, R.TL_messageActionChatAddUser)
            self.assertEqual(str(owner.action.getClass().getSimpleName()), "TL_messageActionChatAddUser")
            self.assertEqual((int(owner.id), list(owner.action.users)), (11, [7]))


WAITING_HOOK = '''    def on_plugin_load(self):
        self.add_on_send_message_hook()

    def on_send_message_hook(self, account, params):
        box = {}

        def runner():
            for index in range(CALLS):
                self.log("line")
            box["result"] = "done"
        thread = threading.Thread(target=runner, daemon=True)
        thread.start()
        thread.join(20)
        params.message = box.get("result", "timeout")
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
'''


class WaitingCallbackBudgetTests(telegram.TelegramCase):
    """Round 16 (python_interpreter). A hook that starts a thread and waits for it serves that thread's bridge calls
    on the queue. They are the worker's work and workers are outside the cooperative budget; Android has no budget
    at all. Charged to the hook, a few thousand calls failed it with ``EXECUTION_TIMEOUT`` and the typed command
    was sent as it was."""

    def setUp(self):
        super().setUp()
        self.limits = dict(bridge.runtime.execution_limits)

    def tearDown(self):
        bridge.runtime.execution_limits.update(self.limits)
        super().tearDown()

    def test_bridge_calls_of_the_awaited_thread_are_not_charged_to_the_waiting_hook(self):
        imports = "import threading\nfrom base_plugin import HookResult, HookStrategy\nCALLS = 6000\n"
        scope = self.load(body=WAITING_HOOK, imports=imports)
        callback = self.host.last("telegram.hooks.send_message")["callback"]
        bridge.runtime.execution_limits["callback"] = 0.03
        result = self.fire(scope, callback, 0, {"peer": 42, "message": ">py", "complete": True})
        self.assertEqual(result["params"]["message"], "done")
        self.assertEqual(sum(1 for request in self.host.requests if request["operation"] == "log.write"), 6000)

    def test_the_hooks_own_work_is_still_charged(self):
        body = ("    def on_plugin_load(self):\n        self.add_on_send_message_hook()\n\n"
                "    def on_send_message_hook(self, account, params):\n"
                "        total = 0\n        for index in range(3000000):\n            total += index\n"
                "        return HookResult()\n")
        scope = self.load(body=body, imports="from base_plugin import HookResult, HookStrategy\n")
        callback = self.host.last("telegram.hooks.send_message")["callback"]
        bridge.runtime.execution_limits["callback"] = 0.03
        with self.assertRaises(bridge.BridgeError) as raised:
            self.fire(scope, callback, 0, {"peer": 42, "message": "x", "complete": True})
        self.assertEqual(raised.exception.code, "EXECUTION_TIMEOUT")


import test_threads_model as thread_model  # noqa: E402

QUEUE_PLUGIN = """
    def on_plugin_load(self):
        self.order = []
        self.names = set()

    def note(self, label):
        self.order.append(label)
        self.names.add((label[0], threading.current_thread().name, threading.get_ident()))

    def heavy(self):
        total = 0
        started = time.thread_time()
        while time.thread_time() - started < 0.12:
            for index in range(2000):
                total += index
        self.set_setting("heavy", "done")

    def post_heavy(self):
        return run_on_queue(self.heavy)

    def post_order(self):
        run_on_queue(lambda: self.note("p-delayed"), PLUGINS_QUEUE, 120)
        run_on_queue(lambda: self.note("p-first"))
        run_on_queue(lambda: 1 / 0)
        run_on_queue(lambda: self.note("p-second"), PLUGINS_QUEUE)
        run_on_queue(lambda: self.note("g-first"), GLOBAL_QUEUE)
        cancelled = run_on_queue(lambda: self.note("p-cancelled"), PLUGINS_QUEUE, 60)
        cancelled.cancel()
        run_on_queue(lambda: self.set_setting("order", "posted"), PLUGINS_QUEUE, 150)

    def post_late(self):
        run_on_queue(lambda: self.set_setting("late", "ran"), PLUGINS_QUEUE, 150)

    def on_plugin_unload(self):
        if getattr(self, "restore", False):
            run_on_queue(lambda: self.set_setting("bio", "restored"))
        if getattr(self, "slow", False):
            run_on_queue(lambda: (time.sleep(0.8), self.set_setting("slow", "ran")))
"""


class QueueWorkerTests(thread_model.ThreadCase):
    """Round 17 (beszel_stats). ``run_on_queue`` is Android's background ``DispatchQueue``: no time limit, serial per
    queue name, delays honoured. It ran as a callback of the Python queue under the 0.25 s CPU budget."""

    IMPORTS = "import threading\nimport time\nfrom client_utils import run_on_queue, PLUGINS_QUEUE, GLOBAL_QUEUE\n"

    def setUp(self):
        super().setUp()
        import _ayu_queues
        self.queues = _ayu_queues
        self.saved = (dict(bridge.runtime.execution_limits), _ayu_queues.UNLOAD_GRACE)

    def tearDown(self):
        bridge.runtime.execution_limits.update(self.saved[0])
        self.queues.UNLOAD_GRACE = self.saved[1]
        super().tearDown()

    def stored(self, key):
        return [request["arguments"]["value"] for request in self.host.requests
                if request["operation"] == "settings.set" and request["arguments"]["key"] == key]

    def test_a_cpu_heavy_item_finishes_outside_the_callback_budget(self):
        scope = self.load(QUEUE_PLUGIN)
        bridge.runtime.execution_limits["callback"] = 0.03
        task = self.enter(scope, scope.instance.post_heavy)
        self.pump(lambda: self.stored("heavy"), "the heavy queue item")
        self.assertEqual(self.stored("heavy"), ["done"])
        self.assertTrue(task.closed)
        self.assertFalse(task.cancelled)

    def test_each_queue_is_serial_in_posting_order_and_delays_are_honoured(self):
        scope = self.load(QUEUE_PLUGIN)
        plugin = scope.instance
        self.enter(scope, plugin.post_order)
        self.pump(lambda: self.stored("order"), "the last queue item")
        self.assertEqual([label for label in plugin.order if label[0] == "p"], ["p-first", "p-second", "p-delayed"])
        self.assertIn("g-first", plugin.order)
        threads = {(kind, name) for kind, name, _ in plugin.names}
        self.assertEqual(threads, {("p", "ayu-queue-pluginsQueue"), ("g", "ayu-queue-globalQueue")})
        self.assertNotIn(self.queue, {ident for _, _, ident in plugin.names})
        # The item that raised is logged, as Android's callback reports it, and the queue went on.
        errors = [request["arguments"]["message"] for request in self.host.requests
                  if request["operation"] == "log.write" and request["arguments"]["level"] == "error"]
        self.assertEqual(errors, ["Uncaught ZeroDivisionError in plugin thread ayu-queue-pluginsQueue"])

    def test_unload_cancels_what_was_queued_and_runs_what_the_unload_callback_queues(self):
        scope = self.load(QUEUE_PLUGIN)
        plugin = scope.instance
        plugin.restore = True
        self.enter(scope, plugin.post_late)
        bridge.unload_plugin("sample")
        operations = [request["operation"] for request in self.host.requests]
        # The cleanup item reached the host before the generation was deactivated.
        self.assertEqual(self.stored("bio"), ["restored"])
        self.assertLess(max(index for index, name in enumerate(operations) if name == "settings.set"),
                        operations.index("plugin.deactivate"))
        time.sleep(0.25)
        self.assertEqual(self.stored("late"), [])

    def test_the_unload_grace_is_bounded(self):
        scope = self.load(QUEUE_PLUGIN)
        scope.instance.slow = True
        self.queues.UNLOAD_GRACE = 0.2
        started = time.monotonic()
        bridge.unload_plugin("sample")
        self.assertLess(time.monotonic() - started, 0.7)
        self.assertEqual(self.stored("slow"), [])


import os  # noqa: E402
import struct  # noqa: E402
import tempfile  # noqa: E402

import test_wave7_images as wave7_images  # noqa: E402


def _iso(kind, *parts):
    data = b"".join(parts)
    return (len(data) + 8).to_bytes(4, "big") + kind + data


class MetadataOfOtherFilesTests(unittest.TestCase):
    """Round 18 (real_metadata). The plugin reads Exif and the retriever keys of whatever file the reply holds: an
    iPhone photo sent as a file is HEIF, and Android's ``ExifInterface`` also reads PNG, WebP and TIFF."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.tiff = wave7_images._tiff("<", [(271, 2, 6, b"Maker\0"), (272, 2, 6, b"Phone\0")],
                                       [(34855, 3, 1, struct.pack("<H", 400))])

    def file(self, name, data):
        path = os.path.join(self.directory.name, name)
        with open(path, "wb") as stream:
            stream.write(data)
        return path

    def heif(self, exif=True):
        """``ftyp``, ``meta`` with one item of type Exif whose single extent lies in ``mdat``."""
        payload = (6).to_bytes(4, "big") + b"Exif\0\0" + self.tiff
        entries = _iso(b"infe", bytes([2, 0, 0, 0]) + (1).to_bytes(2, "big") + bytes(2) + b"hvc1" + b"\0") \
            + _iso(b"infe", bytes([2, 0, 0, 0]) + (2).to_bytes(2, "big") + bytes(2) + (b"Exif" if exif else b"mime") + b"\0")
        iinf = _iso(b"iinf", bytes(4) + (2).to_bytes(2, "big") + entries)

        def iloc(offset):
            # Version 1: 4-byte offsets and lengths, no base offset, no extent index.
            row = lambda identity, start, length: (identity.to_bytes(2, "big") + bytes(2) + bytes(2) + (1).to_bytes(2, "big")
                                                   + start.to_bytes(4, "big") + length.to_bytes(4, "big"))
            return _iso(b"iloc", bytes([1, 0, 0, 0, 0x44, 0x00]) + (2).to_bytes(2, "big") + row(1, offset + len(payload), 16)
                        + row(2, offset, len(payload)))
        head = _iso(b"ftyp", b"heic", bytes(4), b"mif1heic")
        handler = _iso(b"hdlr", bytes(4) + bytes(4) + b"pict" + bytes(13))
        meta = lambda offset: _iso(b"meta", bytes(4), handler, iinf, iloc(offset))
        offset = len(head) + len(meta(0)) + 8
        return head + meta(offset) + _iso(b"mdat", payload + bytes(16))

    def test_exif_is_read_from_png_webp_tiff_and_heif(self):
        from _ayu_javalib.android_exif import ExifInterface
        png = b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + bytes(13) + bytes(4) \
            + struct.pack(">I", len(self.tiff)) + b"eXIf" + self.tiff + bytes(4) + struct.pack(">I", 0) + b"IEND" + bytes(4)
        chunk = b"Exif\0\0" + self.tiff
        chunk += b"\0" * (len(chunk) & 1)
        body = b"WEBP" + b"VP8X" + struct.pack("<I", 10) + bytes(10) + b"EXIF" + struct.pack("<I", len(b"Exif\0\0" + self.tiff)) + chunk
        webp = b"RIFF" + struct.pack("<I", len(body)) + body
        for name, data in (("a.png", png), ("a.webp", webp), ("a.tif", self.tiff), ("a.heic", self.heif())):
            with self.subTest(name=name):
                exif = ExifInterface(self.file(name, data))
                self.assertEqual((exif.getAttribute("Make"), exif.getAttribute("Model"), exif.getAttribute("ISOSpeedRatings"),
                                  exif.getAttribute("GPSLatitude")), ("Maker", "Phone", "400", None))
                exif.setAttribute("Make", None)
                with self.assertRaises(bridge.UnsupportedAPI):
                    exif.saveAttributes()
        self.assertIsNone(ExifInterface(self.file("b.heic", self.heif(exif=False))).getAttribute("Make"))
        self.assertIsNone(ExifInterface(self.file("c.heic", self.heif()[:60])).getAttribute("Make"))

    def test_the_capture_rate_is_the_item_an_android_camera_wrote_and_nothing_else(self):
        from _ayu_javalib import android_media
        keys = _iso(b"keys", bytes(4) + (2).to_bytes(4, "big") + _iso(b"mdta", b"com.android.version")
                    + _iso(b"mdta", b"com.android.capture.fps"))
        items = _iso(b"ilst", _iso((1).to_bytes(4, "big"), _iso(b"data", (1).to_bytes(4, "big") + bytes(4) + b"13")),
                     _iso((2).to_bytes(4, "big"), _iso(b"data", (23).to_bytes(4, "big") + bytes(4) + struct.pack(">f", 120.0))))
        handler = _iso(b"hdlr", bytes(8) + b"mdta" + bytes(12))
        header = _iso(b"mvhd", bytes(100))
        slow = _iso(b"ftyp", b"mp42", bytes(4), b"isommp42") + _iso(b"moov", header, _iso(b"meta", handler, keys, items))
        plain = _iso(b"ftyp", b"mp42", bytes(4), b"isommp42") + _iso(b"moov", header)
        self.assertEqual(android_media._movie_boxes(self.file("slow.mp4", slow))["capture_fps"], 120.0)
        self.assertIsNone(android_media._movie_boxes(self.file("plain.mp4", plain))["capture_fps"])


import test_pil_pixels  # noqa: E402


class AndroidSystemFontTests(test_pil_pixels.HostCase):
    """Round 15. Plugins open Android's system font files by path (``/system/fonts/Roboto-Bold.ttf``). iOS has no
    such file: a known name loads the system font in that face's weight and slant; anything else is Pillow's error."""

    def load(self, path, size=48):
        from PIL import ImageFont
        before = len(self.host.calls)
        font = ImageFont.truetype(path, size)
        return font, [arguments for name, arguments in self.host.calls[before:] if name == "image.font.load"]

    def test_a_known_file_name_is_the_system_font_in_that_weight_and_slant(self):
        for name, weight, italic in (("Roboto-Regular", 400, False), ("Roboto-Bold", 700, False), ("Roboto-Medium", 500, False),
                                     ("Roboto-Italic", 400, True), ("Roboto-BoldItalic", 700, True),
                                     ("DroidSans", 400, False), ("DroidSans-Bold", 700, False)):
            font, loads = self.load(f"/system/fonts/{name}.ttf")
            self.assertEqual(loads, [{"size": 48.0, "weight": weight, "italic": italic}], name)
            self.assertEqual((font.size, font.path), (48, f"/system/fonts/{name}.ttf"))

    def test_any_other_missing_path_raises_as_pillow_does(self):
        from PIL import ImageFont
        for path in ("/system/fonts/NoSuchFont.ttf", "/system/fonts/sub/Roboto-Bold.ttf", "/data/Roboto-Bold.ttf",
                     "Roboto-Bold.ttf", "/system/fonts/roboto-bold.ttf"):
            with self.assertRaises(OSError) as raised:
                ImageFont.truetype(path, 48)
            self.assertEqual(str(raised.exception), "cannot open resource", path)
        self.assertEqual(self.host.count("image.font.load"), 0)

    def test_a_real_file_is_still_loaded_from_its_path(self):
        import tempfile
        with tempfile.NamedTemporaryFile(suffix=".ttf") as stream:
            _, loads = self.load(stream.name, 20)
        self.assertEqual(set(loads[0]), {"size", "path", "index"})


if __name__ == "__main__":
    unittest.main()


import json  # noqa: E402
import sys  # noqa: E402

WAITING_FOR_ANSWER = '''    def on_plugin_load(self):
        self.add_on_send_message_hook()
        self.order = []

    def ask(self, label, done):
        def answered(response, error):
            self.order.append(label)
            if label == "nested":
                inner = threading.Event()
                self.ask("inner", inner)
                self.order.append("inner-" + str(inner.wait(2)))
            done.set() if hasattr(done, "set") else done.put(label)
        send_request(TLRPC.TL_help_getNearestDc(), answered)

    def on_send_message_hook(self, account, params):
        started = time.monotonic()
        if params.message == "event":
            done = threading.Event()
            self.ask("a", done)
            result = done.wait(WAIT)
        elif params.message == "queue":
            done = queue.Queue()
            self.ask("a", done)
            self.ask("b", done)
            try:
                result = [done.get(timeout=WAIT), done.get(timeout=WAIT)]
            except queue.Empty:
                result = "empty"
        elif params.message == "ui":
            done = threading.Event()
            run_on_ui_thread(done.set)
            result = done.wait(0.2)
        elif params.message == "background":
            done = threading.Event()
            client_utils.runtime.schedule(done.set, queue="stageQueue")
            result = done.wait(WAIT)
        else:
            done = threading.Event()
            self.ask(params.message, done)
            result = done.wait(WAIT)
        params.message = repr([result, self.order, time.monotonic() - started < WAIT / 2])
        return HookResult(strategy=HookStrategy.MODIFY, params=params)
'''


class WaitingForAnswersTests(telegram.TelegramCase):
    """Round 19 (songlinker). On Android a request's answer arrives on another thread, so a hook may block in
    ``Event.wait``/``Queue.get`` until its own ``send_request`` callback ran. Here the answer is a delivery queued
    behind the waiting callback; the wait hands it over through ``_ayu_host.deliver``. The fake below is the
    native queue: what the host sends while a callback runs is pending until that callback returns or asks."""

    IMPORTS = ("import queue\nimport threading\nimport time\nimport client_utils\n"
               "from base_plugin import HookResult, HookStrategy\n"
               "from client_utils import run_on_ui_thread, send_request\n"
               "from org.telegram.tgnet import TLRPC\nWAIT = 4\n")

    def setUp(self):
        super().setUp()
        self.scope = self.load(body=WAITING_FOR_ANSWER, imports=self.IMPORTS)
        self.hook = self.host.last("telegram.hooks.send_message")["callback"]
        self.pending, self.asked, self.depth, self.limit = [], [], 0, 8
        self.request_ids = iter(range(1, 100))
        failure = R.TL_error()
        failure.code, failure.text = 400, "X"
        self.failure = failure.to_bridge()
        dispatch = self.host.dispatch

        def host(text):
            request = json.loads(text)
            operation, arguments = request["operation"], request.get("arguments") or {}
            if operation == "telegram.request":
                self.host.results["telegram.request"] = next(self.request_ids)
            answer = dispatch(text)
            # The answer (and a timer) is ready at once and queued behind the running callback.
            if operation == "telegram.request":
                self.queue(arguments["callback"]["$callback"], None, self.failure)
            elif operation == "scheduler.schedule":
                self.queue(arguments["callback"]["$callback"])
            return answer

        def deliver(identifiers):
            self.asked.append(list(identifiers))
            for index, text in enumerate(self.pending):
                if json.loads(text)["callback_id"] in identifiers:
                    if self.depth >= self.limit:
                        return None
                    del self.pending[index]
                    self.depth += 1
                    try:
                        bridge.invoke_callback_json(text)
                    finally:
                        self.depth -= 1
                    return True
            return False

        native = sys.modules["_ayu_host"]
        self.native = (native, native.dispatch, getattr(native, "deliver", None))
        native.dispatch, native.deliver = host, deliver

    def tearDown(self):
        native, dispatch, deliver = self.native
        native.dispatch = dispatch
        if deliver is None:
            del native.deliver
        else:
            native.deliver = deliver
        super().tearDown()

    def queue(self, callback_id, *arguments):
        self.pending.append(json.dumps({"version": 1, "plugin_id": self.scope.plugin_id, "callback_id": callback_id,
                                        "arguments": list(arguments)}))

    def send(self, text):
        result = self.fire(self.scope, self.hook, 0, {"peer": 42, "message": text, "complete": True})
        return eval(result["params"]["message"])  # noqa: S307 - the fixture's own repr of plain values

    def test_an_event_wait_returns_when_the_request_answer_arrives(self):
        self.assertEqual(self.send("event"), [True, ["a"], True])
        self.assertEqual(self.pending, [])

    def test_queue_get_receives_two_answers_in_the_order_they_were_queued(self):
        self.assertEqual(self.send("queue"), [["a", "b"], ["a", "b"], True])

    def test_an_answer_that_waits_for_its_own_request_is_served_too(self):
        self.assertEqual(self.send("nested"), [True, ["nested", "inner", "inner-True"], True])

    def test_a_ui_runnable_is_not_run_under_a_waiting_callback(self):
        # Android: the hook is on the UI thread, the runnable is posted to it, the wait times out.
        result, _, _ = self.send("ui")
        self.assertFalse(result)
        self.assertEqual(len(self.pending), 1, "The runnable is still queued behind the hook")

    def test_a_background_queue_runnable_is_served(self):
        self.assertEqual(self.send("background")[0], True)

    def test_the_nesting_limit_holds_a_delivery_back_and_is_logged_once(self):
        self.limit = 0
        with bridge.runtime.context(self.scope):
            import threading
            import client_utils
            from org.telegram.tgnet import TLRPC
            done = threading.Event()
            client_utils.send_request(TLRPC.TL_help_getNearestDc(), lambda response, error: done.set())
            self.assertFalse(done.wait(0.1))
        logs = [request for request in self.host.requests if request["operation"] == "log.write"
                and "held back" in request["arguments"]["message"]]
        self.assertEqual(len(logs), 1)
        self.assertEqual(len(self.pending), 1)

    def test_served_answers_are_not_charged_to_the_waiting_hook(self):
        limits = dict(bridge.runtime.execution_limits)
        try:
            bridge.runtime.execution_limits["callback"] = 0.05
            before = bridge.runtime.collection_time
            self.assertEqual(self.send("queue")[0], ["a", "b"])
            self.assertGreater(bridge.runtime.collection_time, before)
        finally:
            bridge.runtime.execution_limits.update(limits)

    def test_a_wait_without_anything_to_serve_is_the_plain_wait(self):
        with bridge.runtime.context(self.scope):
            import threading
            started = time.monotonic()
            self.assertFalse(threading.Event().wait(0.05))
            self.assertGreaterEqual(time.monotonic() - started, 0.05)
        self.assertEqual(self.asked, [])
