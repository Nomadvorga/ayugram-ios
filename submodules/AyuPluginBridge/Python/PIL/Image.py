"""``PIL.Image``: the image class and its factory functions, over host-owned pixels.

Modes are ``L``, ``LA``, ``RGB`` and ``RGBA`` (eight bits per band, straight alpha). A palette
image (``P``) comes from ``quantize()``, ``new("P", ...)`` or ``putpalette()`` and holds its indices in
a host ``L`` plane and its palette here; it can be read and written by index, copied, pasted
into another palette image (through a mask too), converted to ``L``/``RGB``/``RGBA`` and saved, and
every other operation on it raises ``UnsupportedAPI``. Bilevel (``1``), CMYK, HSV and wider modes are
not provided: asking for one raises ``UnsupportedAPI``. Files are read through the host's decoders (JPEG, PNG, GIF, WebP, BMP,
TIFF; a multi-frame file one frame at a time through ``seek``, with ``n_frames``, ``tell`` and the
frame's ``info["duration"]``) and written as PNG, JPEG, BMP, TIFF or GIF (one frame, or an
animation with ``save_all``/``append_images``/``duration``/``loop``), as WebP where the system
has an encoder, or as a PDF of JPEG pages (``L`` and ``RGB``, ``save_all``/``append_images``/
``resolution``), as Pillow writes those modes.
"""
from __future__ import annotations

from builtins import open as builtins_open
import enum
import math
import os
import weakref

import _ayu_images

from . import ImageColor, UnidentifiedImageError
from . import _host


class Resampling(enum.IntEnum):
    NEAREST = 0
    BOX = 4
    BILINEAR = 2
    HAMMING = 5
    BICUBIC = 3
    LANCZOS = 1


class Transpose(enum.IntEnum):
    FLIP_LEFT_RIGHT = 0
    FLIP_TOP_BOTTOM = 1
    ROTATE_90 = 2
    ROTATE_180 = 3
    ROTATE_270 = 4
    TRANSPOSE = 5
    TRANSVERSE = 6


class Transform(enum.IntEnum):
    AFFINE = 0
    EXTENT = 1


class Dither(enum.IntEnum):
    NONE = 0
    ORDERED = 1
    RASTERIZE = 2
    FLOYDSTEINBERG = 3


class Quantize(enum.IntEnum):
    MEDIANCUT = 0
    MAXCOVERAGE = 1
    FASTOCTREE = 2
    LIBIMAGEQUANT = 3


NEAREST = Resampling.NEAREST
BOX = Resampling.BOX
BILINEAR = Resampling.BILINEAR
HAMMING = Resampling.HAMMING
BICUBIC = Resampling.BICUBIC
LANCZOS = Resampling.LANCZOS
FLIP_LEFT_RIGHT = Transpose.FLIP_LEFT_RIGHT
FLIP_TOP_BOTTOM = Transpose.FLIP_TOP_BOTTOM
ROTATE_90 = Transpose.ROTATE_90
ROTATE_180 = Transpose.ROTATE_180
ROTATE_270 = Transpose.ROTATE_270
TRANSPOSE = Transpose.TRANSPOSE
TRANSVERSE = Transpose.TRANSVERSE
AFFINE = Transform.AFFINE
EXTENT = Transform.EXTENT
NONE = Dither.NONE
ORDERED = Dither.ORDERED
RASTERIZE = Dither.RASTERIZE
FLOYDSTEINBERG = Dither.FLOYDSTEINBERG
MEDIANCUT = Quantize.MEDIANCUT
MAXCOVERAGE = Quantize.MAXCOVERAGE
FASTOCTREE = Quantize.FASTOCTREE
LIBIMAGEQUANT = Quantize.LIBIMAGEQUANT

_FILTERS = {0: "nearest", 4: "box", 2: "bilinear", 5: "hamming", 3: "bicubic", 1: "lanczos"}
_TRANSPOSES = {0: "flip_left_right", 1: "flip_top_bottom", 2: "rotate_90", 3: "rotate_180", 4: "rotate_270",
               5: "transpose", 6: "transverse"}
_MODES = _ayu_images.MODES
# Extensions and format names Pillow knows; only PNG and JPEG (and WEBP where the system encodes it) are written.
_EXTENSIONS = {".png": "PNG", ".apng": "PNG", ".jpg": "JPEG", ".jpeg": "JPEG", ".jpe": "JPEG", ".jfif": "JPEG",
               ".webp": "WEBP", ".gif": "GIF", ".bmp": "BMP", ".tif": "TIFF", ".tiff": "TIFF", ".ico": "ICO",
               ".pdf": "PDF", ".tga": "TGA", ".ppm": "PPM", ".icns": "ICNS"}
_FORMATS = frozenset(_EXTENSIONS.values()) | {"MPO", "JPEG2000", "EPS", "DDS", "PCX", "SGI"}
_WRITABLE = ("PNG", "JPEG", "WEBP", "BMP", "GIF", "TIFF")
# Save parameters that change only the size or layout of the file, not its pixels.
_HINTS = frozenset({"optimize", "progressive", "progression", "compress_level", "subsampling", "method", "bitmap_format"})
# Save parameters that would change the file's content and are not implemented.
_REFUSED = frozenset({"save_all", "append_images", "exif", "icc_profile", "pnginfo", "transparency", "lossless", "dpi",
                      "qtables", "xmp", "comment", "duration", "loop", "disposal", "palette", "bits"})


def _mode(mode):
    if mode not in _MODES:
        raise _host.unsupported("mode " + repr(mode)[:20])
    return mode


def _byte(value):
    if isinstance(value, float):
        value = int(value)
    if not isinstance(value, int):
        raise TypeError("color must be int or tuple")
    return max(0, min(255, value))


