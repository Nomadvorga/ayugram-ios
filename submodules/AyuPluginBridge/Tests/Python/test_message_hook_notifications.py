"""Android account-notification shape at the message-hook compatibility boundary."""
from pathlib import Path
import unittest


BRIDGE = Path(__file__).resolve().parents[2]


class MessageHookNotificationSemanticsTests(unittest.TestCase):
    def test_global_active_account_change_keeps_android_account_and_payload_slots(self):
        """Android's global center reports account=-1 and posts the new index in args."""
        source = (BRIDGE / "Integration/AyuPluginApplicationBridge.swift").read_text(encoding="utf-8")
        marker = "    private func accountChanged(_ index: Int64) {"
        self.assertIn(marker, source)
        body = source.split(marker, 1)[1].split("\n    }", 1)[0]

        self.assertIn(
            "observation.sink.send([.integer(observation.event), .integer(-1), .array([.integer(index)])])",
            body,
            "Android's getGlobalInstance() has currentAccount=-1; switchToAccount posts the new index as its sole argument",
        )


if __name__ == "__main__":
    unittest.main()
