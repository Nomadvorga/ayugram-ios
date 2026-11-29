"""``android.media.MediaMetadataRetriever``: audio files (MP3, FLAC, Ogg Vorbis/Opus, WAV) are read by
the bundled ``mutagen``, and MPEG-4 and QuickTime files (the ``ftyp`` family: mp4, m4a, mov, 3gp) by
the host's ``media.describe`` plus the boxes Android itself reads for the date, the location and the
iTunes tags. Any other file is refused as unsupported instead of answered wrongly. Frame extraction
and the keys nothing here can answer as Android does are not defined, so their use stays a blocker.

``android.media.MediaExtractor`` lists the tracks of a file through ``media.describe`` ("Media
description" in ``protocol.md``) and ``android.media.MediaFormat`` holds what a track states, under
Android's key names, types and units. A key the host cannot state is absent (``containsKey`` is
false), never invented. Samples are not read: ``selectTrack``, ``readSampleData``, ``advance`` and the
other sample members are not defined, so their use stays a blocker.

``android.media.MediaPlayer`` plays audio through the host's player (``media.player.*``, "Media
player" in ``protocol.md``). The state machine and its ``IllegalStateException``s are Android's
and live here; the host only loads, plays and reports. Deviations: sound only (no surface or
display), ``prepare()`` refuses a network source (it would block every plugin; ``prepareAsync()``
does not), audio attributes and stream types are kept but do not route the sound, and buffering,
info and seek-complete listeners, playback parameters, audio sessions and wake locks are not
implemented, so their use stays a blocker.

``android.media.SoundPool`` plays short sounds held in memory (``media.pool.*``, "Sound pool" in
``protocol.md``). Ids, limits and the values Android clamps are decided here; the host decodes,
allots the streams and plays. Deviations: a sound is loaded before ``load`` returns (Android loads
in the background and refuses to play until then), only ``load(String, int)`` is implemented, and
``setLoop`` and ``setOnLoadCompleteListener`` are not defined, so their use stays a blocker.

``android.media.MediaScannerConnection.scanFile`` publishes files through ``intents.launch``
(kind ``publish``): see the class.
"""
from __future__ import annotations

import base64
import os

from . import java_lang as _l
from . import requires, unbox
from .java_lang import IllegalArgumentException, IllegalStateException, Object, RuntimeException

_TAGS = {1: "album", 2: "artist", 4: "composer", 6: "genre", 7: "title", 13: "albumartist"}
# METADATA_KEY_AUTHOR: ID3's TEXT frame (mutagen's "lyricist"), a Vorbis comment AUTHOR.
_AUTHOR_TAGS = {"audio/mpeg": "lyricist", "audio/x-wav": "lyricist", "audio/flac": "author", "audio/ogg": "author"}
# Android answers null for these on a file with one audio track and nothing else.
_ABSENT = frozenset((17, 18, 19, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37))


def _load(path):
    try:
        import mutagen
        from mutagen.flac import FLAC
        from mutagen.mp3 import MP3
        from mutagen.oggopus import OggOpus
        from mutagen.oggvorbis import OggVorbis
        from mutagen.wave import WAVE
    except ImportError:
        raise _l.unsupported("MediaMetadataRetriever needs the bundled mutagen package") from None
    mimes = ((MP3, "audio/mpeg"), (FLAC, "audio/flac"), (OggVorbis, "audio/ogg"), (OggOpus, "audio/ogg"),
             (WAVE, "audio/x-wav"))
    try:
        parsed = mutagen.File(path)
    except Exception:
        parsed = None
    for kind, mime in mimes:
        if type(parsed) is kind:
            return parsed, mutagen.File(path, easy=True), mime
    return None


EXTRACTOR_OPERATIONS = ("media.describe",)
FRAME_OPERATIONS = ("media.frame",)
_MAX_TRACKS = 64
_TRACK_FIELDS = frozenset(("id", "codec", "duration", "language", "bitrate", "width", "height", "rotation", "frame_rate",
                           "sample_rate", "channels"))
# The four characters CoreMedia names a coding by -> the MIME type Android's extractors give it. A
# track outside this table is left out, as Android's MPEG-4 extractor leaves out a track it cannot name.
_CODEC_MIMES = {
    "avc1": "video/avc", "hvc1": "video/hevc", "hev1": "video/hevc", "mp4v": "video/mp4v-es", "s263": "video/3gpp",
    "h263": "video/3gpp", "av01": "video/av01", "vp09": "video/x-vnd.on2.vp9", "dvh1": "video/dolby-vision",
    "dvhe": "video/dolby-vision", "dvav": "video/dolby-vision", "dva1": "video/dolby-vision",
    "aac ": "audio/mp4a-latm", "aach": "audio/mp4a-latm", "aacp": "audio/mp4a-latm", "aacl": "audio/mp4a-latm",
    "aace": "audio/mp4a-latm", "aacf": "audio/mp4a-latm", "aacg": "audio/mp4a-latm",
    ".mp3": "audio/mpeg", ".mp2": "audio/mpeg-L2", ".mp1": "audio/mpeg-L1", "lpcm": "audio/raw", "alac": "audio/alac",
    "ac-3": "audio/ac3", "ec-3": "audio/eac3", "opus": "audio/opus", "flac": "audio/flac", "samr": "audio/3gpp",
    "sawb": "audio/amr-wb", "ulaw": "audio/g711-mlaw", "alaw": "audio/g711-alaw",
    "tx3g": "text/3gpp-tt",
}
_HEIF_BRANDS = frozenset((b"heic", b"heix", b"hevc", b"hevx", b"heim", b"heis", b"mif1", b"msf1", b"avif", b"avis"))
# Files Android's extractors read and the system's reader does not.
_UNREAD_CONTAINERS = {"heif": "HEIF image", "ogg": "Ogg", "matroska": "Matroska and WebM", "amr": "AMR",
                      "mpegts": "MPEG transport stream", "mpegps": "MPEG program stream", "midi": "MIDI"}


def _container(path):
    """The kind of file ``path`` is by its first bytes, or None when no extractor of Android's takes such a file."""
    with open(path, "rb") as stream:
        head = stream.read(12)
        if head[:3] == b"ID3" and len(head) >= 10:
            # Past the ID3v2 tag, whose size is four 7-bit bytes.
            stream.seek(10 + (head[6] & 0x7F) * 0x200000 + (head[7] & 0x7F) * 0x4000 + (head[8] & 0x7F) * 0x80 + (head[9] & 0x7F))
            tagged = stream.read(4)
            head = tagged if tagged[:4] == b"fLaC" or len(tagged) >= 2 and tagged[0] == 0xFF and tagged[1] & 0xF6 == 0xF0 else b"\xff\xfb"
        elif head[:1] == b"G":
            stream.seek(188)
            if stream.read(1) == b"G":
                return "mpegts"
    if head[4:8] == b"ftyp" and len(head) >= 12:
        return "heif" if head[8:12] in _HEIF_BRANDS else "mp4"
    if head[:4] == b"RIFF" and head[8:12] == b"WAVE":
        return "wav"
    for magic, kind in ((b"fLaC", "flac"), (b"OggS", "ogg"), (b"\x1aE\xdf\xa3", "matroska"), (b"#!AMR", "amr"),
                        (b"\x00\x00\x01\xba", "mpegps"), (b"MThd", "midi")):
        if head.startswith(magic):
            return kind
    if len(head) >= 2 and head[0] == 0xFF and head[1] & 0xE0 == 0xE0:
        # An MPEG audio frame; layer bits of zero are an ADTS (AAC) header.
        return "aac" if head[1] & 0xF6 == 0xF0 else "mp3"
    return None