def _ink(color, mode, alpha=False):
    """One value per band of ``mode`` for a Pillow color.

    ``alpha`` keeps a fourth value of an RGB color (``ImageDraw`` in ``RGBA`` mode on an ``RGB`` image).
    """
    bands = 1 if mode == "P" else _MODES[mode]
    if color is None:
        return [0] * bands
    if isinstance(color, str):
        if alpha and mode == "RGB":
            return list(ImageColor.getcolor(color, "RGBA"))
        color = ImageColor.getcolor(color, mode)
    if isinstance(color, (int, float)):
        if isinstance(color, float):
            color = int(color)
        if bands == 1:
            return [_byte(color)]
        if mode == "LA":
            return [color & 255, (color >> 8) & 255]
        # An integer is the packed pixel, red in the low byte.
        packed = [color & 255, (color >> 8) & 255, (color >> 16) & 255, (color >> 24) & 255]
        if mode == "RGB" and alpha:
            return packed[:3] + [255]
        return packed[:bands]
    try:
        values = list(color)
    except TypeError:
        raise TypeError("color must be int or tuple") from None
    if bands == 1:
        if len(values) != 1:
            raise TypeError("color must be int or single-element tuple")
        return [_byte(values[0])]
    if mode == "LA":
        if len(values) == 1:
            return [_byte(values[0]), 255]
        if len(values) == 2:
            return [_byte(values[0]), _byte(values[1])]
        raise TypeError("color must be int, or tuple of one or two elements")
    if len(values) == 3:
        values.append(255)
    if len(values) != 4:
        raise TypeError("color must be int, or tuple of one, three or four elements")
    values = [_byte(value) for value in values]
    if mode == "RGB" and not alpha:
        return values[:3]
    return values


def _size(size):
    try:
        width, height = size
    except (TypeError, ValueError):
        raise ValueError("Size must be a sequence of length 2") from None
    for value in (width, height):
        if isinstance(value, bool) or not isinstance(value, int):
            raise TypeError("integer argument expected, got " + type(value).__name__)
    if width < 0 or height < 0:
        raise ValueError("Width and height must be >= 0")
    return width, height


def _resample(resample, allowed, default):
    if resample is None:
        resample = default
    if isinstance(resample, bool) or not isinstance(resample, int) or int(resample) not in allowed:
        raise ValueError(f"Unknown resampling filter ({resample}).")
    return int(resample)


# Strips of rows ``PixelAccess`` keeps per image (each at most ``TRANSFER_BYTES``): 32 MiB.
_KEPT_STRIPS = 256


class PixelAccess:
    """``image.load()``: ``pixels[x, y]`` reads and writes single pixels.

    The pixels are fetched from the host a strip of rows at a time and kept by the image, so a
    loop over the pixels costs one host call per strip, not per pixel. Writes change the kept
    strips and reach the host together, before the next host operation that names the image
    (``Image._handle``); a change the host makes to the image discards the strips
    (``Image._touch``), so a kept strip never differs from the host's pixels except by the
    writes that are still to be sent.
    """

    def __init__(self, image):
        self._image = image
        self._epoch = None

    def _refresh(self):
        image = self._image
        handle = image._raw
        handle.require()
        self._width, self._height, self._bands, self._mode = handle.width, handle.height, handle.bands, handle.mode
        self._rows = _strip_rows(handle)
        self._strips, self._dirty, self._epoch = image._strips, image._dirty, image._epoch

    def _locate(self, xy):
        """The strip index, the strip and the offset of a pixel in it."""
        if self._epoch != self._image._epoch:
            self._refresh()
        try:
            x, y = xy
        except (TypeError, ValueError):
            raise TypeError("argument must be sequence of length 2") from None
        if x.__class__ is not int or y.__class__ is not int:
            # Pillow truncates other numbers.
            x, y = int(x), int(y)
        width = self._width
        if x < 0:
            x += width
        if y < 0:
            y += self._height
        if not (0 <= x < width and 0 <= y < self._height):
            raise IndexError("image index out of range")
        index, row = divmod(y, self._rows)
        strip = self._strips.get(index)
        if strip is None:
            strip = self._image._keep(index)
        return index, strip, (row * width + x) * self._bands

    def __getitem__(self, xy):
        _, strip, start = self._locate(xy)
        bands = self._bands
        return strip[start] if bands == 1 else tuple(strip[start:start + bands])

    def __setitem__(self, xy, color):
        index, strip, start = self._locate(xy)
        bands = self._bands
        try:
            # The common case: one value per band, each already a byte.
            if color.__class__ is tuple and len(color) == bands:
                strip[start:start + bands] = bytes(color)
            else:
                strip[start:start + bands] = bytes(_ink(color, self._mode))
        except (TypeError, ValueError):
            strip[start:start + bands] = bytes(_ink(color, self._mode))
        self._dirty.add(index)


