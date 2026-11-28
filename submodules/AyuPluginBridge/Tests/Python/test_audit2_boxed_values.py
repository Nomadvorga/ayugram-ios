"""``java.lang`` boxes where a Java method takes the primitive or the box.

``Integer``/``Long``/``Short``/``Byte`` subclass ``int`` here and the SDK validates by exact type (``True`` is an
``int`` too), so a box was refused where Android unboxes it: ``ArrayList.add(Integer(id))`` then ``deleteMessages``,
``getChat(Long(-dialog_id))``, ``req.id.add(Integer(id))``. The number that crosses the wire is a plain JSON number.
"""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import _ayu_javalib
import ayu_bridge as bridge
import client_utils as client
import plugin_settings
import test_telegram_actions as actions
import test_telegram_host as base
from _ayu_javalib import concurrency, java_lang as lang, java_util
from _ayu_javalib import telegram_messenger as messenger
from _ayu_javalib import telegram_tl as tl
from ui.bulletin import BulletinHelper

R = base.R
Integer, Long, Short, Byte, Float, Double, Boolean, String = (
    lang.Integer, lang.Long, lang.Short, lang.Byte, lang.Float, lang.Double, lang.Boolean, lang.String)


def plain(value):
    """Every number of a wire value is exactly ``int``/``float``, never a subclass."""
    if isinstance(value, dict):
        return all(plain(item) for item in value.values())
    if isinstance(value, (list, tuple)):
        return all(plain(item) for item in value)
    return value is None or type(value) in (bool, int, float, str)


class UnboxTests(unittest.TestCase):
    def test_a_box_becomes_its_primitive_and_everything_else_is_untouched(self):
        for box, expected in ((Integer(5), 5), (Long(-7), -7), (Short(3), 3), (Byte(-1), -1), (Float(1.5), 1.5),
                              (Double(2.5), 2.5), (Boolean.TRUE, True), (Boolean(False), False),
                              (String("x"), "x"), (lang.Character("c"), "c")):
            found = _ayu_javalib.unbox(box)
            self.assertIs(type(found), type(expected), box)
            self.assertEqual(found, expected)
        marker = object()
        for value in (True, False, 5, 1.5, "a", None, marker, [Integer(1)]):
            self.assertIs(_ayu_javalib.unbox(value), value)
        self.assertIs(lang.unbox, _ayu_javalib.unbox)


