"""Alert setters that cost a plugin its dialog, and the size of an item list.

``set_top_animation``/``set_top_image``/``set_top_drawable`` name a picture above the title that the host's system
alert has no place for: the dialog is shown without it. A builder setter called for a dialog on screen only fills
a field, on Android too. ``set_items`` takes Android-sized lists.
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import ayu_bridge as bridge
import test_sdkport_ui as ui
import test_wave5_dialogs as progress
from _ayu_javalib import java_lang
from ui.alert import MAX_ITEMS, AlertDialogBuilder

SWIFT = Path(__file__).resolve().parents[2] / "Integration" / "AyuPluginApplicationBridge.swift"


class TopDecorationTests(ui.Case):
    def test_a_dialog_with_a_top_animation_or_image_is_shown_with_its_text_and_buttons(self):
        scope = self.load()
        clicks = []
        with bridge.runtime.context(scope):
            loading = AlertDialogBuilder(None).set_title("Recognising")
            self.assertIs(loading.set_top_animation(0x7F120001, 60, True, 0, None), loading)
            loading.set_top_animation_is_new(True).set_negative_button("Stop").show()
            loading.dismiss()
            result = AlertDialogBuilder(None).set_title("Track").set_message("Artist - Title")
            self.assertIs(result.set_top_animation(java_lang.Integer(0x7F120002), 40, False, 0), result)
            self.assertIs(result.set_top_image(0x7F080001, 0), result)
            self.assertIs(result.set_top_drawable(object(), -1), result)
            result.set_positive_button("Open", lambda dialog, which: clicks.append(which)).show()
        first, second = self.host.presented()
        self.assertEqual((first["title"], first["negative_button"]["text"]), ("Recognising", "Stop"))
        self.assertEqual((second["title"], second["message"], second["positive_button"]["text"]),
                         ("Track", "Artist - Title", "Open"))
        # Nothing about the decoration is sent to a host that cannot draw it.
        self.assertEqual(sorted(second), ["context", "message", "positive_button", "title"])
        ui.invoke("sample", second["positive_button"]["on_click"], [None, -1])
        self.assertEqual(clicks, [-1])
        logged = self.host.logged()
        # Said once per kind and plugin generation, not once per dialog.
        self.assertEqual(sum("the top animation is not drawn on iOS" in line for line in logged), 1)
        self.assertEqual(sum("the top image is not drawn on iOS" in line for line in logged), 1)


class OnScreenSetterTests(ui.Case):
    def setUp(self):
        super().setUp()
        self.host = progress.Host()    # also answers the loading dialog's setProgress
        sys.modules["_ayu_host"].dispatch = self.host.dispatch

    def test_a_builder_setter_on_a_visible_dialog_stores_the_field_like_android(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            builder = AlertDialogBuilder(None, AlertDialogBuilder.ALERT_TYPE_LOADING)
            builder.set_title("Deleting").set_message("0 / 40").set_negative_button("Stop")
            builder.set_progress(0)
            builder.show()
            # What a deletion loop does on every step: neither call may stop the other.
            self.assertIs(builder.set_message("10 / 40"), builder)
            builder.set_progress(java_lang.Integer(25))
            self.assertIs(builder.set_title("Still deleting"), builder)
            self.assertIs(builder.set_positive_button("OK"), builder)
            self.assertTrue(builder.get_dialog().isShowing())
            # Android has built the views by now: nothing is redrawn, so nothing more is presented.
            self.assertEqual(len(self.host.presented()), 1)
            self.assertEqual(self.host.presented()[0]["message"], "0 / 40")
            self.assertEqual(self.host.calls, [("setProgress", [25])])
            # The stored description is what the next show presents.
            builder.dismiss()
            builder.show()
            shown = self.host.presented()[1]
            self.assertEqual((shown["title"], shown["message"], shown["positive_button"]["text"]),
                             ("Still deleting", "10 / 40", "OK"))

    def test_a_plain_alert_takes_the_same_setters_on_screen(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            builder = AlertDialogBuilder(None).set_title("T").set_message("M").set_positive_button("OK")
            builder.show()
            builder.set_message("later").set_title("later title").set_items(["a", "b"])
            self.assertEqual(len(self.host.presented()), 1)
            # The cancel policy is behaviour, not a field: changing it on a visible system alert stays refused.
            with self.assertRaises(bridge.UnsupportedAPI):
                builder.set_cancelable(False)


class ItemLimitTests(ui.Case):
    def test_item_lists_longer_than_32_are_presented(self):
        scope = self.load()
        labels = ["Genre %d" % index for index in range(36)]
        picked = []
        with bridge.runtime.context(scope):
            AlertDialogBuilder(None).set_title("Genres").set_items(labels, lambda dialog, which: picked.append(which)).show()
            AlertDialogBuilder(None).set_items(["x"] * MAX_ITEMS)
            for bad in ([], ["x"] * (MAX_ITEMS + 1), ["ok", ""]):
                with self.assertRaises(ValueError):
                    AlertDialogBuilder(None).set_items(bad)
        config = self.host.presented()[0]
        self.assertEqual(config["items"]["labels"], labels)
        ui.invoke("sample", config["items"]["on_click"], [None, 35])
        self.assertEqual(picked, [35])

    def test_the_bound_is_the_hosts(self):
        text = SWIFT.read_text(encoding="utf-8")
        self.assertIn("static let maximumAlertItems = %d" % MAX_ITEMS, text)
        self.assertIn("(1...Self.maximumAlertItems).contains(labels.count)", text)
        self.assertGreaterEqual(MAX_ITEMS, 128)


if __name__ == "__main__":
    unittest.main()
