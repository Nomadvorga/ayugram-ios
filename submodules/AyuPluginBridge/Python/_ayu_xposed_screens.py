"""Observers of native screen lifecycles, with emitting-screen snapshots.

The central Xposed table owns Target/HookPoint/Contract. It calls ``targets`` once,
then ``subscribe`` on the first hook of a target and ``unsubscribe`` on its last.
No visible-fragment lookup or Android view handle is involved in a delivery.
"""
from __future__ import annotations

import weakref
from types import MappingProxyType


OPERATION = "telegram.hooks.screen_lifecycle"
METHODS = ("onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden")
CLASSES = {"dialogs": "org.telegram.ui.DialogsActivity", "profile": "org.telegram.ui.ProfileActivity"}
CLASSES.update({"contacts": "org.telegram.ui.ContactsActivity", "calls": "org.telegram.ui.CallLogActivity",
                "invite_contacts": "org.telegram.ui.InviteContactsActivity", "blocked_users": "org.telegram.ui.PrivacyUsersActivity",
                "sessions": "org.telegram.ui.SessionsActivity", "data_settings": "org.telegram.ui.DataSettingsActivity",
                "language": "org.telegram.ui.LanguageSelectActivity", "notification_settings": "org.telegram.ui.NotificationsSettingsActivity"})
# Explicit Android counterparts. DataSettingsActivity opens DataUsage2Activity,
# not the legacy DataUsageActivity still present in the Android source tree.
CLASSES.update({
    "privacy_settings": "org.telegram.ui.PrivacySettingsActivity",
    "privacy_control": "org.telegram.ui.PrivacyControlActivity",
    "passcode_settings": "org.telegram.ui.PasscodeActivity",
    "installed_stickers": "org.telegram.ui.StickersActivity",
    "featured_stickers": "org.telegram.ui.FeaturedStickersActivity",
    "archived_stickers": "org.telegram.ui.ArchivedStickersActivity",
    "proxy_list": "org.telegram.ui.ProxyListActivity",
    "data_usage": "org.telegram.ui.DataUsage2Activity",
    "storage_usage": "org.telegram.ui.CacheControlActivity",
    "appearance": "org.telegram.ui.ThemeActivity",
    "wallpapers": "org.telegram.ui.WallpapersListActivity",
    "chat_folders": "org.telegram.ui.FiltersSetupActivity",
    "admin_rights": "org.telegram.ui.ChatRightsEditActivity",
    "channel_members": "org.telegram.ui.ChatUsersActivity",
    "channel_visibility": "org.telegram.ui.ChatEditTypeActivity",
    "invite_links": "org.telegram.ui.ManageLinksActivity",
    "invite_link_edit": "org.telegram.ui.LinkEditActivity",
    "join_requests": "org.telegram.ui.MemberRequestsActivity",
    "discussion_link": "org.telegram.ui.ChatLinkActivity",
    "chat_reactions": "com.exteragram.messenger.reactions.ReactionsEditActivity",
    "secret_key": "org.telegram.ui.IdenticonActivity",
    "proxy_edit": "org.telegram.ui.ProxySettingsActivity",
    "auto_download": "org.telegram.ui.DataAutoDownloadActivity",
    "power_settings": "org.telegram.ui.LiteModeSettingsActivity",
    "username": "org.telegram.ui.ChangeUsernameActivity",
    "auto_delete": "org.telegram.ui.AutoDeleteMessagesActivity",
    "archive_settings": "org.telegram.ui.ArchiveSettingsActivity",
    "folder_edit": "org.telegram.ui.FilterCreateActivity",
    "admin_log": "org.telegram.ui.ChannelAdminLogActivity",
    "notification_category": "org.telegram.ui.NotificationsCustomSettingsActivity",
})
LEGACY_KINDS = frozenset(("dialogs", "profile"))
_KINDS_BY_CLASS = {name: kind for kind, name in CLASSES.items()}
METHODS_BY_KIND = {kind: METHODS if kind in LEGACY_KINDS else METHODS + ("onFragmentDestroy",) for kind in CLASSES}
_BASE_READS = ("getClass", "getCurrentAccount", "getUserConfig", "getMessagesController", "getConnectionsManager",
               "getSendMessagesHelper", "getMessagesStorage", "getAccountInstance")
RECEIVER_READS = {kind: _BASE_READS + (("getDialogId",) if kind == "profile" else ()) for kind in CLASSES}
MAX_RECEIVERS = 256


def targets(Target, HookPoint, Contract):
    """Only the two legacy screens accept before callbacks."""
    point = HookPoint("screen.visibility", OPERATION)
    return tuple(Target(class_name, method, (), "void", point,
                        contract=Contract(receiver_reads=RECEIVER_READS[kind], empty_args=True, before=kind in LEGACY_KINDS))
                 for kind, class_name in CLASSES.items() for method in METHODS_BY_KIND[kind])


