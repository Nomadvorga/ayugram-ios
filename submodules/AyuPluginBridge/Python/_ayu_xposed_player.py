"""MediaController hook coverage and validation of real player snapshots.

There is no exact native MediaController hook point yet. ``telegram.player``
answers a post-action snapshot (or the state after a one-second timeout), not an
Android method's arguments and return value. Never turn that answer into a
before/after pair around a made-up original.

Reference declarations in Android's org/telegram/messenger/MediaController.java:
cleanupPlayer(boolean, boolean) and its four-boolean overload (2961/2965),
seekToProgress(MessageObject, float) -> boolean (3151), playMessage(MessageObject)
and playMessage(MessageObject, boolean) -> boolean (4491/4541), and
pauseMessage(MessageObject, boolean) -> boolean (6153). There is no stopAudio in
that source. The pause flag requests fading; it cannot be inferred from paused
state. Cleanup's notification/service/voice flags and setPlaylist's original
ArrayList, merge dialog id and load/search arguments are likewise unavailable.

iOS's SharedMediaPlayer.control (SharedMediaPlayer.swift:527) and its underlying
play/pause/seek methods return Void. MediaManager.setPlaylist (MediaManager.swift:
634) asynchronously reads settings/stored position before creating the player;
its return is not playback completion. Previous restarts after five seconds on
iOS (SharedMediaPlayer.swift:543), versus ten on Android (MediaController.java:
3660). Neither native state-change signals nor these Void returns supply the
missing Android invocation context.

The helpers below are for the existing Python MediaController facade. They
preserve the complete TL Message and its account, and refuse malformed snapshots.
They perform no host calls, install no hooks, and keep no playback state.
"""
from __future__ import annotations

import math


def targets(Target, HookPoint, Contract):
    """No app call path currently supplies an exact Android player invocation."""
    return ()


def _state(value):
    from ayu_bridge import ProtocolError
    from _ayu_javalib import telegram_tl as tl

    required = {"account", "paused"}
    timing = {"progress", "position_ms", "duration_ms"}
    if (not isinstance(value, dict) or not required <= set(value) <= required | timing | {"message"}
            or type(value["account"]) is not int or not 0 <= value["account"] < 2 ** 31
            or type(value["paused"]) is not bool):
        raise ProtocolError("Host returned an invalid player state")
    if "progress" in value:
        progress = value["progress"]
        if type(progress) not in (int, float) or not 0 <= progress <= 1 or not math.isfinite(progress):
            raise ProtocolError("Host returned invalid player progress")
    for key in ("position_ms", "duration_ms"):
        if key in value and (type(value[key]) is not int or not 0 <= value[key] < 2 ** 63):
            raise ProtocolError("Host returned an invalid player time")
    message = tl.from_bridge(value.get("message"), tl.TLRPC.Message)
    if message is None and timing.intersection(value):
        # The native protocol drops timing with the cloud message during switches
        # and non-cloud playback. Do not attach stale timing to a later message.
        raise ProtocolError("Host returned player timing without a message")
    return value, message


def validate_state(value):
    """Validate the closed ``telegram.player`` response, including its boxed TL.

    Account slots are Android nonnegative ints; timing is nonnegative signed
    Int64 milliseconds, with a finite progress in 0..1. Bool is neither an
    account, a time nor a progress. No number is rounded through a float.
    """
    return _state(value)[0]


def playing_message(state):
    """A complete MessageObject for this snapshot, or None outside cloud playback."""
    from _ayu_javalib import telegram_messenger as messenger

    state, message = _state(state)
    if message is None:
        return None
    result = messenger.MessageObject(state["account"], message)
    result.audioProgress = float(state.get("progress", 0.0))
    result.audioProgressSec = state.get("position_ms", 0) // 1000
    return result


def same_message(message, state):
    """Match account, dialog and message id, including colliding ids across slots.

    Dialog/message ids alone are insufficient: two logged-in accounts may hold
    the same chat and message, while only one account owns the shared player.
    """
    from _ayu_javalib import telegram_messenger as messenger

    state, playing = _state(state)
    return (playing is not None and isinstance(message, messenger.MessageObject)
            and message.currentAccount == state["account"]
            and (message.getDialogId(), message.getId()) ==
            (messenger.MessageObject.getDialogId(playing), playing.id))
