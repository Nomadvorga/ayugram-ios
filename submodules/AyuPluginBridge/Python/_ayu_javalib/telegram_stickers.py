"""``StickersAlert``: the application's own preview of a sticker set.

Android's alert is a bottom sheet that loads the set, shows its stickers and offers to add or remove it. The
application has that screen (what ``t.me/addstickers/<name>`` opens), so ``show()`` asks the host to open it
for the set (``telegram.navigation.open`` with ``sticker_set``) and nothing of it is drawn here. A set is named
by ``TL_inputStickerSetID`` or ``TL_inputStickerSetShortName``, or by a loaded ``TL_messages_stickerSet``; the
screen loads the set itself, so ``forceRequest`` changes nothing. A delegate (sending a sticker from the alert
into a chat the plugin chose) is refused, as are the constructors for a parent object, a list of covers and an
import. The screen belongs to the application once it is open: ``dismiss()`` is not provided.

``Class.getConstructors()`` lists Android's five public constructors, so a plugin that picks one by its
parameter types finds the one it would find on Android.
"""
from __future__ import annotations

from . import java_lang as _l
from . import telegram_messenger as _m

TLRPC = _m.TLRPC
OPERATION = "telegram.navigation.open"
_PACKAGE = "org.telegram.ui.Components."
_SET, _LOADED, _DELEGATE = "org.telegram.tgnet.TLRPC$InputStickerSet", "org.telegram.tgnet.TLRPC$TL_messages_stickerSet", \
    _PACKAGE + "StickersAlert$StickersAlertDelegate"
_PROVIDER = "org.telegram.ui.ActionBar.Theme$ResourcesProvider"


class StickersAlert(_l.Object):
    __ayu_requires__ = (OPERATION,)
    __ayu_java_constructors__ = (
        ("android.content.Context", "java.lang.Object", "org.telegram.tgnet.TLObject", _PROVIDER),
        ("android.content.Context", "org.telegram.tgnet.Vector", _PROVIDER),
        ("android.content.Context", "java.lang.String", "java.util.ArrayList", "java.util.ArrayList", _PROVIDER),
        ("android.content.Context", "org.telegram.ui.ActionBar.BaseFragment", _SET, _LOADED, _DELEGATE, "boolean"),
        ("android.content.Context", "org.telegram.ui.ActionBar.BaseFragment", _SET, _LOADED, _DELEGATE, _PROVIDER, "boolean"),
    )

    def __init__(self, *args):
        from . import telegram_ui
        if len(args) not in (6, 7) or not (args[1] is None or isinstance(args[1], telegram_ui.BaseFragment)):
            raise _l.unsupported("this StickersAlert constructor: only (context, fragment, inputStickerSet, loadedSet, "
                                 "delegate[, resourcesProvider], forceRequest) is served")
        context, _, named, loaded, delegate = args[:5]
        if context is None:
            raise _l.NullPointerException("context is null")
        if delegate is not None:
            raise _l.unsupported("StickersAlert with a StickersAlertDelegate")
        if args[-1].__class__ is not bool:
            raise TypeError("forceRequest must be a boolean")
        if named is not None and not isinstance(named, TLRPC.InputStickerSet):
            raise TypeError("StickersAlert needs a TLRPC.InputStickerSet")
        if loaded is not None and not isinstance(loaded, TLRPC.TL_messages_stickerSet):
            raise TypeError("StickersAlert needs a TLRPC.TL_messages_stickerSet")
        self._set = self._reference(named, loaded)

    @staticmethod
    def _reference(named, loaded):
        if isinstance(named, TLRPC.TL_inputStickerSetShortName) and named.short_name:
            return {"short_name": str(named.short_name)}
        if isinstance(named, TLRPC.TL_inputStickerSetID):
            return {"id": _m._int(named.id, 64, "id"), "access_hash": _m._int(named.access_hash, 64, "access_hash")}
        if named is None and loaded is not None and loaded.set is not None:
            return {"id": _m._int(loaded.set.id, 64, "id"), "access_hash": _m._int(loaded.set.access_hash, 64, "access_hash")}
        raise _l.unsupported("StickersAlert of " + (type(named).__name__ if named is not None else "no sticker set")
                             + ": a set is named by its id and access hash or by its short name")

    def show(self):
        """Opens the application's sticker set screen over what is on screen; it loads the set and reports a missing one itself."""
        runtime = _m._runtime()
        if OPERATION not in runtime.capabilities["operations"]:
            raise _l.unsupported("StickersAlert.show needs host operation " + OPERATION)
        runtime.call(OPERATION, {"account": runtime.jclass("org.telegram.messenger.UserConfig").selectedAccount, "sticker_set": dict(self._set)})


CLASSES = _l.register({_PACKAGE + "StickersAlert": StickersAlert})
