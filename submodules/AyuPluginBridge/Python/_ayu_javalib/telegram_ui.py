"""Python-local ``org.telegram.ui`` classes that can be expressed over host classes and operations.

``LayoutHelper`` asks the host for ``LayoutParams`` it builds itself. ``LaunchActivity`` exposes
the visible screen's context and fragment. With ``telegram.screen`` the fragment classes become
real Python types: ``get_last_fragment()`` returns a ``ChatActivity``, ``DialogsActivity`` or
``ProfileActivity`` wrapping the host's fragment adapter (every member the adapter has still
works), and a fragment a plugin constructs can be presented through ``telegram.navigation.open``.
Views, cells and everything a plugin would patch with a method hook are not modelled.
"""
from __future__ import annotations

from . import requires, returns, unbox
from . import telegram_messenger as messenger
from . import telegram_tl as tl

PACKAGE = "org.telegram.ui."
_unsupported = tl._unsupported
_Java, _Meta = messenger._Java, messenger._Meta


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _client():
    import client_utils
    return client_utils


def _is_rtl():
    return bool(_runtime().jclass("org.telegram.messenger.LocaleController").getInstance().isRTL())


def _absolute_gravity(gravity, rtl):
    """``Gravity.getAbsoluteGravity``."""
    start, end, relative = 0x00800003, 0x00800005, 0x00800000
    if not gravity & relative:
        return gravity
    if gravity & start == start:
        gravity = (gravity & ~start) | (5 if rtl else 3)
    elif gravity & end == end:
        gravity = (gravity & ~end) | (3 if rtl else 5)
    return gravity & ~relative


def _number(value, what):
    value = unbox(value)
    if type(value) not in (int, float) or value != value or abs(value) > 100_000:
        raise TypeError(f"{what} must be a bounded number")
    return value


class LayoutHelper(_Java):
    """``LayoutHelper``: frame and linear layout params, built by the host in one call.

    Sizes and margins are Android dp (negative sizes are MATCH_PARENT/WRAP_CONTENT); the host
    converts them, applies gravity and resolves start/end margins for its layout direction.
    """
    __ayu_requires__ = ("ui.layout_params",)
    MATCH_PARENT, WRAP_CONTENT = -1, -2

    @staticmethod
    def _params(kind, width, height, weight=None, gravity=None, margins=None, relative=False, pixels=False):
        arguments = {"kind": kind, "width": _number(width, "width"), "height": _number(height, "height")}
        if weight is not None:
            arguments["weight"] = float(_number(weight, "weight"))
        gravity = unbox(gravity)
        if gravity is not None:
            if type(gravity) is not int:
                raise TypeError("gravity must be an integer")
            arguments["gravity"] = gravity
        if margins is not None:
            if len(margins) != 4:
                raise TypeError("Four margins are required")
            arguments["margins"] = [_number(item, "margin") for item in margins]
        if relative:
            arguments["relative"] = True
        if pixels:
            arguments["margins_in_pixels"] = True
        result = _runtime().call("ui.layout_params", arguments)
        from ayu_bridge import ProtocolError, RemoteObject
        expected = "android.widget." + ("FrameLayout" if kind == "frame" else "LinearLayout") + "$LayoutParams"
        if not isinstance(result, RemoteObject) or result._class_name != expected:
            raise ProtocolError("ui.layout_params must return a LayoutParams reference")
        return result

    @staticmethod
    def getAbsoluteGravityStart():
        return 5 if _is_rtl() else 3

    @staticmethod
    def getAbsoluteGravityEnd():
        return 3 if _is_rtl() else 5

    @staticmethod
    def createFrame(width, height, gravity=None, *margins):
        """``createFrame(width, height[, gravity[, left, top, right, bottom]])``."""
        if margins and len(margins) != 4:
            raise TypeError("createFrame takes 2, 3 or 7 arguments")
        return LayoutHelper._params("frame", width, height, None, gravity, margins or None)

    @staticmethod
    def createFrameMarginPx(width, height, gravity, leftMarginPx, topMarginPx, rightMarginPx, bottomMarginPx):
        return LayoutHelper._params("frame", width, height, None, gravity,
                                    (leftMarginPx, topMarginPx, rightMarginPx, bottomMarginPx), pixels=True)

    @staticmethod
    def createFrameMatchParent():
        return LayoutHelper._params("frame", -1, -1)

    @staticmethod
    def createFrameRelatively(width, height, gravity, *margins):
        if margins and len(margins) != 4:
            raise TypeError("createFrameRelatively takes 3 or 7 arguments")
        return LayoutHelper._params("frame", width, height, None, gravity, margins or None, relative=True)

    @staticmethod
    def createLinear(width, height, *rest):
        """Android's ``createLinear`` overloads: a ``float`` third argument is the weight, an ``int`` the gravity."""
        count, rest = len(rest), tuple(map(unbox, rest))
        weight = gravity = margins = None
        if count in (1, 5):
            weight, gravity = (rest[0], None) if type(rest[0]) is float else (None, rest[0])
            margins = rest[1:] or None
        elif count in (2, 6):
            weight, gravity, margins = rest[0], rest[1], rest[2:] or None
        elif count == 4:
            margins = rest
        elif count:
            raise TypeError("createLinear does not take that many arguments")
        return LayoutHelper._params("linear", width, height, weight, gravity, margins)

    @staticmethod
    def createLinearRelatively(width, height, gravity, *margins):
        """Android hands the absolute gravity to ``LayoutParams(width, height, weight)``: it is the weight."""
        if margins and len(margins) != 4:
            raise TypeError("createLinearRelatively takes 3 or 7 arguments")
        gravity = unbox(gravity)
        if type(gravity) is not int:
            raise TypeError("gravity must be an integer")
        return LayoutHelper._params("linear", width, height, float(_absolute_gravity(gravity, _is_rtl())), None,
                                    margins or None, relative=True)


class _LaunchMeta(_Meta):
    @property
    def instance(cls):
        """The activity context of the visible screen, as the host models an Android ``Context``."""
        fragment = _client().get_last_fragment()
        return None if fragment is None else fragment.getParentActivity()


class LaunchActivity(_Java, metaclass=_LaunchMeta):
    """``LaunchActivity``: ``instance`` and the last fragment of the visible screen."""
    __ayu_requires__ = ("client.call",)

    @staticmethod
    def getLastFragment():
        return _client().get_last_fragment()

    getSafeLastFragment = getLastFragment

    def onActivityResult(self, requestCode, resultCode, data):
        """The method behind the ``activity.result`` hook point (``_ayu_xposed``).

        The bridge raises the point with the result of a picker the plugin started; nothing else
        runs behind it, so a direct call only runs the plugin's own hooks.
        """
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.ACTIVITY_RESULT, self, [requestCode, resultCode, data])

    onActivityResult.__ayu_java_signature__ = (("int", "int", "android.content.Intent"), "void")

    # As for onActivityResult, explicit calls only fire this plugin's hooks.
    def onResume(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.ACTIVITY_EVENTS["RESUME"], self, [])

    def onPause(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.ACTIVITY_EVENTS["PAUSE"], self, [])

    def onStop(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.ACTIVITY_EVENTS["STOP"], self, [])

    onResume.__ayu_java_signature__ = onPause.__ayu_java_signature__ = onStop.__ayu_java_signature__ = ((), "void")


def _bundle_long(arguments, key):
    """A ``Bundle`` number by key (local or host ``Bundle``), 0 when absent."""
    if arguments is None:
        return 0
    if isinstance(arguments, dict):
        value = arguments.get(key, 0)
    else:
        value = arguments.getLong(key, 0) or arguments.getInt(key, 0)
    value = unbox(value)
    if type(value) is not int:
        raise TypeError(f"Bundle value {key} must be an integer")
    return value


