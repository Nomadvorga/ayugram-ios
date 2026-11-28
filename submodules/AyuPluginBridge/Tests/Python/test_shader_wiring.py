"""The Swift host serves ``LinearGradient`` and ``Paint.setShader``; the pixels are asserted in
``Tests/Swift/AyuPluginEndToEndImageTests.swift`` (``gradient_*`` cases)."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
RUNTIME = (ROOT / "Sources" / "AyuBridgeJavaRuntime.swift").read_text(encoding="utf-8")
DRAWING = (ROOT / "Sources" / "AyuBridgeImageDrawing.swift").read_text(encoding="utf-8")
HOST = (ROOT / "Sources" / "AyuPluginNativeHost.swift").read_text(encoding="utf-8")


class ShaderWiringTests(unittest.TestCase):
    def test_classes_are_enabled_literals_and_registered(self):
        enabled = re.search(r"let enabled: Set<String> = \[(.*)", RUNTIME).group(1)
        for name in ("android.graphics.LinearGradient", "android.graphics.Shader$TileMode"):
            self.assertIn('"%s"' % name, enabled)
        adapters = re.search(r"static var adapters: \[AyuBridgeClassAdapter\] \{\s*\[(.*?)\]", RUNTIME, re.S).group(1)
        self.assertIn("linearGradient", adapters)
        self.assertIn("shaderTileMode", adapters)
        enums = re.search(r"enumClassNames: Set<String> = \[(.*?)\]", HOST, re.S).group(1)
        self.assertIn('"android.graphics.Shader$TileMode"', enums)

    def test_only_clamp_and_only_linear_gradients_are_accepted(self):
        self.assertIn('name: Self.shaderTileModeName, allowed: ["CLAMP"]', RUNTIME)
        self.assertIn('throw Self.unsupported("Paint.setShader with a shader other than LinearGradient")', RUNTIME)
        self.assertIn('"setShader": {', RUNTIME)

    def test_the_renderer_colors_covered_pixels_with_the_gradient(self):
        self.assertIn('if let shader = paint["shader"]?.object { command.gradient = try Self.gradient(', DRAWING)
        self.assertIn("if let gradient = command.gradient {", DRAWING)
        self.assertIn("context.drawLinearGradient(gradient.gradient", DRAWING)

    def test_the_local_shader_base_prefers_the_host_tile_mode(self):
        source = (ROOT / "Python" / "_ayu_javalib" / "android_graphics.py").read_text(encoding="utf-8")
        self.assertIn('TileMode = _l.HostFirst("android.graphics.Shader$TileMode", _TileMode)', source)
        self.assertNotIn('"android.graphics.LinearGradient":', source)


if __name__ == "__main__":
    unittest.main()
