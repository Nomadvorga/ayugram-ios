"""Android's single-file sends over a synthetic Telegram host."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import test_telegram_host as host
import test_bridge as harness
import ayu_bridge as bridge
import client_utils as client
from _ayu_javalib import java_lang as lang, java_util, telegram_messenger as messenger, telegram_tl as tl

R = tl.TLRPC
Helper = messenger.SendMessagesHelper
SEND = "telegram.send_message"


def blockers(imports, code):
    text = harness.source("preparing", imports=imports, body="    def on_plugin_load(self):\n        " + code + "\n")
    report = json.loads(bridge.preflight_plugin_json(text))
    return sorted((item["code"], item["detail"]) for item in report["blockers"])


class PrepareDocumentTests(host.TelegramCase):
    def test_explicit_sdk_import_and_editable_upload_description(self):
        imports = "from client_utils import _prepare_document\n"
        self.assertEqual(blockers(imports, "_prepare_document('/example')"), [])
        namespace = {}
        exec("from client_utils import *", namespace)
        self.assertIn("send_document", namespace)
        self.assertNotIn("_prepare_document", namespace)
        scope = self.load(imports=imports)
        self.host.results["telegram.connection"] = {
            "time_ms": 1_790_000_123_456, "time_difference": 17, "state": 3, "datacenter_id": 2}
        with bridge.runtime.context(scope), tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "папка.Файл.WeBp"
            path.write_bytes(b"\x00\xffsample")
            doc = scope.module._prepare_document(str(path))
            self.assertIsInstance(doc, R.TL_document)
            self.assertEqual(self.host.last("telegram.connection"), {"account": 0})
            self.assertEqual((doc.id, doc.access_hash, doc.file_reference, doc.dc_id, doc.date, doc.size, doc.mime_type),
                             (0, 0, b"", 0, 1_790_000_123, 8, "image/webp"))
            self.assertTrue(doc.thumbs.isEmpty())
            self.assertEqual(doc.attributes.size(), 1)
            self.assertIsInstance(doc.attributes.get(0), R.TL_documentAttributeFilename)
            self.assertEqual(doc.attributes.get(0).file_name, path.name)
            doc.attributes.get(0).file_name = "changed.webp"
            client.get_client(3).send_message({"peer": -45, "path": str(path), "document": doc, "caption": "file"})
            sent = self.host.last(SEND)
            self.assertEqual(sent, {"account": 3, "params": {"peer": -45, "path": str(path), "document": doc.to_bridge(),
                                                             "caption": "file"}})
            self.assertEqual(tl.from_bridge(sent["params"]["document"]).attributes[0].file_name, "changed.webp")
            self.assertEqual(scope.module._prepare_document(str(path), "image/custom").mime_type, "image/custom")
            other = path.rename(path.with_suffix(".unknown_ext"))
            self.assertEqual(client._prepare_document(str(other)).mime_type, "application/octet-stream")
            before = len(self.host.calls)
            self.assertIsNone(client._prepare_document(str(path)))
            with self.assertRaises(TypeError):
                client._prepare_document(str(other), 0)
            self.assertEqual(len(self.host.calls), before)


class FileSendTests(host.TelegramCase):
    def setUp(self):
        super().setUp()
        self.scope = self.load()
        self.enterContext(bridge.runtime.context(self.scope))
        self.account = client.get_account_instance(3)
        self.reply = messenger.MessageObject(3, host.text_message(27, dialog=8))
        self.top = messenger.MessageObject(3, host.text_message(11, dialog=42))
        self.entity = R.TL_messageEntityBold()
        self.entity.offset, self.entity.length = 1, 2
        self.entities = java_util.ArrayList([self.entity])
        self.caption = "A🚀 <b>literal</b> "
        self.photo = [self.account, "/cache/a.jpg", None, 42, self.reply, self.top, None, self.caption, self.entities,
                      None, None, 0, None, False, 2000, 0, None]
        self.long_photo = [self.account, "/cache/a.png", None, None, 42, self.reply, self.top, None, None, self.entities,
                           None, None, 0, None, None, False, 2000]
        self.doc = [self.account, "/cache/a.bin", "/cache/original.bin", None, self.caption, "application/octet-stream",
                    42, self.reply, self.top, None, None, None, False, 2000, None, None]
        self.video = [self.account, "/cache/movie.mp4", None, None, None, 42, self.reply, self.top, None, None,
                      self.entities, 0, None, False, 2000, 120, False, True, self.caption, None, 91, 0]

    def assert_send(self, method, args, kind, *, entities=True, **extra):
        self.host.calls.clear()
        self.assertIsNone(method(*args))
        params = {"peer": 42, "path": str(args[1]), "caption": self.caption, "notify": False, "scheduleDate": 2000,
                  "replyToMsg": {"dialog_id": 8, "id": 27, "message": self.reply.messageOwner.to_bridge()},
                  "replyToTopMsg": {"dialog_id": 42, "id": 11, "message": self.top.messageOwner.to_bridge()},
                  "attach": {"kind": kind}}
        if entities:
            params["entities"] = [self.entity.to_bridge()]
        params.update(extra)
        self.assertEqual(self.host.calls, [(SEND, {"account": 3, "params": params})])

    def test_short_photo_uses_sending_account_and_utf16_entities(self):
        self.photo[1], self.photo[3] = lang.String(self.photo[1]), lang.Long(42)
        self.photo[11], self.photo[13], self.photo[14] = lang.Integer(0), lang.Boolean(False), lang.Integer(2000)
        self.photo[15] = lang.Integer(1)  # ChatActivity.MODE_SCHEDULED
        with client.account_scope(7):
            self.assert_send(self.account.getSendMessagesHelper().prepareSendingPhoto, self.photo, "photo")
        self.assertIs(self.entities.get(0), self.entity)

    def test_extended_and_legacy_photo_slots_preserve_send_options(self):
        effect = 2**60 + 5
        self.assert_send(Helper.prepareSendingPhoto, self.long_photo + [0, False, self.caption, None, effect, 0],
                         "photo", effect_id=effect)
        self.assert_send(Helper.prepareSendingPhoto, self.long_photo + [0, False, self.caption, None, 0, 0, 0], "photo")
        tail = [120, 0, lang.Boolean(True), self.caption, None, lang.Long(effect), 0, 0, None]
        self.assert_send(Helper.prepareSendingPhoto, self.long_photo + tail, "document", scheduleRepeatPeriod=120, effect_id=effect)

    def test_legacy_photo_without_replies_or_entities_omits_defaults(self):
        peer = -(2**53 + 17)
        args = [self.account, "/cache/a.png", None, None, lang.Long(peer), None, None, None, None, java_util.ArrayList(),
                None, None, 0, None, None, True, 0, 0, False, None, None, 0, 0, 0]
        Helper.prepareSendingPhoto(*args)
        self.assertEqual(self.host.calls, [(SEND, {"account": 3, "params": {"peer": peer, "path": args[1], "caption": "",
                                                                           "attach": {"kind": "photo"}}})])

    def test_document_uses_local_path_and_sends_only_once(self):
        self.assert_send(Helper.prepareSendingDocument, self.doc + [True], "document", entities=False, invert_media=True)
        self.assert_send(Helper.prepareSendingDocument, self.doc + [0, False], "document", entities=False)
        self.doc[1] = "/cache/music.MP3"
        self.assert_send(Helper.prepareSendingDocument, self.doc + [False], "audio", entities=False)

    def test_one_document_with_caption_entities_and_schedule(self):
        args = [self.account, java_util.ArrayList([self.doc[1]]), [self.doc[2]], None, self.caption, self.entities,
                *self.doc[5:14], 120, None, None, 11, True, 0, 0, None]
        for tail in ([], [None, None, None, False]):
            self.assert_send(Helper.prepareSendingDocuments, args + tail, "document", path=self.doc[1],
                             effect_id=11, scheduleRepeatPeriod=120, invert_media=True)
        plain = args[:5] + self.doc[5:] + [0, False, 0]
        self.assert_send(Helper.prepareSendingDocuments, plain, "document", path=self.doc[1], entities=False)
        self.host.calls.clear()
        for index, invalid in ((1, []), (1, ["/a", "/b"]), (2, []), (3, [object()]), (23, object()), (26, True)):
            bad = args + [None, None, None, False]
            bad[index] = invalid
            with self.subTest(index=index), self.assertRaises(bridge.UnsupportedAPI):
                Helper.prepareSendingDocuments(*bad)
        self.assertEqual(self.host.calls, [])

    def test_video_spoiler_invert_and_force_document(self):
        for tail in ([], [0, None], [0, None, True]):
            self.assert_send(Helper.prepareSendingVideo, self.video + tail, "video", effect_id=91, scheduleRepeatPeriod=120,
                             hasMediaSpoilers=True, **({"invert_media": True} if len(tail) == 3 else {}))
        self.video[16:18] = [True, False]
        self.assert_send(Helper.prepareSendingVideo, self.video, "document", effect_id=91, scheduleRepeatPeriod=120)

    def test_picker_entry_preserves_photo_quality_and_refuses_partial_albums(self):
        entry = bridge.runtime.jclass("org.telegram.messenger.SendMessagesHelper$SendingMediaInfo")()
        self.assertIsInstance(entry, Helper.SendingMediaInfo)
        self.assertEqual((entry.uri, entry.path, entry.entities, entry.ttl, entry.isVideo), (None, None, None, 0, False))
        entry.path, entry.caption, entry.entities = "/draft.jpg", self.caption, self.entities
        entry.highQuality, entry.hasMediaSpoilers = True, True
        first = [self.account, java_util.ArrayList([entry]), 42, self.reply, self.top, None, None, False, False, None]
        last = [False, 2000, 90, 0, False, None, None, 45, True, 0, 0, None]
        for args in (first + last, first + [None] + last, first + [None] + last + [None, False]):
            self.assert_send(Helper.prepareSendingMedia, args, "photo", path=entry.path, scheduleRepeatPeriod=90,
                             effect_id=45, sendingHighQuality=True, hasMediaSpoilers=True, invert_media=True)
        self.host.calls.clear()
        with self.assertRaises(AttributeError):
            entry.extra = 1
        for field, value in (("uri", object()), ("params", {"x": "y"}), ("isVideo", True), ("isLivePhoto", True),
                             ("videoEditedInfo", object()), ("stars", 1), ("canDeleteAfter", True)):
            original = getattr(entry, field)
            setattr(entry, field, value)
            with self.subTest(field=field), self.assertRaises(bridge.UnsupportedAPI):
                Helper.prepareSendingMedia(*first, *last)
            setattr(entry, field, original)
        first[1].add(Helper.SendingMediaInfo())
        with self.assertRaises(bridge.UnsupportedAPI):
            Helper.prepareSendingMedia(*first, *last)
        self.assertEqual(self.host.calls, [])

    def test_preflight_resolves_static_and_nested_java_members(self):
        imports = "from org.telegram.messenger import SendMessagesHelper as H\n"
        code = ("info = H.SendingMediaInfo()\n        info.path = '/draft.jpg'\n        info.highQuality = True\n"
                "        H.prepareSendingMedia(*self.params)\n        H.prepareSendingDocument(*self.document)\n"
                "        H.prepareSendingPhoto(*self.photo)\n        H.prepareSendingVideo(*self.video)")
        self.assertEqual(blockers(imports, code), [])

    def test_sdk_file_helpers_keep_explicit_data_or_fail_before_dispatch(self):
        api = client.get_client(3)
        api.send_photo(42, "/photo.jpg", self.caption, lang.Boolean(True), entities=self.entities,
                       notify=lang.Boolean(False), scheduleDate=lang.Integer(123))
        self.assertEqual(self.host.calls, [(SEND, {"account": 3, "params": {
            "peer": 42, "path": "/photo.jpg", "caption": self.caption, "entities": [self.entity.to_bridge()],
            "sendingHighQuality": True, "notify": False, "scheduleDate": 123, "attach": {"kind": "photo"}}})])
        self.host.calls.clear()
        for options in ({"message": "instead"}, {"document": R.TL_document()}, {"path": "/other"},
                        {"entities": self.entities, "parse_mode": "HTML"}, {"entities": [R.TL_user()]},
                        {"sendingHighQuality": False}, {"notify": 0}, {"forceDocument": True}, {"attach": {"kind": "video"}}):
            with self.subTest(options=options), self.assertRaises((TypeError, bridge.UnsupportedAPI)):
                api.send_photo(42, "/photo.jpg", self.caption, True, **options)
        with self.assertRaises(TypeError):
            api.send_document(42, "/doc.pdf", document=R.TL_photo())
        self.assertEqual(self.host.calls, [])

    def test_bad_slots_wrong_overloads_and_unsupported_modes_do_not_send(self):
        wrong = messenger.MessageObject(1, host.text_message())
        photo = self.long_photo + [120, 0, False, self.caption, None, 15, 0, 0, None]
        for method, args, invalid in (
                (Helper.prepareSendingPhoto, self.photo, [(0, 3), (1, ""), (1, "content://path"), (1, "/x.gif"),
                 (1, "/x.webp"), (2, object()), (3, 0), (3, True), (3, 2**63), (3, 1 << 62), (4, wrong), (4, 27),
                 (5, self.reply), (6, object()), (7, {}), (8, [R.TL_peerUser()]), (8, {}), (9, [R.TL_inputDocument()]),
                 (10, object()), (11, 5), (11, False), (12, self.reply), (13, 0), (14, -1), (14, 2**31), (15, 5), (16, {})]),
                (Helper.prepareSendingPhoto, self.photo[:14] + [0, 0, None], [(15, 1)]),
                (Helper.prepareSendingPhoto, photo, [(2, "/thumb"), (7, object()), (14, object()), (16, 0), (17, -1),
                 (19, 1), (22, 2**63), (23, 1), (24, 1), (25, object())]),
                (Helper.prepareSendingPhoto, self.long_photo + [0, False, self.caption, None, 0, 0, 0], [(21, 1), (22, 1), (23, 1)]),
                (Helper.prepareSendingDocument, self.doc + [0, False], [(2, None), (3, object()), (4, 1), (5, 2),
                 (9, object()), (10, object()), (11, self.reply), (14, object()), (15, "shortcut"), (16, 4), (17, 0)]),
                (Helper.prepareSendingVideo, self.video, [(2, object()), (3, "/thumb"), (4, R.TL_photo()), (16, True)])):
            for index, value in invalid:
                bad = list(args)
                bad[index] = value
                with self.subTest(method=method.__name__, index=index, value=value), self.assertRaises(
                        (bridge.UnsupportedAPI, TypeError, ValueError)):
                    method(*bad)
            with self.assertRaises(TypeError):
                method(*args[:15])
        for offset, length in ((-1, 2), (1, 1), (2, 1), (1, 0), (0, 999)):
            self.entity.offset, self.entity.length = offset, length
            with self.assertRaises(ValueError):
                Helper.prepareSendingPhoto(*self.photo)
        self.assertEqual(self.host.calls, [])

    def test_ogg_preserves_voice_and_music_metadata(self):
        from _ayu_javalib import android_media
        from types import SimpleNamespace
        parsed = SimpleNamespace(tags={"title": ["clip"], "artist": ["artist"]}, info=SimpleNamespace(length=1.25))
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(android_media, "_load", return_value=(parsed, parsed, "audio/ogg")):
            file = Path(directory) / "audio.ogg"
            self.doc[1] = self.doc[2] = str(file)
            self.doc[5] = "audio/ogg"
            for codec, voice in ((b"OpusHead", True), (b"\x01vorbis\x00", False)):
                file.write_bytes(b"OggS" + bytes(22) + b"\x01\x08" + codec)
                Helper.prepareSendingDocument(*self.doc, 0, False)
                sent = self.host.last(SEND)
                self.assertEqual((sent["account"], sent["params"]["path"], sent["params"]["attach"]),
                                 (3, str(file), {"kind": "document"}))
                doc = tl.from_bridge(sent["params"]["document"], R.Document)
                self.assertEqual((doc.size, doc.mime_type, doc.attributes[0].file_name), (file.stat().st_size, "audio/ogg", file.name))
                audio = doc.attributes[1]
                self.assertEqual((audio.voice, audio.duration, audio.title, audio.performer), (voice, 2, "clip", "artist"))
            file.write_bytes(b"invalid")
            with self.assertRaises(bridge.UnsupportedAPI):
                Helper.prepareSendingDocument(*self.doc, False)
            self.assertEqual(len(self.host.calls), 2)


class OperationTests(host.TelegramCase):
    operations = ()

    def test_preflight_and_runtime_require_the_operation_even_on_an_unknown_receiver(self):
        for method in ("prepareSendingPhoto", "prepareSendingDocument", "prepareSendingDocuments", "prepareSendingVideo",
                       "prepareSendingMedia"):
            self.assertEqual(blockers("", f"self.helper.{method}()"), [("OPERATION", f"{SEND} ({method}())")])
        self.assertEqual(blockers("from client_utils import _prepare_document\n", "_prepare_document('/file')"),
                         [("OPERATION", "telegram.connection (client_utils._prepare_document)")])
        scope = self.load()
        with bridge.runtime.context(scope):
            with self.assertRaises(bridge.UnsupportedAPI):
                Helper.prepareSendingDocument(messenger.AccountInstance(0), "/file", "/file", None, "", None, 3,
                                              None, None, None, None, None, True, 0, None, None, False)
            with self.assertRaises(bridge.UnsupportedAPI):
                client._prepare_document(__file__)
        self.assertEqual(self.host.calls, [])


if __name__ == "__main__":
    unittest.main()