class BaseFragment(_Java):
    """``BaseFragment``: the host's fragment adapter with a Python type, or a fragment to present.

    Replaces the host adapter and forwards every member it does not define to it.
    """
    __ayu_requires__ = ("client.call", "telegram.screen")
    __ayu_overrides_host__ = True
    _ayu_kind = None

    def __init__(self, args=None):
        values = self.__dict__
        values["arguments"], values["_host"], values["_info"] = args, None, None

    @classmethod
    def _ayu_current(cls):
        runtime = _runtime()
        info = runtime.call("telegram.screen", {})
        if info is None:
            return None
        if not isinstance(info, dict) or type(info.get("account")) is not int or not isinstance(info.get("kind"), str):
            from ayu_bridge import ProtocolError
            raise ProtocolError("Host returned an invalid screen description")
        host = runtime.call("client.call", {"name": "get_last_fragment", "args": [], "kwargs": {}})
        kind = {"chat": ChatActivity, "dialogs": DialogsActivity, "profile": ProfileActivity}.get(info["kind"], BaseFragment)
        fragment = object.__new__(kind)
        values = fragment.__dict__
        values["arguments"], values["_host"], values["_info"] = None, host, info
        return fragment

    def __getattr__(self, name):
        host = self.__dict__.get("_host")
        if host is None or name.startswith("_"):
            raise _unsupported(f"{type(self).__name__}.{name} is not available on a fragment that is not on screen")
        return getattr(host, name)

    def to_bridge(self):
        if self._host is None:
            raise _unsupported("A fragment that is not on screen cannot be passed to the host")
        return self._host

    def getArguments(self):
        return self.arguments

    @requires("ui.present")
    def showDialog(self, dialog):
        """Present an SDK dialog through its existing host adapter and preserve its listeners."""
        from .telegram_sheets import BottomSheet
        from ui.alert import _AlertDialog
        if not isinstance(dialog, (AlertDialog, PlatformAlertDialog, ProgressDialog, BottomSheet, _AlertDialog)):
            raise _unsupported("showDialog requires an SDK alert, progress dialog or bottom sheet")
        if self._host is None or self._host.getParentActivity() is None:
            raise _unsupported("showDialog requires a visible fragment")
        dialog.show()
        return dialog

    def getResourceProvider(self):
        """Android's base fragment has none; a chat's own theme (``ChatActivity.themeDelegate``) is not modelled."""
        return None

    def isSupportEdgeToEdge(self):
        """Every iOS screen lays out under the status bar and the home indicator (Android: a per-fragment constant)."""
        return True

    isSupportEdgeToEdge.__ayu_java_signature__ = ((), "boolean")

    def getCurrentAccount(self):
        if self._info is not None:
            return self._info["account"]
        return _client().get_selected_account()

    @returns("com.ayugram.bridge.AccountNotificationCenter")
    def getNotificationCenter(self):
        return _client().get_notification_center(self.getCurrentAccount())

    def getMessagesController(self):
        return _client().get_messages_controller(self.getCurrentAccount())

    def getUserConfig(self):
        return _client().get_user_config(self.getCurrentAccount())

    def getConnectionsManager(self):
        return _client().get_connections_manager(self.getCurrentAccount())

    def getSendMessagesHelper(self):
        return _client().get_send_messages_helper(self.getCurrentAccount())

    def getMessagesStorage(self):
        return _client().get_messages_storage(self.getCurrentAccount())

    def getAccountInstance(self):
        return _client().get_account_instance(self.getCurrentAccount())

    def presentFragment(self, fragment, *options):
        """Open a constructed chat/profile fragment or plugin settings; other fragments go to the host adapter."""
        target = getattr(fragment, "_ayu_present", None)
        if callable(target) and getattr(fragment, "_host", None) is None:
            target(self.getCurrentAccount())
            return True
        if self._host is None:
            raise _unsupported("presentFragment needs a fragment that is on screen")
        return self._host.presentFragment(fragment, *options)


class _Navigable(BaseFragment):
    __ayu_requires__ = ("client.call", "telegram.screen", "telegram.navigation.open", "telegram.peer")

    def _dialog(self):
        if self._info is not None:
            value = self._info.get("dialog_id", 0)
            if type(value) is not int:
                from ayu_bridge import ProtocolError
                raise ProtocolError("Host returned an invalid dialog id")
            return value
        user, chat = _bundle_long(self.arguments, "user_id"), _bundle_long(self.arguments, "chat_id")
        if _bundle_long(self.arguments, "enc_id"):
            raise _unsupported("Secret chats cannot be opened by a plugin")
        return user if user else -chat

    def getDialogId(self):
        return self._dialog()

    def _ayu_present(self, account):
        dialog_id = self._dialog()
        if dialog_id == 0:
            raise ValueError("The fragment has no user_id or chat_id argument")
        arguments = {"account": account, "dialog_id": dialog_id, "screen": self._ayu_kind}
        message_id = _bundle_long(self.arguments, "message_id")
        if message_id:
            arguments["message_id"] = message_id
        _runtime().call("telegram.navigation.open", arguments)


_CHAT_LIST = PACKAGE + "Components.RecyclerListView"


def _has_chat_list():
    caps = _runtime().capabilities or {}
    table = caps.get("members", {}).get(_CHAT_LIST)
    return (_CHAT_LIST in caps.get("classes", ()) and _CHAT_LIST in caps.get("local_classes", ())
            and (table is None or {"smoothScrollBy", "canScrollVertically"}.issubset(table["methods"])))


class RecyclerListView(_Java):
    """The app's history handle. Only ChatActivity can obtain one."""
    __ayu_requires__ = ("client.call", "telegram.screen", "java.invoke")
    __ayu_overrides_host__ = True

    def __init__(self, *args):
        raise _unsupported("Constructing a chat history list")

    def smoothScrollBy(self, dx, dy, interpolator=None, /):
        if messenger._int(dx, 32, "dx") != 0 or interpolator is not None:
            raise _unsupported("Chat history supports vertical scrolling with the default interpolator only")
        dy = messenger._int(dy, 32, "dy")
        if not -8192 <= dy <= 8192:
            raise ValueError("Chat scroll distance exceeds 8192 pixels")
        if self._host.smoothScrollBy(0, dy) is not None:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Invalid chat scroll response")

    def canScrollVertically(self, direction, /):
        direction = messenger._int(direction, 32, "direction")
        if not direction:
            raise ValueError("Chat scroll direction must be nonzero")
        result = self._host.canScrollVertically(direction)
        if type(result) is not bool:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Invalid chat scroll boundary")
        return result


class _ChatFields:
    # Reflection lists only the fields the running host can actually supply.
    def __iter__(self):
        yield "dialog_id"
        if _has_chat_list():
            yield "chatListView"

    def get(self, name):
        if name == "dialog_id":
            return ChatActivity._dialog
        if name == "chatListView" and name in self:
            return ChatActivity.getChatListView


class ChatActivity(_Navigable):
    """``ChatActivity``: the visible chat (dialog, topic, peers) or a chat to open."""
    _ayu_kind = "chat"
    MODE_DEFAULT, MODE_SCHEDULED, MODE_PINNED, MODE_SAVED = 0, 1, 2, 3
    MODE_QUICK_REPLIES, MODE_EDIT_BUSINESS_LINK, MODE_SEARCH, MODE_SUGGESTIONS, MODE_WELCOME_MESSAGES = 5, 6, 7, 8, 9
    # Android's ``private long dialog_id``: found by getDeclaredField only, read after setAccessible(true).
    __ayu_private_fields__ = _ChatFields()

    @returns(RecyclerListView)
    def getChatListView(self):
        from ayu_bridge import RemoteObject, ProtocolError
        runtime = _runtime()
        runtime.require()
        if (not isinstance(self, ChatActivity) or not isinstance(self._host, RemoteObject)
                or self._host._class_name != PACKAGE + "ActionBar.BaseFragment"
                or self._info is None or self._info.get("kind") != "chat" or not _has_chat_list()):
            raise _unsupported("Chat history needs a visible host chat")
        host = runtime.call("client.call", {"name": "get_chat_list_view", "args": [self._host], "kwargs": {
            "account": self.getCurrentAccount(), "dialog_id": self._dialog(),
            "topic_id": self.getTopicId(), "chat_mode": self.getChatMode(),
            **({"thread_id": self._info["thread_id"]} if "thread_id" in self._info else {})}})
        if not isinstance(host, RemoteObject) or host._class_name != _CHAT_LIST:
            raise ProtocolError("Host returned an invalid chat history handle")
        result = object.__new__(RecyclerListView)
        result._host = host
        return result

    getChatListView.__ayu_java_signature__ = ((), _CHAT_LIST)

    # As on LaunchActivity, an explicit call runs only the calling plugin's observers.
    def onResume(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.CHAT_EVENTS["onResume"], self, [])

    def onPause(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.CHAT_EVENTS["onPause"], self, [])

    def onBecomeFullyVisible(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.CHAT_EVENTS["onBecomeFullyVisible"], self, [])

    def onBecomeFullyHidden(self):
        import _ayu_xposed
        _ayu_xposed.fire(_ayu_xposed.CHAT_EVENTS["onBecomeFullyHidden"], self, [])

    onResume.__ayu_java_signature__ = onPause.__ayu_java_signature__ = ((), "void")
    onBecomeFullyVisible.__ayu_java_signature__ = onBecomeFullyHidden.__ayu_java_signature__ = ((), "void")

    @staticmethod
    def of(dialogId, messageId=None):
        messenger._int(dialogId, 64, "dialogId")
        arguments = {"user_id": dialogId} if dialogId >= 0 else {"chat_id": -dialogId}
        if messageId is not None:
            arguments["message_id"] = messenger._int(messageId, 32, "messageId")
        return ChatActivity(arguments)

    def getMessageContent(messageObject, previousUid, name):
        """The method behind the ``message.copy`` hook point (``_ayu_xposed``): a message's text for the clipboard."""
        import _ayu_xposed
        return _ayu_xposed.message_content(messageObject, previousUid, name)

    getMessageContent.__ayu_java_signature__ = (("org.telegram.messenger.MessageObject", "long", "boolean"), "java.lang.CharSequence")
    getMessageContent = staticmethod(getMessageContent)

    def _controller(self):
        return messenger.MessagesController._ayu_usable().getInstance(self.getCurrentAccount())

    def getCurrentUser(self):
        dialog_id = self._dialog()
        return self._controller().getUser(dialog_id) if dialog_id > 0 else None

    def getCurrentChat(self):
        dialog_id = self._dialog()
        return self._controller().getChat(-dialog_id) if dialog_id < 0 else None

    def _number(self, key):
        if self._info is None:
            return 0
        value = self._info.get(key, 0)
        if type(value) is not int:
            from ayu_bridge import ProtocolError
            raise ProtocolError("Host returned an invalid chat screen value")
        return value

    def getTopicId(self):
        return self._number("topic_id")

    def getThreadId(self):
        return self._number("thread_id") or self._number("topic_id")

    def getChatMode(self):
        return self._number("chat_mode")

    def isThreadChat(self):
        return self.getThreadId() != 0


