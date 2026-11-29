"""Android local notifications over the host's notification center (``notifications.*`` operations).

``NotificationManager`` posts and cancels by ``(tag, id)`` as Android does; a notification is the
title, text, sub text and big text of its builder, shown at once. The rules of Android 8 and later
apply, since that is the system this SDK reports: a notification needs an existing channel whose
importance is not ``IMPORTANCE_NONE``, and the channel, not the builder's priority, defaults, sound
or vibration, decides whether it makes a sound (importance default and above, unless the channel's
sound was removed or the notification is silent).

A notification without a small icon is not shown, and a plugin shows at most 50 at a time, both
as on Android. Channels are kept in the plugin's storage, so one made in an earlier run is there.

Deviations: channels, notification ids and the limit of 50 belong to the plugin, not to the whole
application. Which small icon, the colour, category, visibility, ticker and the time set with
``setWhen`` are accepted and not shown: iOS shows the application's icon and the time of delivery. A tap always opens the application and removes the notification, so the
only content intent is the one that opens the application, and ``setAutoCancel(False)`` keeps
nothing. Large icons, actions, progress, ongoing and grouped-summary notifications, remote views,
broadcast and service intents are not provided.
"""
from __future__ import annotations

import json
import os

import _ayu_intents

from . import returns
from . import java_lang as _l
from .java_lang import IllegalArgumentException, NullPointerException, Object

OPERATIONS = ("notifications.enabled", "notifications.post", "notifications.cancel", "notifications.cancel_all")
PACKAGE_NAME = _ayu_intents.PACKAGE_NAME
_ACTIVITY = "org.telegram.ui.LaunchActivity"
# ``Notification.MAX_CHARSEQUENCE_LENGTH``: Android cuts every text of a notification there.
_MAX_TEXT = 1024
_MAX_NAME = 256
_MAX_CHANNEL_BYTES = 256 * 1024
# ``R.mipmap.ic_launcher`` of the emulated client; only its identity matters.
_ICON = 0x7F100000


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _text(value):
    return None if value is None else str(value)[:_MAX_TEXT]


def _int(value, what):
    if not _l.is_int(value) or not _l.fits_int(value):
        raise TypeError(what + " is an int")
    return value


def _name(value, what):
    if value is not None and (not isinstance(value, str) or len(value) > _MAX_NAME):
        raise _l.unsupported(f"{what} is a string of at most {_MAX_NAME} characters")
    return value


class ApplicationInfo(Object):
    """``Context.getApplicationInfo()``: the emulated client."""
    FLAG_SYSTEM, FLAG_DEBUGGABLE = 1, 2
    icon, packageName, name, flags, uid, enabled = _ICON, PACKAGE_NAME, "org.telegram.messenger.ApplicationLoaderImpl", 0, 10000, True

    def __init__(self):
        self.icon, self.packageName, self.processName = _ICON, PACKAGE_NAME, PACKAGE_NAME
        self.targetSdkVersion, self.minSdkVersion = 36, 23


@returns(ApplicationInfo)
def _application_info(*args):
    if args:
        raise TypeError("Context.getApplicationInfo takes no arguments")
    _runtime().require()
    return ApplicationInfo()


