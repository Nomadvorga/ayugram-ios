"""Local SDK drawing hooks through the bridge's synthetic image transport."""

from test_telegram_host import TelegramCase
from test_wave5_images import Host
import _ayu_images
import ayu_bridge as bridge
from _ayu_javalib.android_bitmap import Bitmap, Canvas
from _ayu_javalib.android_graphics import Matrix, Rect, RectF


class BitmapHookTests(TelegramCase):
    operations = _ayu_images.OPERATIONS

    def setUp(self):
        super().setUp()
        self.images = Host()
        perform = self.host.perform

        def route(request):
            if request["operation"].startswith("image."):
                return self.images.call(request["operation"], request["arguments"])
            return perform(request)

        self.host.perform = route
        self.scope = self.load(imports="__ayu_hook_scope__ = 'python_local'\n")
        self.hook = self.scope.instance.hook_all_methods
        with bridge.runtime.context(self.scope):
            self.bitmap = Bitmap.createBitmap(8, 6, Bitmap.Config.ARGB_8888)
            self.canvas = Canvas(self.bitmap)

    def draws(self):
        return [args for op, args in self.images.calls if op == "image.draw"]

    def test_nested_color_trace_and_skip(self):
        trace = []

        def before(p):
            trace.append((p.method.getName(), p.thisObject, len(self.draws())))
            if p.method.getName() == "drawARGB":
                p.args[2] = 99

        def after(p):
            trace.append((p.method.getName(), p.getResult(), len(self.draws())))

        with bridge.runtime.context(self.scope):
            for method in ("drawRGB", "drawARGB", "drawColor"):
                self.hook(Canvas, method, before=before, after=after)
            self.canvas.drawRGB(1, 2, 3)
            self.assertEqual(trace, [(name, self.canvas, 0) for name in ("drawRGB", "drawARGB", "drawColor")]
                             + [(name, None, 1) for name in ("drawColor", "drawARGB", "drawRGB")])
            self.assertEqual(self.draws()[0]["commands"], [{"op": "fill", "fill": [1, 99, 3, 255], "blend": "over"}])
            self.hook(Canvas, "drawRGB", before=lambda p: p.setResult(None))
            self.canvas.drawRGB(4, 5, 6)
            self.assertEqual(len(self.draws()), 1)

    def test_pixel_round_trip_and_copy(self):
        trace = []

        def before(p):
            if p.method.getName() == "copy":
                p.args[1] = False
            else:
                p.args[0] = -1 if p.method.getName() == "eraseColor" else 4

        def after(p):
            trace.append((p.thisObject, p.getResult()))
            p.setResult(-42)

        with bridge.runtime.context(self.scope):
            for name in ("eraseColor", "setPixel", "copy"):
                self.hook(Bitmap, name, before=before)
            self.hook(Bitmap, "getPixel", after=after)
            self.bitmap.eraseColor(0)
            self.bitmap.setPixel(0, 1, -65536)
            copy = self.bitmap.copy(Bitmap.Config.ARGB_8888, True)
            self.assertFalse(copy.isMutable())
            self.assertEqual(copy.getPixel(0, 1), -42)
            self.assertEqual(copy.getPixel(4, 1), -42)
            self.assertEqual(trace, [(copy, -1), (copy, -65536)])

    def test_matrix_and_save_stack_reach_draw(self):
        trace = []

        def before(p):
            if p.method.getName() == "translate":
                p.args[0] = 3.5
            elif p.method.getName() == "restore":
                p.setResult(None)

        def after(p):
            trace.append((p.method.getName(), p.getResult()))

        with bridge.runtime.context(self.scope):
            c = self.canvas
            methods = ("setBitmap", "save", "setMatrix", "concat", "translate", "scale", "rotate",
                       "restore", "getSaveCount", "restoreToCount")
            for name in methods:
                self.hook(Canvas, name, before=before, after=after)
            target = Bitmap.createBitmap(3, 3, Bitmap.Config.ARGB_8888)
            c.setBitmap(target)
            count = c.save()
            c.setMatrix(None)
            c.concat(Matrix())
            c.translate(1, 2)
            c.scale(2, 3)
            c.rotate(180)
            c.restore()
            self.assertEqual(c.getSaveCount(), 2)
            c.drawColor(-1)
            c.restoreToCount(count)
            c.drawColor(-1)
            self.assertEqual([name for name, _ in trace], list(methods))
            first, second = self.draws()
            self.assertEqual(first["image"], target.to_bridge()["image"])
            self.assertEqual([round(v, 5) for v in first["commands"][0]["matrix"]], [-2, 0, 0, -3, 3.5, 2])
            self.assertNotIn("matrix", second["commands"][0])

    def test_clip_and_blit_overload_trace(self):
        trace = []

        def before(p):
            trace.append(tuple(t.getName() for t in p.method.getParameterTypes()))
            if p.method.getName() == "clipRect" and len(p.args) == 4:
                p.args[2] = 5

        def after(p):
            if p.method.getName() == "clipRect":
                p.setResult(False)

        with bridge.runtime.context(self.scope):
            for name in ("clipRect", "drawBitmap"):
                self.hook(Canvas, name, before=before, after=after)
            rect, rectf = Rect(0, 0, 2, 2), RectF(0, 0, 2.5, 3)
            for args in ((rect,), (rectf,), (0, 0, 8, 6), (0.5, 0, 8, 6)):
                self.assertFalse(self.canvas.clipRect(*args))
            source = Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888)
            for args in ((Matrix(),), (1.5, 2), (None, rect), (rect, rectf)):
                self.canvas.drawBitmap(source, *args, None)
            self.assertEqual([row[0] for row in trace[:4]], ["android.graphics.Rect", "android.graphics.RectF", "int", "float"])
            self.assertEqual([row[-2] for row in trace[4:]], ["android.graphics.Matrix", "float", "android.graphics.Rect", "android.graphics.RectF"])
            commands = [draw["commands"][0] for draw in self.draws()]
            self.assertEqual([cmd["dst"] for cmd in commands], [[0, 0, 2, 2], [1.5, 2, 3.5, 4], [0, 0, 2, 2], [0, 0, 2.5, 3]])
            self.assertEqual(commands[-1]["clips"][-1]["rect"], [0.5, 0, 5, 6])

    def test_no_opt_in(self):
        other = self.load("other")
        with bridge.runtime.context(other), self.assertRaises(bridge.UnsupportedAPI):
            other.instance.hook_all_methods(Canvas, "drawColor", before=lambda p: p.setResult(None))