class ProfileActivity(_Navigable):
    """``ProfileActivity``: the visible profile's dialog, or a profile to open."""
    _ayu_kind = "profile"

    def onResume(self):
        from _ayu_xposed_screens import fire_local
        fire_local("profile", "onResume", self)

    def onPause(self):
        from _ayu_xposed_screens import fire_local
        fire_local("profile", "onPause", self)

    def onBecomeFullyVisible(self):
        from _ayu_xposed_screens import fire_local
        fire_local("profile", "onBecomeFullyVisible", self)

    def onBecomeFullyHidden(self):
        from _ayu_xposed_screens import fire_local
        fire_local("profile", "onBecomeFullyHidden", self)

    onResume.__ayu_java_signature__ = onPause.__ayu_java_signature__ = ((), "void")
    onBecomeFullyVisible.__ayu_java_signature__ = onBecomeFullyHidden.__ayu_java_signature__ = ((), "void")


class DialogsActivity(BaseFragment):
    """``DialogsActivity``: the chat list as a fragment type; the dialog picker cannot be presented."""
    _ayu_kind = "dialogs"

    def onResume(self):
        from _ayu_xposed_screens import fire_local
        fire_local("dialogs", "onResume", self)

    def onPause(self):
        from _ayu_xposed_screens import fire_local
        fire_local("dialogs", "onPause", self)

    def onBecomeFullyVisible(self):
        from _ayu_xposed_screens import fire_local
        fire_local("dialogs", "onBecomeFullyVisible", self)

    def onBecomeFullyHidden(self):
        from _ayu_xposed_screens import fire_local
        fire_local("dialogs", "onBecomeFullyHidden", self)

    onResume.__ayu_java_signature__ = onPause.__ayu_java_signature__ = ((), "void")
    onBecomeFullyVisible.__ayu_java_signature__ = onBecomeFullyHidden.__ayu_java_signature__ = ((), "void")


class _ObservedScreen(BaseFragment):
    """A native controller's account snapshot, with no Android view or navigation handle."""

    def onResume(self):
        from _ayu_xposed_screens import fire_local
        fire_local(self._ayu_kind, "onResume", self)

    def onBecomeFullyVisible(self):
        from _ayu_xposed_screens import fire_local
        fire_local(self._ayu_kind, "onBecomeFullyVisible", self)

    def onPause(self):
        from _ayu_xposed_screens import fire_local
        fire_local(self._ayu_kind, "onPause", self)

    def onBecomeFullyHidden(self):
        from _ayu_xposed_screens import fire_local
        fire_local(self._ayu_kind, "onBecomeFullyHidden", self)

    def onFragmentDestroy(self):
        from _ayu_xposed_screens import fire_local
        fire_local(self._ayu_kind, "onFragmentDestroy", self)

    onResume.__ayu_java_signature__ = onBecomeFullyVisible.__ayu_java_signature__ = ((), "void")
    onPause.__ayu_java_signature__ = onBecomeFullyHidden.__ayu_java_signature__ = ((), "void")
    onFragmentDestroy.__ayu_java_signature__ = ((), "void")


class ContactsActivity(_ObservedScreen):
    _ayu_kind = "contacts"


class CallLogActivity(_ObservedScreen):
    _ayu_kind = "calls"


class InviteContactsActivity(_ObservedScreen):
    _ayu_kind = "invite_contacts"


class PrivacyUsersActivity(_ObservedScreen):
    """Only the native blocked-users screen maps to this observer class."""
    _ayu_kind = "blocked_users"


class SessionsActivity(_ObservedScreen):
    _ayu_kind = "sessions"


class DataSettingsActivity(_ObservedScreen):
    _ayu_kind = "data_settings"


class LanguageSelectActivity(_ObservedScreen):
    """Authenticated language settings; the authorization chooser is excluded."""
    _ayu_kind = "language"


class NotificationsSettingsActivity(_ObservedScreen):
    _ayu_kind = "notification_settings"


SCREEN_CLASSES = {"dialogs": DialogsActivity, "profile": ProfileActivity, "contacts": ContactsActivity,
                  "calls": CallLogActivity, "invite_contacts": InviteContactsActivity, "blocked_users": PrivacyUsersActivity,
                  "sessions": SessionsActivity, "data_settings": DataSettingsActivity, "language": LanguageSelectActivity,
                  "notification_settings": NotificationsSettingsActivity}

# Each allowlisted name needs its own receiver type for reflection and typed
# delivery. The five inherited methods share the same read-only snapshot API.
from _ayu_xposed_screens import CLASSES as _screen_names, METHODS_BY_KIND as _screen_methods

for _kind, _qualified_name in _screen_names.items():
    if _kind not in SCREEN_CLASSES:
        SCREEN_CLASSES[_kind] = type(_qualified_name.rsplit(".", 1)[1], (_ObservedScreen,),
                                     {"_ayu_kind": _kind, "__module__": __name__})
    # Declared reflection only sees descriptors on the concrete facade. Without
    # these, hook-only lookup defaults to static and invoke drops the receiver.
    if issubclass(SCREEN_CLASSES[_kind], _ObservedScreen):
        for _method in _screen_methods[_kind]:
            setattr(SCREEN_CLASSES[_kind], _method, vars(_ObservedScreen)[_method])


@requires("client.call", "telegram.screen")
def _activity_present_fragment(fragment, *options):
    """``LaunchActivity.presentFragment(fragment, ...)`` on the activity context: the screen on top presents it."""
    last = _client().get_last_fragment()
    return False if last is None else bool(last.presentFragment(fragment, *options))


def _mult_alpha(*args):
    """``Theme.multAlpha(color, multiply)``: the colour with its alpha scaled, as Android truncates and clamps it."""
    if len(args) != 2:
        raise TypeError("Theme.multAlpha takes (color, multiply)")
    color, multiply = args
    lang = messenger._l
    if not lang.is_int(color) or isinstance(multiply, bool) or not isinstance(multiply, (int, float)):
        raise TypeError("Theme.multAlpha takes (color, multiply)")
    color = lang.i32(color)
    if multiply == 1:
        return color
    scaled = lang.to_float32(((color >> 24) & 0xFF) * lang.to_float32(multiply))
    # Java's float-to-int cast: NaN is 0, the rest is truncated; then clamped to a byte.
    alpha = 0 if scaled != scaled else int(max(0.0, min(255.0, scaled)))
    return lang.i32((color & 0x00FFFFFF) | (alpha << 24))


def _dialog_listener(listener, method):
    """A Java dialog listener as a Python function: an implementation of ``method`` or, as Chaquopy converts one, a callable."""
    if listener is None:
        return None
    bound = getattr(listener, method, None)
    if callable(bound):
        return bound
    if callable(listener):
        return listener
    raise TypeError(f"Dialog listener must implement {method}")


def _unrendered(what):
    """A layout hint the host's dialog does not render: accepted, and logged once per plugin generation."""
    seen = messenger._l.scoped_store("dialog_hints")
    if what not in seen:
        seen[what] = True
        from android_utils import log
        log(f"AlertDialog: {what} is not rendered on iOS; the dialog keeps the host's layout.")


def _literal_style(arguments, index):
    """Whether literal constructor arguments name a progress style Android's ``AlertDialog`` has."""
    return len(arguments) <= index or arguments[index] is ... or arguments[index] in (0, 2, 3)