class PendingIntent(Object):
    """The intent a notification starts when tapped. Only the launch intent of the application can be one."""
    __ayu_requires__ = OPERATIONS
    FLAG_ONE_SHOT, FLAG_NO_CREATE, FLAG_CANCEL_CURRENT, FLAG_UPDATE_CURRENT = 1 << 30, 1 << 29, 1 << 28, 1 << 27
    FLAG_IMMUTABLE, FLAG_MUTABLE = 1 << 26, 1 << 25

    def __init__(self, *args):
        raise _l.unsupported("PendingIntent has no constructor; use PendingIntent.getActivity")

    @staticmethod
    def getActivity(context, request_code, intent, flags, options=None):
        from .android_intents import Intent
        _runtime().require()
        _int(request_code, "requestCode"), _int(flags, "flags")
        if intent is None:
            raise NullPointerException("intent is null")
        if not isinstance(intent, Intent):
            raise TypeError("PendingIntent.getActivity takes (context, requestCode, intent, flags)")
        immutable, mutable = flags & PendingIntent.FLAG_IMMUTABLE, flags & PendingIntent.FLAG_MUTABLE
        if immutable and mutable:
            raise IllegalArgumentException("Cannot set both FLAG_IMMUTABLE and FLAG_MUTABLE for PendingIntent")
        if not immutable and not mutable:
            # The emulated client targets Android 12 and later, where this is an error.
            raise IllegalArgumentException(
                PACKAGE_NAME + ": Targeting S+ (version 31 and above) requires that one of FLAG_IMMUTABLE or FLAG_MUTABLE "
                "be specified when creating a PendingIntent.")
        component = intent._component
        launches = intent._action == Intent.ACTION_MAIN and intent._data is None and (
            component.getClassName() == _ACTIVITY if component is not None else intent._package == PACKAGE_NAME)
        if not launches:
            raise _l.unsupported("A notification on iOS opens the application; only its launch intent can be a PendingIntent")
        made = _l.scoped_store("notifications").setdefault("intents", set())
        if flags & PendingIntent.FLAG_NO_CREATE and request_code not in made:
            return None
        made.add(request_code)
        pending = Object.__new__(PendingIntent)
        pending._request_code, pending._flags = request_code, flags
        return pending

    def getCreatorPackage(self):
        return PACKAGE_NAME

    def isImmutable(self):
        return bool(self._flags & PendingIntent.FLAG_IMMUTABLE)

    def cancel(self):
        _l.scoped_store("notifications").setdefault("intents", set()).discard(self._request_code)


class NotificationChannel(Object):
    __ayu_requires__ = OPERATIONS
    DEFAULT_CHANNEL_ID = "miscellaneous"

    def __init__(self, channel_id, name, importance):
        if not isinstance(channel_id, str):
            raise NullPointerException("id is null")
        self._id, self._name, self._importance = _name(channel_id, "A channel id"), _text(name), _int(importance, "importance")
        self._description, self._sound, self._vibration, self._lights, self._badge = None, True, False, False, True

    def getId(self):
        return self._id

    def getName(self):
        return self._name

    def setName(self, name):
        self._name = _text(name)

    def getImportance(self):
        return self._importance

    def setImportance(self, importance):
        self._importance = _int(importance, "importance")

    def getDescription(self):
        return self._description

    def setDescription(self, description):
        self._description = _text(description)

    def enableVibration(self, enabled):
        self._vibration = bool(enabled)

    def shouldVibrate(self):
        return self._vibration

    def enableLights(self, enabled):
        self._lights = bool(enabled)

    def shouldShowLights(self):
        return self._lights

    def setShowBadge(self, enabled):
        self._badge = bool(enabled)

    def canShowBadge(self):
        return self._badge

    def setSound(self, sound, attributes):
        """Any sound plays the system's notification sound; ``None`` makes the channel silent."""
        self._sound = sound is not None

    _FIELDS = ("_id", "_name", "_importance", "_description", "_sound", "_vibration", "_lights", "_badge")

    def _state(self):
        return {name: getattr(self, name) for name in self._FIELDS}

    @staticmethod
    def _of(state):
        """A channel of stored fields; ``None`` for anything a channel cannot have stored."""
        if not isinstance(state, dict) or set(state) != set(NotificationChannel._FIELDS):
            return None
        texts = (state["_id"], state["_name"], state["_description"])
        flags = [state[name] for name in ("_sound", "_vibration", "_lights", "_badge")]
        if (not isinstance(texts[0], str) or any(item is not None and not isinstance(item, str) for item in texts)
                or not _l.is_int(state["_importance"]) or any(type(item) is not bool for item in flags)):
            return None
        channel = Object.__new__(NotificationChannel)
        channel.__dict__.update(state)
        return channel


class _Style(Object):
    def __init__(self):
        self._big_text = self._big_title = self._summary = None


