"""``FileLoader.getPathToAttach`` of a photo size that is inline bytes.

Android answers ``new File("")`` for a stripped or path size: plugins ask for the path of ``photo.sizes.get(0)``,
which is the stripped thumbnail, before they look for a real size. The host is synthetic.
"""
from __future__ import annotations

import unittest

import test_telegram_host as telegram  # first: it puts the SDK on the path
import ayu_bridge as bridge
from _ayu_javalib import telegram_messenger as messenger

TLRPC = messenger.TLRPC


class InlinePhotoSizePathTests(telegram.TelegramCase):
    def test_an_inline_size_has_no_file_and_asks_the_host_nothing(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            loader = messenger.FileLoader.getInstance(0)
            for cls in (TLRPC.TL_photoStrippedSize, TLRPC.TL_photoPathSize):
                path = loader.getPathToAttach(cls(), True)
                self.assertEqual((path.getPath(), path.exists()), ("", False))
        self.assertNotIn("telegram.files.path", [name for name, _ in self.host.calls])


if __name__ == "__main__":
    unittest.main()
