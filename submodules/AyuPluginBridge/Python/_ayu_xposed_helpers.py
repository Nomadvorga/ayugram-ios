"""Explicit Xposed dispatch around existing Python-local data helpers.

These are calls made by this SDK (or by a plugin using its local classes), never
notifications that Telegram's native renderer, player or peer store ran a method.
The finite signatures below come from the Android reference declarations. A
Python convenience call outside those signatures keeps its existing behaviour
without being reported as an Android overload.

``targets`` has no provider imports, so the central registry can call it during
its own import. Providers call ``install(CLASSES)`` after defining their classes;
the wrappers look up the central dispatcher only when called. Reinstalling a
provider does not stack wrappers. ``invoke`` lets reflection retain a selected
overload, including otherwise ambiguous nulls and array/Iterable arguments.
"""
from __future__ import annotations

from dataclasses import dataclass
import functools
import inspect
import sys


_M = "org.telegram.messenger."
_T = "org.telegram.tgnet.TLRPC$"
_TL = "org.telegram.tgnet.TLObject"
_MO = _M + "MessageObject"
_D, _C, _U, _F = (_M + name for name in ("DialogObject", "ChatObject", "UserObject", "FileLoader"))
_TEXT = "android.text.TextUtils"
_STRING, _CS = "java.lang.String", "java.lang.CharSequence"
_ARRAY, _ITERABLE = "[Ljava.lang.Object;", "java.lang.Iterable"
_MESSAGE, _DOCUMENT, _MEDIA = (_T + name for name in ("Message", "Document", "MessageMedia"))
_CHAT, _USER, _PHOTO_SIZE = (_T + name for name in ("Chat", "User", "PhotoSize"))


@dataclass(frozen=True)
class _Signature:
    owner: str
    method: str
    parameters: tuple
    result: str
    static: bool = True