class BigTextStyle(_Style):
    def __init__(self, builder=None):
        super().__init__()
        if builder is not None:
            builder.setStyle(self)

    def bigText(self, text):
        self._big_text = _text(text)
        return self

    def setBigContentTitle(self, title):
        self._big_title = _text(title)
        return self

    def setSummaryText(self, text):
        self._summary = _text(text)
        return self


class CompatBigTextStyle(BigTextStyle):
    """``androidx.core.app.NotificationCompat.BigTextStyle``."""


class Notification(Object):
    """What a builder built: the texts and the channel a post carries."""
    __ayu_requires__ = OPERATIONS
    DEFAULT_ALL, DEFAULT_SOUND, DEFAULT_VIBRATE, DEFAULT_LIGHTS = -1, 1, 2, 4
    FLAG_SHOW_LIGHTS, FLAG_ONGOING_EVENT, FLAG_ONLY_ALERT_ONCE, FLAG_AUTO_CANCEL = 1, 2, 8, 16
    PRIORITY_MIN, PRIORITY_LOW, PRIORITY_DEFAULT, PRIORITY_HIGH, PRIORITY_MAX = -2, -1, 0, 1, 2
    VISIBILITY_SECRET, VISIBILITY_PRIVATE, VISIBILITY_PUBLIC = -1, 0, 1
    CATEGORY_MESSAGE, CATEGORY_REMINDER, CATEGORY_ALARM, CATEGORY_EVENT = "msg", "reminder", "alarm", "event"
    CATEGORY_STATUS, CATEGORY_SERVICE, CATEGORY_ERROR, CATEGORY_PROGRESS = "status", "service", "err", "progress"
    BigTextStyle = BigTextStyle

    def __init__(self, *args):
        raise _l.unsupported("Build a Notification with Notification.Builder or NotificationCompat.Builder")

    def getChannelId(self):
        return self._channel

    def getGroup(self):
        return self._group


class _Builder(Object):
    __ayu_requires__ = OPERATIONS

    def __init__(self, context, channel_id=None):
        if context is None:
            raise NullPointerException("context is null")
        _runtime().require()
        self._channel = _name(channel_id, "A channel id")
        self._title = self._text_ = self._sub = self._style = self._group = None
        self._silent, self._icon, self._priority, self._defaults, self._flags = False, False, 0, 0, 0

    def setSmallIcon(self, icon, level=0):
        """A resource id (0 is none), a resource name or an ``Icon``; iOS shows the application's icon for each."""
        self._icon = icon is not None and not (_l.is_int(icon) and icon == 0)
        return self

    def setContentTitle(self, title):
        self._title = _text(title)
        return self

    def setContentText(self, text):
        self._text_ = _text(text)
        return self

    def setSubText(self, text):
        self._sub = _text(text)
        return self

    def setStyle(self, style):
        if style is not None and not isinstance(style, BigTextStyle):
            raise _l.unsupported("Only BigTextStyle has a counterpart on iOS")
        self._style = style
        return self

    def setChannelId(self, channel_id):
        self._channel = _name(channel_id, "A channel id")
        return self

    def setGroup(self, group):
        self._group = _name(group, "A group key")
        return self

    def setContentIntent(self, intent):
        if intent is not None and not isinstance(intent, PendingIntent):
            raise TypeError("setContentIntent takes a PendingIntent")
        return self

    def setPriority(self, priority):
        self._priority = _int(priority, "priority")
        return self

    def setDefaults(self, defaults):
        self._defaults = _int(defaults, "defaults")
        return self

    def setAutoCancel(self, enabled):
        self._flag(Notification.FLAG_AUTO_CANCEL, enabled)
        return self

    def setOnlyAlertOnce(self, enabled):
        self._flag(Notification.FLAG_ONLY_ALERT_ONCE, enabled)
        return self

    def _flag(self, flag, enabled):
        self._flags = self._flags | flag if enabled else self._flags & ~flag

    def _accepted(self, *args):
        """A setter of something iOS does not show or that the channel decides on Android 8 and later."""
        return self

    setColor = setCategory = setVisibility = setTicker = setWhen = setShowWhen = _accepted
    setSound = setVibrate = setLights = _accepted

    def build(self):
        built = Object.__new__(Notification)
        style = self._style
        built._title = (style._big_title if style is not None and style._big_title is not None else self._title) or ""
        built._text = (style._big_text if style is not None and style._big_text is not None else self._text_) or ""
        built._sub = (style._summary if style is not None and style._summary is not None else self._sub) or None
        built._channel, built._group, built._silent, built._icon = self._channel, self._group, self._silent, self._icon
        built.priority, built.defaults, built.flags = self._priority, self._defaults, self._flags
        return built


