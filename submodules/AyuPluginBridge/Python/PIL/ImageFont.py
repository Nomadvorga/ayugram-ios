"""``PIL.ImageFont``: fonts loaded by the host through CoreText.

``truetype(path, size)`` reads a TrueType or OpenType file; the size is the em size in
pixels. A path that names one of Android's system font files (``/system/fonts/Roboto-Bold.ttf``)
loads the system font in that face's weight and slant (``_ANDROID_SYSTEM_FONTS``); any other
path that is not a file raises ``OSError`` as in Pillow. ``load_default(size)`` is the system font, not Pillow's embedded Aileron, so its
glyph shapes and metrics differ from Pillow's default font. Text is laid out left to right
on one line without Raqm; glyphs are drawn from their outlines, so color-bitmap glyphs
(emoji) are not drawn. A variable font loads at the default of every axis and takes a named
instance with ``set_variation_by_name``; setting the axes one by one is not implemented, and
CoreText chooses the optical size of a font that has that axis from the font size.
"""
from __future__ import annotations

import math
import os

import _ayu_images

from . import _host


# Android's system font files, which plugins open by path. iOS has no such files and no Roboto: each name
# stands for the system font (San Francisco) in the weight and slant of that face, so the text keeps its
# size and weight while the glyph shapes and widths differ. A substitution, not the Android font. AOSP
# ships only ``Roboto-Regular.ttf`` (variable) and ``RobotoStatic-Regular.ttf`` since Android 12; the
# other static faces exist up to Android 11, the ``DroidSans`` names up to Android 6 and on vendor builds.
_ANDROID_FONT_DIRECTORY = "/system/fonts"
_ANDROID_SYSTEM_FONTS = {
    "Roboto-Thin.ttf": (100, False), "Roboto-ThinItalic.ttf": (100, True),
    "Roboto-Light.ttf": (300, False), "Roboto-LightItalic.ttf": (300, True),
    "Roboto-Regular.ttf": (400, False), "Roboto-Italic.ttf": (400, True), "RobotoStatic-Regular.ttf": (400, False),
    "Roboto-Medium.ttf": (500, False), "Roboto-MediumItalic.ttf": (500, True),
    "Roboto-Bold.ttf": (700, False), "Roboto-BoldItalic.ttf": (700, True),
    "Roboto-Black.ttf": (900, False), "Roboto-BlackItalic.ttf": (900, True),
    "DroidSans.ttf": (400, False), "DroidSans-Bold.ttf": (700, False),
}


def _android_system_face(path):
    """``(weight, italic)`` for a path that names a known Android system font file, else None."""
    directory, name = os.path.split(path)
    if directory != _ANDROID_FONT_DIRECTORY:
        return None
    return _ANDROID_SYSTEM_FONTS.get(name)