class AlertDialog(messenger._l.Object):
    """``org.telegram.ui.ActionBar.AlertDialog`` over the SDK's ``ui.alert`` presentation.

    The dialog is a description until ``show``; the host then presents one alert and answers
    ``isShowing``/``dismiss`` for it. Listeners receive this object as Android's ``dialog``.
    What ``ui.alert`` refuses is refused here the same way, and a red button is only logged. ``setTitle``
    and ``setMessage`` of the dialog redraw it on Android; for an alert on screen they raise
    ``UNSUPPORTED_API``. The other setters, the builder's included, only fill fields on Android too. The progress styles
    (``ALERT_TYPE_LOADING``, ``ALERT_TYPE_SPINNER``) are the host's button-less progress dialogs.
    Members the host alert has no counterpart for (button views, the window, top images,
    back-button listeners) are not defined.
    """
    __ayu_overrides_host__ = True
    __ayu_requires__ = ("ui.present",)
    ALERT_TYPE_MESSAGE, ALERT_TYPE_LOADING, ALERT_TYPE_SPINNER = 0, 2, 3
    BUTTON_POSITIVE, BUTTON_NEGATIVE, BUTTON_NEUTRAL, BUTTON_NEGATIVE_2 = -1, -2, -3, -4
    _BUTTONS = {-1: "positive_button", -2: "negative_button", -3: "neutral_button"}

    def __init__(self, context, progressStyle, resourcesProvider=None):
        from ui.alert import AlertDialogBuilder
        progressStyle = unbox(progressStyle)
        if type(progressStyle) is not int:
            raise TypeError("AlertDialog takes (Context, int progressStyle[, ResourcesProvider])")
        presenter = AlertDialogBuilder(context, progressStyle, resourcesProvider)
        # ``ui.alert`` applies the cancel switches to a created dialog only.
        presenter.create()
        presenter.set_on_dismiss_listener(self._dismissed)
        self._presenter = presenter
        self._pre_dismiss = self._on_dismiss = None
        self._can_cancel = True

    @staticmethod
    def __ayu_constructs__(arguments):
        """Static preflight: whether a construction with these literal arguments (``...`` for any other) can succeed."""
        return _literal_style(arguments, 1)

    def _dismissed(self, presenter):
        # Android runs the dialog's own listener inside dismiss() and the Dialog one after it.
        for listener in (self._pre_dismiss, self._on_dismiss):
            if listener is not None:
                listener(self)

    def _button(self, button, text, listener):
        key = self._BUTTONS.get(button)
        if key is None:
            raise tl._unsupported("AlertDialog has no host button for id " + repr(button))
        click = _dialog_listener(listener, "onClick")
        if text is None:
            # Android shows no button without a text.
            self._presenter._set(key, None)
        else:
            self._presenter._button(key, text, None if click is None else lambda presenter, which: click(self, which))

    def getContext(self):
        return self._presenter.get_context()

    def show(self):
        self._presenter.show()

    def dismiss(self):
        self._presenter.dismiss()

    def cancel(self):
        self._presenter.cancel()

    def setOnCancelListener(self, listener):
        cancel = _dialog_listener(listener, "onCancel")
        self._presenter.set_on_cancel_listener(None if cancel is None else lambda presenter: cancel(self))

    def setOnShowListener(self, listener):
        # Sent by the host when the dialog is on screen; only a dialog with a custom view reports it.
        shown = _dialog_listener(listener, "onShow")
        self._presenter.set_on_show_listener(None if shown is None else lambda presenter: shown(self))

    def setProgress(self, progress):
        self._presenter.set_progress(progress)

    def isShowing(self):
        return self._presenter.get_dialog().isShowing()

    def setTitle(self, text):
        self._presenter._live_change()
        self._presenter.set_title(text)

    def setMessage(self, text):
        self._presenter._live_change()
        self._presenter.set_message(text)

    def setMessageTextViewClickable(self, value):
        self._presenter.set_message_text_view_clickable(value)

    def setPositiveButton(self, text, listener):
        self._button(self.BUTTON_POSITIVE, text, listener)

    def setNegativeButton(self, text, listener):
        self._button(self.BUTTON_NEGATIVE, text, listener)

    def setNeutralButton(self, text, listener):
        self._button(self.BUTTON_NEUTRAL, text, listener)

    def setButton(self, type, text, listener):
        self._button(type, text, listener)

    def setOnDismissListener(self, listener):
        self._on_dismiss = _dialog_listener(listener, "onDismiss")

    def setCancelable(self, flag):
        self._presenter.set_cancelable(flag)

    def setCanceledOnTouchOutside(self, cancel):
        self._presenter.set_canceled_on_touch_outside(cancel)

    def setCanCancel(self, value):
        # Read by the spinner style's "stop loading?" prompt only.
        self._presenter._set_can_cancel(value)

    def redPositive(self):
        self._presenter.make_button_red(self.BUTTON_POSITIVE)

    def makeRed(self, button):
        self._presenter.make_button_red(button)


class _AlertDialogBuilder(messenger._l.Object):
    """``AlertDialog.Builder``: every setter fills the dialog it will return and answers the builder."""
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, *arguments):
        # Builder(Context), Builder(Context, ResourcesProvider), Builder(Context, int progressViewStyle, ResourcesProvider)
        style, provider = arguments if len(arguments) == 2 else (0, *arguments) if len(arguments) == 1 else (0, None)
        style = unbox(style)
        if len(arguments) > 2 or type(style) is not int or type(provider) in (bool, int, float, str):
            raise TypeError("AlertDialog.Builder takes (Context[, [int progressViewStyle,] ResourcesProvider])")
        self._dialog = AlertDialog(context, style, provider)

    @staticmethod
    def __ayu_constructs__(arguments):
        return len(arguments) != 3 or _literal_style(arguments, 1)

    def getContext(self):
        return self._dialog.getContext()

    def setTitle(self, title):
        # The builder only fills the dialog's field (``alertDialog.title = title``); the dialog's own setTitle redraws.
        self._dialog._presenter.set_title(title)
        return self

    def setMessage(self, message):
        self._dialog._presenter.set_message(message)
        return self

    def setMessageTextViewClickable(self, value):
        self._dialog.setMessageTextViewClickable(value)
        return self

    def setPositiveButton(self, text, listener):
        self._dialog.setPositiveButton(text, listener)
        return self

    def setNegativeButton(self, text, listener):
        self._dialog.setNegativeButton(text, listener)
        return self

    def setNeutralButton(self, text, listener):
        self._dialog.setNeutralButton(text, listener)
        return self

    def setButton(self, button, text, listener):
        self._dialog.setButton(button, text, listener)
        return self

    def setItems(self, items, *arguments):
        # setItems(CharSequence[], OnClickListener), setItems(CharSequence[], int[] icons, OnClickListener)
        if len(arguments) not in (1, 2):
            raise TypeError("AlertDialog.Builder.setItems takes (items, [icons,] listener)")
        dialog, click = self._dialog, _dialog_listener(arguments[-1], "onClick")
        dialog._presenter.set_items(items, None if click is None else lambda presenter, which: click(dialog, which),
                                    arguments[0] if len(arguments) == 2 else None)
        return self

    def setView(self, view, height=-2):
        self._dialog._presenter.set_view(view, height)
        return self

    def setOnDismissListener(self, listener):
        self._dialog.setOnDismissListener(listener)
        return self

    def setOnPreDismissListener(self, listener):
        self._dialog._pre_dismiss = _dialog_listener(listener, "onDismiss")
        return self

    def setDimEnabled(self, enabled):
        self._dialog._presenter.set_dim_enabled(enabled)
        return self

    def setDimAlpha(self, alpha):
        _unrendered("the dim amount")
        return self

    def setDialogButtonColorKey(self, key):
        self._dialog._presenter.set_dialog_button_color_key(key)
        return self

    def setBlurredBackground(self, blur):
        self._dialog._presenter.set_blurred_background(blur)
        return self

    def setTopAnimationIsNew(self, value):
        self._dialog._presenter.set_top_animation_is_new(value)
        return self

    def setCustomViewOffset(self, offset):
        _unrendered("the custom view offset")
        return self

    def forceVerticalButtons(self):
        _unrendered("the vertical button layout")
        return self

    def setWidth(self, width):
        _unrendered("the custom width")
        return self

    def makeCustomMaxHeight(self):
        _unrendered("the custom maximum height")
        return self

    def makeRed(self, button):
        self._dialog.makeRed(button)
        return self

    @returns(AlertDialog)
    def create(self):
        return self._dialog

    @returns(AlertDialog)
    def show(self):
        self._dialog.show()
        return self._dialog


def _platform_text(text):
    """A dialog text of the platform builder: Android also takes a string resource id, which nothing resolves here."""
    if type(unbox(text)) is int:
        raise tl._unsupported("Android string resources are not provided: pass the text itself")
    return text


class PlatformAlertDialog(messenger._l.Object):
    """``android.app.AlertDialog``: the platform's dialog over the host alert Telegram's ``AlertDialog`` shows.

    What the two classes share works the same way: title, message, the three buttons, cancelling, the
    dismiss, cancel and show listeners (they receive this object). The platform's own look, a theme
    included, is not rendered. Members the host alert has no counterpart for (``getButton``,
    ``getWindow``, ``getListView``, icons, a custom title, a view set after creation) are not defined.
    A dialog comes from its ``Builder``.
    """
    __ayu_requires__ = ("ui.present",)
    BUTTON_POSITIVE, BUTTON_NEGATIVE, BUTTON_NEUTRAL = -1, -2, -3

    def __init__(self, *args):
        raise tl._unsupported("android.app.AlertDialog comes from AlertDialog.Builder")

    @classmethod
    def _of(cls, context):
        dialog = object.__new__(cls)
        dialog._inner = AlertDialog(context, 0)
        return dialog

    def _listener(self, listener, method):
        call = _dialog_listener(listener, method)
        return None if call is None else lambda inner, *rest: call(self, *rest)

    def getContext(self):
        return self._inner.getContext()

    def show(self):
        self._inner.show()

    def dismiss(self):
        self._inner.dismiss()

    def cancel(self):
        self._inner.cancel()

    def isShowing(self):
        return self._inner.isShowing()

    def setTitle(self, title):
        self._inner.setTitle(_platform_text(title))

    def setMessage(self, message):
        self._inner.setMessage(_platform_text(message))

    def setButton(self, whichButton, text, listener):
        self._inner.setButton(whichButton, _platform_text(text), self._listener(listener, "onClick"))

    def setCancelable(self, flag):
        self._inner.setCancelable(flag)

    def setCanceledOnTouchOutside(self, cancel):
        self._inner.setCanceledOnTouchOutside(cancel)

    def setOnDismissListener(self, listener):
        self._inner.setOnDismissListener(self._listener(listener, "onDismiss"))

    def setOnCancelListener(self, listener):
        self._inner.setOnCancelListener(self._listener(listener, "onCancel"))

    def setOnShowListener(self, listener):
        self._inner.setOnShowListener(self._listener(listener, "onShow"))