def _strip_rows(handle):
    return max(1, _ayu_images.TRANSFER_BYTES // (handle.width * handle.bands))


class Image:
    """An image whose pixels live in the host."""
    format = None
    format_description = None
    # The file (a path, or its bytes) of an image opened with several frames, and the frame it shows.
    _source = None
    _frame = 0

    def __init__(self):
        raise TypeError("Use Image.new() or Image.open()")

    @classmethod
    def _wrap(cls, handle, source=None):
        image = object.__new__(cls)
        image._epoch = 0
        image._handle = handle
        image.info = dict(source.info) if source is not None else {}
        image.readonly = 0
        image._frames = 1
        # Pillow keeps the file's EXIF block in ``info`` of every derived image; this is the part of it that is used.
        image._orientation = source._orientation if source is not None else 1
        # The palette of a ``P`` image (``RGB`` triples); the host image is then the ``L`` plane of its indices.
        image._palette = None
        return image

    # Attributes

    @property
    def mode(self):
        return "P" if self._palette is not None else self._raw.mode

    @property
    def size(self):
        return self._raw.size

    @property
    def width(self):
        return self._raw.width

    @property
    def height(self):
        return self._raw.height

    @property
    def n_frames(self):
        return self._frames

    @property
    def is_animated(self):
        return self._frames > 1

    def __repr__(self):
        return f"<PIL.Image.Image image mode={self.mode} size={self.width}x{self.height}>"

    def __enter__(self):
        return self

    def __exit__(self, *arguments):
        pass

    @property
    def _handle(self):
        """The host image, with the pixels written through ``PixelAccess`` already in it.

        Every host operation names the image through this (or ``_id``), so the host never works
        on pixels older than the plugin's writes. ``_raw`` is the same handle without the flush,
        for what does not read the host's pixels (the size, the mode, the strips themselves).
        """
        if self._dirty:
            self._flush()
        return self._raw

    @_handle.setter
    def _handle(self, handle):
        self._raw = handle
        self._forget()

    def _forget(self):
        """Drop the strips ``PixelAccess`` keeps; every accessor notices by the epoch."""
        self._strips, self._dirty = {}, set()
        self._epoch += 1

    def _write_strip(self, index):
        handle = self._raw
        rows = _strip_rows(handle)
        top = index * rows
        _ayu_images.write(handle, bytes(self._strips[index]), (0, top, handle.width, min(handle.height, top + rows)))
        self._dirty.discard(index)

    def _flush(self):
        """Send the strips ``PixelAccess`` changed, one host call each. A strip that fails stays dirty."""
        for index in sorted(self._dirty):
            self._write_strip(index)

    def _keep(self, index):
        """Fetch a strip of rows and keep it, letting go of the oldest half when too many are kept."""
        strips = self._strips
        if len(strips) >= _KEPT_STRIPS:
            for old in list(strips)[:len(strips) // 2]:
                if old in self._dirty:
                    self._write_strip(old)
                del strips[old]
        handle = self._raw
        rows = _strip_rows(handle)
        top = index * rows
        strip = strips[index] = bytearray(_ayu_images.read(handle, (0, top, handle.width, min(handle.height, top + rows))))
        return strip

    def _id(self):
        """The host image for an operation on colors: a palette image has indices there, so it is refused."""
        if self._palette is not None:
            raise _host.unsupported("this operation on a palette image")
        return self._handle.require()

    def _plane(self):
        """The host image for an operation that only moves values: the index plane of a palette image too."""
        return self._handle.require()

    def _indexed(self, handle, palette):
        image = Image._wrap(handle, self)
        image._palette = bytearray(palette)
        return image

    def _touch(self):
        """The host image changed: what ``PixelAccess`` kept of it is stale."""
        self._forget()

    def _new(self, operation, arguments):
        return Image._wrap(_host.new(operation, arguments), self)

    def _adopt(self, other):
        """Become ``other`` (an in-place Pillow method that Pillow implements by swapping the core image)."""
        self._handle, other._handle = other._handle, self._handle
        self._touch()

    def close(self):
        self._raw.release()
        self._forget()

    def load(self):
        """An accessor that keeps the image alive, as Pillow's does. What it reads is kept by the image."""
        self._raw.require()
        return PixelAccess(self)

    def _pixels(self):
        """The image's own accessor for ``getpixel``/``putpixel``; it refers back weakly, so the image
        is still freed the moment its last reference goes, not at the next garbage collection."""
        access = self.__dict__.get("_access")
        if access is None:
            access = self._access = PixelAccess(weakref.proxy(self))
        return access

    def verify(self):
        """The file was decoded completely when it was opened; nothing is left to check."""
        self._id()

    def draft(self, mode, size):
        """Pillow's decoder hint. The image is already decoded, so nothing is reconfigured."""
        return None

    def seek(self, frame):
        """Decode another frame of the file in place of the current one; the host holds one frame of the image at a time."""
        if isinstance(frame, bool) or not isinstance(frame, int):
            raise TypeError("frame must be an integer")
        if frame == self._frame:
            return
        if not 0 <= frame < self._frames or self._source is None:
            raise EOFError("attempt to seek outside sequence")
        from ayu_bridge import BridgeError
        try:
            handle, info = _ayu_images.decode(self._source, frame)
        except BridgeError as error:
            translated = _host.translate(error)
            if translated is error:
                raise
            raise translated from None
        previous = self._raw
        self._handle = handle
        previous.release()
        self._frame = frame
        self._timing(info)

    def tell(self):
        return self._frame

    def _timing(self, info):
        """Pillow's ``info["duration"]`` (of the current frame, milliseconds) and ``info["loop"]``, where the file states them."""
        for key in ("duration", "loop"):
            if key in info:
                self.info[key] = info[key]
            else:
                self.info.pop(key, None)

    def getbands(self):
        return tuple(self.mode)

    # Copies and modes

    def copy(self):
        if self._palette is not None:
            return self._indexed(_host.new("image.copy", {"image": self._plane()}), self._palette)
        return self._new("image.copy", {"image": self._id()})

    def convert(self, mode=None, matrix=None, dither=None, palette=0, colors=256):
        if mode is None or mode == self.mode:
            return self.copy()
        if matrix is not None:
            raise _host.unsupported("convert() with a matrix")
        if self._palette is not None:
            return self._from_palette(_mode(mode))
        return self._new("image.convert", {"image": self._id(), "mode": _mode(mode)})

    def _from_palette(self, mode, transparency=...):
        """The colors of a palette image. An index stated as ``info["transparency"]`` is clear in ``RGBA``
        and names its color in the ``info`` of an ``RGB`` or ``L`` result, as Pillow converts."""
        if transparency is ...:
            transparency = self.info.get("transparency")
        if transparency is not None and (isinstance(transparency, bool) or not isinstance(transparency, int)):
            raise _host.unsupported("a transparency that is not one palette index")
        if mode not in ("L", "RGB", "RGBA"):
            raise _host.unsupported("converting a palette image to " + mode)
        entries = bytes(self._palette) + bytes(768 - len(self._palette))
        plane = self._plane()
        tables = [list(entries[band::3]) for band in range(3)]
        if mode == "RGBA":
            tables.append([0 if index == transparency else 255 for index in range(256)])
        bands = [_host.new("image.point", {"image": plane, "table": table}) for table in tables]
        image = Image._wrap(_host.new("image.merge", {"mode": "RGBA" if mode == "RGBA" else "RGB",
                                                      "bands": [band.require() for band in bands]}), self)
        for band in bands:
            band.release()
        image.info.pop("transparency", None)
        if mode == "L":
            image = image.convert("L")
        if transparency is not None and mode != "RGBA" and 0 <= transparency < 256:
            color = tuple(entries[transparency * 3:transparency * 3 + 3])
            image.info["transparency"] = color if mode == "RGB" else (color[0] * 19595 + color[1] * 38470 + color[2] * 7471 + 0x8000) >> 16
        return image

    def getpalette(self, rawmode="RGB"):
        if self._palette is None:
            return None
        if rawmode not in (None, "RGB"):
            raise _host.unsupported("getpalette() in " + repr(rawmode)[:12])
        return list(self._palette)

    def putpalette(self, data, rawmode="RGB"):
        if self.mode not in ("L", "P"):
            raise ValueError("illegal image mode")
        if rawmode != "RGB" or not isinstance(data, (bytes, bytearray, list, tuple)):
            raise _host.unsupported("putpalette() of anything but RGB values")
        palette = bytearray(data)
        if len(palette) % 3 or len(palette) > 768:
            raise ValueError("a palette holds up to 256 RGB triples")
        self._palette = palette
        self.__dict__.pop("_nearest", None)

    def quantize(self, colors=256, method=None, kmeans=0, palette=None, dither=Dither.FLOYDSTEINBERG):
        """A palette image of at most ``colors`` colors, or of the colors of ``palette`` (a ``P`` image).

        Without ``palette`` the colors are chosen by median cut whatever ``method`` names (Pillow's
        octree and maximum-coverage quantizers choose other, equally many colors) and every pixel takes
        the color of its box. With ``palette`` every pixel takes the nearest entry as Pillow finds it
        (per color rounded down to six bits a channel, the lowest index among equals); only
        ``dither=Dither.NONE`` is provided there. ``RGB`` and ``L`` images only.
        """
        if self.mode not in ("L", "RGB"):
            if palette is not None:
                raise ValueError("only RGB or L mode images can be quantized to a palette")
            raise _host.unsupported("quantize() of a " + self.mode + " image")
        data = _ayu_images.read(self._handle)
        if self.mode == "L":
            channels = (data, data, data)
        else:
            channels = (data[0::3], data[1::3], data[2::3])
        if palette is not None:
            if not isinstance(palette, Image) or palette.mode != "P":
                raise ValueError("bad mode for palette image")
            if dither != Dither.NONE:
                raise _host.unsupported("quantize() to a palette with dithering")
            entries = palette._palette
            if not entries:
                raise _host.unsupported("quantize() to an empty palette")
            # Pillow keeps the same cache in the palette: one entry per color of six bits a channel.
            cache = palette.__dict__.setdefault("_nearest", {})
            keys = list(zip(*(channel.translate(_SIX_BITS) for channel in channels)))
            triples = [tuple(entries[start:start + 3]) for start in range(0, len(entries), 3)]
            for key in set(keys).difference(cache):
                red, green, blue = key[0] << 2, key[1] << 2, key[2] << 2
                best, nearest = 0, None
                for index, (r, g, b) in enumerate(triples):
                    distance = (red - r) * (red - r) + (green - g) * (green - g) + (blue - b) * (blue - b)
                    if nearest is None or distance < nearest:
                        best, nearest = index, distance
                cache[key] = best
            indices, chosen = bytes(map(cache.__getitem__, keys)), entries
        else:
            if isinstance(colors, bool) or not isinstance(colors, int) or not 1 <= colors <= 256:
                raise ValueError("bad number of colors")
            if method is not None and method not in (0, 1, 2):
                raise _host.unsupported("quantize() method " + repr(method)[:24])
            if kmeans < 0:
                raise ValueError("kmeans must not be negative")
            if kmeans:
                raise _host.unsupported("quantize() with kmeans")
            indices, chosen = _median_cut(list(zip(*channels)), colors)
        handle = _host.new("image.create", {"mode": "L", "width": self.width, "height": self.height, "color": [0]})
        _ayu_images.write(handle, indices)
        return self._indexed(handle, chosen)

    def split(self):
        return tuple(self._new("image.band", {"image": self._id(), "band": index}) for index in range(len(self.mode)))

    def getchannel(self, channel):
        if isinstance(channel, str):
            try:
                channel = self.getbands().index(channel)
            except ValueError:
                raise ValueError(f'The image has no channel "{channel}"') from None
        if isinstance(channel, bool) or not isinstance(channel, int) or not 0 <= channel < len(self.mode):
            raise ValueError("band index out of range")
        return self._new("image.band", {"image": self._id(), "band": channel})

    def putalpha(self, alpha):
        if isinstance(alpha, Image):
            if alpha.mode != "L":
                raise ValueError("illegal image mode")
            value = alpha._id()
        else:
            value = _byte(alpha)
        self._handle.update(_host.call("image.putalpha", {"image": self._id(), "alpha": value}))
        self._touch()

    # Geometry

    def crop(self, box=None):
        if box is None:
            return self.copy()
        left, top, right, bottom = (int(round(value)) for value in box)
        if right < left:
            raise ValueError("Coordinate 'right' is less than 'left'")
        if bottom < top:
            raise ValueError("Coordinate 'lower' is less than 'upper'")
        return self._new("image.crop", {"image": self._id(), "box": [left, top, right, bottom]})

    def resize(self, size, resample=None, box=None, reducing_gap=None):
        resample = _resample(resample, _FILTERS, Resampling.BICUBIC)
        if reducing_gap is not None and reducing_gap < 1.0:
            raise ValueError("reducing_gap must be 1.0 or greater")
        width, height = _size(size)
        arguments = {"image": self._id(), "width": width, "height": height, "filter": _FILTERS[resample]}
        if box is not None:
            arguments["box"] = [float(value) for value in box]
        elif (width, height) == self.size:
            return self.copy()
        return self._new("image.resize", arguments)

    def thumbnail(self, size, resample=Resampling.BICUBIC, reducing_gap=2.0):
        """Shrink in place to fit ``size``, keeping the aspect ratio."""
        x, y = (math.floor(value) for value in size)
        if x >= self.width and y >= self.height:
            return

        def round_aspect(number, key):
            return max(min(math.floor(number), math.ceil(number), key=key), 1)

        aspect = self.width / self.height
        if x / y >= aspect:
            x = round_aspect(y * aspect, key=lambda n: abs(aspect - n / y))
        else:
            y = round_aspect(x / aspect, key=lambda n: 0 if n == 0 else abs(aspect - x / n))
        if (x, y) != self.size:
            self._adopt(self.resize((x, y), resample))
        self.readonly = 0

    def transpose(self, method):
        if isinstance(method, bool) or not isinstance(method, int) or int(method) not in _TRANSPOSES:
            raise ValueError("Unknown transposition method")
        return self._new("image.transpose", {"image": self._id(), "method": _TRANSPOSES[int(method)]})

    def transform(self, size, method, data=None, resample=Resampling.NEAREST, fill=1, fillcolor=None):
        resample = _resample(resample, (0, 2, 3), Resampling.NEAREST)
        width, height = _size(size)
        if method == Transform.AFFINE:
            matrix = [float(value) for value in data[:6]]
        elif method == Transform.EXTENT:
            x0, y0, x1, y1 = data
            matrix = [(x1 - x0) / width, 0.0, float(x0), 0.0, (y1 - y0) / height, float(y0)]
        else:
            raise _host.unsupported("transform method " + repr(method)[:24])
        if len(matrix) != 6:
            raise ValueError("an affine transform needs six coefficients")
        arguments = {"image": self._id(), "width": width, "height": height, "matrix": matrix, "filter": _FILTERS[resample]}
        if fillcolor is not None:
            arguments["fill"] = _ink(fillcolor, self.mode)
        return self._new("image.transform", arguments)

    def rotate(self, angle, resample=Resampling.NEAREST, expand=0, center=None, translate=None, fillcolor=None):
        """Rotate counter-clockwise by ``angle`` degrees around the center."""
        angle = angle % 360.0
        if not (center or translate):
            if angle == 0:
                return self.copy()
            if angle == 180:
                return self.transpose(Transpose.ROTATE_180)
            if angle in (90, 270) and (expand or self.width == self.height):
                return self.transpose(Transpose.ROTATE_90 if angle == 90 else Transpose.ROTATE_270)
        width, height = self.size
        shift = (0, 0) if translate is None else translate
        middle = (width / 2.0, height / 2.0) if center is None else center
        radians = -math.radians(angle)
        matrix = [round(math.cos(radians), 15), round(math.sin(radians), 15), 0.0,
                  round(-math.sin(radians), 15), round(math.cos(radians), 15), 0.0]

        def apply(x, y):
            a, b, c, d, e, f = matrix
            return a * x + b * y + c, d * x + e * y + f

        matrix[2], matrix[5] = apply(-middle[0] - shift[0], -middle[1] - shift[1])
        matrix[2] += middle[0]
        matrix[5] += middle[1]
        if expand:
            corners = [apply(x, y) for x, y in ((0, 0), (width, 0), (width, height), (0, height))]
            new_width = math.ceil(max(x for x, _ in corners)) - math.floor(min(x for x, _ in corners))
            new_height = math.ceil(max(y for _, y in corners)) - math.floor(min(y for _, y in corners))
            matrix[2], matrix[5] = apply(-(new_width - width) / 2.0, -(new_height - height) / 2.0)
            width, height = new_width, new_height
        return self.transform((width, height), Transform.AFFINE, matrix, resample, fillcolor=fillcolor)

    # Compositing

    def paste(self, im, box=None, mask=None):
        if isinstance(box, Image):
            if mask is not None:
                raise ValueError("If using second argument as mask, third argument must be None")
            box, mask = None, box
        box = (0, 0) if box is None else tuple(box)
        if len(box) == 2:
            if isinstance(im, Image):
                size = im.size
            elif isinstance(mask, Image):
                size = mask.size
            else:
                raise ValueError("cannot determine region size; use 4-item box")
            box += (box[0] + size[0], box[1] + size[1])
        left, top, right, bottom = (int(value) for value in box)
        region = (right - left, bottom - top)
        if mask is not None and not isinstance(mask, Image):
            raise TypeError("mask must be an image")
        if mask is not None and mask.size != region:
            raise ValueError("images do not match")
        indexed = self._palette is not None
        arguments = {"image": self._plane() if indexed else self._id(), "box": [left, top]}
        keep = None
        if isinstance(im, Image):
            if im.size != region:
                raise ValueError("images do not match")
            if indexed and im.mode != "P":
                raise _host.unsupported("pasting a " + im.mode + " image into a palette image")
            # Pasting an alpha image into RGB copies its color bands, which is what the conversion does.
            # A palette image pasted into another one brings its indices, not its palette, as in Pillow.
            keep = im if im.mode == self.mode else im.convert(self.mode)
            arguments["source"] = keep._plane()
        elif mask is None:
            if region[0] <= 0 or region[1] <= 0:
                return
            keep = new(self.mode, region, im)
            arguments["source"] = keep._plane()
        else:
            arguments["color"] = _ink(im, self.mode)
        if mask is not None:
            arguments["mask"] = mask._id()
        _host.call("image.paste", arguments)
        self._touch()

    def alpha_composite(self, im, dest=(0, 0), source=(0, 0)):
        """Composite ``im`` over this image in place; both must be ``RGBA``."""
        if not isinstance(source, (list, tuple)) or not isinstance(dest, (list, tuple)):
            raise ValueError("Source and destination must be sequences")
        if len(source) not in (2, 4):
            raise ValueError("Source must be a sequence of length 2 or 4")
        if len(dest) != 2:
            raise ValueError("Destination must be a sequence of length 2")
        if min(source) < 0:
            raise ValueError("Source must be non-negative")
        source = tuple(source) + im.size if len(source) == 2 else tuple(source)
        overlay = im if source == (0, 0) + im.size else im.crop(source)
        box = tuple(dest) + (dest[0] + overlay.width, dest[1] + overlay.height)
        if box == (0, 0) + self.size:
            background = self
        else:
            background = self.crop(box)
        result = alpha_composite(background, overlay)
        self.paste(result, box)

    # Pixels

    def getpixel(self, xy):
        return self._pixels()[xy]

    def putpixel(self, xy, value):
        self._pixels()[xy] = value

    def tobytes(self, encoder_name="raw", *arguments):
        if encoder_name != "raw" or arguments not in ((), (self.mode,)):
            raise _host.unsupported("tobytes() with an encoder")
        return _ayu_images.read(self._handle)

    def getdata(self, band=None):
        """Pixel values as a list: integers for one band, tuples otherwise."""
        image = self if band is None else self.getchannel(band)
        data = _ayu_images.read(image._handle)
        bands = image._handle.bands
        if bands == 1:
            return list(data)
        return list(zip(*(data[index::bands] for index in range(bands))))

    def putdata(self, data, scale=1.0, offset=0.0):
        bands = self._handle.bands
        count = self.width * self.height
        out = bytearray(_ayu_images.read(self._handle))
        for index, value in enumerate(data):
            if index >= count:
                break
            if bands == 1:
                out[index] = _byte(value * scale + offset if (scale, offset) != (1.0, 0.0) else value)
            else:
                out[index * bands:(index + 1) * bands] = bytes(_ink(value, self.mode))
        _ayu_images.write(self._handle, bytes(out))
        self._touch()

    def point(self, lut, mode=None):
        if mode is not None and mode != self.mode:
            raise _host.unsupported("point() to another mode")
        bands = self._handle.bands
        if callable(lut):
            lut = [lut(index) for index in range(256)] * bands
        table = list(lut)
        if len(table) == 256 and bands > 1:
            table = table * bands
        if len(table) != 256 * bands:
            raise ValueError("wrong number of lut entries")
        return self._new("image.point", {"image": self._id(), "table": [_byte(value) for value in table]})

    def histogram(self, mask=None, extrema=None):
        if mask is not None or extrema is not None:
            raise _host.unsupported("histogram() with a mask or extrema")
        return _host.call("image.stats", {"image": self._id(), "kind": "histogram"})

    def getbbox(self, *, alpha_only=True):
        image = self
        if not alpha_only and self.mode in ("LA", "RGBA"):
            image = self.convert("RGB" if self.mode == "RGBA" else "L")
            alpha = self.getchannel("A").getbbox()
            color = image.getbbox()
            boxes = [box for box in (alpha, color) if box]
            if not boxes:
                return None
            return (min(box[0] for box in boxes), min(box[1] for box in boxes), max(box[2] for box in boxes), max(box[3] for box in boxes))
        box = _host.call("image.stats", {"image": image._id(), "kind": "bbox"})
        return None if box is None else tuple(box)

    def getextrema(self):
        extrema = [tuple(pair) for pair in _host.call("image.stats", {"image": self._id(), "kind": "extrema"})]
        return extrema[0] if len(extrema) == 1 else tuple(extrema)

    def getcolors(self, maxcolors=256):
        colors = _host.call("image.stats", {"image": self._id(), "kind": "colors", "max": int(maxcolors)})
        if colors is None:
            return None
        return [(count, value[0] if len(value) == 1 else tuple(value)) for count, value in colors]

    def filter(self, filter):
        from . import ImageFilter
        if callable(filter):
            filter = filter()
        if not isinstance(filter, ImageFilter.Filter):
            raise TypeError("filter argument should be ImageFilter.Filter instance or class")
        return filter.filter(self)

    # Files

    def save(self, fp, format=None, **params):
        filename = None
        if isinstance(fp, (str, bytes, os.PathLike)):
            filename = os.fsdecode(os.fspath(fp))
        elif not hasattr(fp, "write"):
            raise TypeError("fp must be a path or a writable file object")
        if format is None:
            name = filename if filename is not None else getattr(fp, "name", "")
            extension = os.path.splitext(name if isinstance(name, str) else "")[1].lower()
            if extension not in _EXTENSIONS:
                raise ValueError(f"unknown file extension: {extension}")
            format = _EXTENSIONS[extension]
        format = format.upper()
        if format not in _FORMATS:
            raise KeyError(format)
        if format == "PDF":
            return _save_pdf(self, fp, filename, params)
        if format == "GIF" and params.get("save_all"):
            return _save_animation(self, fp, filename, params)
        refused = sorted(key for key, value in params.items() if key in _REFUSED and value not in (None, False))
        if format not in _WRITABLE:
            raise _host.unsupported("saving as " + format)
        if refused:
            raise _host.unsupported("save(" + refused[0] + "=...)")
        if self._palette is not None:
            # The file holds the colors the palette names (and the clear index as alpha), not a palette of its own.
            clear = self.info.get("transparency") is not None and format != "JPEG"
            return self._from_palette("RGBA" if clear else "RGB").save(fp, format, **params)
        quality = None
        if format != "PNG":
            quality = params.get("quality", 75)
            if isinstance(quality, bool) or not isinstance(quality, int):
                raise _host.unsupported("a quality that is not a number")
            quality = max(0, min(100, quality))
        if format == "JPEG" and self.mode not in ("L", "RGB"):
            raise OSError(f"cannot write mode {self.mode} as JPEG")
        if filename is not None:
            try:
                _host.call("image.encode", dict({"image": self._id(), "format": format, "path": os.path.realpath(filename)},
                                               **({} if quality is None else {"quality": quality})))
            except OSError:
                if not os.path.isdir(os.path.dirname(os.path.realpath(filename))):
                    raise FileNotFoundError(2, "No such file or directory", filename) from None
                raise
            return
        from ayu_bridge import BridgeError
        try:
            data = _ayu_images.encode(self._handle, format, quality)
        except BridgeError as error:
            translated = _host.translate(error)
            if translated is error:
                raise
            raise translated from None
        fp.write(data)


def _save_animation(image, fp, filename, params):
    """``save(..., "GIF", save_all=True)``: every frame of the image and of ``append_images``, with
    ``duration`` (one number or one per frame, milliseconds; a frame's own ``info["duration"]`` when
    omitted) and ``loop`` (omitted: the file plays once). Equal neighbouring frames are not merged.

    Palette frames are written by their colors, with the index ``transparency`` names (or the frame's
    own ``info["transparency"]``) clear. The system's encoder writes every frame over a cleared canvas
    (disposal 2, the frame trimmed to its opaque pixels), with one color table for the file that it builds itself: so ``disposal=2`` is
    what the file has, frames with clear pixels are refused under any other disposal, and a color may
    differ from the palette's by a few levels."""
    known = {"save_all", "append_images", "duration", "loop", "disposal", "transparency"} | _HINTS
    for key in sorted(set(params) - known):
        if params[key] not in (None, False):
            raise _host.unsupported("save(" + key + "=...) of an animated GIF")
    duration, loop = params.get("duration"), params.get("loop")
    if loop is not None and (isinstance(loop, bool) or not isinstance(loop, int)):
        raise TypeError("loop must be an integer")
    disposal, transparency = params.get("disposal"), params.get("transparency")
    if disposal is not None and (isinstance(disposal, bool) or disposal not in (0, 1, 2)):
        raise _host.unsupported("save(disposal=...) other than 0, 1 or 2 for every frame")
    if transparency is not None and (isinstance(transparency, bool) or not isinstance(transparency, int)):
        raise _host.unsupported("save(transparency=...) that is not one palette index")
    frames, durations = [], []
    try:
        for sequence in [image] + list(params.get("append_images") or []):
            if not isinstance(sequence, Image):
                raise TypeError("append_images must hold images")
            if sequence._palette is not None:
                clear = transparency if transparency is not None else sequence.info.get("transparency")
                if clear is not None and disposal != 2:
                    raise _host.unsupported("save() of palette frames with a clear index without disposal=2")
                sequence = sequence._from_palette("RGB" if clear is None else "RGBA", clear)
            elif transparency is not None:
                raise _host.unsupported("save(transparency=...) of frames that are not palette images")
            for index in range(sequence.n_frames):
                sequence.seek(index)
                if isinstance(duration, (list, tuple)):
                    value = duration[len(frames)]
                elif duration is None:
                    value = sequence.info.get("duration", 0)
                else:
                    value = duration
                durations.append(int(value))
                # A multi-frame source shows one frame at a time, so each of its frames is copied for the encoder.
                frames.append(sequence._handle if sequence.n_frames == 1 else sequence.copy()._handle)
        if filename is not None:
            _ayu_images.encode_animation(frames, filename, durations, loop)
            return
        path = _ayu_images.temporary(".gif")
        try:
            _ayu_images.encode_animation(frames, path, durations, loop)
            with builtins_open(path, "rb") as stream:
                fp.write(stream.read())
        finally:
            _ayu_images.remove(path)
    finally:
        frames.clear()


def _save_pdf(image, fp, filename, params):
    """Pillow's PDF writer for ``L`` and ``RGB`` pages: each page is one JPEG (``DCTDecode``) that fills
    a page of ``size * 72 / resolution`` points. ``save_all`` adds ``append_images``; every other
    parameter that changes the file is refused, and so are modes Pillow would write as JPEG 2000."""
    known = {"save_all", "append_images", "resolution", "quality"} | _HINTS
    for key in sorted(set(params) - known):
        if params[key] not in (None, False):
            raise _host.unsupported("save(" + key + "=...) as PDF")
    pages = [image]
    appended = params.get("append_images") or []
    if params.get("save_all"):
        pages += list(appended)
    resolution = params.get("resolution", 72.0)
    if isinstance(resolution, bool) or not isinstance(resolution, (int, float)) or not resolution > 0:
        raise ValueError("resolution must be a positive number")
    quality = params.get("quality", 75)
    if isinstance(quality, bool) or not isinstance(quality, int):
        raise _host.unsupported("a quality that is not a number")
    quality = max(0, min(100, quality))
    objects = [b"", b""]

    def add(body):
        objects.append(body)
        return len(objects)

    kids = []
    for page in pages:
        if not isinstance(page, Image):
            raise TypeError("append_images must hold images")
        if page.mode not in ("L", "RGB"):
            raise _host.unsupported("saving a " + page.mode + " image as PDF")
        width, height = page.size
        jpeg = _ayu_images.encode(page._handle, "JPEG", quality)
        space = b"/DeviceGray" if page.mode == "L" else b"/DeviceRGB"
        picture = add(b"<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s /BitsPerComponent 8 "
                      b"/Filter /DCTDecode /Length %d >>\nstream\n" % (width, height, space, len(jpeg)) + jpeg + b"\nendstream")
        box = (width * 72.0 / resolution, height * 72.0 / resolution)
        content = b"q %f 0 0 %f 0 0 cm /image Do Q\n" % box
        stream = add(b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream")
        kids.append(add(b"<< /Type /Page /Parent 2 0 R /MediaBox [ 0 0 %f %f ] /Resources << /ProcSet [ /PDF %s ] "
                        b"/XObject << /image %d 0 R >> >> /Contents %d 0 R >>"
                        % (box[0], box[1], b"/ImageB" if page.mode == "L" else b"/ImageC", picture, stream)))
    objects[0] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objects[1] = b"<< /Type /Pages /Count %d /Kids [ %s ] >>" % (len(kids), b" ".join(b"%d 0 R" % kid for kid in kids))
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    start = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    for offset in offsets:
        out += b"%010d 00000 n \n" % offset
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, start)
    if filename is not None:
        with builtins_open(filename, "wb") as stream:
            stream.write(out)
    else:
        fp.write(bytes(out))


_SIX_BITS = bytes(value >> 2 for value in range(256))


def _median_cut(pixels, colors):
    """Indices and a palette of at most ``colors`` entries for ``RGB`` tuples: the most populous box that
    still holds two colors is cut at its median along its widest channel until there are enough boxes;
    a box's entry is the mean of its pixels."""
    counts = {}
    for pixel in pixels:
        counts[pixel] = counts.get(pixel, 0) + 1

    def box(members):
        spans = [max(color[band] for color, _ in members) - min(color[band] for color, _ in members) for band in range(3)]
        return [sum(count for _, count in members), spans.index(max(spans)), members]

    boxes = [box(sorted(counts.items()))]
    while len(boxes) < colors:
        splittable = [item for item in boxes if len(item[2]) > 1]
        if not splittable:
            break
        target = max(splittable, key=lambda item: item[0])
        members = sorted(target[2], key=lambda member: member[0][target[1]])
        half, running, cut = target[0] / 2.0, 0, 1
        for position, (_, count) in enumerate(members[:-1], 1):
            running += count
            cut = position
            if running >= half:
                break
        position = next(index for index, item in enumerate(boxes) if item is target)
        boxes[position:position + 1] = [box(members[:cut]), box(members[cut:])]
    palette, lookup = bytearray(), {}
    for index, (total, _, members) in enumerate(boxes):
        for band in range(3):
            palette.append((sum(color[band] * count for color, count in members) + total // 2) // total)
        for color, _ in members:
            lookup[color] = index
    return bytes(map(lookup.__getitem__, pixels)), palette


# Factories

def new(mode, size, color=0):
    width, height = _size(size)
    if width == 0 or height == 0:
        raise _host.unsupported("an image without pixels")
    if mode == "P":
        # Pillow's new palette image has an empty palette; its pixels are the index given.
        if isinstance(color, bool) or not isinstance(color, int):
            raise _host.unsupported("a new palette image filled with a color instead of an index")
        handle = _host.new("image.create", {"mode": "L", "width": width, "height": height, "color": [_byte(color)]})
        image = Image._wrap(handle)
        image._palette = bytearray()
        return image
    return Image._wrap(_host.new("image.create", {"mode": _mode(mode), "width": width, "height": height, "color": _ink(color, mode)}))


def open(fp, mode="r", formats=None):
    if mode != "r":
        raise ValueError(f"bad mode {mode!r}")
    from ayu_bridge import BridgeError
    label = fp
    try:
        if isinstance(fp, (str, bytes, os.PathLike)):
            path = os.fsdecode(os.fspath(fp))
            if not os.path.exists(path):
                raise FileNotFoundError(2, "No such file or directory", path)
            if os.path.isdir(path):
                raise IsADirectoryError(21, "Is a directory", path)
            handle, info = _ayu_images.decode(path)
        elif hasattr(fp, "read"):
            data = fp.read()
            if not isinstance(data, (bytes, bytearray, memoryview)):
                raise TypeError("file object must be opened in binary mode")
            handle, info = _ayu_images.decode(data)
        else:
            raise TypeError("fp must be a path or a readable binary file object")
    except BridgeError as error:
        if error.code == "IMAGE_FORMAT":
            raise UnidentifiedImageError(f"cannot identify image file {label!r}") from None
        translated = _host.translate(error)
        if translated is error:
            raise
        raise translated from None
    if formats is not None and info.get("format") not in [str(name).upper() for name in formats]:
        handle.release()
        raise UnidentifiedImageError(f"cannot identify image file {label!r}")
    image = Image._wrap(handle)
    image.format = info.get("format")
    image._frames = info.get("frames", 1)
    image._orientation = info.get("orientation", 1)
    image._timing(info)
    if image._frames > 1:
        # Later frames are decoded from the file when they are sought.
        image._source = os.path.realpath(path) if isinstance(fp, (str, bytes, os.PathLike)) else bytes(data)
    if isinstance(fp, (str, os.PathLike)):
        image.filename = os.fsdecode(os.fspath(fp))
    return image


def merge(mode, bands):
    bands = list(bands)
    if _mode(mode) and len(bands) != _MODES[mode]:
        raise ValueError("wrong number of bands")
    for band in bands:
        if band.mode != "L":
            raise ValueError("mode mismatch")
        if band.size != bands[0].size:
            raise ValueError("size mismatch")
    return Image._wrap(_host.new("image.merge", {"mode": mode, "bands": [band._id() for band in bands]}))


def blend(im1, im2, alpha):
    """``im1 * (1 - alpha) + im2 * alpha``."""
    return im1._new("image.blend", {"image": im1._id(), "source": im2._id(), "alpha": float(alpha)})


def composite(image1, image2, mask):
    """``image1`` where ``mask`` is 255, ``image2`` where it is 0."""
    image = image2.copy()
    image.paste(image1, None, mask)
    return image


def alpha_composite(im1, im2):
    """``im2`` over ``im1``; both ``RGBA`` and the same size."""
    return im1._new("image.alpha_composite", {"image": im1._id(), "source": im2._id()})
