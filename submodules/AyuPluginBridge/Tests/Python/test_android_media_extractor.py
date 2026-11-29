"""``android.media.MediaExtractor``, ``MediaFormat`` and the MPEG-4 side of ``MediaMetadataRetriever``
against a synthetic host: Android's keys, types and failures over ``media.describe``."""
import json
import os
import re
import tempfile
import unittest
from pathlib import Path

import test_bridge as harness
import ayu_bridge as bridge
import _ayu_javalib as javalib
from _ayu_javalib import android_media as media
from _ayu_javalib import java_io
from _ayu_javalib.java_lang import (ClassCastException, IllegalArgumentException, IllegalStateException,
                                    NullPointerException, RuntimeException)

EXTRACTOR = "android.media.MediaExtractor"
OPERATIONS = list(media.EXTRACTOR_OPERATIONS)
MMR = media.MediaMetadataRetriever


def track(**stated):
    """One track as the host states it; what is not given is null."""
    return {**dict.fromkeys(media._TRACK_FIELDS), "id": 1, "duration": 0, **stated}


VIDEO = track(id=1, codec="avc1", duration=2_002_000, language="und", bitrate=1_250_000, width=1920, height=1080,
              rotation=90, frame_rate=29.97)
AUDIO = track(id=2, codec="aac ", duration=2_043_000, language="eng", bitrate=128_000, sample_rate=44_100, channels=2)
# A track Android's extractor cannot name either: timed metadata of a camera.
METADATA = track(id=3, codec="mebx", duration=2_002_000)


def box(kind, *parts):
    data = b"".join(parts)
    return (len(data) + 8).to_bytes(4, "big") + kind + data


def item(kind, payload, flavour=1):
    """An iTunes item: its ``data`` box holds a type, a locale and the value."""
    return box(kind, box(b"data", flavour.to_bytes(4, "big") + bytes(4) + payload))


def movie(created=3_786_912_000, user_data=b"", version=0):
    """The boxes of an MPEG-4 file without samples: enough for everything the SDK reads itself."""
    header = bytes([version, 0, 0, 0]) + (created.to_bytes(8, "big") + bytes(8) + (1000).to_bytes(4, "big") + bytes(8) if version
                                          else created.to_bytes(4, "big") + bytes(4) + (1000).to_bytes(4, "big") + bytes(4))
    return box(b"ftyp", b"isom", bytes(4), b"isommp42") + box(b"free", bytes(8)) \
        + box(b"moov", box(b"mvhd", header + bytes(80)), box(b"udta", user_data) if user_data else b"") + box(b"mdat", bytes(1000))


class ExtractorCase(unittest.TestCase):
    load = harness.BridgeTests.load
    tearDown = harness.BridgeTests.tearDown

    def setUp(self):
        harness.BridgeTests.setUp(self)
        self.host.capabilities["operations"] += OPERATIONS
        self.asked, self.tracks = [], [VIDEO, AUDIO, METADATA]
        perform = self.host.perform

        def answering(request):
            if request["operation"] != "media.describe":
                return perform(request)
            self.asked.append(request["arguments"])
            if self.tracks is None:
                raise bridge.BridgeError("INVALID_ARGUMENTS", "synthetic")
            return {"tracks": self.tracks}
        self.host.perform = answering
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)

    def file(self, name, data):
        path = os.path.join(self.directory.name, name)
        with open(path, "wb") as stream:
            stream.write(data)
        return path