class _PlatformAlertDialogBuilder(messenger._l.Object):
    """``android.app.AlertDialog.Builder``: ``Builder(Context[, int themeResId])``; a theme is accepted and not rendered."""
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, themeResId=0):
        if type(unbox(themeResId)) is not int:
            raise TypeError("AlertDialog.Builder takes (Context[, int themeResId])")
        if unbox(themeResId):
            _unrendered("the dialog theme")
        self._dialog = PlatformAlertDialog._of(context)
        self._presenter = self._dialog._inner._presenter

    def getContext(self):
        return self._dialog.getContext()

    def setTitle(self, title):
        self._presenter.set_title(_platform_text(title))
        return self

    def setMessage(self, message):
        self._presenter.set_message(_platform_text(message))
        return self

    def setPositiveButton(self, text, listener):
        self._dialog.setButton(-1, text, listener)
        return self

    def setNegativeButton(self, text, listener):
        self._dialog.setButton(-2, text, listener)
        return self

    def setNeutralButton(self, text, listener):
        self._dialog.setButton(-3, text, listener)
        return self

    def setItems(self, items, listener):
        if type(unbox(items)) is int:
            raise tl._unsupported("Android array resources are not provided: pass the items themselves")
        click = self._dialog._listener(listener, "onClick")
        self._presenter.set_items(items, None if click is None else lambda presenter, which: click(presenter, which))
        return self

    def setView(self, view):
        if type(unbox(view)) is int:
            raise tl._unsupported("Android layout resources are not provided: pass the view itself")
        self._presenter.set_view(view, -2)
        return self

    def setCancelable(self, cancelable):
        self._dialog.setCancelable(cancelable)
        return self

    def setOnCancelListener(self, listener):
        self._dialog.setOnCancelListener(listener)
        return self

    def setOnDismissListener(self, listener):
        self._dialog.setOnDismissListener(listener)
        return self

    @returns(PlatformAlertDialog)
    def create(self):
        return self._dialog

    @returns(PlatformAlertDialog)
    def show(self):
        dialog = self.create()
        dialog.show()
        return dialog


PlatformAlertDialog.Builder = _PlatformAlertDialogBuilder


class _OnButtonClickListener(messenger._l.Object):
    """``AlertDialog.OnButtonClickListener``: ``onClick(dialog, which)``."""

    def onClick(self, dialog, which):
        raise messenger._l.missing_member(type(self), "onClick")


class ProgressDialog(messenger._l.Object):
    """``android.app.ProgressDialog`` in its default ``STYLE_SPINNER``: a spinner beside a message.

    The message may change while the dialog is on screen. ``STYLE_HORIZONTAL`` and its members
    (``setProgressStyle``, ``setMax``, ``setProgress``, ...) have no host presentation and are not defined.
    """
    __ayu_requires__ = ("ui.present",)
    STYLE_SPINNER, STYLE_HORIZONTAL = 0, 1
    BUTTON_POSITIVE, BUTTON_NEGATIVE, BUTTON_NEUTRAL = -1, -2, -3
    _BUTTONS = AlertDialog._BUTTONS

    def __init__(self, context, theme=0):
        from ui.alert import IndeterminateDialog
        theme = unbox(theme)
        if type(theme) is not int:
            raise TypeError("ProgressDialog takes (Context[, int theme])")
        presenter = IndeterminateDialog(context)
        presenter.create()
        presenter.set_on_dismiss_listener(self._dismissed)
        self._presenter = presenter
        self._on_dismiss = None

    def _dismissed(self, presenter):
        if self._on_dismiss is not None:
            self._on_dismiss(self)

    def getContext(self):
        return self._presenter.get_context()

    def show(self):
        self._presenter.show()

    def dismiss(self):
        self._presenter.dismiss()

    def cancel(self):
        self._presenter.cancel()

    def isShowing(self):
        return self._presenter.get_dialog().isShowing()

    def setTitle(self, text):
        self._presenter._live_change()
        self._presenter.set_title(text)

    def setMessage(self, text):
        self._presenter.set_message(text)

    def setButton(self, whichButton, text, listener):
        AlertDialog._button(self, whichButton, text, listener)

    def setOnCancelListener(self, listener):
        cancel = _dialog_listener(listener, "onCancel")
        self._presenter.set_on_cancel_listener(None if cancel is None else lambda presenter: cancel(self))

    def setOnDismissListener(self, listener):
        self._on_dismiss = _dialog_listener(listener, "onDismiss")

    def setCancelable(self, flag):
        self._presenter.set_cancelable(flag)

    def setCanceledOnTouchOutside(self, cancel):
        self._presenter.set_canceled_on_touch_outside(cancel)


class VisibleReaction(messenger._l.Object):
    """``ReactionsLayoutInBubble.VisibleReaction``: a reaction as the chat screen handles it (an emoji, a custom emoji or a star).

    The fields and the conversions are Android's. ``flatten``, ``toCharSequence`` and the text of a
    custom emoji need the document cache of the animated-emoji views and are not defined.
    """

    def __init__(self):
        self.isStar = self.isEffect = self.premium = self.sticker = False
        self.effectId = self.documentId = self.hash = 0
        self.emojicon = None

    @staticmethod
    def _hash(text):
        return tl._signed(messenger._java_hash(text), 32)

    @staticmethod
    def asStar():
        reaction = VisibleReaction()
        reaction.isStar = True
        return reaction

    @staticmethod
    def fromTL(value):
        reaction = VisibleReaction()
        if isinstance(value, tl.TLRPC.TL_availableEffect):
            reaction.isEffect, reaction.effectId, reaction.hash = True, value.id, value.id
            reaction.sticker, reaction.documentId = value.effect_animation_id == 0, value.effect_sticker_id
            reaction.premium, reaction.emojicon = value.premium_required, value.emoticon
        elif isinstance(value, tl.TLRPC.TL_reactionPaid):
            reaction.isStar = True
        elif isinstance(value, tl.TLRPC.TL_reactionEmoji):
            reaction.emojicon = value.emoticon
            reaction.hash = VisibleReaction._hash(value.emoticon)
        elif isinstance(value, tl.TLRPC.TL_reactionCustomEmoji):
            reaction.documentId = reaction.hash = value.document_id
        elif value is not None and not isinstance(value, tl.TLRPC.Reaction):
            raise TypeError("VisibleReaction.fromTL takes a TLRPC.Reaction or a TL_availableEffect")
        return reaction

    @staticmethod
    def fromEmojicon(value):
        """``fromEmojicon(TL_availableReaction | String)``; a string ``animated_<id>`` names a custom emoji."""
        if isinstance(value, tl.TLRPC.TL_availableReaction):
            value = value.reaction
        elif value is None:
            value = ""
        if not isinstance(value, str):
            raise TypeError("VisibleReaction.fromEmojicon takes a String or a TL_availableReaction")
        reaction = VisibleReaction()
        if value.startswith("animated_"):
            try:
                reaction.documentId = reaction.hash = messenger._l.Long.parseLong(value[9:])
                return reaction
            except Exception:
                pass
        reaction.emojicon, reaction.hash = value, VisibleReaction._hash(value)
        return reaction

    @staticmethod
    def fromCustomEmoji(documentId):
        reaction = VisibleReaction()
        reaction.documentId = reaction.hash = messenger._int(documentId, 64, "documentId")
        return reaction

    def toTLReaction(self):
        if self.isStar:
            return tl.TLRPC.TL_reactionPaid()
        if self.emojicon is not None:
            result = tl.TLRPC.TL_reactionEmoji()
            result.emoticon = self.emojicon
            return result
        result = tl.TLRPC.TL_reactionCustomEmoji()
        result.document_id = self.documentId
        return result

    def isSame(self, reaction):
        if isinstance(reaction, tl.TLRPC.TL_reactionEmoji):
            return reaction.emoticon == self.emojicon
        if isinstance(reaction, tl.TLRPC.TL_reactionCustomEmoji):
            return reaction.document_id == self.documentId
        return False

    def __eq__(self, other):
        return type(other) is VisibleReaction and other.documentId == self.documentId and other.emojicon == self.emojicon

    def __hash__(self):
        return self.hashCode()

    def hashCode(self):
        """``Objects.hash(emojicon, documentId)``."""
        text = 0 if self.emojicon is None else messenger._java_hash(self.emojicon)
        number = (self.documentId ^ (self.documentId >> 32)) & 0xFFFFFFFF
        return tl._signed((31 * (31 + text) + number) & 0xFFFFFFFF, 32)

    def toString(self):
        if self.emojicon:
            return self.emojicon
        if self.documentId != 0:
            raise _unsupported("VisibleReaction.toString of a custom emoji reads the animated-emoji document cache")
        return "VisibleReaction{0, " + ("null" if self.emojicon is None else self.emojicon) + "}"


class ReactionsLayoutInBubble(messenger._l.Object):
    """``ReactionsLayoutInBubble``: only its nested ``VisibleReaction``; the view that draws a message's reactions is not modelled."""
    VisibleReaction = VisibleReaction

    def __init__(self, *args):
        raise _unsupported("ReactionsLayoutInBubble is a view of the Android chat screen")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False


class VoIPHelper(messenger._l.Object):
    """``Components.voip.VoIPHelper``: a name for hook targets only (``_ayu_xposed``); a plugin cannot place a call."""

    def __init__(self, *args):
        raise _unsupported("VoIPHelper has no instances")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False


class ArticleViewerWindowView(messenger._l.Object):
    """``ArticleViewer$WindowView``: a name for hook targets only (``_ayu_xposed``); the browser's window is not modelled."""

    def __init__(self, *args):
        raise _unsupported("ArticleViewer.WindowView is a view of the Android browser")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False


class ChatMessageCell(messenger._l.Object):
    """``ChatMessageCell``: a name for hook targets only (``_ayu_xposed``); the view that draws a message is not modelled."""

    def __init__(self, *args):
        raise _unsupported("ChatMessageCell is a view of the Android chat screen")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False