class Builder(_Builder):
    """``android.app.Notification.Builder``."""


class CompatBuilder(_Builder):
    """``androidx.core.app.NotificationCompat.Builder``."""

    def setSilent(self, silent):
        self._silent = bool(silent)
        return self


Notification.Builder = Builder


class NotificationCompat(Object):
    __ayu_requires__ = OPERATIONS
    DEFAULT_ALL, DEFAULT_SOUND, DEFAULT_VIBRATE, DEFAULT_LIGHTS = -1, 1, 2, 4
    FLAG_SHOW_LIGHTS, FLAG_ONGOING_EVENT, FLAG_ONLY_ALERT_ONCE, FLAG_AUTO_CANCEL = 1, 2, 8, 16
    PRIORITY_MIN, PRIORITY_LOW, PRIORITY_DEFAULT, PRIORITY_HIGH, PRIORITY_MAX = -2, -1, 0, 1, 2
    VISIBILITY_SECRET, VISIBILITY_PRIVATE, VISIBILITY_PUBLIC = -1, 0, 1
    CATEGORY_MESSAGE, CATEGORY_REMINDER, CATEGORY_ALARM, CATEGORY_EVENT = "msg", "reminder", "alarm", "event"
    CATEGORY_STATUS, CATEGORY_SERVICE, CATEGORY_ERROR, CATEGORY_PROGRESS = "status", "service", "err", "progress"
    Builder = CompatBuilder
    BigTextStyle = CompatBigTextStyle

    def __init__(self, *args):
        raise _l.unsupported("NotificationCompat has no instances")


