"""``PIL`` pixel access and font boxes over a synthetic image host: no Swift, no plugin source."""
from __future__ import annotations

import base64
from pathlib import Path
import sys
import types
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Python"))

import _ayu_images
from PIL import Image, ImageDraw, ImageFont

BANDS = {"L": 1, "LA": 2, "RGB": 3, "RGBA": 4}


class Host:
    """Straight-alpha images with the few operations these tests name, and a font of fixed-size glyphs."""

    def __init__(self):
        self.capabilities = {"operations": list(_ayu_images.OPERATIONS)}
        self.scope = types.SimpleNamespace(state="active", generation=1)
        self.images = {}
        self.calls = []
        self.next = 0
        self.fail_puts = False

    def require(self, scope=None):
        return self.scope

    def count(self, operation):
        return sum(1 for name, _ in self.calls if name == operation)

    def store(self, mode, width, height, data):
        self.next += 1
        ident = f"image-{self.next}"
        self.images[ident] = [mode, width, height, bytearray(data)]
        return {"image": ident, "mode": mode, "width": width, "height": height}

    def pixel(self, ident, x, y):
        mode, width, _, data = self.images[ident]
        start = (y * width + x) * BANDS[mode]
        return tuple(data[start:start + BANDS[mode]])

    def call(self, operation, arguments):
        self.calls.append((operation, arguments))
        if operation == "image.release":
            for ident in arguments.get("images", ()):
                self.images.pop(ident, None)
            return None
        if operation == "image.create":
            return self.store(arguments["mode"], arguments["width"], arguments["height"],
                              bytes(arguments["color"]) * (arguments["width"] * arguments["height"]))
        if operation == "image.font.load":
            return {"font": "font-1", "size": arguments["size"], "ascent": 9.2, "descent": 2.4, "family": "Synthetic",
                    "style": "Regular", "variations": []}
        if operation == "image.font.measure":
            # Every character advances 6.4; a space has no ink, "j" starts left of the pen and hangs below the
            # baseline, "f" leans past its advance, everything else is an x-height box.
            text, stroke = arguments["text"], arguments["stroke_width"]
            boxes = []
            for index, character in enumerate(text):
                pen = index * 6.4
                if character == "j":
                    boxes.append((pen - 1.5, -7.0, pen + 2.0, 2.2))
                elif character == "f":
                    boxes.append((pen + 0.5, -8.0, pen + 7.9, 0.0))
                elif character != " ":
                    boxes.append((pen + 0.6, -5.0, pen + 5.4, 0.0))
            ink = [0.0, 0.0, 0.0, 0.0]
            if boxes:
                ink = [min(box[0] for box in boxes) - stroke, min(box[1] for box in boxes) - stroke,
                       max(box[2] for box in boxes) + stroke, max(box[3] for box in boxes) + stroke]
            return {"advance": len(text) * 6.4, "ink": ink, "ascent": 9.2, "descent": 2.4}
        image = self.images[arguments["image"]]
        mode, width, height, data = image
        bands = BANDS[mode]
        if operation == "image.copy":
            return self.store(mode, width, height, data)
        if operation == "image.encode":
            with open(arguments["path"], "wb") as stream:
                stream.write(bytes(data))
            return {"bytes": len(data)}
        if operation == "image.putalpha":
            out = bytearray()
            for index in range(0, len(data), bands):
                out += data[index:index + 3] + bytes((arguments["alpha"],))
            image[0], image[3] = "RGBA", out
            return {"image": arguments["image"], "mode": "RGBA", "width": width, "height": height}
        if operation == "image.paste":
            _, source_width, source_height, source = self.images[arguments["source"]]
            left, top = arguments["box"]
            for row in range(source_height):
                start = ((top + row) * width + left) * bands
                data[start:start + source_width * bands] = source[row * source_width * bands:(row + 1) * source_width * bands]
            return None
        if operation == "image.draw":
            for command in arguments["commands"]:
                left, top, right, bottom = command["box"]
                for y in range(top, bottom):
                    for x in range(left, right):
                        data[(y * width + x) * bands:(y * width + x + 1) * bands] = bytes(command["fill"])
            return None
        left, top, right, bottom = arguments["box"]
        rows = [(((top + row) * width + left) * bands, ((top + row) * width + right) * bands) for row in range(bottom - top)]
        if operation == "image.pixels.put":
            if self.fail_puts:
                raise RuntimeError("the host refused the pixels")
            new, span = base64.b64decode(arguments["data"]), (right - left) * bands
            for row, (start, end) in enumerate(rows):
                data[start:end] = new[row * span:(row + 1) * span]
            return None
        part = b"".join(bytes(data[start:end]) for start, end in rows)
        if operation == "image.pixels.get":
            return {"data": base64.b64encode(part).decode()}
        if operation == "image.crop":
            return self.store(mode, right - left, bottom - top, part)
        raise AssertionError(operation)