def _describe(path):
    """``media.describe`` of ``path`` as ``[(mime, track)]`` for the tracks Android names; None for a file the host cannot read."""
    from ayu_bridge import BridgeError, ProtocolError
    if len(path.encode("utf-8")) > _MAX_SOURCE_BYTES:
        return None
    try:
        result = _runtime().call("media.describe", {"path": path})
    except BridgeError as error:
        if error.code != "INVALID_ARGUMENTS":
            raise
        return None
    tracks = result.get("tracks") if isinstance(result, dict) and set(result) == {"tracks"} else None
    if not isinstance(tracks, list) or not 0 < len(tracks) <= _MAX_TRACKS:
        raise ProtocolError("Host returned an invalid media description")
    named = []
    for track in tracks:
        if not isinstance(track, dict) or set(track) != _TRACK_FIELDS:
            raise ProtocolError("Host returned an invalid media track")
        for field, least in (("id", 0), ("duration", 0), ("bitrate", 1), ("width", 1), ("height", 1), ("rotation", 0),
                             ("sample_rate", 1), ("channels", 1)):
            value = track[field]
            if value is None and field not in ("id", "duration"):
                continue
            if type(value) is not int or value < least or value > (2 ** 63 - 1 if field == "duration" else _INT_MAX):
                raise ProtocolError("Host returned an invalid media track")
        rate, codec, language = track["frame_rate"], track["codec"], track["language"]
        if rate is not None and (type(rate) not in (int, float) or not 0 < rate <= 100000) \
                or codec is not None and (type(codec) is not str or len(codec) != 4) \
                or language is not None and (type(language) is not str or not language) \
                or track["rotation"] not in (None, 0, 90, 180, 270):
            raise ProtocolError("Host returned an invalid media track")
        mime = _CODEC_MIMES.get(codec)
        if mime is not None:
            named.append((mime, track))
    return named


def _boxes(stream, start, end):
    """``(type, data start, data end)`` of the boxes laid out in ``[start, end)`` of an ISO base media file."""
    position = start
    for _ in range(4096):
        if position + 8 > end:
            return
        stream.seek(position)
        header = stream.read(8)
        if len(header) < 8:
            return
        size, data = int.from_bytes(header[:4], "big"), position + 8
        if size == 1:
            wide = stream.read(8)
            if len(wide) < 8:
                return
            size, data = int.from_bytes(wide, "big"), position + 16
        elif size == 0:
            size = end - position
        if size < data - position or position + size > end:
            return
        yield header[4:], data, position + size
        position += size


def _box(stream, start, end, *names):
    """The data range of the box at the path ``names`` below ``[start, end)``, or None."""
    for name in names:
        for kind, first, last in _boxes(stream, start, end):
            if kind == name:
                start, end = first, last
                break
        else:
            return None
    return start, end


_ITUNES_TAGS = {b"\xa9alb": 1, b"\xa9ART": 2, b"\xa9gen": 6, b"gnre": 6, b"\xa9nam": 7, b"aART": 13}
_3GPP_TAGS = frozenset((b"titl", b"perf", b"auth", b"gnre", b"albm", b"yrrc"))
_MAX_TAG_BYTES, _MAX_PICTURE_BYTES = 65536, 16 << 20


def _capture_fps(stream, moov):
    """``com.android.capture.fps`` of the QuickTime metadata below ``moov``, or None.

    Android's cameras write it for a high-speed recording and its extractor answers it as
    ``METADATA_KEY_CAPTURE_FRAMERATE``; it is not the frame rate of the track.
    """
    import struct
    for kind, first, last in _boxes(stream, *moov):
        if kind != b"meta":
            continue
        # QuickTime's ``meta`` starts with its first box, ISO's with four zero bytes.
        stream.seek(first)
        start = first + 4 if stream.read(4) == bytes(4) else first
        keys, items = _box(stream, start, last, b"keys"), _box(stream, start, last, b"ilst")
        if keys is None or items is None or not 8 <= keys[1] - keys[0] <= _MAX_TAG_BYTES:
            continue
        stream.seek(keys[0])
        data = stream.read(keys[1] - keys[0])
        names, position = [], 8
        for _ in range(min(int.from_bytes(data[4:8], "big"), 1024)):
            size = int.from_bytes(data[position:position + 4], "big")
            if size < 8 or position + size > len(data):
                break
            names.append(data[position + 8:position + size].lower())
            position += size
        for kind, a, b in _boxes(stream, *items):
            index = int.from_bytes(kind, "big")
            if not 1 <= index <= len(names) or names[index - 1] != b"com.android.capture.fps":
                continue
            value = _box(stream, a, b, b"data")
            if value is None or value[1] - value[0] < 12:
                continue
            stream.seek(value[0])
            payload = stream.read(12)
            # Type 23: a big-endian 32-bit float.
            if int.from_bytes(payload[:4], "big") == 23:
                return struct.unpack(">f", payload[8:12])[0]
    return None


def _movie_boxes(path):
    """What Android's MPEG-4 extractor reads from the boxes of a file and the host does not state.

    ``date``: the movie header's creation time (seconds since 1904, so an unset one is 1904, as on
    Android); ``location``: the ``\xa9xyz`` user-data box; ``tags``: the iTunes items by
    ``METADATA_KEY``; ``picture``: the cover; ``foreign``: whether 3GPP user-data tags, which are not
    read here, are present.
    """
    facts = {"date": None, "location": None, "tags": {}, "picture": None, "foreign": False, "capture_fps": None}
    with open(path, "rb") as stream:
        moov = _box(stream, 0, os.fstat(stream.fileno()).st_size, b"moov")
        if moov is None:
            return facts
        try:
            facts["capture_fps"] = _capture_fps(stream, moov)
        except (OSError, ValueError, IndexError):
            pass
        header = _box(stream, *moov, b"mvhd")
        if header is not None and header[1] - header[0] >= 32:
            stream.seek(header[0])
            data = stream.read(32)
            created = int.from_bytes(data[4:12] if data[0] == 1 else data[4:8], "big") if data[0] in (0, 1) else None
            if created is not None and created < 2 ** 63:
                import datetime
                try:
                    moment = datetime.datetime(1904, 1, 1) + datetime.timedelta(seconds=created)
                    facts["date"] = moment.strftime("%Y%m%dT%H%M%S.000Z")
                except OverflowError:
                    pass
        udta = _box(stream, *moov, b"udta")
        if udta is None:
            return facts
        items = None
        for kind, first, last in _boxes(stream, *udta):
            if kind == b"\xa9xyz" and 8 <= last - first <= _MAX_TAG_BYTES:
                stream.seek(first)
                data = stream.read(last - first)
                length = int.from_bytes(data[:2], "big")
                if 4 <= length <= len(data) - 4:
                    text = data[4:4 + length].split(b"\0")[0]
                    if len(text) >= 4:
                        # Some devices omit the closing slash; Android adds it.
                        facts["location"] = text.decode("utf-8", "replace") + ("" if text.endswith(b"/") else "/")
            elif kind in _3GPP_TAGS:
                facts["foreign"] = True
            elif kind == b"meta" and last - first >= 4 and items is None:
                stream.seek(first)
                # Version and flags of zero, or it is not the box Android reads.
                if stream.read(4) == bytes(4):
                    items = _box(stream, first + 4, last, b"ilst")
        for kind, first, last in _boxes(stream, *items) if items else ():
            if kind not in _ITUNES_TAGS and kind != b"covr":
                continue
            value = _box(stream, first, last, b"data")
            limit = _MAX_PICTURE_BYTES if kind == b"covr" else _MAX_TAG_BYTES
            if value is None or not 8 <= value[1] - value[0] <= limit:
                continue
            stream.seek(value[0] + 8)
            data = stream.read(value[1] - value[0] - 8)
            if kind == b"covr":
                facts["picture"] = facts["picture"] or data or None
            elif kind == b"gnre":
                # iTunes numbers the ID3 genres from 1; Android answers the ID3 number.
                if len(data) == 2:
                    facts["tags"][6] = str((data[1] - 1) % 256 if data[1] else 255)
            else:
                facts["tags"][_ITUNES_TAGS[kind]] = data.split(b"\0")[0].decode("utf-8", "replace")
    return facts