def handles(target):
    if target.point.operation != OPERATION or target.class_name not in _KINDS_BY_CLASS:
        return False
    # Match the complete registered contract, including the permitted phases.
    from _ayu_xposed import TARGETS
    return target in TARGETS.get((target.class_name, target.method), ())


def _kind(target):
    if not handles(target):
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("This target has no native screen visibility event")
    return _KINDS_BY_CLASS[target.class_name]


def _store(name):
    from _ayu_javalib.java_lang import scoped_store
    return scoped_store("xposed_screens." + name)


def subscribe(target):
    """Register one revocable callback per kind/method in the current generation."""
    from ayu_bridge import runtime
    import _ayu_threads
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, subscribe, target)
    kind = _kind(target)
    scope = runtime.require()
    routes = _store("routes")
    if target in routes:
        return

    # hook_all_methods can register without reflection. Build the SDK's class
    # model during registration, so its cold AST scan is not charged to the
    # first lifecycle callback. Do not cache mutable Method objects here.
    from _ayu_xposed import method_of
    if method_of(target) is None:
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("Screen observer requires a reflected method")

    def received(identity, info):
        runtime.require(scope)
        deliver(target, identity, info)

    callback = runtime.callback(received)
    try:
        runtime.call(OPERATION, {"kind": kind, "method": target.method, "callback": callback})
    except BaseException:
        scope.callbacks.pop(callback.callback_id, None)
        raise
    routes[target] = callback


def unsubscribe(target):
    """Revoke queued notifications only after the host accepted the removal."""
    from ayu_bridge import runtime
    import _ayu_threads
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, unsubscribe, target)
    kind = _kind(target)
    runtime.require()
    routes = _store("routes")
    callback = routes.get(target)
    if callback is None:
        return
    runtime.call(OPERATION, {"kind": kind, "method": target.method, "callback": None})
    routes.pop(target)
    callback.scope.callbacks.pop(callback.callback_id, None)


def deliver(target, identity, info):
    """Dispatch an immutable receiver snapshot without consulting whichever screen is now on top."""
    from ayu_bridge import ProtocolError, runtime
    from _ayu_javalib.telegram_ui import SCREEN_CLASSES
    from client_utils import account_scope
    kind = _kind(target)
    runtime.require()
    keys = {"account", "account_identity"} | ({"dialog_id"} if kind == "profile" else set())
    if (not isinstance(identity, str) or not 1 <= len(identity) <= 64 or not isinstance(info, dict)
            or set(info) != keys or type(info.get("account")) is not int or not 0 <= info["account"] < 2 ** 63
            or not isinstance(info.get("account_identity"), str) or not 1 <= len(info["account_identity"]) <= 64
            or kind == "profile" and (type(info.get("dialog_id")) is not int
                                      or not 0 < abs(info["dialog_id"]) < 2 ** 63)):
        raise ProtocolError("Invalid screen visibility snapshot")
    screens = _store("receivers")
    if "live" not in screens:
        screens["live"] = weakref.WeakValueDictionary()
    key = (kind, identity, info["account"], info["account_identity"], info.get("dialog_id"))
    receiver = screens["live"].get(key)
    if receiver is None:
        if len(screens["live"]) >= MAX_RECEIVERS:
            from ayu_bridge import BridgeError
            raise BridgeError("RESOURCE_LIMIT", "Retained screen snapshot limit reached")
        receiver = SCREEN_CLASSES[kind]()
        receiver._info = MappingProxyType(dict(info, kind=kind))
        screens["live"][key] = receiver
    import _ayu_xposed
    with account_scope(info["account"]):
        return _ayu_xposed.fire(target, receiver, [])


def fire_local(kind, method, receiver):
    """An explicit facade call runs only this plugin's observers, as ChatActivity does."""
    from ayu_bridge import UnsupportedAPI
    import _ayu_xposed
    if kind not in CLASSES or method not in METHODS_BY_KIND[kind]:
        raise UnsupportedAPI("This screen method has no native visibility event")
    overloads = _ayu_xposed.TARGETS.get((CLASSES[kind], method))
    if not overloads or not handles(overloads[0]):
        raise UnsupportedAPI("Native screen visibility hooks are unavailable")
    if receiver._info is not None:
        from client_utils import account_scope
        with account_scope(receiver.getCurrentAccount()):
            return _ayu_xposed.fire(overloads[0], receiver, [])
    return _ayu_xposed.fire(overloads[0], receiver, [])
