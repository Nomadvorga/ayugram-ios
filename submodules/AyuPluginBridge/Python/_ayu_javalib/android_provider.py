"""``android.provider.Settings``: the overlay permission.

Android asks the user before an application may draw over other applications. The windows the
window service adds here (``WindowManager.addView``, ``window.overlay.*``) stay inside this
application and need nobody's permission, so ``canDrawOverlays`` answers true wherever the host
adds them, and the class does not exist for a host that does not.

The ``ACTION_*`` constants are plain data: an intent built with one opens an Android settings
screen, has no iOS counterpart and is a preflight blocker (``_ayu_intents.static_actions``)
unless it is built only where ``canDrawOverlays`` answered false. The settings tables
(``Settings.System``, ``Settings.Secure``, ``Settings.Global``) are not provided.
"""
from __future__ import annotations

from . import java_lang as _l
from .java_lang import Object


class Settings(Object):
    __ayu_requires__ = ("window.overlay.add",)

    ACTION_MANAGE_OVERLAY_PERMISSION = "android.settings.action.MANAGE_OVERLAY_PERMISSION"
    ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION = "android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION"
    ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION = "android.settings.MANAGE_APP_ALL_FILES_ACCESS_PERMISSION"

    def __init__(self, *arguments):
        raise TypeError("android.provider.Settings has no public constructor")

    @staticmethod
    def canDrawOverlays(context):
        """True: an overlay of the window service is a view of this application, which needs no permission."""
        if context is None:
            raise _l.NullPointerException("context is null")
        return True


CLASSES = _l.register({
    "android.provider.Settings": Settings,
})