class _Movie:
    """An MPEG-4 or QuickTime file as ``MediaMetadataRetriever`` answers for it on Android."""

    def __init__(self, path):
        from _ayu_operations import declared
        # Outside a plugin there is no host to ask.
        if _l.active_scope() is None or not declared(*EXTRACTOR_OPERATIONS):
            raise _l.unsupported("MediaMetadataRetriever reads MPEG-4 files only on a host that describes media")
        tracks = _describe(path)
        if tracks is None:
            raise RuntimeException("setDataSource failed: status = 0x80000000")
        self._tracks, self._size, self._boxes = tracks, os.path.getsize(path), _movie_boxes(path)
        self._path = path

    def _first(self, kind):
        return next((pair for pair in self._tracks if pair[0].startswith(kind)), (None, None))

    def picture(self):
        return self._boxes["picture"]

    def metadata(self, key):
        (_, video), (sound, audio) = self._first("video/"), self._first("audio/")
        # The longest track, as Android takes it.
        longest = max((track["duration"] for _, track in self._tracks), default=0)
        if key == 25:
            # Only what an Android camera wrote; any other file has none, as on Android.
            fps = self._boxes["capture_fps"]
            return None if fps is None else "%f" % fps
        # 3: the author is the 3GPP ``auth`` box only; no iTunes item is.
        if key in (1, 2, 3, 6, 7, 13):
            if self._boxes["foreign"]:
                raise _l.unsupported("MediaMetadataRetriever does not read 3GPP tags on iOS")
            return self._boxes["tags"].get(key)
        if key == 4:
            # No box of an MPEG-4 file is the composer on Android.
            return None
        if key == 5:
            return self._boxes["date"]
        if key == 9:
            return str((longest + 500) // 1000)
        if key == 10:
            return str(len(self._tracks))
        if key == 12:
            return "video/mp4" if video else "audio/mp4" if audio else "application/octet-stream"
        if key == 16:
            return "yes" if audio else None
        if key == 17:
            return "yes" if video else None
        if key in (18, 19):
            side = video and video["width" if key == 18 else "height"]
            if video and side is None:
                raise _l.unsupported("The host does not state the size of the video")
            return str(side) if video else None
        if key == 20:
            if len(self._tracks) == 1 and audio and audio["bitrate"]:
                return str(audio["bitrate"])
            # Android's own estimate when no single audio track states one.
            return str(int(self._size * 8E6 / longest)) if longest else None
        if key == 23:
            return self._boxes["location"]
        if key == 24:
            return str(video["rotation"] or 0) if video else None
        if key == 38:
            return str(audio["sample_rate"]) if audio and audio["sample_rate"] else None
        if key == 39 and sound not in ("audio/raw", "audio/alac", "audio/flac"):
            # Android states the sample size only for uncompressed and lossless sound, which the host does not.
            return None
        raise _l.unsupported(f"MediaMetadataRetriever.extractMetadata({key}) is not provided for this file on iOS")


class MediaMetadataRetriever(Object):
    METADATA_KEY_ALBUM = 1
    METADATA_KEY_ARTIST = 2
    METADATA_KEY_AUTHOR = 3
    METADATA_KEY_COMPOSER = 4
    METADATA_KEY_DATE = 5
    METADATA_KEY_GENRE = 6
    METADATA_KEY_TITLE = 7
    METADATA_KEY_DURATION = 9
    METADATA_KEY_NUM_TRACKS = 10
    METADATA_KEY_MIMETYPE = 12
    METADATA_KEY_ALBUMARTIST = 13
    METADATA_KEY_HAS_AUDIO = 16
    # The video keys are answered null for a file without a video track, as on Android.
    METADATA_KEY_HAS_VIDEO = 17
    METADATA_KEY_VIDEO_WIDTH = 18
    METADATA_KEY_VIDEO_HEIGHT = 19
    METADATA_KEY_BITRATE = 20
    METADATA_KEY_LOCATION = 23
    METADATA_KEY_VIDEO_ROTATION = 24
    METADATA_KEY_CAPTURE_FRAMERATE = 25
    METADATA_KEY_SAMPLERATE = 38
    METADATA_KEY_BITS_PER_SAMPLE = 39

    OPTION_PREVIOUS_SYNC = 0
    OPTION_NEXT_SYNC = 1
    OPTION_CLOSEST_SYNC = 2
    OPTION_CLOSEST = 3

    def __init__(self):
        self._released = False
        self._source = None

    def _check(self):
        if self._released:
            raise IllegalStateException("No retriever available")

    def setDataSource(self, path):
        self._check()
        if path is None:
            raise IllegalArgumentException("null path")
        if not isinstance(path, str):
            raise _l.unsupported("MediaMetadataRetriever.setDataSource takes only a file path on iOS")
        path = str.__str__(path)
        if not os.path.isfile(path):
            raise IllegalArgumentException(path + " does not exist")
        if os.path.getsize(path) == 0:
            raise RuntimeException("setDataSource failed: status = 0x80000000")
        kind = _container(path)
        self._source = _Movie(path) if kind == "mp4" else _load(path)
        if self._source is None:
            if kind is None:
                # A photo, a text: no extractor of Android's takes it either.
                raise RuntimeException("setDataSource failed: status = 0x80000000")
            raise _l.unsupported("MediaMetadataRetriever reads only MPEG-4 files and MP3, FLAC, Ogg Vorbis/Opus and WAV audio on iOS")

    def extractMetadata(self, keyCode):
        self._check()
        if self._source is None:
            return None
        key = int(keyCode)
        if isinstance(self._source, _Movie):
            return self._source.metadata(key)
        parsed, easy, mime = self._source
        info = parsed.info
        if key == 5:
            # Android takes the date from a Vorbis comment only; ID3 and RIFF have none it reads.
            values = (parsed.tags or {}).get("date") if mime in ("audio/flac", "audio/ogg") else None
            return str(values[0]) if values else None
        if key in _TAGS or key == 3:
            name = _TAGS[key] if key in _TAGS else _AUTHOR_TAGS.get(mime)
            values = (easy.tags or {}).get(name) if easy is not None and name else None
            return str(values[0]) if values else None
        if key == 9:
            return str(int(info.length * 1000))
        if key == 10:
            return "1"
        if key == 12:
            return mime
        if key == 16:
            return "yes"
        if key == 20:
            bitrate = int(getattr(info, "bitrate", 0) or 0)
            return str(bitrate) if bitrate > 0 else None
        if key == 38:
            rate = int(getattr(info, "sample_rate", 0) or 0)
            return str(rate) if rate > 0 else None
        if key == 39:
            bits = int(getattr(info, "bits_per_sample", 0) or 0)
            return str(bits) if bits > 0 else None
        if key in _ABSENT:
            return None
        raise _l.unsupported(f"MediaMetadataRetriever.extractMetadata({key}) is not provided on iOS")

    def getEmbeddedPicture(self):
        self._check()
        if self._source is None:
            return None
        if isinstance(self._source, _Movie):
            data = self._source.picture()
            return _l.ByteArray(data) if data else None
        parsed = self._source[0]
        data = None
        if hasattr(parsed, "pictures"):
            data = parsed.pictures[0].data if parsed.pictures else None
        elif parsed.tags is not None and hasattr(parsed.tags, "getall"):
            frames = parsed.tags.getall("APIC")
            data = frames[0].data if frames else None
        elif parsed.tags is not None:
            from mutagen.flac import Picture
            blocks = parsed.tags.get("metadata_block_picture") or ()
            try:
                data = Picture(base64.b64decode(blocks[0])).data if blocks else None
            except Exception:
                data = None
        return _l.ByteArray(data) if data else None

    # Frames

    def _frame(self, timeUs, option, size=None):
        """One video frame as a ``Bitmap``, or null where Android has none to give: no data source, a sound
        file, a movie without video. The host reads it (``media.frame``); a negative time is Android's
        "representative" frame, here the first sync frame."""
        self._check()
        time_us, option = int(unbox(timeUs)), int(unbox(option))
        if not 0 <= option <= 3:
            raise IllegalArgumentException(f"Unsupported option: {option}")
        arguments = {}
        if size is not None:
            width, height = (int(unbox(item)) for item in size)
            if width <= 0:
                raise IllegalArgumentException(f"Invalid width: {width}")
            if height <= 0:
                raise IllegalArgumentException(f"Invalid height: {height}")
            arguments = {"width": width, "height": height}
        if not isinstance(self._source, _Movie) or self._source._first("video/")[1] is None:
            return None
        import _ayu_images
        from .android_bitmap import BitmapFactory
        output = _ayu_images.temporary(".png")
        try:
            found = _runtime().call("media.frame", dict(arguments, path=self._source._path, time_us=time_us, option=option,
                                                        output=output))
            if not isinstance(found, dict) or found.get("found") is not True:
                return None
            return BitmapFactory.decodeFile(output)
        finally:
            _ayu_images.remove(output)

    @requires(*FRAME_OPERATIONS)
    def getFrameAtTime(self, *arguments):
        """``()``, ``(timeUs)`` and ``(timeUs, option)``; the option defaults to ``OPTION_CLOSEST_SYNC``."""
        if len(arguments) > 2:
            raise _l.unsupported("MediaMetadataRetriever.getFrameAtTime with BitmapParams is not provided on iOS")
        return self._frame(*((-1, self.OPTION_CLOSEST_SYNC) if not arguments else (arguments[0], self.OPTION_CLOSEST_SYNC)
                             if len(arguments) == 1 else arguments))

    @requires(*FRAME_OPERATIONS)
    def getScaledFrameAtTime(self, timeUs, option, dstWidth, dstHeight):
        """The frame made to fit ``dstWidth`` x ``dstHeight`` in its own shape, smaller or larger."""
        return self._frame(timeUs, option, (dstWidth, dstHeight))

    def release(self):
        self._released = True
        self._source = None

    def close(self):
        self.release()


PLAYER_OPERATIONS = ("media.player.prepare", "media.player.start", "media.player.pause", "media.player.seek",
                     "media.player.configure", "media.player.position", "media.player.release")
_MAX_SOURCE_BYTES = 8192


def _runtime():
    from ayu_bridge import runtime
    return runtime


class AudioAttributes(Object):
    """What a sound is for. Kept as given: iOS plays a plugin's player on the media route."""
    CONTENT_TYPE_UNKNOWN, CONTENT_TYPE_SPEECH, CONTENT_TYPE_MUSIC, CONTENT_TYPE_MOVIE, CONTENT_TYPE_SONIFICATION = 0, 1, 2, 3, 4
    USAGE_UNKNOWN, USAGE_MEDIA, USAGE_VOICE_COMMUNICATION, USAGE_VOICE_COMMUNICATION_SIGNALLING, USAGE_ALARM = 0, 1, 2, 3, 4
    USAGE_NOTIFICATION, USAGE_NOTIFICATION_RINGTONE, USAGE_NOTIFICATION_EVENT = 5, 6, 10
    USAGE_ASSISTANCE_ACCESSIBILITY, USAGE_ASSISTANCE_NAVIGATION_GUIDANCE, USAGE_ASSISTANCE_SONIFICATION = 11, 12, 13
    USAGE_GAME, USAGE_ASSISTANT = 14, 16
    FLAG_AUDIBILITY_ENFORCED, FLAG_HW_AV_SYNC, FLAG_LOW_LATENCY = 1, 16, 256

    def __init__(self):
        raise _l.unsupported("AudioAttributes are built by AudioAttributes.Builder")

    def getUsage(self):
        return self._usage

    def getContentType(self):
        return self._content_type

    def getFlags(self):
        return self._flags


def _attribute(value, what):
    value = unbox(value)
    if type(value) is not int:
        raise TypeError(what + " must be an int")
    return value


class AudioAttributesBuilder(Object):
    def __init__(self, attributes=None):
        if attributes is not None and not isinstance(attributes, AudioAttributes):
            raise TypeError("Expected AudioAttributes")
        self._usage = attributes._usage if attributes else AudioAttributes.USAGE_UNKNOWN
        self._content_type = attributes._content_type if attributes else AudioAttributes.CONTENT_TYPE_UNKNOWN
        self._flags = attributes._flags if attributes else 0

    def setUsage(self, usage):
        self._usage = _attribute(usage, "usage")
        return self

    def setContentType(self, contentType):
        self._content_type = _attribute(contentType, "contentType")
        return self

    def setFlags(self, flags):
        self._flags = _attribute(flags, "flags")
        return self

    def build(self):
        built = Object.__new__(AudioAttributes)
        built._usage, built._content_type, built._flags = self._usage, self._content_type, self._flags
        return built


AudioAttributes.Builder = AudioAttributesBuilder


class OnPreparedListener(Object):
    def onPrepared(self, mp):
        raise NotImplementedError("MediaPlayer.OnPreparedListener.onPrepared is abstract")


class OnCompletionListener(Object):
    def onCompletion(self, mp):
        raise NotImplementedError("MediaPlayer.OnCompletionListener.onCompletion is abstract")


class OnErrorListener(Object):
    def onError(self, mp, what, extra):
        raise NotImplementedError("MediaPlayer.OnErrorListener.onError is abstract")


def _listener(value, method, what):
    if value is None:
        return None
    from ayu_bridge import JavaClass, RemoteObject
    if isinstance(value, (RemoteObject, JavaClass)):
        raise _l.unsupported("A host object cannot be used as a " + what + " by a Python-local class")
    if not callable(getattr(value, method, None)):
        raise TypeError("Expected a " + what)
    return value


_IDLE, _INITIALIZED, _PREPARING, _PREPARED, _STARTED, _PAUSED, _STOPPED, _COMPLETED, _ERROR, _END = range(10)
# The states the host holds a player in.
_LOADED = frozenset((_PREPARING, _PREPARED, _STARTED, _PAUSED, _COMPLETED))


class MediaPlayer(Object):
    __ayu_requires__ = PLAYER_OPERATIONS

    MEDIA_ERROR_UNKNOWN, MEDIA_ERROR_SERVER_DIED, MEDIA_ERROR_NOT_VALID_FOR_PROGRESSIVE_PLAYBACK = 1, 100, 200
    MEDIA_ERROR_IO, MEDIA_ERROR_MALFORMED, MEDIA_ERROR_UNSUPPORTED, MEDIA_ERROR_TIMED_OUT = -1004, -1007, -1010, -110
    SEEK_PREVIOUS_SYNC, SEEK_NEXT_SYNC, SEEK_CLOSEST_SYNC, SEEK_CLOSEST = 0, 1, 2, 3
    OnPreparedListener, OnCompletionListener, OnErrorListener = OnPreparedListener, OnCompletionListener, OnErrorListener

    def __init__(self):
        store = _l.scoped_store("media_players")
        self._id = store["next"] = store.get("next", 0) + 1
        self._state, self._source, self._serial = _IDLE, None, 0
        self._duration, self._looping, self._left, self._right = -1, False, 1.0, 1.0
        self._prepared = self._completion = self._error = None
        self._attributes, self._stream, self._events = None, None, None

    # --- State ---------------------------------------------------------------------

    def _require(self, states, what):
        if self._state not in states:
            raise IllegalStateException(what + " called in an invalid state")

    def _call(self, operation, **arguments):
        return _runtime().call("media.player." + operation, {"player": self._id, **arguments})

    def _unload(self):
        if self._state in _LOADED:
            self._call("release")
        # Events of the load that ends here are no longer this player's.
        self._serial += 1

    def _event(self, kind, serial, *values):
        if serial != self._serial or self._state not in _LOADED:
            return
        if kind == "prepared" and self._state == _PREPARING and len(values) == 1 and type(values[0]) is int:
            self._state, self._duration = _PREPARED, values[0]
            if self._prepared is not None:
                self._prepared.onPrepared(self)
        elif kind == "completed" and self._state == _STARTED and not values:
            self._state = _COMPLETED
            if self._completion is not None:
                self._completion.onCompletion(self)
        elif kind == "error" and len(values) == 2 and all(type(value) is int for value in values):
            self._state = _ERROR
            self._serial += 1
            handled = self._error is not None and self._error.onError(self, *values)
            # Android ends an unhandled error with the completion listener.
            if not handled and self._completion is not None:
                self._completion.onCompletion(self)

    # --- Source and preparation ------------------------------------------------------

    def setDataSource(self, *arguments):
        """``(String path)`` and ``(Context, Uri)``; headers, cookies and file descriptors are not implemented."""
        self._require((_IDLE,), "setDataSource")
        if len(arguments) == 1 and isinstance(arguments[0], str):
            source = arguments[0]
        elif len(arguments) == 2 and arguments[1] is not None and not isinstance(arguments[1], str):
            source = arguments[1].toString()
        else:
            raise _l.unsupported("MediaPlayer.setDataSource takes a path or a Context and a Uri")
        if not isinstance(source, str) or not source:
            raise IllegalArgumentException("setDataSource: the source is empty")
        if source.startswith("file://"):
            from urllib.parse import unquote
            source = unquote(source[len("file://"):])
        if source.startswith("/"):
            if not os.path.isfile(source):
                from .java_io import IOException
                raise IOException("setDataSource failed.")
        elif not source.lower().startswith(("http://", "https://")):
            raise _l.unsupported("MediaPlayer plays files and http(s) streams")
        if len(source.encode("utf-8")) > _MAX_SOURCE_BYTES:
            raise IllegalArgumentException("setDataSource: the source is too long")
        self._source, self._state = source, _INITIALIZED

    def _load(self, wait):
        if self._events is None:
            self._events = _runtime().callback(self._event)
        self._serial += 1
        result = self._call("prepare", source=self._source, wait=wait, serial=self._serial, events=self._events,
                            looping=self._looping, left=self._left, right=self._right)
        duration = result.get("duration") if isinstance(result, dict) else ...
        if set(result if isinstance(result, dict) else ()) != {"duration"} or type(duration) is not int and (wait or duration is not None):
            from ayu_bridge import ProtocolError
            raise ProtocolError("Host returned an invalid player preparation")
        return duration

    def prepare(self):
        self._require((_INITIALIZED, _STOPPED), "prepare")
        if not self._source.startswith("/"):
            raise _l.unsupported("MediaPlayer.prepare() of a network source would block; use prepareAsync()")
        from ayu_bridge import BridgeError
        try:
            self._duration = self._load(True)
        except BridgeError as error:
            if error.code not in ("INVALID_ARGUMENTS", "IO_ERROR"):
                raise
            from .java_io import IOException
            raise IOException("Prepare failed.: status=0x1") from None
        self._state = _PREPARED

    def prepareAsync(self):
        self._require((_INITIALIZED, _STOPPED), "prepareAsync")
        self._load(False)
        self._state = _PREPARING

    @staticmethod
    def create(context, uri, *more):
        """``create(Context, Uri)``: a prepared player, or null when it cannot be prepared. Resource ids are not served."""
        if more or uri is None or isinstance(uri, (int, str)):
            raise _l.unsupported("MediaPlayer.create takes a Context and a Uri")
        player = MediaPlayer()
        from ayu_bridge import UnsupportedAPI
        try:
            player.setDataSource(context, uri)
            player.prepare()
        except UnsupportedAPI:
            raise
        except _l.Exception_:
            player.release()
            return None
        return player

    # --- Playback --------------------------------------------------------------------

    def start(self):
        self._require((_PREPARED, _STARTED, _PAUSED, _COMPLETED), "start")
        if self._state != _STARTED:
            self._call("start")
            self._state = _STARTED

    def pause(self):
        self._require((_STARTED, _PAUSED, _COMPLETED), "pause")
        if self._state == _STARTED:
            self._call("pause")
        self._state = _PAUSED

    def stop(self):
        self._require((_PREPARED, _STARTED, _STOPPED, _PAUSED, _COMPLETED), "stop")
        self._unload()
        self._state = _STOPPED

    def reset(self):
        self._require(tuple(state for state in range(_END)), "reset")
        self._unload()
        self._state, self._source, self._duration, self._looping = _IDLE, None, -1, False

    def release(self):
        if self._state == _END:
            return
        self._unload()
        self._state, self._source = _END, None
        self._prepared = self._completion = self._error = None
        if self._events is not None:
            scope = _l.active_scope()
            if scope is not None:
                scope.callbacks.pop(self._events.callback_id, None)
            self._events = None

    def isPlaying(self):
        self._require(tuple(state for state in range(_END)), "isPlaying")
        return self._state == _STARTED

    def getDuration(self):
        self._require((_PREPARED, _STARTED, _PAUSED, _STOPPED, _COMPLETED), "getDuration")
        return self._duration

    def getCurrentPosition(self):
        self._require(tuple(state for state in range(_END)), "getCurrentPosition")
        if self._state not in (_PREPARED, _STARTED, _PAUSED, _COMPLETED):
            return 0
        position = self._call("position")
        if type(position) is not int or position < 0:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Host returned an invalid player position")
        return position

    def seekTo(self, msec, mode=0):
        msec, mode = unbox(msec), unbox(mode)
        if type(msec) is not int or type(mode) is not int:
            raise TypeError("seekTo(msec[, mode])")
        if mode not in (0, 1, 2, 3):
            raise IllegalArgumentException("Illegal seek mode: %d" % mode)
        self._require((_PREPARED, _STARTED, _PAUSED, _COMPLETED), "seekTo")
        self._call("seek", position=max(0, min(msec, 0x7FFFFFFF)))

    # --- Settings --------------------------------------------------------------------

    def _configure(self):
        if self._state in _LOADED:
            self._call("configure", looping=self._looping, left=self._left, right=self._right)

    def setLooping(self, looping):
        looping = unbox(looping)
        if type(looping) is not bool:
            raise TypeError("looping must be a boolean")
        self._require(tuple(state for state in range(_ERROR)), "setLooping")
        self._looping = looping
        self._configure()

    def isLooping(self):
        return self._looping

    def setVolume(self, leftVolume, rightVolume):
        volumes = []
        for value in (unbox(leftVolume), unbox(rightVolume)):
            if type(value) not in (int, float) or value != value:
                raise TypeError("setVolume(float, float)")
            volumes.append(min(1.0, max(0.0, float(value))))
        self._require(tuple(state for state in range(_ERROR)), "setVolume")
        self._left, self._right = volumes
        self._configure()

    def setAudioAttributes(self, attributes):
        if attributes is None:
            raise IllegalArgumentException("Cannot set AudioAttributes to null")
        if not isinstance(attributes, AudioAttributes):
            raise TypeError("Expected AudioAttributes")
        self._attributes = attributes

    def setAudioStreamType(self, streamtype):
        self._stream = _attribute(streamtype, "streamtype")

    def setOnPreparedListener(self, listener):
        self._prepared = _listener(listener, "onPrepared", "MediaPlayer.OnPreparedListener")

    def setOnCompletionListener(self, listener):
        self._completion = _listener(listener, "onCompletion", "MediaPlayer.OnCompletionListener")

    def setOnErrorListener(self, listener):
        self._error = _listener(listener, "onError", "MediaPlayer.OnErrorListener")


POOL_OPERATIONS = ("media.pool.load", "media.pool.play", "media.pool.stream", "media.pool.configure",
                   "media.pool.unload", "media.pool.release")
_MAX_POOL_STREAMS = 32
_MAX_POOL_LOOP = 255
_INT_MIN, _INT_MAX = -2 ** 31, 2 ** 31 - 1


def _float(value, low, high, what):
    """A Java float argument, clamped as SoundPool clamps it."""
    value = unbox(value)
    if type(value) not in (int, float) or value != value:
        raise TypeError(what)
    return min(high, max(low, float(value)))


def _int(value, what):
    value = unbox(value)
    if type(value) is not int or not _INT_MIN <= value <= _INT_MAX:
        raise TypeError(what)
    return value


class SoundPool(Object):
    __ayu_requires__ = POOL_OPERATIONS

    def __init__(self, maxStreams, streamType, srcQuality):
        _attribute(streamType, "streamType")
        _attribute(srcQuality, "srcQuality")
        # Android clamps the count instead of refusing it.
        self._open(min(_MAX_POOL_STREAMS, max(1, _attribute(maxStreams, "maxStreams"))), None)

    def _open(self, streams, attributes):
        store = _l.scoped_store("sound_pools")
        self._id = store["next"] = store.get("next", 0) + 1
        self._streams, self._attributes = streams, attributes
        self._sounds, self._stream, self._released = 0, 0, False
        # Sound id -> whether the host holds it (False: a file that could not be decoded).
        self._loaded = {}

    def _call(self, operation, **arguments):
        return _runtime().call("media.pool." + operation, {"pool": self._id, **arguments})

    def _known(self, streamID):
        """Whether ``streamID`` may still play: ids are never reused, so only issued ones can."""
        return not self._released and 0 < _int(streamID, "streamID") <= self._stream

    def load(self, *arguments):
        """``load(String path, int priority)``; resources, assets and file descriptors are not implemented."""
        if len(arguments) != 2 or not isinstance(arguments[0], str):
            raise _l.unsupported("SoundPool.load takes a file path and a priority")
        path = str.__str__(arguments[0])
        _int(arguments[1], "priority")
        # Android answers 0 for a pool that was released and for a file it cannot open.
        if self._released or not path.startswith("/") or not os.path.isfile(path) or len(path.encode("utf-8")) > _MAX_SOURCE_BYTES:
            return 0
        from ayu_bridge import BridgeError
        sound = self._sounds + 1
        try:
            self._call("load", sound=sound, path=path, streams=self._streams)
            self._loaded[sound] = True
        except BridgeError as error:
            if error.code != "INVALID_ARGUMENTS":
                raise
            # Android gives the id and never plays it.
            self._loaded[sound] = False
        self._sounds = sound
        return sound

    def unload(self, soundID):
        held = self._loaded.pop(_int(soundID, "soundID"), None)
        if held and not self._released:
            self._call("unload", sound=soundID)
        return held is not None and not self._released

    def play(self, soundID, leftVolume, rightVolume, priority, loop, rate):
        left = _float(leftVolume, 0.0, 1.0, "leftVolume")
        right = _float(rightVolume, 0.0, 1.0, "rightVolume")
        rate = _float(rate, 0.5, 2.0, "rate")
        priority, loop = _int(priority, "priority"), max(-1, _int(loop, "loop"))
        if loop > _MAX_POOL_LOOP:
            raise _l.unsupported(f"SoundPool.play repeats a sound at most {_MAX_POOL_LOOP} times or forever")
        if self._released or not self._loaded.get(_int(soundID, "soundID")):
            return 0
        stream = self._stream + 1
        if not self._call("play", sound=soundID, stream=stream, left=left, right=right, priority=priority, loop=loop, rate=rate):
            return 0
        self._stream = stream
        return stream

    def _streamAction(self, streamID, action):
        if streamID is None:
            if not self._released and self._stream:
                self._call("stream", stream=None, action=action)
        elif self._known(streamID):
            self._call("stream", stream=streamID, action=action)

    def pause(self, streamID):
        self._streamAction(_int(streamID, "streamID"), "pause")

    def resume(self, streamID):
        self._streamAction(_int(streamID, "streamID"), "resume")

    def stop(self, streamID):
        self._streamAction(_int(streamID, "streamID"), "stop")

    def autoPause(self):
        self._streamAction(None, "pause")

    def autoResume(self):
        self._streamAction(None, "resume")

    def _configure(self, streamID, **changes):
        if self._known(streamID):
            self._call("configure", stream=streamID, **{"left": None, "right": None, "rate": None, "priority": None, **changes})

    def setVolume(self, streamID, leftVolume, rightVolume):
        self._configure(streamID, left=_float(leftVolume, 0.0, 1.0, "leftVolume"), right=_float(rightVolume, 0.0, 1.0, "rightVolume"))

    def setRate(self, streamID, rate):
        self._configure(streamID, rate=_float(rate, 0.5, 2.0, "rate"))

    def setPriority(self, streamID, priority):
        self._configure(streamID, priority=_int(priority, "priority"))

    def release(self):
        if self._released:
            return
        self._released = True
        if self._sounds:
            self._call("release")
        self._loaded.clear()


class SoundPoolBuilder(Object):
    def __init__(self):
        self._streams, self._attributes = 1, None

    def setMaxStreams(self, maxStreams):
        if _attribute(maxStreams, "maxStreams") <= 0:
            raise IllegalArgumentException("Strictly positive value required for the maximum number of streams")
        self._streams = maxStreams
        return self

    def setAudioAttributes(self, attributes):
        if attributes is None:
            raise IllegalArgumentException("Invalid null AudioAttributes")
        if not isinstance(attributes, AudioAttributes):
            raise TypeError("Expected AudioAttributes")
        self._attributes = attributes
        return self

    def build(self):
        pool = Object.__new__(SoundPool)
        pool._open(min(_MAX_POOL_STREAMS, self._streams), self._attributes)
        return pool


SoundPool.Builder = SoundPoolBuilder


class MediaFormat(Object):
    """What a track or a codec configuration states: typed values under Android's key names.

    A value keeps the Java type it was stored with, so a getter of another type is a
    ``ClassCastException`` and a number getter of a missing key a ``NullPointerException``, as on
    Android. Byte buffers (``csd-0``) and features are not implemented.
    """
    KEY_MIME, KEY_LANGUAGE, KEY_DURATION, KEY_TRACK_ID = "mime", "language", "durationUs", "track-id"
    KEY_BIT_RATE, KEY_BITRATE_MODE, KEY_MAX_INPUT_SIZE, KEY_PRIORITY = "bitrate", "bitrate-mode", "max-input-size", "priority"
    KEY_WIDTH, KEY_HEIGHT, KEY_MAX_WIDTH, KEY_MAX_HEIGHT = "width", "height", "max-width", "max-height"
    KEY_FRAME_RATE, KEY_CAPTURE_RATE, KEY_OPERATING_RATE = "frame-rate", "capture-rate", "operating-rate"
    KEY_I_FRAME_INTERVAL, KEY_ROTATION, KEY_COLOR_FORMAT = "i-frame-interval", "rotation-degrees", "color-format"
    KEY_COLOR_RANGE, KEY_COLOR_STANDARD, KEY_COLOR_TRANSFER = "color-range", "color-standard", "color-transfer"
    KEY_PROFILE, KEY_LEVEL, KEY_AAC_PROFILE, KEY_IS_ADTS = "profile", "level", "aac-profile", "is-adts"
    KEY_SAMPLE_RATE, KEY_CHANNEL_COUNT, KEY_CHANNEL_MASK, KEY_PCM_ENCODING = "sample-rate", "channel-count", "channel-mask", "pcm-encoding"
    KEY_IS_DEFAULT, KEY_IS_AUTOSELECT, KEY_IS_FORCED_SUBTITLE = "is-default", "is-autoselect", "is-forced-subtitle"

    MIMETYPE_VIDEO_AVC, MIMETYPE_VIDEO_HEVC, MIMETYPE_VIDEO_MPEG4, MIMETYPE_VIDEO_H263 = "video/avc", "video/hevc", "video/mp4v-es", "video/3gpp"
    MIMETYPE_VIDEO_VP8, MIMETYPE_VIDEO_VP9, MIMETYPE_VIDEO_AV1 = "video/x-vnd.on2.vp8", "video/x-vnd.on2.vp9", "video/av01"
    MIMETYPE_VIDEO_MPEG2, MIMETYPE_VIDEO_RAW, MIMETYPE_VIDEO_DOLBY_VISION = "video/mpeg2", "video/raw", "video/dolby-vision"
    MIMETYPE_AUDIO_AAC, MIMETYPE_AUDIO_MPEG, MIMETYPE_AUDIO_RAW, MIMETYPE_AUDIO_FLAC = "audio/mp4a-latm", "audio/mpeg", "audio/raw", "audio/flac"
    MIMETYPE_AUDIO_AMR_NB, MIMETYPE_AUDIO_AMR_WB, MIMETYPE_AUDIO_OPUS, MIMETYPE_AUDIO_VORBIS = "audio/3gpp", "audio/amr-wb", "audio/opus", "audio/vorbis"
    MIMETYPE_AUDIO_G711_ALAW, MIMETYPE_AUDIO_G711_MLAW, MIMETYPE_AUDIO_AC3, MIMETYPE_AUDIO_EAC3 = "audio/g711-alaw", "audio/g711-mlaw", "audio/ac3", "audio/eac3"
    MIMETYPE_TEXT_VTT, MIMETYPE_TEXT_SUBRIP, MIMETYPE_TEXT_CEA_608 = "text/vtt", "application/x-subrip", "text/cea-608"

    TYPE_NULL, TYPE_INTEGER, TYPE_LONG, TYPE_FLOAT, TYPE_STRING, TYPE_BYTE_BUFFER = 0, 1, 2, 3, 4, 5

    def __init__(self, other=None):
        if other is not None and not isinstance(other, MediaFormat):
            raise TypeError("Expected a MediaFormat")
        # Key -> (Java type, value), in the order the keys were set.
        self._values = dict(other._values) if other is not None else {}

    @staticmethod
    def createVideoFormat(mime, width, height):
        created = MediaFormat()
        created.setString("mime", mime)
        created.setInteger("width", width)
        created.setInteger("height", height)
        return created

    @staticmethod
    def createAudioFormat(mime, sampleRate, channelCount):
        created = MediaFormat()
        created.setString("mime", mime)
        created.setInteger("sample-rate", sampleRate)
        created.setInteger("channel-count", channelCount)
        return created

    @staticmethod
    def _key(name):
        if not isinstance(name, str):
            raise TypeError("A MediaFormat key is a String")
        return str.__str__(name)

    def _typed(self, name, kind, what, default):
        held = self._values.get(self._key(name))
        if held is None or held[1] is None:
            if default is not ...:
                return default
            raise _l.NullPointerException(f"MediaFormat has no {what} for the key {name}")
        if held[0] != kind:
            raise _l.ClassCastException(f"The value of the key {name} is not {what}")
        return held[1]

    def containsKey(self, name):
        return self._key(name) in self._values

    def getInteger(self, name, defaultValue=...):
        return self._typed(name, self.TYPE_INTEGER, "an Integer", defaultValue)

    def getLong(self, name, defaultValue=...):
        return self._typed(name, self.TYPE_LONG, "a Long", defaultValue)

    def getFloat(self, name, defaultValue=...):
        return self._typed(name, self.TYPE_FLOAT, "a Float", defaultValue)

    def getString(self, name, defaultValue=None):
        return self._typed(name, self.TYPE_STRING, "a String", defaultValue)

    def getNumber(self, name, defaultValue=None):
        held = self._values.get(self._key(name))
        if held is None:
            return defaultValue
        if held[0] == self.TYPE_STRING:
            raise _l.ClassCastException(f"The value of the key {name} is not a Number")
        return held[1]

    def getValueTypeForKey(self, name):
        held = self._values.get(self._key(name))
        return self.TYPE_NULL if held is None or held[1] is None else held[0]

    def getKeys(self):
        from .java_util import HashSet
        return HashSet(list(self._values))

    def setInteger(self, name, value):
        self._values[self._key(name)] = (self.TYPE_INTEGER, _int(value, "setInteger(String, int)"))

    def setLong(self, name, value):
        value = unbox(value)
        if type(value) is not int or not -2 ** 63 <= value < 2 ** 63:
            raise TypeError("setLong(String, long)")
        self._values[self._key(name)] = (self.TYPE_LONG, value)

    def setFloat(self, name, value):
        value = unbox(value)
        if type(value) not in (int, float):
            raise TypeError("setFloat(String, float)")
        self._values[self._key(name)] = (self.TYPE_FLOAT, _l.to_float32(float(value)))

    def setString(self, name, value):
        if value is not None and not isinstance(value, str):
            raise TypeError("setString(String, String)")
        self._values[self._key(name)] = (self.TYPE_STRING, None if value is None else str.__str__(value))

    def removeKey(self, name):
        self._values.pop(self._key(name), None)

    def toString(self):
        shown = (name + "=" + ("null" if value is None else _l.float_to_string(value) if kind == self.TYPE_FLOAT else str(value))
                 for name, (kind, value) in self._values.items())
        return "{" + ", ".join(shown) + "}"


def _track_format(mime, track, numbered):
    """A track of ``media.describe`` under Android's keys; what the host does not state is left out."""
    described = MediaFormat()
    described.setString("mime", mime)
    if numbered:
        described.setInteger("track-id", track["id"])
    described.setLong("durationUs", track["duration"])
    if track["language"]:
        described.setString("language", track["language"])
    if track["bitrate"]:
        described.setInteger("bitrate", track["bitrate"])
    if mime.startswith("video/"):
        if track["width"] and track["height"]:
            described.setInteger("width", track["width"])
            described.setInteger("height", track["height"])
        if track["rotation"]:
            # Android's extractor states only a quarter turn that is not zero.
            described.setInteger("rotation-degrees", track["rotation"])
        # Whole frames per second, rounded as Android's MPEG-4 extractor rounds samples over duration.
        frames = int(track["frame_rate"] + 0.5) if track["frame_rate"] else 0
        if 0 < frames <= _INT_MAX:
            described.setInteger("frame-rate", frames)
    elif mime.startswith("audio/"):
        if track["sample_rate"]:
            described.setInteger("sample-rate", track["sample_rate"])
        if track["channels"]:
            described.setInteger("channel-count", track["channels"])
    return described


class MediaExtractor(Object):
    """The tracks of a local file. Samples are not read (see the module description)."""
    __ayu_requires__ = EXTRACTOR_OPERATIONS

    SEEK_TO_PREVIOUS_SYNC, SEEK_TO_NEXT_SYNC, SEEK_TO_CLOSEST_SYNC = 0, 1, 2
    SAMPLE_FLAG_SYNC, SAMPLE_FLAG_ENCRYPTED, SAMPLE_FLAG_PARTIAL_FRAME = 1, 2, 4

    def __init__(self):
        self._released, self._formats = False, None

    def _check(self):
        if self._released:
            raise IllegalStateException("The extractor was released")

    def setDataSource(self, *arguments):
        """``setDataSource(String path)`` of a local file; URLs, headers, ``Uri``s and file descriptors are not implemented."""
        self._check()
        if len(arguments) == 1 and arguments[0] is None:
            raise IllegalArgumentException("null path")
        if len(arguments) != 1 or not isinstance(arguments[0], str):
            raise _l.unsupported("MediaExtractor.setDataSource takes only a file path on iOS")
        path = str.__str__(arguments[0])
        if path.startswith("file://"):
            from urllib.parse import unquote
            path = unquote(path[len("file://"):])
        elif not path.startswith("/") and "://" in path:
            raise _l.unsupported("MediaExtractor.setDataSource takes only a file path on iOS")
        from .java_io import IOException
        # A second source, a missing file and a file no extractor takes all fail alike on Android.
        if self._formats is not None or not path.startswith("/") or not os.path.isfile(path):
            raise IOException("Failed to instantiate extractor.")
        kind = _container(path)
        if kind in _UNREAD_CONTAINERS:
            raise _l.unsupported("MediaExtractor does not read " + _UNREAD_CONTAINERS[kind] + " files on iOS")
        tracks = _describe(path) if kind is not None else None
        if tracks is None:
            raise IOException("Failed to instantiate extractor.")
        self._formats = [_track_format(mime, track, kind == "mp4") for mime, track in tracks]

    def getTrackCount(self):
        self._check()
        return len(self._formats or ())

    def getTrackFormat(self, index):
        self._check()
        index = unbox(index)
        if type(index) is not int:
            raise TypeError("getTrackFormat(int)")
        if not 0 <= index < len(self._formats or ()):
            raise IllegalArgumentException("The track index is out of range")
        # The caller's own copy, as Android builds a new format for every call.
        return MediaFormat(self._formats[index])

    def release(self):
        self._released, self._formats = True, None


class OnScanCompletedListener(Object):
    def onScanCompleted(self, path, uri):
        raise NotImplementedError("MediaScannerConnection.OnScanCompletedListener.onScanCompleted is abstract")


class MediaScannerConnection(Object):
    """``MediaScannerConnection.scanFile``: makes a file of the plugin storage public ("Public files" in ``protocol.md``).

    Android's scanner lists the file in the gallery or in Downloads. iOS has neither, so an image
    or a video is added to the user's photo library and any other file is offered once in the
    export sheet. The listener gets a URI for a published file and ``None`` for one that was not
    (missing, outside the plugin storage, denied by the user, refused by the host's rate limit),
    as Android reports a failed scan. The connection object (``connect``, ``scanFile(path, mime)``)
    is not defined, so its use stays a blocker.
    """

    OnScanCompletedListener = OnScanCompletedListener

    @staticmethod
    def scanFile(context, paths, mimeTypes, callback):
        import _ayu_intents
        import _ayu_operations
        import android_utils
        from ayu_bridge import BridgeError, runtime
        scope = runtime.require()
        _ayu_operations.require(_ayu_intents.OPERATION, "MediaScannerConnection.scanFile")
        listener = _listener(callback, "onScanCompleted", "MediaScannerConnection.OnScanCompletedListener")
        if paths is None:
            raise _l.NullPointerException("paths is null")
        paths = [unbox(item) for item in paths]
        types = [None] * len(paths) if mimeTypes is None else [unbox(item) for item in mimeTypes]
        if len(types) < len(paths):
            raise _l.ArrayIndexOutOfBoundsException(f"length={len(types)}; index={len(types)}")
        reference = _ayu_intents._activity(context)[0]

        def report(path, uri):
            if listener is not None:
                listener.onScanCompleted(path, uri)

        def refuse(path, why):
            android_utils.log(f"MediaScannerConnection.scanFile: {path} was not published: {why}")
            android_utils.run_on_ui_thread(lambda: report(path, None))

        for path, mime in zip(paths, types):
            if not isinstance(path, str) or (mime is not None and not isinstance(mime, str)):
                raise TypeError("MediaScannerConnection.scanFile takes String[] paths and mimeTypes")
            if not os.path.isfile(path):
                refuse(path, "no such file")
                continue
            if not any(path != directory and _ayu_intents._inside(path, directory) for _, directory in _ayu_intents._roots()):
                refuse(path, "it is outside the plugin storage")
                continue
            request = {"kind": "publish", "context": reference, "path": os.path.realpath(path)}
            if mime is not None:
                request["mime_type"] = mime.lower()
            handle = None
            if listener is not None:
                def deliver(wire, path=path):
                    report(path, None if wire is None else runtime.jclass("android.net.Uri").parse(wire))
                handle = request["callback"] = runtime.callback(deliver, once=True)
            try:
                runtime.call(_ayu_intents.OPERATION, request)
            except BridgeError as error:
                if handle is not None:
                    scope.callbacks.pop(handle.callback_id, None)
                refuse(path, str(error))


CLASSES = _l.register({
    "android.media.MediaScannerConnection": MediaScannerConnection,
    "android.media.MediaScannerConnection$OnScanCompletedListener": OnScanCompletedListener,
    "android.media.MediaExtractor": MediaExtractor,
    "android.media.MediaFormat": MediaFormat,
    "android.media.SoundPool": SoundPool,
    "android.media.SoundPool$Builder": SoundPoolBuilder,
    "android.media.MediaMetadataRetriever": MediaMetadataRetriever,
    "android.media.AudioAttributes": AudioAttributes,
    "android.media.AudioAttributes$Builder": AudioAttributesBuilder,
    "android.media.MediaPlayer": MediaPlayer,
    "android.media.MediaPlayer$OnPreparedListener": OnPreparedListener,
    "android.media.MediaPlayer$OnCompletionListener": OnCompletionListener,
    "android.media.MediaPlayer$OnErrorListener": OnErrorListener,
})