class RadioColorCell(messenger._l.Object):
    """``RadioColorCell``: a 50-high row with a radio mark and one line of text, composed of host views.

    Laid out as Android's cell (mark 22 from the start edge 18 and top 14, text at 51/13, 21 to the end,
    mirrored for a right-to-left language). The object stands for its host ``FrameLayout`` wherever a
    view is passed, so a parent's ``getChildAt`` and a click listener give that frame. The check is not
    animated and the second text line (``setTextAndText2AndValue``) is not built.
    """
    __ayu_requires__ = ("ui.layout_params",)
    heightDp = 50

    def __init__(self, context, resourcesProvider=None):
        if resourcesProvider is not None:
            raise _unsupported("RadioColorCell with a Theme.ResourcesProvider")
        runtime = _runtime()
        view, text_view = runtime.jclass("android.view.View"), runtime.jclass("android.widget.TextView")
        start = 5 if _is_rtl() else 3
        colors = self._theme()
        self._context, self._start, self._checked = context, start, False
        self._colors = [colors.get("ring", 0xFFB3B3B3 - (1 << 32)), colors.get("checked", 0xFF3A95D5 - (1 << 32))]
        self._frame = runtime.jclass("android.widget.FrameLayout")(context)
        self._frame.setMinimumHeight(self.heightDp)
        self._ring, self._dot = view(context), view(context)
        self._frame.addView(self._ring)
        self._frame.addView(self._dot, self._at(10, 10, 24, 20))
        self._text = text_view(context)
        self._text.setTextSize(1, 16)
        self._text.setSingleLine(True)
        self._text.setGravity(start | 16)
        if "text" in colors:
            self._text.setTextColor(colors["text"])
        self._frame.addView(self._text, LayoutHelper.createFrame(-2, -2, start | 48, *((21, 13, 51, 0) if start == 5 else (51, 13, 21, 0))))
        self._draw()

    @staticmethod
    def _theme():
        from ayu_bridge import BridgeError
        found = {}
        try:
            theme = _runtime().jclass(PACKAGE + "ActionBar.Theme")
            for name, key in (("ring", "key_dialogRadioBackground"), ("checked", "key_dialogRadioBackgroundChecked"),
                              ("text", "key_dialogTextBlack")):
                color = theme.getColor(getattr(theme, key))
                if messenger._l.is_int(color):
                    found[name] = messenger._l.i32(color)
        except (BridgeError, AttributeError):
            pass
        return found

    def _at(self, width, height, start, top):
        margins = (0, top, start, 0) if self._start == 5 else (start, top, 0, 0)
        return LayoutHelper.createFrame(width, height, self._start | 48, *margins)

    def _oval(self, fill, stroke=None):
        drawable = _runtime().jclass("android.graphics.drawable.GradientDrawable")()
        drawable.setShape(1)
        drawable.setColor(fill)
        if stroke is not None:
            drawable.setStroke(2, stroke)
        return drawable

    def _draw(self):
        # Android's RadioButton of size 20: a ring of radius 9 (8 when checked) two wide, and a dot of radius 5.
        size = 18 if self._checked else 20
        inset = (22 - size) // 2
        self._ring.setLayoutParams(self._at(size, size, 18 + inset, 14 + inset))
        self._ring.setBackground(self._oval(0, self._colors[1 if self._checked else 0]))
        self._dot.setBackground(self._oval(self._colors[1]))
        self._dot.setVisibility(0 if self._checked else 4)

    def to_bridge(self):
        return self._frame

    def setCheckColor(self, color1, color2):
        color1, color2 = unbox(color1), unbox(color2)
        if not messenger._l.is_int(color1) or not messenger._l.is_int(color2):
            raise TypeError("setCheckColor takes two colours")
        self._colors = [messenger._l.i32(color1), messenger._l.i32(color2)]
        self._draw()

    def setTextAndValue(self, text, checked):
        self._text.setText(text)
        self.setChecked(checked, False)

    def setChecked(self, checked, animated=False):
        checked = bool(unbox(checked))
        if checked != self._checked:
            self._checked = checked
            self._draw()

    def isChecked(self):
        return self._checked


def _cell_view_member(name):
    def member(self, *arguments):
        return getattr(self._frame, name)(*arguments)
    member.__name__ = name
    return member


for _name in ("setPadding", "setBackground", "setBackgroundColor", "setBackgroundDrawable", "setOnClickListener",
              "setOnLongClickListener", "setTag", "getTag", "setLayoutParams", "getLayoutParams", "setVisibility",
              "getVisibility", "setEnabled", "isEnabled", "setAlpha", "setClickable", "getContext", "getParent",
              "requestLayout", "invalidate", "setId", "getId", "setMinimumHeight"):
    setattr(RadioColorCell, _name, _cell_view_member(_name))
del _name


def _theme_color(key):
    """A colour of the application's theme, or ``None`` where the host serves none."""
    from ayu_bridge import BridgeError
    try:
        theme = _runtime().jclass(PACKAGE + "ActionBar.Theme")
        color = theme.getColor(getattr(theme, key))
    except (BridgeError, AttributeError):
        return None
    return messenger._l.i32(color) if messenger._l.is_int(color) else None


class TextDetailSettingsCell(messenger._l.Object):
    """``TextDetailSettingsCell``: a title over a detail line, composed of host views.

    Laid out as Android's cell: the title (16, one line) at 21/10, the detail (13) at 21/35, 21 to the end,
    mirrored for a right-to-left language; 64 high, one more with a divider, which starts 20 from the start edge.
    ``setMultilineDetail(True)`` lets the detail wrap and the cell grow to it, with 12 below. The object stands
    for its host ``FrameLayout`` wherever a view is passed. The icon (``setTextAndValueAndIcon``) is not built,
    and the divider is one unit thick where Android draws one pixel.
    """
    __ayu_requires__ = ("ui.layout_params",)

    def __init__(self, context):
        runtime = _runtime()
        text_view = runtime.jclass("android.widget.TextView")
        start = 5 if _is_rtl() else 3
        self._context, self._start, self._multiline, self._divided = context, start, False, False
        self._frame = runtime.jclass("android.widget.FrameLayout")(context)
        self._text = text_view(context)
        self._text.setTextSize(1, 16)
        self._text.setSingleLine(True)
        self._text.setGravity(start | 16)
        self._value = text_view(context)
        self._value.setTextSize(1, 13)
        self._value.setGravity(start)
        self._value.setSingleLine(True)
        for view, key in ((self._text, "key_windowBackgroundWhiteBlackText"), (self._value, "key_windowBackgroundWhiteGrayText2")):
            color = _theme_color(key)
            if color is not None:
                view.setTextColor(color)
        self._frame.addView(self._text, LayoutHelper.createFrame(-2, -2, start | 48, 21, 10, 21, 0))
        self._frame.addView(self._value, LayoutHelper.createFrame(-2, -2, start | 48, 21, 35, 21, 0))
        self._line = runtime.jclass("android.view.View")(context)
        divider = _theme_color("key_divider")
        self._line.setBackgroundColor(divider if divider is not None else 0x1F000000)
        self._line.setVisibility(8)
        self._frame.addView(self._line, LayoutHelper.createFrame(-1, 1, start | 80, *((0, 0, 20, 0) if start == 5 else (20, 0, 0, 0))))
        self._measure()

    def _measure(self):
        # onMeasure: exactly 64 (+1 with a divider) for one detail line, the height of the content otherwise.
        self._frame.setMinimumHeight(0 if self._multiline else 64 + (1 if self._divided else 0))

    def to_bridge(self):
        return self._frame

    def getTextView(self):
        return self._text

    def getValueTextView(self):
        return self._value

    def setMultilineDetail(self, value):
        self._multiline = bool(unbox(value))
        self._value.setSingleLine(not self._multiline)
        self._value.setPadding(0, 0, 0, 12 if self._multiline else 0)
        self._measure()

    def setTextAndValue(self, text, value, divider):
        self._text.setText(text)
        self._value.setText(value)
        self._divided = bool(unbox(divider))
        self._line.setVisibility(0 if self._divided else 8)
        self._measure()

    # Android replaces emoji by images in the title; the host's text draws them itself.
    setTextWithEmojiAnd21Value = setTextAndValue

    def setValue(self, value):
        self._value.setText(value)


for _name in ("setPadding", "setBackground", "setBackgroundColor", "setBackgroundDrawable", "setOnClickListener",
              "setOnLongClickListener", "setTag", "getTag", "setLayoutParams", "getLayoutParams", "setVisibility",
              "getVisibility", "setEnabled", "isEnabled", "setAlpha", "setClickable", "getContext", "getParent",
              "requestLayout", "invalidate", "setId", "getId"):
    setattr(TextDetailSettingsCell, _name, _cell_view_member(_name))
del _name


def _next_view_id():
    """``View.generateViewId()``: ids from 1 that no ``setId`` of this bridge hands out by itself."""
    store = messenger._l.scoped_store("view_ids")
    store["next"] = store.get("next", 0) + 1
    return store["next"]


