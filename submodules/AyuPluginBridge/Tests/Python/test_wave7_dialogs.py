"""``android.app.Dialog`` is a window of its own now: see ``test_android_window``. This file keeps the wave 7 pin that
a black full-screen theme presents the content view alone, in the terms of the window the host is given."""
from __future__ import annotations

import test_android_window as window

import ayu_bridge as bridge


class FullscreenDialogTests(window.Case):
    def test_presents_the_content_view_alone_over_the_whole_screen(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            style = bridge.runtime.jclass("android.R").style
            dialog = bridge.runtime.jclass("android.app.Dialog")(None, style.Theme_Black_NoTitleBar_Fullscreen)
            dialog.setContentView(self.view())
            dialog.show()
            self.assertTrue(hasattr(dialog, "getWindow"))
        (config,) = self.host.dialogs()
        described = config["window"]
        self.assertEqual((described["width"], described["height"], described["dim"], described["inset"]), (-1, -1, 0.0, 0))
        self.assertEqual((described["background"], described["status_bar_hidden"]), (-0x1000000, True))
        self.assertEqual(self.host.presented(), [], "no alert is involved")