class HostCase(unittest.TestCase):
    def setUp(self):
        self.host = Host()
        patch = mock.patch.object(_ayu_images, "_runtime", lambda: self.host)
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(_ayu_images._pending.clear)


class PixelAccessTests(HostCase):
    def small_strips(self, size):
        """Strips of ``size`` bytes, so a small image has several."""
        patch = mock.patch.object(_ayu_images, "TRANSFER_BYTES", size)
        patch.start()
        self.addCleanup(patch.stop)

    def test_a_loop_over_the_pixels_costs_one_host_call_per_strip(self):
        self.small_strips(4 * 20 * 5)  # five rows of a 20-pixel RGBA row
        image = Image.new("RGBA", (20, 23), (1, 2, 3, 4))
        pixels = image.load()
        self.assertEqual(self.host.count("image.pixels.get"), 0)
        for y in range(image.height):
            for x in range(image.width):
                red, green, blue, alpha = pixels[x, y]
                pixels[x, y] = (red + x, green + y, blue, 255)
        self.assertEqual(self.host.count("image.pixels.get"), 5)
        self.assertEqual(self.host.count("image.pixels.put"), 0, "writes wait for the next host operation")
        self.assertEqual(self.host.pixel(image._raw.id, 19, 22), (1, 2, 3, 4))
        self.assertEqual(pixels[19, 22], (20, 24, 3, 255), "a read sees the write before the host does")
        copy = image.copy()
        self.assertEqual(self.host.count("image.pixels.put"), 5)
        self.assertEqual(self.host.pixel(copy._raw.id, 19, 22), (20, 24, 3, 255))
        self.assertEqual(self.host.pixel(copy._raw.id, 0, 0), (1, 2, 3, 255))
        image.copy()
        self.assertEqual(self.host.count("image.pixels.put"), 5, "nothing is sent twice")

    def test_only_the_changed_strips_are_sent(self):
        self.small_strips(3 * 10 * 2)
        image = Image.new("RGB", (10, 10), (0, 0, 0))
        image.putpixel((4, 7), (9, 8, 7))
        image.putpixel((5, 7), (6, 5, 4))
        self.assertEqual(self.host.count("image.pixels.get"), 1)
        self.assertEqual(image.tobytes()[(7 * 10 + 4) * 3:(7 * 10 + 6) * 3], bytes((9, 8, 7, 6, 5, 4)))
        puts = [arguments["box"] for name, arguments in self.host.calls if name == "image.pixels.put"]
        self.assertEqual(puts, [[0, 6, 10, 8]])

    def test_getpixel_and_putpixel_loops_stay_local(self):
        image = Image.new("L", (16, 16), 7)
        for index in range(16):
            image.putpixel((index, index), image.getpixel((index, 0)) + index)
        self.assertEqual((self.host.count("image.pixels.get"), self.host.count("image.pixels.put")), (1, 0))
        self.assertEqual([image.getpixel((index, index)) for index in (0, 5, 15)], [7, 12, 22])

    def test_reading_the_size_does_not_send_the_pixels(self):
        image = Image.new("RGB", (6, 4), (0, 0, 0))
        pixels = image.load()
        for y in range(image.height):
            for x in range(image.width):
                pixels[x, y] = (x, y, image.size[0] + len(image.mode))
        self.assertEqual(self.host.count("image.pixels.put"), 0)
        self.assertEqual(repr(image), "<PIL.Image.Image image mode=RGB size=6x4>")
        self.assertEqual(self.host.count("image.pixels.put"), 0)

    def test_every_host_operation_sees_the_written_pixels(self):
        def written():
            image = Image.new("RGBA", (4, 4), (0, 0, 0, 0))
            image.load()[2, 1] = (10, 20, 30, 40)
            return image

        target = Image.new("RGBA", (4, 4), (0, 0, 0, 0))
        target.paste(written(), (0, 0))
        self.assertEqual(self.host.pixel(target._raw.id, 2, 1), (10, 20, 30, 40), "as the source of a paste")
        self.assertEqual(self.host.pixel(written().crop((2, 1, 3, 2))._raw.id, 0, 0), (10, 20, 30, 40), "crop")
        self.assertEqual(written().tobytes()[(4 + 2) * 4:(4 + 3) * 4], bytes((10, 20, 30, 40)), "tobytes")
        self.assertEqual(written().getdata()[6], (10, 20, 30, 40), "getdata")
        drawn = written()
        ImageDraw.Draw(drawn).rectangle((0, 0, 0, 0), fill=(1, 1, 1, 1))
        self.assertEqual(self.host.pixel(drawn._raw.id, 2, 1), (10, 20, 30, 40), "a draw keeps what was written before it")
        pasted = written()
        pasted.paste(Image.new("RGBA", (1, 1), (5, 5, 5, 5)), (0, 0))
        self.assertEqual((self.host.pixel(pasted._raw.id, 2, 1), self.host.pixel(pasted._raw.id, 0, 0)), ((10, 20, 30, 40), (5, 5, 5, 5)))
        import io
        stream = io.BytesIO()
        written().save(stream, "PNG")
        self.assertEqual(stream.getvalue()[(4 + 2) * 4:(4 + 3) * 4], bytes((10, 20, 30, 40)), "save")

    def test_a_host_change_is_seen_by_the_next_read(self):
        image = Image.new("RGB", (8, 8), (0, 0, 0))
        pixels = image.load()
        self.assertEqual(pixels[1, 1], (0, 0, 0))
        ImageDraw.Draw(image).rectangle((0, 0, 3, 3), fill=(9, 9, 9))
        self.assertEqual((pixels[1, 1], pixels[5, 5], image.getpixel((3, 3))), ((9, 9, 9), (0, 0, 0), (9, 9, 9)), "draw")
        image.paste(Image.new("RGB", (2, 2), (7, 7, 7)), (4, 4))
        self.assertEqual((pixels[5, 5], pixels[1, 1]), ((7, 7, 7), (9, 9, 9)), "paste")
        image.paste((3, 3, 3), (6, 6, 8, 8))
        self.assertEqual(pixels[7, 7], (3, 3, 3), "paste of a color")
        image.putdata([(index, 0, 0) for index in range(64)])
        self.assertEqual(pixels[2, 1], (10, 0, 0), "putdata")
        image.putalpha(128)
        self.assertEqual((image.mode, pixels[2, 1], image.getpixel((0, 0))), ("RGBA", (10, 0, 0, 128), (0, 0, 0, 128)), "putalpha changes the mode")
        pixels[2, 1] = (1, 2, 3, 4)
        other = Image.new("RGBA", (2, 2), (50, 60, 70, 80))
        image._adopt(other)
        self.assertEqual((image.size, pixels[1, 1]), ((2, 2), (50, 60, 70, 80)), "an image swapped in place")
        self.assertEqual(self.host.pixel(other._raw.id, 2, 1), (1, 2, 3, 4), "the swapped-out pixels kept the write")

    def test_writes_then_a_host_change_then_writes(self):
        image = Image.new("L", (5, 5), 0)
        pixels = image.load()
        pixels[0, 0] = 10
        ImageDraw.Draw(image).rectangle((4, 4, 4, 4), fill=99)
        pixels[1, 0] = 20
        self.assertEqual((pixels[0, 0], pixels[4, 4]), (10, 99))
        self.assertEqual(list(image.tobytes()[:2]) + [image.tobytes()[24]], [10, 20, 99])

    def test_kept_strips_are_bounded_without_losing_writes(self):
        self.small_strips(4)  # one RGBA pixel of a one-pixel-wide image per strip
        image = Image.new("RGBA", (1, 40), (0, 0, 0, 0))
        pixels = image.load()
        with mock.patch.object(Image, "_KEPT_STRIPS", 8):
            for y in range(40):
                pixels[0, y] = (y, y, y, y)
                self.assertLessEqual(len(image._strips), 8)
            self.assertEqual([pixels[0, y][0] for y in (0, 17, 39)], [0, 17, 39], "an evicted strip comes back with its writes")
        self.assertEqual(list(image.tobytes()[::4]), list(range(40)))

    def test_indexes_and_colors_follow_pillow(self):
        image = Image.new("RGBA", (3, 2), (0, 0, 0, 0))
        pixels = image.load()
        pixels[-1, -1] = (1, 2, 3)
        self.assertEqual(pixels[2, 1], (1, 2, 3, 255), "a negative index counts from the end; three values are opaque")
        pixels[0.9, 1.2] = (300, -5, 7.9, 255)
        self.assertEqual(pixels[0, 1], (255, 0, 7, 255), "numbers are truncated and clipped to a byte")
        pixels[1, 0] = [4, 5, 6, 7]
        self.assertEqual(image.getpixel([1, 0]), (4, 5, 6, 7))
        for bad in ((3, 0), (0, 2), (-4, 0)):
            with self.assertRaises(IndexError):
                pixels[bad]
            with self.assertRaises(IndexError):
                pixels[bad] = (0, 0, 0, 0)
        with self.assertRaises(TypeError):
            pixels[1]
        gray = Image.new("L", (2, 2), 0)
        gray.putpixel((1, 1), 300)
        gray.putpixel((0, 1), (17,))
        self.assertEqual((gray.getpixel((1, 1)), gray.getpixel((0, 1)), gray.load()[0, 0]), (255, 17, 0))
        with self.assertRaises(TypeError):
            pixels[0, 0] = object()

    def test_a_closed_image_has_no_pixels(self):
        image = Image.new("L", (2, 2), 0)
        pixels = image.load()
        pixels[0, 0] = 5
        image.close()
        with self.assertRaises(ValueError):
            pixels[0, 0]
        with self.assertRaises(ValueError):
            image.load()
        with self.assertRaises(ValueError):
            image.getpixel((0, 0))
        self.assertEqual(self.host.count("image.pixels.put"), 0, "nothing is sent for an image that is going away")

    def test_pixel_access_does_not_keep_an_image_alive(self):
        """The host holds 64 images per plugin: one must go when its last reference goes, without a collection."""
        import gc
        gc.disable()
        self.addCleanup(gc.enable)
        image = Image.new("L", (2, 2), 3)
        image.putpixel((0, 0), image.getpixel((1, 1)) + 1)
        ident = image._raw.id
        del image
        Image.new("L", (1, 1), 0)
        self.assertNotIn(ident, self.host.images)
        # An accessor from load() keeps its image, as in Pillow.
        pixels = Image.new("L", (2, 2), 3).load()
        Image.new("L", (1, 1), 0)
        self.assertEqual(pixels[1, 1], 3)
        ident = pixels._image._raw.id
        del pixels
        Image.new("L", (1, 1), 0)
        self.assertNotIn(ident, self.host.images)

    def test_a_refused_write_stays_pending(self):
        image = Image.new("L", (2, 2), 0)
        image.putpixel((1, 1), 9)
        self.host.fail_puts = True
        with self.assertRaises(RuntimeError):
            image.copy()
        self.host.fail_puts = False
        self.assertEqual(self.host.pixel(image.copy()._raw.id, 1, 1), (9,))