class NotificationManager(Object):
    """The manager ``Context.getSystemService("notification")`` answers."""
    __ayu_requires__ = OPERATIONS
    IMPORTANCE_UNSPECIFIED, IMPORTANCE_NONE, IMPORTANCE_MIN, IMPORTANCE_LOW = -1000, 0, 1, 2
    IMPORTANCE_DEFAULT, IMPORTANCE_HIGH, IMPORTANCE_MAX = 3, 4, 5

    def __init__(self):
        raise _l.unsupported("NotificationManager has no constructor; ask Context.getSystemService for it")

    @staticmethod
    def _ayu_service():
        """The one manager of the current plugin generation."""
        import _ayu_operations
        if not _ayu_operations.declared(*OPERATIONS):
            raise _l.unsupported("The host posts no notifications")
        store = _l.scoped_store("notifications")
        if "service" not in store:
            store["service"] = Object.__new__(NotificationManager)
        return store["service"]

    @staticmethod
    def _channels_file():
        """Where the plugin's channels are kept; ``None`` outside a plugin or without an application container."""
        from ayu_bridge import BridgeError
        scope = _l.active_scope()
        if scope is None:
            return None
        try:
            from .android_compose import _data
            return os.path.join(_data("notification_channels", scope.plugin_id), "channels.json")
        except BridgeError:
            return None

    @staticmethod
    def _channels():
        store = _l.scoped_store("notifications")
        if "channels" not in store:
            channels, path = {}, NotificationManager._channels_file()
            try:
                with open(path, "rb") as stream:
                    stored = json.loads(stream.read(_MAX_CHANNEL_BYTES + 1).decode("utf-8"))
                for channel in map(NotificationChannel._of, stored if isinstance(stored, list) else ()):
                    if channel is not None:
                        channels[channel._id] = channel
            except (OSError, ValueError, TypeError):
                pass
            store["channels"] = channels
        return store["channels"]

    @staticmethod
    def _save_channels():
        path = NotificationManager._channels_file()
        if path is None:
            return
        data = json.dumps([channel._state() for channel in NotificationManager._channels().values()]).encode("utf-8")
        if len(data) > _MAX_CHANNEL_BYTES:
            raise _l.unsupported("A plugin's notification channels take at most 256 KB")
        try:
            with open(path + ".tmp", "wb") as stream:
                stream.write(data)
            os.replace(path + ".tmp", path)
        except OSError:
            # Without the file the channels live as long as the loaded plugin.
            pass

    def areNotificationsEnabled(self):
        from ayu_bridge import ProtocolError
        result = _runtime().call("notifications.enabled", {})
        if type(result) is not bool:
            raise ProtocolError("Host returned an invalid notification state")
        return result

    def createNotificationChannel(self, channel):
        if not isinstance(channel, NotificationChannel):
            raise NullPointerException("channel is null")
        if not NotificationManager.IMPORTANCE_NONE <= channel._importance <= NotificationManager.IMPORTANCE_MAX:
            raise IllegalArgumentException("Invalid importance level")
        existing = self._channels().get(channel._id)
        if existing is None:
            # The system keeps its own copy: later changes to the plugin's object change nothing.
            self._channels()[channel._id] = NotificationChannel._of(channel._state())
        else:
            # Android updates only the name and description of a channel that exists, and lowers its importance.
            existing._name, existing._description = channel._name, channel._description
            existing._importance = min(existing._importance, channel._importance)
        self._save_channels()

    def createNotificationChannels(self, channels):
        for channel in list(channels):
            self.createNotificationChannel(channel)

    def getNotificationChannel(self, channel_id):
        channel = self._channels().get(channel_id)
        return None if channel is None else NotificationChannel._of(channel._state())

    def getNotificationChannels(self):
        return [NotificationChannel._of(channel._state()) for channel in self._channels().values()]

    def deleteNotificationChannel(self, channel_id):
        if self._channels().pop(channel_id, None) is not None:
            self._save_channels()

    @staticmethod
    def _key(arguments, what):
        if len(arguments) not in (1, 2):
            raise TypeError(f"{what} takes (id) or (tag, id)")
        tag = arguments[0] if len(arguments) == 2 else None
        return {"tag": _name(tag, "A notification tag"), "id": _int(arguments[-1], "id")}

    def notify(self, *arguments):
        """``notify(id, notification)`` and ``notify(tag, id, notification)``."""
        if not arguments or not isinstance(arguments[-1], Notification):
            raise TypeError("notify takes (id, notification) or (tag, id, notification)")
        key, notification = self._key(arguments[:-1], "notify"), arguments[-1]
        channel = self._channels().get(notification._channel)
        # Android 8 and later drop a notification without a channel or on a blocked one, and log it.
        if channel is None or channel._importance == NotificationManager.IMPORTANCE_NONE:
            return
        # "Not posting notification without small icon", Android's log says.
        if not notification._icon:
            return
        sound = channel._importance >= NotificationManager.IMPORTANCE_DEFAULT and channel._sound and not notification._silent
        _runtime().call("notifications.post", {**key, "title": notification._title, "text": notification._text,
                                               "subtitle": notification._sub, "group": notification._group, "sound": sound})

    def cancel(self, *arguments):
        """``cancel(id)`` and ``cancel(tag, id)``."""
        _runtime().call("notifications.cancel", self._key(arguments, "cancel"))

    def cancelAll(self):
        _runtime().call("notifications.cancel_all", {})


HOST_MEMBERS = {"android.content.Context": {"getApplicationInfo": _application_info}}

CLASSES = _l.register({
    "android.app.NotificationManager": NotificationManager,
    "android.app.NotificationChannel": NotificationChannel,
    "android.app.Notification": Notification,
    "android.app.Notification$Builder": Builder,
    "android.app.Notification$BigTextStyle": BigTextStyle,
    "android.app.PendingIntent": PendingIntent,
    "android.content.pm.ApplicationInfo": ApplicationInfo,
    "androidx.core.app.NotificationCompat": NotificationCompat,
    "androidx.core.app.NotificationCompat$Builder": CompatBuilder,
    "androidx.core.app.NotificationCompat$BigTextStyle": CompatBigTextStyle,
})