class MediaExtractorTests(ExtractorCase):
    def test_tracks_are_stated_under_androids_keys_types_and_units(self):
        scope = self.load()
        path = self.file("clip one.mp4", movie())
        with bridge.runtime.context(scope):
            cls = javalib.local_class(EXTRACTOR, bridge.runtime.capabilities["operations"])
            self.assertIs(cls, media.MediaExtractor)
            extractor = cls()
            self.assertEqual(extractor.getTrackCount(), 0)
            extractor.setDataSource(path)
            self.assertEqual(self.asked, [{"path": path}])
            # The track nobody can name is left out, as Android leaves it out.
            self.assertEqual(extractor.getTrackCount(), 2)
            video, audio = extractor.getTrackFormat(0), extractor.getTrackFormat(1)
            self.assertEqual(str(video), "{mime=video/avc, track-id=1, durationUs=2002000, language=und, bitrate=1250000, "
                                         "width=1920, height=1080, rotation-degrees=90, frame-rate=30}")
            self.assertEqual(str(audio), "{mime=audio/mp4a-latm, track-id=2, durationUs=2043000, language=eng, bitrate=128000, "
                                         "sample-rate=44100, channel-count=2}")
            F = media.MediaFormat
            self.assertEqual((video.getString(F.KEY_MIME), video.getInteger(F.KEY_WIDTH), video.getInteger(F.KEY_HEIGHT),
                              video.getLong(F.KEY_DURATION), video.getInteger(F.KEY_ROTATION), video.getInteger(F.KEY_FRAME_RATE)),
                             ("video/avc", 1920, 1080, 2_002_000, 90, 30))
            self.assertEqual((audio.getInteger(F.KEY_SAMPLE_RATE), audio.getInteger(F.KEY_CHANNEL_COUNT), audio.getString(F.KEY_LANGUAGE)),
                             (44_100, 2, "eng"))
            # A value has one Java type; the wrong getter fails as on Android instead of converting.
            for wrong in (lambda: video.getString(F.KEY_WIDTH), lambda: video.getInteger(F.KEY_DURATION), lambda: video.getLong(F.KEY_WIDTH),
                          lambda: video.getFloat(F.KEY_FRAME_RATE), lambda: video.getInteger(F.KEY_MIME)):
                with self.assertRaises(ClassCastException):
                    wrong()
            # What the host cannot state is absent, not invented.
            for absent in (F.KEY_PROFILE, F.KEY_LEVEL, F.KEY_MAX_INPUT_SIZE, F.KEY_COLOR_RANGE, F.KEY_COLOR_STANDARD, F.KEY_COLOR_TRANSFER,
                           "csd-0", F.KEY_SAMPLE_RATE):
                self.assertFalse(video.containsKey(absent), absent)
                self.assertIsNone(video.getString(absent))
                with self.assertRaises(NullPointerException):
                    video.getInteger(absent)
            self.assertFalse(audio.containsKey(F.KEY_WIDTH))
            # Each call answers a format of its own.
            video.setInteger(F.KEY_WIDTH, 1)
            self.assertEqual(extractor.getTrackFormat(0).getInteger(F.KEY_WIDTH), 1920)
            for index in (-1, 2):
                with self.assertRaises(IllegalArgumentException):
                    extractor.getTrackFormat(index)
            with self.assertRaises(java_io.IOException):
                extractor.setDataSource(path)                 # a second source
            extractor.release()
            extractor.release()
            for method in (extractor.getTrackCount, lambda: extractor.getTrackFormat(0), lambda: extractor.setDataSource(path)):
                with self.assertRaises(IllegalStateException):
                    method()

    def test_what_a_track_does_not_state_is_left_out(self):
        scope = self.load()
        self.tracks = [track(id=7, codec="hvc1", duration=5, rotation=0, frame_rate=0.2), track(id=8, codec=".mp3", duration=9)]
        with bridge.runtime.context(scope):
            extractor = media.MediaExtractor()
            extractor.setDataSource("file://" + self.file("a b.mp4", movie()).replace(" ", "%20"))
            self.assertEqual(self.asked[0]["path"], os.path.join(self.directory.name, "a b.mp4"))
            # An upright picture has no rotation key on Android, and a rate that rounds to nothing is not a rate.
            self.assertEqual(str(extractor.getTrackFormat(0)), "{mime=video/hevc, track-id=7, durationUs=5}")
            self.assertEqual(str(extractor.getTrackFormat(1)), "{mime=audio/mpeg, track-id=8, durationUs=9}")
            # Only an MPEG-4 file numbers its tracks.
            sound = media.MediaExtractor()
            self.tracks = [track(codec="lpcm", duration=300_000, sample_rate=8000, channels=1)]
            sound.setDataSource(self.file("tone.wav", b"RIFF\x24\x00\x00\x00WAVEfmt " + bytes(64)))
            self.assertEqual(str(sound.getTrackFormat(0)), "{mime=audio/raw, durationUs=300000, sample-rate=8000, channel-count=1}")
            # No track with a name Android knows: an extractor without tracks.
            self.tracks = [METADATA]
            empty = media.MediaExtractor()
            empty.setDataSource(self.file("b.mp4", movie()))
            self.assertEqual(empty.getTrackCount(), 0)

    def test_files_fail_as_on_android_or_are_refused_never_guessed(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            extractor = media.MediaExtractor()
            with self.assertRaises(IllegalArgumentException):
                extractor.setDataSource(None)
            # A missing file and a file no extractor of Android's takes: its IOException, without asking the host.
            for path in (os.path.join(self.directory.name, "missing.mp4"), self.file("notes.txt", b"plain text, nothing else"),
                         self.file("photo.jpg", b"\xff\xd8\xff\xe0" + bytes(32)), self.file("empty.mp4", b""), "relative.mp4"):
                with self.assertRaises(java_io.IOException) as raised:
                    extractor.setDataSource(path)
                self.assertEqual(str(raised.exception.getMessage()), "Failed to instantiate extractor.")
            self.assertEqual(self.asked, [])
            # Files Android reads and the system does not are refused as unsupported.
            for name, data in (("voice.ogg", b"OggS" + bytes(32)), ("clip.webm", b"\x1a\x45\xdf\xa3" + bytes(32)),
                               ("photo.heic", b"\x00\x00\x00\x18ftypheic" + bytes(32)), ("voice.amr", b"#!AMR\n" + bytes(32))):
                with self.assertRaises(bridge.UnsupportedAPI):
                    extractor.setDataSource(self.file(name, data))
            for source in ("https://example.org/clip.mp4", "content://media/1", 7, ("a", {})):
                with self.assertRaises(bridge.UnsupportedAPI):
                    extractor.setDataSource(*(source if isinstance(source, tuple) else (source,)))
            self.assertEqual(self.asked, [])
            # A file of a kind both read that the host cannot open is broken on Android too.
            self.tracks = None
            with self.assertRaises(java_io.IOException):
                extractor.setDataSource(self.file("broken.mp4", movie()))
            self.assertEqual(len(self.asked), 1)
            self.assertEqual(extractor.getTrackCount(), 0)

    def test_the_kind_of_a_file_is_read_from_its_first_bytes(self):
        tagged = b"ID3\x04\x00\x00\x00\x00\x00\x0a" + bytes(10)
        for name, data, kind in (("a.mp4", movie(), "mp4"), ("a.mov", b"\x00\x00\x00\x14ftypqt  " + bytes(8), "mp4"),
                                 ("a.avif", b"\x00\x00\x00\x18ftypavif" + bytes(8), "heif"), ("a.wav", b"RIFF\0\0\0\0WAVE", "wav"),
                                 ("a.avi", b"RIFF\0\0\0\0AVI LIST", None), ("a.flac", b"fLaC" + bytes(8), "flac"),
                                 ("a.mp3", b"\xff\xfb\x90\x00" + bytes(8), "mp3"), ("b.mp3", tagged + b"\xff\xfb\x90\x00", "mp3"),
                                 ("a.aac", b"\xff\xf1\x50\x80" + bytes(8), "aac"), ("b.aac", tagged + b"\xff\xf1\x50\x80", "aac"),
                                 ("b.flac", tagged + b"fLaC", "flac"), ("a.ts", b"G" + bytes(187) + b"G" + bytes(8), "mpegts"),
                                 ("a.mkv", b"\x1a\x45\xdf\xa3", "matroska"), ("a.mid", b"MThd" + bytes(8), "midi"),
                                 ("a.bin", b"", None), ("a.caf", b"caff" + bytes(8), None), ("a.aiff", b"FORM\0\0\0\0AIFF", None)):
            self.assertEqual(media._container(self.file(name, data)), kind, name)

    def test_a_description_the_host_garbles_is_a_protocol_error(self):
        scope = self.load()
        path = self.file("clip.mp4", movie())
        garbled = ([], [dict(VIDEO, extra=1)], [{key: value for key, value in VIDEO.items() if key != "codec"}], [dict(VIDEO, rotation=45)],
                   [dict(VIDEO, duration=-1)], [dict(VIDEO, width=0)], [dict(VIDEO, codec="avc")], [dict(VIDEO, frame_rate="30")],
                   [dict(VIDEO, id=True)], [dict(AUDIO, channels=2.0)], [VIDEO] * 65)
        with bridge.runtime.context(scope):
            for tracks in garbled:
                self.tracks = tracks
                with self.assertRaises(bridge.ProtocolError, msg=tracks):
                    media.MediaExtractor().setDataSource(path)
            self.host.perform = lambda request: {"tracks": [VIDEO], "more": 1} if request["operation"] == "media.describe" else None
            with self.assertRaises(bridge.ProtocolError):
                media.MediaExtractor().setDataSource(path)


class MediaFormatTests(unittest.TestCase):
    def test_a_format_keeps_the_java_type_of_every_value(self):
        F = media.MediaFormat
        self.assertEqual((F.KEY_MIME, F.KEY_DURATION, F.KEY_BIT_RATE, F.KEY_FRAME_RATE, F.KEY_SAMPLE_RATE, F.KEY_CHANNEL_COUNT, F.KEY_ROTATION,
                          F.KEY_LANGUAGE, F.KEY_TRACK_ID, F.KEY_MAX_INPUT_SIZE, F.KEY_PCM_ENCODING, F.KEY_I_FRAME_INTERVAL),
                         ("mime", "durationUs", "bitrate", "frame-rate", "sample-rate", "channel-count", "rotation-degrees",
                          "language", "track-id", "max-input-size", "pcm-encoding", "i-frame-interval"))
        self.assertEqual((F.MIMETYPE_VIDEO_AVC, F.MIMETYPE_VIDEO_HEVC, F.MIMETYPE_AUDIO_AAC, F.MIMETYPE_AUDIO_OPUS),
                         ("video/avc", "video/hevc", "audio/mp4a-latm", "audio/opus"))
        made = F.createAudioFormat("audio/opus", 48_000, 1)
        made.setInteger(F.KEY_BIT_RATE, 64_000)
        made.setLong(F.KEY_DURATION, 2 ** 40)
        made.setFloat(F.KEY_FRAME_RATE, 29.97)
        made.setString("note", None)
        self.assertEqual(str(made), "{mime=audio/opus, sample-rate=48000, channel-count=1, bitrate=64000, durationUs=1099511627776, "
                                    "frame-rate=29.97, note=null}")
        self.assertEqual([made.getValueTypeForKey(key) for key in ("mime", "bitrate", "durationUs", "frame-rate", "note", "none")],
                         [F.TYPE_STRING, F.TYPE_INTEGER, F.TYPE_LONG, F.TYPE_FLOAT, F.TYPE_NULL, F.TYPE_NULL])
        self.assertEqual((made.getInteger("none", 5), made.getLong("none", 6), made.getFloat("none", 1.5), made.getString("none", "x"),
                          made.getString("note", "y"), made.getNumber("bitrate"), made.getNumber("none"), made.getInteger("bitrate", 0)),
                         (5, 6, 1.5, "x", "y", 64_000, None, 64_000))
        self.assertAlmostEqual(made.getFloat(F.KEY_FRAME_RATE), 29.97, places=5)
        self.assertEqual(sorted(made.getKeys()), ["bitrate", "channel-count", "durationUs", "frame-rate", "mime", "note", "sample-rate"])
        self.assertTrue(made.containsKey("note"))
        made.removeKey("note")
        self.assertFalse(made.containsKey("note"))
        with self.assertRaises(ClassCastException):
            made.getNumber("mime")
        for wrong in (lambda: made.setInteger("a", 2 ** 31), lambda: made.setInteger("a", True), lambda: made.setInteger("a", 1.0),
                      lambda: made.setLong("a", 2 ** 63), lambda: made.setFloat("a", "1"), lambda: made.setString("a", 1),
                      lambda: made.containsKey(None), lambda: F.createVideoFormat("video/avc", "1", 2)):
            with self.assertRaises(TypeError):
                wrong()
        video = F.createVideoFormat("video/avc", 640, 360)
        self.assertEqual(str(video), "{mime=video/avc, width=640, height=360}")
        for name in ("getByteBuffer", "setByteBuffer", "containsFeature", "setFeatureEnabled"):
            self.assertFalse(hasattr(F, name), name)
        for name in ("selectTrack", "readSampleData", "advance", "getSampleTime", "seekTo", "getSampleSize", "unselectTrack"):
            self.assertFalse(hasattr(media.MediaExtractor, name), name)


class MovieMetadataTests(ExtractorCase):
    TAGS = box(b"\xa9xyz", (17).to_bytes(2, "big"), b"\x15\xc7", b"+37.3320-122.0307") \
        + box(b"meta", bytes(4), box(b"hdlr", bytes(24)), box(b"ilst", item(b"\xa9nam", "Заголовок".encode()), item(b"\xa9ART", b"Artist\0junk"),
                                                              item(b"\xa9alb", b"Album"), item(b"aART", b"Band"), item(b"gnre", b"\x00\x0e", 0),
                                                              item(b"\xa9wrt", b"Writer"), item(b"covr", b"\x89PNG-cover", 14)))

    def keys(self, retriever, *names):
        return [retriever.extractMetadata(getattr(MMR, "METADATA_KEY_" + name)) for name in names]

    def test_a_video_file_answers_in_androids_formats(self):
        scope = self.load()
        self.assertEqual((MMR.METADATA_KEY_DATE, MMR.METADATA_KEY_HAS_VIDEO, MMR.METADATA_KEY_LOCATION), (5, 17, 23))
        path = self.file("clip.mp4", movie(user_data=self.TAGS))
        size = os.path.getsize(path)
        with bridge.runtime.context(scope):
            retriever = MMR()
            retriever.setDataSource(path)
            self.assertEqual(self.asked, [{"path": path}])
            # Milliseconds of the longest track, rounded; the named tracks; the container; the first video track as coded.
            self.assertEqual(self.keys(retriever, "DURATION", "NUM_TRACKS", "MIMETYPE", "HAS_AUDIO", "HAS_VIDEO", "VIDEO_WIDTH", "VIDEO_HEIGHT",
                                       "VIDEO_ROTATION", "SAMPLERATE", "BITS_PER_SAMPLE"),
                             ["2043", "2", "video/mp4", "yes", "yes", "1920", "1080", "90", "44100", None])
            # Android's estimate: the size of the file over the longest track.
            self.assertEqual(self.keys(retriever, "BITRATE"), [str(int(size * 8E6 / 2_043_000))])
            # 2024-01-01 in seconds since 1904, the location with the slash Android adds, the iTunes items.
            self.assertEqual(self.keys(retriever, "DATE", "LOCATION", "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "GENRE", "COMPOSER"),
                             ["20240101T000000.000Z", "+37.3320-122.0307/", "Заголовок", "Artist", "Album", "Band", "13", None])
            self.assertEqual(bytes(retriever.getEmbeddedPicture()), b"\x89PNG-cover")
            # The author is a 3GPP box and the capture rate an item Android's cameras write: this file has neither.
            self.assertEqual((MMR.METADATA_KEY_AUTHOR, MMR.METADATA_KEY_CAPTURE_FRAMERATE), (3, 25))
            self.assertEqual(self.keys(retriever, "AUTHOR", "CAPTURE_FRAMERATE"), [None, None])
            for unserved in (32, 35):                         # frame count, colour
                with self.assertRaises(bridge.UnsupportedAPI):
                    retriever.extractMetadata(unserved)
            retriever.release()
            with self.assertRaises(IllegalStateException):
                retriever.extractMetadata(MMR.METADATA_KEY_DURATION)

    def test_a_sound_file_and_a_bare_one_answer_null_where_android_does(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            self.tracks = [AUDIO]
            retriever = MMR()
            retriever.setDataSource(self.file("song.m4a", movie(created=0, version=1)))
            self.assertEqual(self.keys(retriever, "DURATION", "NUM_TRACKS", "MIMETYPE", "HAS_AUDIO", "HAS_VIDEO", "VIDEO_WIDTH", "VIDEO_HEIGHT",
                                       "VIDEO_ROTATION", "BITRATE", "SAMPLERATE", "LOCATION", "TITLE", "GENRE"),
                             ["2043", "1", "audio/mp4", "yes", None, None, None, None, "128000", "44100", None, None, None])
            # A creation time nobody set is 1904, as Android answers it.
            self.assertEqual(self.keys(retriever, "DATE"), ["19040101T000000.000Z"])
            self.assertIsNone(retriever.getEmbeddedPicture())
            # An upright video without a stated rate: "0" for the rotation, and lossless sound has a sample size nobody states.
            self.tracks = [track(id=1, codec="hvc1", duration=1_000_400, width=640, height=360, rotation=0), track(id=2, codec="alac", duration=5)]
            retriever = MMR()
            retriever.setDataSource(self.file("clip.mov", b"\x00\x00\x00\x14ftypqt  " + bytes(8) + box(b"mdat", bytes(8))))
            self.assertEqual(self.keys(retriever, "DURATION", "VIDEO_ROTATION", "SAMPLERATE", "DATE", "TITLE"), ["1000", "0", None, None, None])
            with self.assertRaises(bridge.UnsupportedAPI):
                retriever.extractMetadata(MMR.METADATA_KEY_BITS_PER_SAMPLE)
            # 3GPP tags are not read, so they are not answered as missing either.
            retriever = MMR()
            retriever.setDataSource(self.file("old.3gp", movie(user_data=box(b"titl", bytes(6), b"Title\0"))))
            with self.assertRaises(bridge.UnsupportedAPI):
                retriever.extractMetadata(MMR.METADATA_KEY_TITLE)
            self.assertEqual(self.keys(retriever, "DATE"), ["20240101T000000.000Z"])

    def test_boxes_that_are_cut_short_or_malformed_answer_nothing(self):
        tags = box(b"\xa9xyz", (40).to_bytes(2, "big"), b"\x15\xc7", b"+1+2/") + box(b"meta", b"\0\0\0\1", box(b"ilst", item(b"\xa9nam", b"T")))
        facts = media._movie_boxes(self.file("a.mp4", movie(user_data=tags)))
        self.assertEqual((facts["location"], facts["tags"], facts["picture"]), (None, {}, None))
        whole = movie(user_data=self.TAGS)
        cut = media._movie_boxes(self.file("b.mp4", whole[:whole.index(b"udta") + 40]))
        self.assertEqual(cut, {"date": None, "location": None, "tags": {}, "picture": None, "foreign": False, "capture_fps": None})
        # A size that runs for ever, and a 64-bit one.
        self.assertEqual(media._movie_boxes(self.file("c.mp4", box(b"ftyp", b"isom") + b"\0\0\0\0moov"))["date"], None)
        wide = b"\0\0\0\1moov" + (16 + 116).to_bytes(8, "big") + box(b"mvhd", bytes(4) + (86_400).to_bytes(4, "big") + bytes(100))
        self.assertEqual(media._movie_boxes(self.file("d.mp4", box(b"ftyp", b"isom") + wide))["date"], "19040102T000000.000Z")

    def test_a_file_the_host_cannot_read_fails_as_on_android_and_a_host_without_the_operation_refuses(self):
        scope = self.load()
        path = self.file("clip.mp4", movie())
        with bridge.runtime.context(scope):
            self.tracks = None
            with self.assertRaises(RuntimeException) as raised:
                MMR().setDataSource(path)
            self.assertEqual(str(raised.exception.getMessage()), "setDataSource failed: status = 0x80000000")
            bridge.runtime.capabilities["operations"].remove("media.describe")
            with self.assertRaises(bridge.UnsupportedAPI):
                MMR().setDataSource(path)
            self.assertEqual(len(self.asked), 1)


class ExtractorPreflightTests(ExtractorCase):
    BODY = ("    def on_plugin_load(self):\n"
            "        Extractor = jclass('android.media.MediaExtractor')\n"
            "        extractor = Extractor()\n"
            "        extractor.setDataSource('/tmp/clip.mp4')\n"
            "        for index in range(extractor.getTrackCount()):\n"
            "            fmt = extractor.getTrackFormat(index)\n"
            "            if fmt.containsKey(MediaFormat.KEY_MIME):\n"
            "                self.log(fmt.getString(MediaFormat.KEY_MIME), fmt.getLong(MediaFormat.KEY_DURATION))\n"
            "        extractor.release()\n"
            "        retriever = MediaMetadataRetriever()\n"
            "        self.log(retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO))\n{}")
    IMPORTS = "from android.media import MediaFormat, MediaMetadataRetriever\nfrom java import jclass\n"

    def blockers(self, extra=""):
        text = harness.source("tracks", imports=self.IMPORTS, body=self.BODY.format(extra))
        return sorted((entry["code"], entry["detail"]) for entry in json.loads(bridge.preflight_plugin_json(text))["blockers"])

    def test_the_extractor_needs_its_operation_and_sample_reading_stays_a_blocker(self):
        self.assertEqual(self.blockers(), [])
        self.assertEqual(self.blockers("        extractor.selectTrack(0)\n        extractor.readSampleData(None, 0)\n"
                                       "        MediaFormat.createVideoFormat('video/avc', 1, 1).getByteBuffer('csd-0')\n"), [
            ("MEMBER", "android.media.MediaExtractor.readSampleData"), ("MEMBER", "android.media.MediaExtractor.selectTrack"),
            ("MEMBER", "android.media.MediaFormat.getByteBuffer")])
        self.host.capabilities["operations"].remove("media.describe")
        self.assertIn(("CLASS", EXTRACTOR), self.blockers())
        self.assertEqual(javalib.missing_operations(EXTRACTOR, []), tuple(OPERATIONS))
        # The format is plain data and needs no host.
        self.assertEqual(javalib.missing_operations("android.media.MediaFormat", []), ())


class ExtractorWiringTests(unittest.TestCase):
    """The Swift side serves exactly the operation the classes need, on every layer a call passes."""

    def test_the_host_declares_and_routes_the_description(self):
        root = Path(__file__).resolve().parents[2]
        provider = (root / "Integration/AyuPluginMediaExtractor.swift").read_text(encoding="utf-8")
        self.assertIn('public static let operations = ["media.describe"]', provider)
        self.assertEqual(media._MAX_SOURCE_BYTES, int(re.search(r"static let maximumPathBytes = (\d+)", provider).group(1)))
        self.assertEqual(media._MAX_TRACKS, int(re.search(r"static let maximumTracks = (\d+)", provider).group(1)))
        # Every field of a track the SDK expects is one the host writes.
        self.assertEqual(set(re.findall(r'"([a-z_]+)": ', provider[provider.index("return .object(["):provider.index("private static var unreadable")])),
                         set(media._TRACK_FIELDS))
        # The native host forwards only the operations it names; anything else is UNSUPPORTED_API.
        host = (root / "Sources/AyuPluginNativeHost.swift").read_text(encoding="utf-8")
        self.assertIn('             "media.describe",\n', host)
        composite = (root / "Integration/AyuPluginMenuBridge.swift").read_text(encoding="utf-8")
        composite = composite[composite.index("public final class AyuPluginMenuHostProvider"):]
        self.assertIn("+ self.extractors.capabilities ", composite)
        self.assertIn('if operation == "media.describe" { return try self.extractors.prepareCall(', composite)
        contract = (root / "Python/protocol.md").read_text(encoding="utf-8")
        self.assertIn("| `media.describe` |", contract)
        for field in media._TRACK_FIELDS:
            self.assertIn("`" + field + "`", contract)


if __name__ == "__main__":
    unittest.main()