# One row per supported Android declaration. In particular there is no four-
# argument closest-photo overload, WebFile GIF overload, static music metadata
# overload, media-layout hook, or native FileLoader.changePriority event here.
_SIGNATURES = (
    _Signature(_TEXT, "join", (_CS, _ARRAY), _STRING),
    _Signature(_TEXT, "join", (_CS, _ITERABLE), _STRING),
    _Signature(_TEXT, "isEmpty", (_CS,), "boolean"),
    _Signature(_TEXT, "equals", (_CS, _CS), "boolean"),
    _Signature(_TEXT, "getTrimmedLength", (_CS,), "int"),
    _Signature(_D, "getDialogId", (_TL,), "long"),
    _Signature(_D, "getPeerDialogId", (_T + "Peer",), "long"),
    _Signature(_D, "getPeerDialogId", (_T + "InputPeer",), "long"),
    _Signature(_D, "isEncryptedDialog", ("long",), "boolean"),
    _Signature(_D, "isFolderDialogId", ("long",), "boolean"),
    _Signature(_D, "initDialog", (_T + "Dialog",), "void"),
    _Signature(_U, "isBot", (_USER,), "boolean"),
    _Signature(_U, "isDeleted", (_USER,), "boolean"),
    _Signature(_U, "isUserSelf", (_USER,), "boolean"),
    _Signature(_U, "getUserName", (_USER,), _STRING),
    _Signature(_U, "getPublicUsername", (_USER,), _STRING),
    _Signature(_U, "getPublicUsername", (_USER, "boolean"), _STRING),
    _Signature(_C, "areTabsEnabled", (_CHAT,), "boolean"),
    _Signature(_C, "isChannel", (_CHAT,), "boolean"),
    _Signature(_C, "isChannel", ("long", "int"), "boolean"),
    _Signature(_C, "isMegagroup", (_CHAT,), "boolean"),
    _Signature(_C, "isMegagroup", ("int", "long"), "boolean"),
    _Signature(_C, "isForum", (_CHAT,), "boolean"),
    _Signature(_C, "isForum", ("int", "long"), "boolean"),
    _Signature(_C, "isMonoForum", (_CHAT,), "boolean"),
    _Signature(_C, "isMonoForum", ("int", "long"), "boolean"),
    _Signature(_C, "getPublicUsername", (_CHAT,), _STRING),
    _Signature(_C, "getPublicUsername", (_CHAT, "boolean"), _STRING),
    _Signature(_C, "hasAdminRights", (_CHAT,), "boolean"),
    # isLeftFromChat, isNotInChat and isKickedFromChat read Android's
    # AyuConfig.getSaveDeletedMessages(), absent from this local facade. Their
    # existing data-only implementations therefore remain outside this table.
    # canSendMessages reaches isNotInChat; canPinMessages is conservatively
    # withdrawn with the permission helpers pending separate semantic coverage.
    _Signature(_F, "getDocumentFileName", (_DOCUMENT,), _STRING),
    _Signature(_F, "getAttachFileName", (_TL,), _STRING),
    _Signature(_F, "getAttachFileName", (_TL, _STRING), _STRING),
    _Signature(_F, "getAttachFileName", (_TL, _STRING, _STRING), _STRING),
    _Signature(_F, "getClosestPhotoSizeWithSize", ("java.util.ArrayList", "int"), _PHOTO_SIZE),
    _Signature(_F, "getClosestPhotoSizeWithSize", ("java.util.ArrayList", "int", "boolean"), _PHOTO_SIZE),
    _Signature(_F, "getClosestPhotoSizeWithSize",
               ("java.util.ArrayList", "int", "boolean", _PHOTO_SIZE, "boolean"), _PHOTO_SIZE),
    _Signature(_MO, "getId", (), "int", False),
    _Signature(_MO, "getRealId", (), "int", False),
    _Signature(_MO, "getDialogId", (), "long", False),
    _Signature(_MO, "getDialogId", (_MESSAGE,), "long"),
    _Signature(_MO, "getChatId", (), "long", False),
    _Signature(_MO, "getChatId", (_MESSAGE,), "long"),
    _Signature(_MO, "getPeerId", (_T + "Peer",), "long"),
    _Signature(_MO, "getFromChatId", (), "long", False),
    _Signature(_MO, "getFromChatId", (_MESSAGE,), "long"),
    _Signature(_MO, "getMedia", (_MESSAGE,), _MEDIA),
    _Signature(_MO, "getMedia", (_MO,), _MEDIA),
    _Signature(_MO, "getDocument", (), _DOCUMENT, False),
    _Signature(_MO, "getDocument", (_MESSAGE,), _DOCUMENT),
    _Signature(_MO, "getPhoto", (), _T + "Photo", False),
    _Signature(_MO, "getPhoto", (_MESSAGE,), _T + "Photo"),
    _Signature(_MO, "getSize", (), "long", False),
    _Signature(_MO, "getMessageSize", (_MESSAGE,), "long"),
    _Signature(_MO, "getFileName", (), _STRING, False),
    _Signature(_MO, "getFileName", (_MESSAGE,), _STRING),
    _Signature(_MO, "getFileName", (_DOCUMENT,), _STRING),
    _Signature(_MO, "getFileName", (_MEDIA,), _STRING),
    _Signature(_MO, "getDocumentName", (), _STRING, False),
    _Signature(_MO, "getDuration", (), "double", False),
    _Signature(_MO, "getMusicTitle", (), _STRING, False),
    _Signature(_MO, "getMusicTitle", ("boolean",), _STRING, False),
    _Signature(_MO, "getMusicAuthor", (), _STRING, False),
    _Signature(_MO, "getMusicAuthor", ("boolean",), _STRING, False),
    _Signature(_MO, "isMediaEmpty", (), "boolean", False),
    _Signature(_MO, "isMediaEmpty", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isVoice", (), "boolean", False),
    _Signature(_MO, "isVoiceMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isRoundVideo", (), "boolean", False),
    _Signature(_MO, "isRoundVideoMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isGif", (), "boolean", False),
    _Signature(_MO, "isGifMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isVideo", (), "boolean", False),
    _Signature(_MO, "isVideoMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isMusic", (), "boolean", False),
    _Signature(_MO, "isMusicMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isPhoto", (), "boolean", False),
    _Signature(_MO, "isPhoto", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isForwarded", (), "boolean", False),
    _Signature(_MO, "isForwardedMessage", (_MESSAGE,), "boolean"),
    _Signature(_MO, "isVoiceDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isMusicDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isVideoDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isRoundVideoDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isGifDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isGifDocument", (_DOCUMENT, "boolean"), "boolean"),
    _Signature(_MO, "isNewGifDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isStickerDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isVideoStickerDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isAnimatedStickerDocument", (_DOCUMENT,), "boolean"),
    _Signature(_MO, "isAnimatedStickerDocument", (_DOCUMENT, "boolean"), "boolean"),
)
import _ayu_ui_bitmap, _ayu_ui_dialog, _ayu_ui_spans

_SIGNATURES += (_ayu_ui_bitmap.signatures(_Signature) + _ayu_ui_dialog.signatures(_Signature)
                + _ayu_ui_spans.signatures(_Signature))
_BY_METHOD = {}
for _signature in _SIGNATURES:
    _key = (_signature.owner, _signature.method)
    _BY_METHOD[_key] = _BY_METHOD.get(_key, ()) + (_signature,)


def targets(Target, HookPoint, Contract):
    """Build the explicit central targets without importing the registry or providers.

    A local call supports the complete MethodHookParam contract, including a
    caller-visible throwable. ``contract=None`` expresses that in the core;
    restricted native-event Contracts deliberately refuse setThrowable().
    """
    return tuple(Target(item.owner, item.method, item.parameters, item.result,
                        HookPoint("python.helper." + item.owner + "." + item.method, None))
                 for item in _SIGNATURES)


def is_static(target):
    """Staticness of an exact helper target, or None for a target outside this table."""
    for item in _BY_METHOD.get((target.class_name, target.method), ()):
        if item.parameters == target.parameters:
            return item.static
    return None


def validate_invocation(target, receiver, arguments):
    """Validate reflection's receiver/arguments before any target hook or body runs.

    Return normalized arguments. Reflection calls this outside its target-
    exception wrapper; ``invoke`` repeats it so callers cannot bypass validation.
    Python list/tuple inputs may become Object[] or a local Java collection when
    the selected parameter requires one. Existing Java objects must be assignable
    to that exact parameter: an ArrayList is not an Object[], nor is a
    MessageObject a TLRPC.Message. Null is valid for every reference parameter.
    """
    import _ayu_javalib
    from _ayu_javalib import java_lang, java_util
    from java import LocalArray

    static = is_static(target)
    if static is None:
        raise java_lang.IllegalArgumentException("Unsupported helper target")
    if not static:
        if receiver is None:
            raise java_lang.NullPointerException("null receiver")
        owner = _ayu_javalib.local_class(target.class_name)
        if not isinstance(receiver, owner):
            raise java_lang.IllegalArgumentException("object is not an instance of declaring class")
    try:
        values = list(arguments)
    except TypeError:
        raise java_lang.IllegalArgumentException("arguments must be a sequence") from None
    if len(values) != len(target.parameters):
        raise java_lang.IllegalArgumentException("wrong number of arguments")
    for index, (kind, value) in enumerate(zip(target.parameters, values)):
        if type(value) in (list, tuple):
            if kind == _ARRAY:
                value = LocalArray(object, value)
            elif kind in (_ITERABLE, "java.util.ArrayList"):
                value = java_util.ArrayList(value)
        elif kind in ("int", "long", "boolean", "float", "double"):
            value = _ayu_javalib.unbox(value)
        if not _matches(kind, value):
            raise java_lang.IllegalArgumentException(f"argument {index} is not assignable to {kind}")
        values[index] = value
    return values


def _matches(name, value):
    # This selects a declared overload, not a general Java conversion engine.
    # Existing implementations (including their host-snapshot guards) still
    # validate the actual call and the arguments a hook leaves to the original.
    import _ayu_javalib
    from _ayu_javalib import java_lang

    # TL's isinstance facade intentionally recognizes native snapshots as their
    # abstract TL class. They are still not local data a helper can evaluate.
    if type(value).__name__ in ("RemoteObject", "JavaClass"):
        return False
    if name in ("float", "double"):
        import math
        value = _ayu_javalib.unbox(value)
        return type(value) in (int, float) and abs(value) <= (3.4028235e38 if name == 'float' else sys.float_info.max) and math.isfinite(value)
    if name in ("int", "long", "boolean"):
        value = _ayu_javalib.unbox(value)
        if name == "boolean":
            return type(value) is bool
        bits = 32 if name == "int" else 64
        return type(value) is int and -(1 << (bits - 1)) <= value < 1 << (bits - 1)
    if value is None:
        return True
    if name == _STRING:
        return isinstance(value, str)
    if name == _CS:
        return isinstance(value, (str, java_lang.CharSequence))
    if name == _ARRAY:
        from java import LocalArray
        return type(value) in (list, tuple) or isinstance(value, LocalArray)
    if name == _ITERABLE:
        return isinstance(value, java_lang.Iterable)
    if name == "java.util.ArrayList" and type(value) in (list, tuple):
        return True
    kind = _ayu_javalib.local_class(name)
    return kind is not None and isinstance(value, kind)


def _wrap(owner, name, function, signatures):
    python_signature = inspect.signature(function)

    def dispatch(item, receiver, arguments):
        core = sys.modules.get("_ayu_xposed")
        prefix = () if item.static else (receiver,)

        def original(changed):
            selected_original = getattr(function, "__ayu_xposed_originals__", {}).get(item.parameters, function)
            return selected_original(*prefix, *changed)

        if any(type(value).__name__ in ("RemoteObject", "JavaClass") for value in arguments):
            return original(arguments)
        target = None if core is None else core.overload(item.owner, item.method, item.parameters)
        if target is None or not core.hook_count(target):
            return original(arguments)
        return core.fire(target, receiver, arguments, original=original).getResultOrThrowable()

    @functools.wraps(function)
    def wrapped(*args, **kwargs):
        # Java permits a static method to be called through an instance. Python
        # binds that instance to these mixed facade descriptors; discard it only
        # when the remaining arguments match a declared static signature.
        if args and isinstance(args[0], owner) and not kwargs:
            for item in signatures:
                if item.static and len(args) == len(item.parameters) + 1 and all(
                        _matches(kind, value) for kind, value in zip(item.parameters, args[1:])):
                    return dispatch(item, None, list(args[1:]))
        # bind() preserves which defaults were explicitly supplied. Supplying
        # ``unknown=False`` must select (boolean), while omitting it selects ().
        bound = python_signature.bind(*args, **kwargs)
        values = []
        parameter_names = tuple(python_signature.parameters)
        for index, parameter in enumerate(python_signature.parameters.values()):
            if parameter.name not in bound.arguments:
                if any(later in bound.arguments for later in parameter_names[index + 1:]):
                    return function(*args, **kwargs)
                break
            value = bound.arguments[parameter.name]
            if parameter.kind == parameter.VAR_POSITIONAL:
                values.extend(value)
            else:
                values.append(value)
        for item in signatures:
            receiver = None
            arguments = values
            if not item.static:
                if not values or not isinstance(values[0], owner):
                    continue
                receiver, arguments = values[0], values[1:]
            elif values and isinstance(values[0], owner) and len(values) == len(item.parameters) + 1:
                arguments = values[1:]
            if len(arguments) == len(item.parameters) and all(
                    _matches(kind, value) for kind, value in zip(item.parameters, arguments)):
                return dispatch(item, receiver, arguments)
        return function(*args, **kwargs)

    def selected(target, receiver, arguments):
        for item in signatures:
            if item.parameters == target.parameters:
                if len(arguments) != len(item.parameters):
                    raise TypeError("wrong number of arguments")
                if not item.static and not isinstance(receiver, owner):
                    raise TypeError("object is not an instance of declaring class")
                return dispatch(item, None if item.static else receiver, list(arguments))
        raise TypeError("Unsupported helper overload")

    wrapped.__ayu_xposed_helper__ = True
    wrapped.__ayu_xposed_invoke__ = selected
    return wrapped


def install(classes):
    """Wrap only table members in this provider; repeat installation is harmless."""
    for (class_name, name), signatures in _BY_METHOD.items():
        owner = classes.get(class_name)
        if owner is None:
            continue
        member = vars(owner)[name]
        static = isinstance(member, staticmethod)
        function = member.__func__ if static else member
        if getattr(function, "__ayu_xposed_helper__", False):
            continue
        wrapped = _wrap(owner, name, function, signatures)
        setattr(owner, name, staticmethod(wrapped) if static else wrapped)


def invoke(target, receiver, arguments):
    """Invoke an exact reflected helper overload, preserving its static/instance shape.

    Reflection may call this instead of guessing the overload again from values.
    The wrapper fires once and the original receives precisely the mutated args.
    """
    import _ayu_javalib

    arguments = validate_invocation(target, receiver, arguments)
    owner = _ayu_javalib.local_class(target.class_name)
    return getattr(owner, target.method).__ayu_xposed_invoke__(target, receiver, arguments)