class RadioButton(messenger._l.Object):
    """``android.widget.RadioButton``: a round mark and a text in one row, composed of host views.

    The object stands for its host row wherever a view is passed. A tap checks it (a checked radio button is
    not unchecked by a tap, as on Android), then runs the click listener. The mark is Android's 20 unit ring with
    a 10 unit dot in a 32 unit box, in the theme's radio colours; the check is not animated and
    ``setButtonTintList``/``setButtonDrawable`` are not defined.
    """
    __ayu_requires__ = ("ui.layout_params",)

    def __init__(self, context):
        runtime = _runtime()
        view, frame = runtime.jclass("android.view.View"), runtime.jclass("android.widget.FrameLayout")
        colors = RadioColorCell._theme()
        self._colors = [colors.get("ring", 0xFFB3B3B3 - (1 << 32)), colors.get("checked", 0xFF3A95D5 - (1 << 32))]
        self._context, self._id, self._checked, self._enabled, self._broadcasting = context, -1, False, True, False
        self._on_checked = self._on_click = self._group = None
        self._frame = runtime.jclass("android.widget.LinearLayout")(context)
        self._frame.setOrientation(0)
        self._frame.setGravity(16)
        mark = frame(context)
        self._ring, self._dot = view(context), view(context)
        mark.addView(self._ring, LayoutHelper.createFrame(20, 20, 17))
        mark.addView(self._dot, LayoutHelper.createFrame(10, 10, 17))
        self._frame.addView(mark, LayoutHelper.createLinear(32, 32))
        self._text = runtime.jclass("android.widget.TextView")(context)
        if "text" in colors:
            self._text.setTextColor(colors["text"])
        self._frame.addView(self._text, LayoutHelper.createLinear(-2, -2))
        self._frame.setOnClickListener(self._tapped)
        self._draw()

    def _draw(self):
        self._ring.setBackground(RadioColorCell._oval(self, 0, self._colors[1 if self._checked else 0]))
        self._dot.setBackground(RadioColorCell._oval(self, self._colors[1]))
        self._dot.setVisibility(0 if self._checked else 4)

    def _tapped(self, view=None):
        if self._enabled:
            self.performClick()

    def to_bridge(self):
        return self._frame

    def getContext(self):
        return self._context

    def setId(self, id):
        id = unbox(id)
        if not messenger._l.is_int(id):
            raise TypeError("setId takes an int")
        self._id = messenger._l.i32(id)
        self._frame.setId(self._id)

    def getId(self):
        return self._id

    def setChecked(self, checked):
        checked = bool(unbox(checked))
        if checked == self._checked:
            return
        self._checked = checked
        self._draw()
        # CompoundButton: no listener runs for a change made inside a listener of the same button.
        if self._broadcasting:
            return
        self._broadcasting = True
        try:
            if self._on_checked is not None:
                self._on_checked(self, checked)
            if self._group is not None:
                self._group._child_changed(self, checked)
        finally:
            self._broadcasting = False

    def isChecked(self):
        return self._checked

    def toggle(self):
        # RadioButton.toggle: the user cannot uncheck a checked radio button.
        if not self._checked:
            self.setChecked(True)

    def performClick(self):
        self.toggle()
        if self._on_click is None:
            return False
        self._on_click(self)
        return True

    def setOnCheckedChangeListener(self, listener):
        self._on_checked = _dialog_listener(listener, "onCheckedChanged")

    def setOnClickListener(self, listener):
        self._on_click = _dialog_listener(listener, "onClick")

    def setEnabled(self, enabled):
        self._enabled = bool(unbox(enabled))
        self._frame.setEnabled(self._enabled)
        self._frame.setAlpha(1.0 if self._enabled else 0.5)

    def isEnabled(self):
        return self._enabled


def _radio_text_member(name):
    def member(self, *arguments):
        return getattr(self._text, name)(*arguments)
    member.__name__ = name
    return member


for _name in ("setText", "getText", "setTextSize", "setTextColor", "setTypeface", "setSingleLine", "setMaxLines", "setEllipsize"):
    setattr(RadioButton, _name, _radio_text_member(_name))
for _name in ("setPadding", "setBackground", "setBackgroundColor", "setBackgroundDrawable", "setTag", "getTag", "setLayoutParams",
              "getLayoutParams", "setVisibility", "getVisibility", "setAlpha", "getParent", "requestLayout", "invalidate",
              "setMinimumHeight"):
    setattr(RadioButton, _name, _cell_view_member(_name))
del _name


class RadioGroup(messenger._l.Object):
    """``android.widget.RadioGroup``: a host ``LinearLayout`` (vertical by default) that keeps one ``RadioButton`` checked.

    Follows Android's ``RadioGroup``: a radio button added without an id gets a generated one, a checked one added
    replaces the selection, ``check``/``clearCheck`` and a tap uncheck the previous button, and the listener hears
    ``onCheckedChanged(group, checkedId)`` after every one of them (-1 for none). Only buttons added through
    ``addView`` of this object take part; the object stands for its host layout wherever a view is passed.
    """
    __ayu_requires__ = ("ui.layout_params",)
    HORIZONTAL, VERTICAL = 0, 1

    def __init__(self, context):
        self._context, self._checked_id, self._protect, self._on_checked = context, -1, False, None
        self._children = []
        self._frame = _runtime().jclass("android.widget.LinearLayout")(context)
        self._frame.setOrientation(1)

    def to_bridge(self):
        return self._frame

    def getContext(self):
        return self._context

    def _button(self, id):
        # findViewById: the first radio button of the group with the id.
        for child in self._children:
            if isinstance(child, RadioButton) and child._id == id:
                return child
        return None

    def _set_state(self, id, checked):
        button = self._button(id)
        if button is not None:
            button.setChecked(checked)

    def _set_checked_id(self, id):
        self._checked_id = id
        if self._on_checked is not None:
            self._on_checked(self, id)

    def _child_changed(self, button, checked):
        # RadioGroup.CheckedStateTracker.
        if self._protect:
            return
        self._protect = True
        try:
            if self._checked_id != -1:
                self._set_state(self._checked_id, False)
        finally:
            self._protect = False
        self._set_checked_id(button._id)

    def addView(self, child, *rest):
        index = unbox(rest[0]) if rest and messenger._l.is_int(unbox(rest[0])) else -1
        if isinstance(child, RadioButton) and child._checked:
            # RadioGroup.addView: before the child is added, with the id it has then (-1 without one).
            self._protect = True
            try:
                if self._checked_id != -1:
                    self._set_state(self._checked_id, False)
            finally:
                self._protect = False
            self._set_checked_id(child._id)
        self._frame.addView(child, *rest)
        if index < 0 or index > len(self._children):
            self._children.append(child)
        else:
            self._children.insert(index, child)
        if isinstance(child, RadioButton):
            # onChildViewAdded: an id is generated for a button without one.
            if child._id == -1:
                child.setId(_next_view_id())
            child._group = self

    def removeView(self, child):
        self._frame.removeView(child)
        if child in self._children:
            self._children.remove(child)
            if isinstance(child, RadioButton):
                child._group = None

    def removeAllViews(self):
        self._frame.removeAllViews()
        for child in self._children:
            if isinstance(child, RadioButton):
                child._group = None
        self._children = []

    def getChildCount(self):
        return len(self._children)

    def getChildAt(self, index):
        index = unbox(index)
        return self._children[index] if messenger._l.is_int(index) and 0 <= index < len(self._children) else None

    def check(self, id):
        id = unbox(id)
        if not messenger._l.is_int(id):
            raise TypeError("RadioGroup.check takes an id")
        if id != -1 and id == self._checked_id:
            return
        # AOSP's check() does not set mProtectFromCheckedChange: each button reports its own change to the group
        # on the way, so the listener hears the id that lost the check, the new id, and the new id again.
        if self._checked_id != -1:
            self._set_state(self._checked_id, False)
        if id != -1:
            self._set_state(id, True)
        self._set_checked_id(id)

    def clearCheck(self):
        self.check(-1)

    def getCheckedRadioButtonId(self):
        return self._checked_id

    def setOnCheckedChangeListener(self, listener):
        self._on_checked = _dialog_listener(listener, "onCheckedChanged")


for _name in ("setOrientation", "getOrientation", "setGravity", "setPadding", "setBackground", "setBackgroundColor",
              "setBackgroundDrawable", "setTag", "getTag", "setLayoutParams", "getLayoutParams", "setVisibility", "getVisibility",
              "setEnabled", "isEnabled", "setAlpha", "getParent", "requestLayout", "invalidate", "setId", "getId", "setMinimumHeight"):
    setattr(RadioGroup, _name, _cell_view_member(_name))
del _name


AlertDialog.Builder = _AlertDialogBuilder
AlertDialog.OnButtonClickListener = _OnButtonClickListener

# Pure functions of host classes.
class _BulletinText(messenger._l.Object):
    """``Bulletin$LottieLayout.textView``: the bulletin's text, live while it is shown."""

    def __init__(self, layout):
        self._layout, self._text = layout, ""

    def setText(self, text):
        self._text = "" if text is None else str(text)
        bulletin = self._layout._bulletin
        if bulletin is not None:
            bulletin._retitle()

    def getText(self):
        return self._text

    def getCurrentTextColor(self):
        return -1   # the host draws bulletin text white (Android: ``key_undo_infoColor``)


class _BulletinImage(messenger._l.Object):
    """``Bulletin$LottieLayout.imageView``: only whether the icon is shown."""

    def __init__(self):
        self._visibility = 0

    def setVisibility(self, visibility):
        visibility = unbox(visibility)
        if visibility not in (0, 4, 8):
            raise ValueError("visibility is VISIBLE, INVISIBLE or GONE")
        self._visibility = visibility

    def getVisibility(self):
        return self._visibility


class RadialProgressView(messenger._l.Object):
    """``RadialProgressView`` as the spinner of a bulletin (``Bulletin$LottieLayout.addView``).

    The host draws its own white spinner in the icon's place: size, stroke and colour are kept and not
    applied. It is not a host view, so a host layout refuses it.
    """
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, resourcesProvider=None):
        self._size, self._stroke, self._color = 40, 3.0, -1

    def setSize(self, value):
        self._size = unbox(value)

    def setStrokeWidth(self, value):
        self._stroke = unbox(value)

    def setProgressColor(self, color):
        self._color = unbox(color)


