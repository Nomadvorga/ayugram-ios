"""``android.media.ToneGenerator`` over the host's tone synthesizer (``media.tone.*`` operations).

A tone is what Android's generator plays for the same type: the DTMF pairs sound until
``stopTone`` or the duration given to ``startTone``, the proprietary tones (``TONE_PROP_*``) end
by definition. The volume is Android's scale, half a decibel per step below 100.

Deviations: every stream type plays on the one output iOS has; the supervisory tones (which
Android picks by the SIM's country) and the CDMA tones have no constant here, so their use is a
preflight blocker; ``getAudioSessionId`` is not provided.
"""
from __future__ import annotations

from . import java_lang as _l
from .java_lang import Object, RuntimeException

OPERATIONS = ("media.tone.start", "media.tone.stop", "media.tone.release")
_INT_MIN, _INT_MAX = -(1 << 31), (1 << 31) - 1
# ``AudioSystem.STREAM_*``: voice call to accessibility.
_STREAMS = range(0, 11)
# ``ToneGenerator::NUM_TONES``: any type from there on is one Android does not start either.
_ANDROID_TONES = 98
_VOLUME_BOUND = 1000


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _int(value, what):
    value = _l.unbox(value)
    if type(value) is not int or not _INT_MIN <= value <= _INT_MAX:
        raise TypeError(what + " must be an int")
    return value


class ToneGenerator(Object):
    __ayu_requires__ = OPERATIONS

    MAX_VOLUME, MIN_VOLUME = 100, 0
    TONE_UNKNOWN = -1
    (TONE_DTMF_0, TONE_DTMF_1, TONE_DTMF_2, TONE_DTMF_3, TONE_DTMF_4, TONE_DTMF_5, TONE_DTMF_6, TONE_DTMF_7,
     TONE_DTMF_8, TONE_DTMF_9, TONE_DTMF_S, TONE_DTMF_P, TONE_DTMF_A, TONE_DTMF_B, TONE_DTMF_C, TONE_DTMF_D) = range(16)
    TONE_PROP_BEEP, TONE_PROP_ACK, TONE_PROP_NACK, TONE_PROP_PROMPT, TONE_PROP_BEEP2 = 24, 25, 26, 27, 28

    def __init__(self, streamType, volume):
        _int(volume, "volume")
        if _int(streamType, "streamType") not in _STREAMS:
            # No audio track opens on a stream Android does not have.
            raise RuntimeException("Init failed")
        store = _l.scoped_store("tone_generators")
        self._id = store["next"] = store.get("next", 0) + 1
        # The host's scale is Android's; past its ends the track's gain no longer changes.
        self._volume = max(-_VOLUME_BOUND, min(_VOLUME_BOUND, volume))
        self._released = False

    def _live(self):
        if self._released:
            raise RuntimeException("Method called after release()")

    def startTone(self, toneType, durationMs=-1):
        """``startTone(toneType)`` and ``startTone(toneType, durationMs)``; a negative duration does not limit the tone."""
        self._live()
        duration = _int(durationMs, "durationMs")
        if not 0 <= _int(toneType, "toneType") < _ANDROID_TONES:
            return False
        if toneType not in _TONES:
            raise _l.unsupported("ToneGenerator tone type " + str(toneType) + " is not provided")
        started = _runtime().call("media.tone.start", {"generator": self._id, "tone": toneType, "volume": self._volume,
                                                       "duration": max(-1, duration)})
        if type(started) is not bool:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Host returned an invalid tone start")
        return started

    def stopTone(self):
        self._live()
        _runtime().call("media.tone.stop", {"generator": self._id})

    def release(self):
        if not self._released:
            self._released = True
            _runtime().call("media.tone.release", {"generator": self._id})


_TONES = frozenset(value for name, value in vars(ToneGenerator).items()
                   if name.startswith("TONE_") and name != "TONE_UNKNOWN")

CLASSES = _l.register({
    "android.media.ToneGenerator": ToneGenerator,
})
