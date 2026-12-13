"""Packed ARGB values passed to AndroidX by synthetic plugins."""
from pymembers_fixtures import HostCase
import ayu_bridge as bridge


class AndroidXColorTests(HostCase):
    def test_argb_blending_truncates_and_keeps_both_alpha_channels(self):
        imports = ("from androidx.core.graphics import ColorUtils\nfrom android.graphics import Color\n"
                   "from java.lang import IllegalArgumentException\n")
        self.assertEqual(self.blockers(imports + "ColorUtils.blendARGB(Color.BLACK, Color.WHITE, 0.5)\n"), [])
        scope = self.load(imports=imports)
        with bridge.runtime.context(scope):
            colors, android = scope.module.ColorUtils, scope.module.Color
            self.assertEqual(colors.setAlphaComponent(0x12123456, 255), android.parseColor("#123456"))
            self.assertEqual(colors.setAlphaComponent(android.WHITE, 0), 0xFFFFFF)
            for alpha in (-1, 256):
                with self.assertRaises(scope.module.IllegalArgumentException):
                    colors.setAlphaComponent(0, alpha)
            self.assertEqual(colors.blendARGB(android.RED, android.BLUE, 0.5), android.parseColor("#7F007F"))
            self.assertEqual(colors.blendARGB(0, android.WHITE, 0.5), 0x7F7F7F7F)
            self.assertEqual(colors.compositeColors(0x80FF0000, android.BLUE), android.parseColor("#80007F"))
            self.assertEqual(colors.compositeColors(0xFF0000, 0x00FF00), 0)
        self.assertEqual(self.host_requests("java.invoke"), [])