class _UndoButton(messenger._l.Object):
    """``Bulletin$UndoButton(context, text[, resourcesProvider])``: the bulletin's one button.

    Its title is "Undo" until ``setText``; tapping it runs the undo action and hides the bulletin. The
    icon-only button (``text`` false) and ``setDelayedAction`` are not built.
    """
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, text, *rest):
        if len(rest) > 2:
            raise TypeError("UndoButton(context, text[, textAndIcon][, resourcesProvider])")
        if unbox(text) is not True:
            raise _unsupported("Bulletin$UndoButton without a text (the icon-only button)")
        self._text, self._action = "Undo", None

    def setText(self, text):
        if text is None or not str(text):
            raise ValueError("The button needs a text")
        self._text = str(text)
        return self

    def setUndoAction(self, runnable):
        if runnable is not None and not callable(getattr(runnable, "run", runnable)):
            raise TypeError("setUndoAction takes a Runnable")
        self._action = runnable
        return self

    def _run(self):
        action = self._action
        if action is not None:
            getattr(action, "run", action)()


class _LottieLayout(messenger._l.Object):
    """``Bulletin$LottieLayout(context, resourcesProvider)``: what a bulletin shows, described for the host.

    ``textView.setText`` (live once shown), ``setAnimation(resId, …)`` (the host's still icon of that
    resource, as ``BulletinHelper``), ``setButton(Bulletin$UndoButton)`` and ``addView(RadialProgressView,
    params)``: a spinner drawn in the icon's place wherever the params put it, shown when the icon is
    absent or hidden (``imageView.setVisibility``). Other children are refused.
    """
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, resourcesProvider=None, *colors):
        self.textView, self.imageView = _BulletinText(self), _BulletinImage()
        self._icon = self._spinner = self._button = self._bulletin = None

    def setAnimation(self, resId, *layers):
        from ui.bulletin import BulletinHelper
        self._icon = BulletinHelper._icon(resId)

    def setButton(self, button):
        if button is not None and not isinstance(button, _UndoButton):
            raise _unsupported("A bulletin button that is not a Bulletin$UndoButton")
        self._button = button

    def getButton(self):
        return self._button

    def addView(self, child, *rest):
        if not isinstance(child, RadialProgressView):
            raise _unsupported("Bulletin$LottieLayout.addView of anything but a RadialProgressView")
        self._spinner = child


class _MadeBulletin(messenger._l.Object):
    """What ``Bulletin.make(fragment, layout, duration)`` returns: ``show``, ``hide``, ``setDuration``, ``getLayout``.

    Shown through ``ui.present`` under a name of its own, so ``hide()`` and a later ``textView.setText``
    reach it; both do nothing once it is gone, and ``show()`` of a bulletin that is still up does nothing,
    as on Android. The plugin's next bulletin replaces it. ``isShowing`` is not provided.
    """
    MAX_DURATION = 3_600_000

    def __init__(self, fragment, layout, duration):
        import uuid
        self._fragment, self._layout, self._id = fragment, layout, str(uuid.uuid4())
        self._presented, self._callback = False, None
        self.setDuration(duration)

    def setDuration(self, duration):
        duration = unbox(duration)
        if not messenger._l.is_int(duration):
            raise TypeError("A bulletin duration is an int")
        if not 1 <= duration <= self.MAX_DURATION:
            raise _unsupported("A bulletin duration outside 1 ms to 1 hour")
        self._duration = duration
        return self

    def getLayout(self):
        return self._layout

    def _forget(self):
        reference, self._callback = self._callback, None
        if reference is not None:
            _runtime().require().callbacks.pop(reference.callback_id, None)

    def show(self, *top):
        from ayu_bridge import BridgeError
        layout, runtime = self._layout, _runtime()
        text = layout.textView._text
        if not text:
            raise _unsupported("A bulletin without a text")
        config = {"style": "simple", "text": text, "id": self._id, "duration_ms": self._duration}
        spinner = layout._spinner is not None and (layout._icon is None or layout.imageView._visibility != 0)
        if spinner:
            config["progress"] = True
        elif layout._icon is not None and layout.imageView._visibility == 0:
            config["icon"] = layout._icon
        if self._fragment is not None:
            config["fragment"] = self._fragment
        button, previous = layout._button, self._callback
        reference = runtime.callback(button._run, once=True) if button is not None else None
        if reference is not None:
            config["button"] = {"text": button._text, "on_click": reference}
        self._callback = reference
        try:
            runtime.call("ui.present", {"kind": "bulletin", "config": config})
        except BridgeError as error:
            # Still on screen (``invalid_state``): Android's show() of a showing bulletin does nothing, and
            # the button that is up keeps its callback.
            self._forget()
            self._callback = previous
            if error.code != "invalid_state":
                raise
            return self
        self._callback = previous
        self._forget()
        self._callback = reference
        layout._bulletin, self._presented = self, True
        return self

    def hide(self, *arguments):
        if self._presented:
            _runtime().call("ui.present", {"kind": "bulletin", "config": {"id": self._id, "hide": True}})
            self._forget()

    def _retitle(self):
        text = self._layout.textView._text
        if self._presented and text:
            _runtime().call("ui.present", {"kind": "bulletin", "config": {"id": self._id, "text": text}})


def _bulletin_make(*arguments):
    """``Bulletin.make(BaseFragment, Layout, int duration)``; a bulletin in a bare container is not built."""
    if len(arguments) != 3:
        raise _unsupported("Bulletin.make takes (fragment, layout, duration)")
    fragment, layout, duration = arguments
    if not isinstance(layout, _LottieLayout):
        raise _unsupported("Bulletin.make of a layout that is not a Bulletin$LottieLayout")
    if fragment is not None and not isinstance(fragment, BaseFragment):
        raise _unsupported("Bulletin.make in a container that is not a fragment")
    return _MadeBulletin(fragment, layout, duration)


def _set_drawable_color(drawable, color):
    """``Theme.setDrawableColor``: Android's own branches over what the drawable has.

    A ``ShapeDrawable`` takes the colour in its paint; any other drawable a ``PorterDuffColorFilter`` of the
    colour in ``MULTIPLY``, which a drawable without ``setColorFilter`` here refuses. Null changes nothing.
    """
    if drawable is None:
        return
    color = messenger._int(color, 32, "color")
    name = getattr(drawable, "_class_name", None) if type(drawable).__name__ == "RemoteObject" else messenger._l.java_name(type(drawable))
    if name == "android.graphics.drawable.ShapeDrawable":
        drawable.getPaint().setColor(color)
        return
    runtime = _runtime()
    mode = runtime.jclass("android.graphics.PorterDuff$Mode").MULTIPLY
    drawable.setColorFilter(runtime.jclass("android.graphics.PorterDuffColorFilter")(color, mode))


HOST_MEMBERS = {PACKAGE + "ActionBar.Theme": {"multAlpha": _mult_alpha, "setDrawableColor": _set_drawable_color},
                PACKAGE + "Components.Bulletin": {"make": _bulletin_make, "DURATION_SHORT": 1500, "DURATION_LONG": 2750,
                                                  "DURATION_PROLONG": 5000},
                "android.content.Context": {"presentFragment": _activity_present_fragment}}

CLASSES = {
    _CHAT_LIST: RecyclerListView,
    PACKAGE + "Components.LayoutHelper": LayoutHelper,
    PACKAGE + "LaunchActivity": LaunchActivity,
    PACKAGE + "ActionBar.BaseFragment": BaseFragment,
    PACKAGE + "ChatActivity": ChatActivity,
    PACKAGE + "ProfileActivity": ProfileActivity,
    PACKAGE + "DialogsActivity": DialogsActivity,
    **{_screen_names[kind]: cls for kind, cls in SCREEN_CLASSES.items() if issubclass(cls, _ObservedScreen)},
    PACKAGE + "ActionBar.AlertDialog": AlertDialog,
    PACKAGE + "ActionBar.AlertDialog$Builder": _AlertDialogBuilder,
    PACKAGE + "ActionBar.AlertDialog$OnButtonClickListener": _OnButtonClickListener,
    PACKAGE + "ArticleViewer$WindowView": ArticleViewerWindowView,
    PACKAGE + "Cells.ChatMessageCell": ChatMessageCell,
    PACKAGE + "Cells.RadioColorCell": RadioColorCell,
    PACKAGE + "Cells.TextDetailSettingsCell": TextDetailSettingsCell,
    PACKAGE + "Components.Bulletin$LottieLayout": _LottieLayout,
    PACKAGE + "Components.Bulletin$UndoButton": _UndoButton,
    PACKAGE + "Components.RadialProgressView": RadialProgressView,
    PACKAGE + "Components.voip.VoIPHelper": VoIPHelper,
    PACKAGE + "Components.Reactions.ReactionsLayoutInBubble": ReactionsLayoutInBubble,
    PACKAGE + "Components.Reactions.ReactionsLayoutInBubble$VisibleReaction": VisibleReaction,
    "android.app.AlertDialog": PlatformAlertDialog,
    "android.app.AlertDialog$Builder": _PlatformAlertDialogBuilder,
    "android.app.ProgressDialog": ProgressDialog,
    "android.widget.RadioButton": RadioButton,
    "android.widget.RadioGroup": RadioGroup,
}
messenger._l.register(CLASSES)

import _ayu_xposed_helpers
_ayu_xposed_helpers.install(CLASSES)