class FontBoxTests(HostCase):
    """Pillow's ``getbbox`` spans the pen line from the origin to the advance as well as the ink."""

    def setUp(self):
        super().setUp()
        self.font = ImageFont.load_default(12)

    def test_a_space_is_as_wide_as_its_advance(self):
        font = self.font
        self.assertEqual(font.getmetrics(), (10, 3))
        self.assertEqual(font.getbbox(" "), (0, 10, 6, 10), "no ink: the baseline, from the pen to the advance")
        self.assertEqual(font.getbbox("   "), (0, 10, 19, 10))
        self.assertEqual(font.getbbox("x"), (0, 5, 6, 10), "the box starts at the pen, not at the ink")
        self.assertEqual(font.getbbox("x "), (0, 5, 13, 10))
        self.assertEqual(font.getbbox(""), (0, 10, 0, 10))

    def test_ink_outside_the_pen_line_grows_the_box(self):
        font = self.font
        self.assertEqual(font.getbbox("j"), (-2, 3, 6, 13), "left of the pen and below the baseline")
        self.assertEqual(font.getbbox("f"), (0, 2, 8, 10), "past the advance")

    def test_words_measured_one_by_one_add_up_to_the_line(self):
        font, draw = self.font, ImageDraw.Draw(Image.new("L", (4, 4), 0))
        parts = ["one", " ", "two", "  ", "three"]
        widths = [draw.textbbox((0, 0), part, font=font)[2] for part in parts]
        self.assertEqual(widths, [19, 6, 19, 13, 32])
        self.assertLessEqual(abs(sum(widths) - draw.textlength("".join(parts), font=font)), 0.5 * len(parts))

    def test_anchors_and_strokes(self):
        font = self.font
        self.assertEqual(font.getbbox(" ", anchor="ls"), (0, 0, 6, 0))
        self.assertEqual(font.getbbox("x", anchor="lt"), (0, 0, 6, 5))
        self.assertEqual(font.getbbox("x", anchor="lb"), (0, -5, 6, 0))
        self.assertEqual(font.getbbox("j", anchor="lb"), (-2, -10, 6, 0))
        self.assertEqual(font.getbbox("xx", anchor="rs"), (-13, -5, 0, 0))
        self.assertEqual(font.getbbox("x", stroke_width=2), (-2, 3, 8, 12), "a stroke grows the box and moves nothing")
        draw = ImageDraw.Draw(Image.new("L", (4, 4), 0))
        self.assertEqual(draw.textbbox((100, 50), " ", font=font), (100, 60, 106, 60))
        self.assertEqual(font.getlength("xx "), 3 * 6.4)
        self.assertEqual(draw.textlength("xx ", font=font), 3 * 6.4)


if __name__ == "__main__":
    unittest.main()