class BoxedMessengerTests(actions.ActionCase):
    def test_delete_messages_takes_a_list_of_boxed_ids_and_sends_plain_numbers(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = messenger.MessagesController.getInstance(0)
            ids = java_util.ArrayList()
            ids.add(Integer(7))
            ids.add(Integer.valueOf(9))
            ids.add(11)
            controller.deleteMessages(ids, None, None, Long(-55), 0, True, 0)
            controller.deleteMessages([Long(8)], None, None, Long.valueOf(42), Integer(0), Boolean.TRUE, Integer(0))
            sent = self.host.named("telegram.action.delete_messages")
            self.assertEqual(sent, [{"account": 0, "dialog_id": -55, "ids": [7, 9, 11], "revoke": True},
                                    {"account": 0, "dialog_id": 42, "ids": [8], "revoke": True}])
            self.assertTrue(plain(sent))
            # What the host is handed is the JSON text of plain numbers.
            request = self.host.requests[-1]
            self.assertIn('"ids":[8]', json.dumps(request, separators=(",", ":")))
            # A boolean is still not a message id, and a box does not lift the range.
            self.host.calls.clear()
            for bad in ([True], [Boolean.TRUE], [1.0], [Double(1.0)], ["1"], [String("1")], [Long(2 ** 31)]):
                with self.assertRaises(TypeError):
                    controller.deleteMessages(bad, None, None, 42, 0, True, 0)
            with self.assertRaises(TypeError):
                controller.deleteMessages([1], None, None, True, 0, True, 0)
            self.assertEqual(self.host.calls, [])

    def test_dialog_zero_deletes_by_account_wide_id(self):
        # Android's ``dialogId == 0``: no dialog, the ids are those of messages outside channels.
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = messenger.MessagesController.getInstance(0)
            ids = java_util.ArrayList()
            for value in (41, 42, 41):
                ids.add(Integer(value))
            controller.deleteMessages(ids, None, None, 0, 0, False, 0)
            controller.deleteMessages([7], None, None, Long(0), True, 0)
            self.assertEqual(self.host.named("telegram.action.delete_messages"), [
                {"account": 0, "dialog_id": 0, "ids": [41, 42], "revoke": False},
                {"account": 0, "dialog_id": 0, "ids": [7], "revoke": True}])

    def test_peer_lookups_take_a_boxed_id(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            controller = messenger.MessagesController.getInstance(0)
            controller.getChat(Long(5))
            controller.getChat(Long.valueOf(-int(-6)))
            controller.getUser(Long(7))
            controller.getUser(Integer(8))
            lookups = [call for name, call in self.host.calls if name == "telegram.peer"]
            self.assertEqual([(call["kind"], call["id"]) for call in lookups],
                             [("chat", 5), ("chat", 6), ("user", 7), ("user", 8)])
            self.assertTrue(plain(lookups))
            for bad in (True, Boolean.TRUE, 5.0, Double(5.0), "5"):
                with self.assertRaises(TypeError):
                    controller.getChat(bad)
            self.assertIs(type(messenger.MessagesController.getInstance(Integer(0)).currentAccount), int)
            with self.assertRaises((TypeError, ValueError)):
                messenger.MessagesController.getInstance(True)

    def test_send_message_and_request_helpers_take_boxes(self):
        scope = self.load()
        self.host.results["telegram.request"] = 7
        with bridge.runtime.context(scope):
            request = R.TL_help_getConfig()
            self.assertEqual(client.send_request(request, lambda response, error: None), 7)
            self.assertEqual(client.get_connections_manager().sendRequest(request, None, Integer(0)), 7)
            self.assertEqual(self.host.last("telegram.request")["flags"], 0)
            self.assertIs(type(self.host.last("telegram.request")["flags"]), int)


class BoxedTLTests(unittest.TestCase):
    def test_integer_fields_and_vectors_encode_a_box_as_its_number(self):
        boxed, unboxed = R.TL_messages_deleteMessages(), R.TL_messages_deleteMessages()
        boxed.revoke = unboxed.revoke = True
        boxed.id.add(Integer(7))
        boxed.id.add(Integer.valueOf(8))
        unboxed.id.add(7)
        unboxed.id.add(8)
        self.assertEqual(boxed.to_bridge(), unboxed.to_bridge())

        boxed, unboxed = R.TL_channels_deleteMessages(), R.TL_channels_deleteMessages()
        for request, wrap, short in ((boxed, Long, Integer), (unboxed, int, int)):
            request.channel = R.TL_inputChannel()
            request.channel.channel_id, request.channel.access_hash = wrap(5), wrap(-(2 ** 62))
            request.id.add(short(3))
        self.assertEqual(boxed.to_bridge(), unboxed.to_bridge())

    def test_a_boolean_is_still_not_an_integer_field(self):
        for bad in (True, Boolean.TRUE, 1.5, Double(1.0), "1"):
            request = R.TL_messages_deleteMessages()
            request.id.add(bad)
            with self.assertRaises(TypeError, msg=repr(bad)):
                request.to_bridge()
        request = R.TL_inputChannel()
        request.channel_id = Long(2 ** 62)
        request.to_bridge()
        with self.assertRaises(OverflowError):
            Integer(2 ** 31)

    def test_stream_writers_take_boxes(self):
        left, right = tl.SerializedData(), tl.SerializedData()
        left.writeInt32(Integer(-2))
        left.writeInt64(Long(2 ** 40))
        left.writeBool(Boolean.TRUE)
        left.writeDouble(Double(1.5))
        left.writeByte(Byte(-1))
        right.writeInt32(-2)
        right.writeInt64(2 ** 40)
        right.writeBool(True)
        right.writeDouble(1.5)
        right.writeByte(-1)
        self.assertEqual(bytes(left.toByteArray()), bytes(right.toByteArray()))
        for bad in (True, Boolean.TRUE):
            with self.assertRaises(TypeError):
                tl.SerializedData().writeInt32(bad)
        with self.assertRaises(TypeError):
            tl.SerializedData().writeBool(Integer(1))


class BoxedWireTests(base.TelegramCase):
    def test_the_encoder_sends_the_plain_value_of_every_box(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            encoded = bridge.runtime.encode({"a": Integer(1), "b": [Long(2 ** 40), Short(2), Byte(3)], "c": Float(0.5),
                                             "d": Double(1.25), "e": Boolean.TRUE, "f": String("text"),
                                             "g": lang.Character("c")})
        self.assertEqual(encoded, {"a": 1, "b": [2 ** 40, 2, 3], "c": 0.5, "d": 1.25, "e": True, "f": "text", "g": "c"})
        self.assertTrue(plain(encoded))
        self.assertEqual(json.dumps(encoded["b"]), "[1099511627776, 2, 3]")

    def test_sdk_helpers_take_boxes_where_java_does(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            plugin_settings._persistent({"count": Integer(3), "ratio": Double(0.5), "on": Boolean.TRUE})
            counter = concurrency.AtomicInteger(Integer(4))
            self.assertEqual(counter.addAndGet(Integer(2)), 6)
            flag = concurrency.AtomicBoolean(Boolean.TRUE)
            self.assertIs(flag.get(), True)
            with self.assertRaises(TypeError):
                concurrency.AtomicInteger(True)
            self.assertIsNone(BulletinHelper._icon(Integer(0)))    # 0 is "no icon", boxed or not


if __name__ == "__main__":
    unittest.main()