class FreeTypeFont:
    """A font at one size. The name is Pillow's; the rasterizer is CoreText."""

    def __init__(self, font=None, size=10, index=0, encoding="", layout_engine=None):
        if isinstance(size, bool) or not isinstance(size, (int, float)):
            raise TypeError("size must be a number")
        if size <= 0:
            raise ValueError(f"font size must be greater than 0, not {size}")
        self.path = font
        self.size = size
        self.index = index
        self.encoding = encoding
        arguments = {"size": float(size)}
        temporary = None
        if font is not None:
            if hasattr(font, "read"):
                temporary = _ayu_images.temporary(".font")
                with open(temporary, "wb") as stream:
                    stream.write(font.read())
                arguments["path"] = temporary
            else:
                path = os.fsdecode(os.fspath(font))
                face = None if os.path.isfile(path) else _android_system_face(path)
                if face is not None:
                    arguments["weight"], arguments["italic"] = face
                elif not os.path.isfile(path):
                    raise OSError("cannot open resource")
                else:
                    arguments["path"] = os.path.realpath(path)
            if "path" in arguments:
                arguments["index"] = int(index)
        try:
            from ayu_bridge import BridgeError
            try:
                self._handle = _ayu_images.FontHandle(_ayu_images.call("image.font.load", arguments))
            except BridgeError as error:
                if error.code in ("IO_ERROR", "IMAGE_FORMAT"):
                    raise OSError("cannot open resource" if error.code == "IO_ERROR" else "unknown file format") from None
                translated = _host.translate(error)
                if translated is error:
                    raise
                raise translated from None
        finally:
            if temporary is not None:
                _ayu_images.remove(temporary)
        self._measured = {}

    def _id(self):
        return self._handle.require()

    def _measure(self, text, stroke_width=0):
        if not isinstance(text, str):
            if isinstance(text, (bytes, bytearray)):
                text = bytes(text).decode("latin-1")
            else:
                raise TypeError("expected string")
        key = (text, stroke_width)
        found = self._measured.get(key)
        if found is None:
            if len(self._measured) >= 256:
                self._measured.clear()
            found = self._measured[key] = _host.call("image.font.measure", {"font": self._id(), "text": text, "stroke_width": float(stroke_width)})
        return found

    def getname(self):
        return (self._handle.metrics["family"], self._handle.metrics["style"])

    def get_variation_names(self):
        """The named instances of a variable font, as bytes like Pillow's."""
        names = self._handle.metrics.get("variations")
        if not isinstance(names, list) or not names or not all(isinstance(name, str) for name in names):
            # FreeType's answer for a font without variations.
            raise OSError("invalid argument")
        return [name.encode("utf-8") for name in names]

    def set_variation_by_name(self, name):
        """Switch this font to a named instance. A name the font lacks is a ``ValueError``, as in Pillow."""
        names = self.get_variation_names()
        if not isinstance(name, bytes):
            name = name.encode()
        index = names.index(name) + 1
        if index == getattr(self, "_last_variation_index", None):
            return
        handle = _ayu_images.FontHandle(_host.call("image.font.vary", {"font": self._id(), "name": names[index - 1].decode("utf-8")}))
        self._last_variation_index = index
        self._handle = handle
        self._measured = {}

    def getmetrics(self):
        """``(ascent, descent)`` in whole pixels, rounded away from the baseline as FreeType does."""
        metrics = self._handle.metrics
        return (math.ceil(metrics["ascent"] - 1e-6), math.ceil(metrics["descent"] - 1e-6))

    def getlength(self, text, mode="", direction=None, features=None, language=None):
        _plain(direction, features, language)
        return self._measure(text)["advance"]

    def _extent(self, text):
        """Pillow's box of a text relative to the pen on the baseline, y down: the ink together with the
        pen line from the origin to the advance. The origin and the advance are always inside, so a space
        is as wide as its advance and a text above the baseline still reaches down to it."""
        measured = self._measure(text)
        ink = measured["ink"]
        return (min(0.0, ink[0]), min(0.0, ink[1]), max(measured["advance"], ink[2]), max(0.0, ink[3]))

    def _anchor(self, text, anchor, stroke_width=0):
        """Where the pen starts relative to the anchor point: ``(dx, dy)`` to the baseline origin.

        A stroke does not move the text: Pillow anchors the text without it.
        """
        if anchor is None:
            anchor = "la"
        if not isinstance(anchor, str) or len(anchor) != 2:
            raise ValueError("anchor must be a 2 character string")
        measured = self._measure(text)
        ascent, descent = self.getmetrics()
        horizontal, vertical = anchor
        if horizontal in ("l", "s"):
            dx = 0.0
        elif horizontal == "m":
            dx = -measured["advance"] / 2.0
        elif horizontal == "r":
            dx = -measured["advance"]
        else:
            raise ValueError(f"bad anchor specified: {anchor}")
        extent = self._extent(text)
        if vertical == "a":
            dy = float(ascent)
        elif vertical == "t":
            dy = -float(math.floor(extent[1]))
        elif vertical == "m":
            dy = (ascent - descent) / 2.0
        elif vertical == "s":
            dy = 0.0
        elif vertical == "b":
            dy = -float(math.ceil(extent[3]))
        elif vertical == "d":
            dy = -float(descent)
        else:
            raise ValueError(f"bad anchor specified: {anchor}")
        return dx, dy

    def getbbox(self, text, mode="", direction=None, features=None, language=None, stroke_width=0, anchor=None):
        """Pillow's box of the text (``_extent``), in pixels relative to the anchor point (default: left,
        ascender), grown by the stroke on every side. Pillow rounds the anchor to a pixel first."""
        _plain(direction, features, language)
        dx, dy = (math.floor(offset + 0.5) for offset in self._anchor(text, anchor))
        left, top, right, bottom = self._extent(text)
        advance = self._measure(text)["advance"]
        # The pen line ends at the advance rounded to a pixel; ink beyond it counts whole.
        right = max(math.floor(advance + 0.5), math.ceil(right - 1e-6) if right > advance else 0)
        stroke = stroke_width
        return (math.floor(left) + dx - stroke, math.floor(top) + dy - stroke, right + dx + stroke, math.ceil(bottom) + dy + stroke)


def _plain(direction, features, language):
    if direction not in (None, "ltr") or features is not None or language is not None:
        raise _host.unsupported("text direction, OpenType features and language (Raqm layout)")


def truetype(font=None, size=10, index=0, encoding="", layout_engine=None):
    """Load a TrueType or OpenType font file. A file that does not exist raises ``OSError``, as in Pillow."""
    if font is None:
        raise _host.unsupported("truetype() without a font file")
    return FreeTypeFont(font, size, index, encoding, layout_engine)


def load_default(size=None):
    """The system font (Pillow: Aileron Regular) at ``size`` pixels, 10 by default."""
    return FreeTypeFont(None, 10 if size is None else size)
