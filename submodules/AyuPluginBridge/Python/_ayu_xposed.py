"""Xposed method hooks served by named hook points instead of method patching.

``TARGETS`` lists the Android methods the bridge can raise itself: each belongs to a hook point,
an event with a typed payload, and names the host operation that makes the point real. A hook
on a listed target is kept by the SDK and run with a synthesized ``MethodHookParam`` when the
point fires; a hook on any other target stays the reserved ``hooks.java_method``.

A target is named the way Android names it: the method is a member of its Python-local class, so
``java_reflect`` finds it, and the class of a host object stands for an Android class through
``HOST_CLASSES``. The design is in ``docs/plugins-xposed-hook-mapping.md`` ("Implemented").
Nothing here patches code: a point fires only where the bridge calls ``fire``.
"""
from __future__ import annotations

import ast
import functools
import itertools
import weakref
from dataclasses import dataclass

import _ayu_hook_map
import _ayu_javalib
import _ayu_xposed_helpers
import _ayu_ui_settings
import _ayu_xposed_screens
import _ayu_xposed_ui

# ``XC_MethodHook.PRIORITY_DEFAULT``.
PRIORITY_DEFAULT = 50
MAX_HOOKS = 256
APIS = ("hook_method", "hook_all_methods", "hook_all_constructors")
LOCAL_SCOPE_KEY = "__ayu_hook_scope__"
LOCAL_SCOPE = "python_local"


def _local_target(target):
    return target.point.name.startswith(("python.helper.", "python.ui."))


def _local_scope(tree):
    """Require one explicit module declaration; unknown or duplicate values never opt in."""
    declarations = []
    for node in tree.body if isinstance(tree, ast.Module) else ():
        if isinstance(node, (ast.Assign, ast.AnnAssign)):
            names = node.targets if isinstance(node, ast.Assign) else [node.target]
            declarations.extend(node.value for name in names if isinstance(name, ast.Name) and name.id == LOCAL_SCOPE_KEY)
    return (len(declarations) == 1 and isinstance(declarations[0], ast.Constant)
            and declarations[0].value == LOCAL_SCOPE)


@dataclass(frozen=True)
class HookPoint:
    """A named event the bridge raises; ``operation`` is the host operation it cannot exist without.

    None for a Python-local helper or a static override that holds on iOS as it is:
    nothing is asked of the host.
    """
    name: str
    operation: str


@dataclass(frozen=True)
class Contract:
    """What a point can honour of a callback; static preflight refuses a hook that does anything else.

    ``writable`` are the argument indices a callback may assign, ``result`` whether it may set the
    result (which also means it may skip the original), ``before``/``after`` whether each phase can be
    served. A callback outside the contract keeps the hook a ``hooks.java_method`` blocker: the
    point would otherwise accept a write and drop it.

    ``constant`` (a one-tuple) makes the target a static override: the hook is served only when
    its callback sets exactly that value without reading the call, so the host needs a flag set
    when the hook is added and never calls Python. ``after`` then says whether replacing the
    result after the method ran is the same thing (true only for a method without side effects).
    ``spellings`` are the source texts that name a constant no literal can (an enum constant).
    ``neutral_conditions`` are MVEL filter conditions under which the method answers the constant
    by itself: a callback filtered by one of them is the same override, any other filter is not.
    ``receiver_reads`` limits snapshot member reads to those the event actually supplies;
    ``empty_args`` rejects indexing events whose Java methods have no parameters.
    """
    writable: tuple = ()
    result: bool = False
    after: bool = True
    constant: tuple = None
    spellings: tuple = ()
    neutral_conditions: tuple = ()
    receiver_reads: tuple = None
    empty_args: bool = False
    before: bool = True


@dataclass(frozen=True)
class Target:
    """One Android method served by a point: ``parameters`` and ``result`` are Java type names.

    ``live_receiver`` lets static preflight take the method named on the class of an object it
    cannot type (``activity.getClass()``) for this target: no other class the bridge hands out
    declares a method of that name, and at run time another class has no such method.
    ``contract`` limits what a callback may do (None: anything ``MethodHookParam`` offers).
    """
    class_name: str
    method: str
    parameters: tuple
    result: str
    point: HookPoint
    live_receiver: bool = False
    contract: Contract = None

    @property
    def label(self):
        return self.class_name + "." + self.method


ACTIVITY_RESULT_POINT = HookPoint("activity.result", "intents.launch")
# The result of a picker the plugin itself started with ``startActivityForResult``.
ACTIVITY_RESULT = Target("org.telegram.ui.LaunchActivity", "onActivityResult",
                         ("int", "int", "android.content.Intent"), "void", ACTIVITY_RESULT_POINT, live_receiver=True)

# The existing app event is already ordered and bound to this generation. START is
# plugin activation, which says nothing about creation of Android's main activity.
ACTIVITY_LIFECYCLE = HookPoint("activity.lifecycle", "hooks.activity_context")
_ACTIVITY_OBSERVER = Contract(empty_args=True)
ACTIVITY_EVENTS = {
    event: Target(ACTIVITY_RESULT.class_name, method, (), "void", ACTIVITY_LIFECYCLE, contract=_ACTIVITY_OBSERVER)
    for event, method in (("RESUME", "onResume"), ("PAUSE", "onPause"), ("STOP", "onStop"))
}

CHAT_LIFECYCLE = HookPoint("screen.lifecycle", "telegram.hooks.chat_lifecycle")
_CHAT_READS = frozenset({"getClass", "getCurrentAccount", "getDialogId", "getTopicId", "getThreadId", "getChatMode",
                         "isThreadChat", "getCurrentUser", "getCurrentChat", "getUserConfig", "getMessagesController",
                          "getConnectionsManager", "getSendMessagesHelper", "getMessagesStorage", "getAccountInstance"})
_CHAT_OBSERVER = Contract(receiver_reads=_CHAT_READS, empty_args=True)
CHAT_EVENTS = {
    method: Target("org.telegram.ui.ChatActivity", method, (), "void", CHAT_LIFECYCLE, contract=_CHAT_OBSERVER)
    for method in ("onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden")
}

# The global centre publishes only a completed account change. The event id is
# a host constant, not a general notification stream or a writable method.
ACCOUNT_CHANGE = HookPoint("account.changed", "java.proxy")
ACCOUNT_NOTIFICATION = Target("org.telegram.messenger.NotificationCenter", "postNotificationName",
                              ("int", "[Ljava.lang.Object;"), "void", ACCOUNT_CHANGE, contract=Contract())
_NOTIFICATION_DELEGATE = ACCOUNT_NOTIFICATION.class_name + "$NotificationCenterDelegate"
_NOTIFICATION_OPS = ("java.proxy", "java.member", "java.invoke")

URL_OPEN_POINT = HookPoint("url.open", "hooks.url_open")
_URL_SIGNATURE = ("android.content.Context", "java.lang.String")
# Android chains its ``openUrl`` overloads into each other; the point reports the one a link tap enters.
URL_OPEN = Target("org.telegram.messenger.browser.Browser", "openUrl", _URL_SIGNATURE, "void", URL_OPEN_POINT)
URL_OPEN_SYSTEM = Target("org.telegram.messenger.browser.Browser", "openUrlInSystemBrowser", _URL_SIGNATURE, "void",
                         URL_OPEN_POINT)

REACTION_SEND_POINT = HookPoint("reaction.send", "hooks.reaction_send")
SEND_POINT = HookPoint("message.send", "telegram.hooks.send_message")
# Only the single-object overload runs at the typed enqueue boundary. Forwards
# and post-send callbacks have no corresponding host event.
SEND_MESSAGE = Target("org.telegram.messenger.SendMessagesHelper", "sendMessage",
                      ("org.telegram.messenger.SendMessagesHelper$SendMessageParams",), "void", SEND_POINT,
                      contract=Contract(result=True, after=False))
_VISIBLE_REACTION = "org.telegram.ui.Components.Reactions.ReactionsLayoutInBubble$VisibleReaction"
# The one method every reaction the user sets or removes goes through. A callback may rewrite ``big``
# (``args[3]``); the app cannot take back a reaction it already shows, so a hook that skips the call is refused.
REACTION_SEND = Target("org.telegram.messenger.SendMessagesHelper", "sendReaction",
                       ("org.telegram.messenger.MessageObject", "java.util.ArrayList", _VISIBLE_REACTION, "boolean", "boolean",
                        "org.telegram.ui.ActionBar.BaseFragment", "java.lang.Runnable"), "void", REACTION_SEND_POINT,
                       contract=Contract(writable=(3,)))

MESSAGE_COPY_POINT = HookPoint("message.copy", "hooks.message_copy")
# The text the chat screen copies for a message without a caption. A callback may set the result (an after
# hook rewrites the text, a before hook or a replacement supplies it); the arguments are read-only.
MESSAGE_CONTENT = Target("org.telegram.ui.ChatActivity", "getMessageContent",
                         ("org.telegram.messenger.MessageObject", "long", "boolean"), "java.lang.CharSequence",
                         MESSAGE_COPY_POINT, contract=Contract(result=True))

_CELL = "org.telegram.ui.Cells.ChatMessageCell"
_DISABLED = Contract(constant=(False,), after=False)
# Touch handlers of the sender's badge in a message: a before hook that answers false leaves the badge
# without its tap. ``checkAdminTouchEvent`` opens the member's rank, ``checkAdminMotionEvent`` the boost badge.
ADMIN_RANK_TAP = Target(_CELL, "checkAdminTouchEvent", ("android.view.MotionEvent",), "boolean",
                        HookPoint("chat.admin_rank.tap", "hooks.override.admin_rank_tap"), contract=_DISABLED)
BOOST_COUNTER_TAP = Target(_CELL, "checkAdminMotionEvent", ("android.view.MotionEvent",), "boolean",
                           HookPoint("chat.boost_counter.tap", "hooks.override.boost_counter_tap"), contract=_DISABLED)

# Static overrides the iOS app already behaves like: the point has no host operation, the SDK accepts the hook
# when its callback sets this constant and nothing happens. Each is a statement about the app, pinned in
# ``Tests/Python/test_hook_point_wiring.py`` where the app's source can show it.
# Every iOS screen lays out under the status bar and the home indicator.
EDGE_TO_EDGE = Target("org.telegram.ui.ActionBar.BaseFragment", "isSupportEdgeToEdge", (), "boolean",
                      HookPoint("layout.edge_to_edge", None), contract=Contract(constant=(True,)))
# The iOS news feed inserts no promotional posts.
FEED_ADS = Target("com.exteragram.messenger.feed.ads.FeedAdController", "isEnabled", (), "boolean",
                  HookPoint("feed.ads", None), contract=Contract(constant=(False,)))

# The touch handler of Android's in-app browser and Instant View window: all it does is the left-to-right swipe
# back to the previous page of the viewer's own page stack (with one page it does nothing). A before hook that
# answers false leaves the viewer without that swipe. The iOS browser goes back by its button only; the swipe
# that closes its sheet is another gesture, which Android's handler never was, and stays.
BROWSER_PAGE_SWIPE = Target("org.telegram.ui.ArticleViewer$WindowView", "handleTouchEvent", ("android.view.MotionEvent",),
                            "boolean", HookPoint("browser.page_swipe", None), contract=_DISABLED)

CALL_START_POINT = HookPoint("call.start", "hooks.call_start")
_VOIP = "org.telegram.ui.Components.voip.VoIPHelper"
_ACCOUNT, _FRAGMENT = "org.telegram.messenger.AccountInstance", "org.telegram.ui.ActionBar.BaseFragment"
_USER_CALL = ("org.telegram.tgnet.TLRPC$User", "boolean", "boolean", "android.app.Activity",
              "org.telegram.tgnet.TLRPC$UserFull", _ACCOUNT)
_SKIPPABLE = Contract(result=True)
# Where a call to a user the person starts enters: it calls the next overload with ``confirmed`` false.
CALL_ENTRY = Target(_VOIP, "startCall", _USER_CALL, "void", CALL_START_POINT, contract=_SKIPPABLE)
# The overload every such call ends in. Without ``confirmed`` (``args[6]``) Android asks first and calls again
# with it set; a callback may set it, and may skip the call, which places none.
CALL_START = Target(_VOIP, "startCall", _USER_CALL + ("boolean",), "void", CALL_START_POINT,
                    contract=Contract(writable=(6,), result=True))
_GROUP_CALL = ("org.telegram.tgnet.TLRPC$Chat", "org.telegram.tgnet.TLRPC$InputPeer", "java.lang.String", "boolean")
_GROUP_HOST = ("android.app.Activity", _FRAGMENT, _ACCOUNT)
# Joining a chat's voice chat or live stream, or creating one (``createCall``, ``args[3]``); the first overload
# calls the second with ``checkJoiner`` null. A callback may skip the call: nothing is joined or created.
GROUP_CALL_START = Target(_VOIP, "startCall", _GROUP_CALL + _GROUP_HOST, "void", CALL_START_POINT, contract=_SKIPPABLE)
GROUP_CALL_CHECKED = Target(_VOIP, "startCall", _GROUP_CALL + ("java.lang.Boolean",) + _GROUP_HOST, "void",
                            CALL_START_POINT, contract=_SKIPPABLE)
# What the profile and the chat call to create a voice chat; it goes on to ``startCall`` with ``createCall`` set.
GROUP_CALL_ALERT = Target(_VOIP, "showGroupCallAlert",
                          (_FRAGMENT, "org.telegram.tgnet.TLRPC$Chat", "org.telegram.tgnet.TLRPC$InputPeer", "boolean",
                           _ACCOUNT), "void", CALL_START_POINT, contract=_SKIPPABLE)

_KEYBOARD = "org.telegram.messenger.BotInlineKeyboard"


def _no_color():
    from _ayu_javalib import telegram_messenger
    return telegram_messenger.BotInlineKeyboard.BackgroundColor.NONE


# The colour the chat screen draws a bot's button under a message with. A before hook that answers ``NONE``
# leaves those buttons plain. A button without a style answers ``NONE`` by itself, so a hook filtered to
# styled buttons is the same override. The keyboard under the input field does not ask this method.
BOT_BUTTON_COLOR = Target(_KEYBOARD + "$ButtonBot", "getColor", (), _KEYBOARD + "$BackgroundColor",
                          HookPoint("chat.bot_button.color", "hooks.override.bot_button_color"),
                          contract=Contract(constant=(_no_color,), spellings=("BotInlineKeyboard.BackgroundColor.NONE",),
                                            neutral_conditions=("this.button.style != null",)))

# Whether downloads finished that the person has not looked at; while it holds, Android's chat list shows its
# downloads button with the "done" icon. A hook that answers true keeps the button there. The method only reads.
UNVIEWED_DOWNLOADS = Target("org.telegram.messenger.DownloadController", "hasUnviewedDownloads", (), "boolean",
                            HookPoint("downloads.unviewed", "hooks.override.unviewed_downloads"),
                            contract=Contract(constant=(True,)))

TARGETS = {}
for _target in (ACTIVITY_RESULT, *ACTIVITY_EVENTS.values(), *CHAT_EVENTS.values(), ACCOUNT_NOTIFICATION,
                URL_OPEN, URL_OPEN_SYSTEM, SEND_MESSAGE, REACTION_SEND, MESSAGE_CONTENT, ADMIN_RANK_TAP,
                BOOST_COUNTER_TAP, EDGE_TO_EDGE, FEED_ADS, BROWSER_PAGE_SWIPE, CALL_ENTRY, CALL_START, GROUP_CALL_START, GROUP_CALL_CHECKED,
                GROUP_CALL_ALERT, BOT_BUTTON_COLOR, UNVIEWED_DOWNLOADS,
                *_ayu_xposed_screens.targets(Target, HookPoint, Contract),
                *_ayu_xposed_ui.targets(Target, HookPoint, Contract),
                *_ayu_ui_settings.targets(Target, HookPoint, Contract),
                *_ayu_xposed_helpers.targets(Target, HookPoint, Contract)):
    # Every overload Android declares under the name: ``hook_all_methods`` hooks them all.
    TARGETS[(_target.class_name, _target.method)] = TARGETS.get((_target.class_name, _target.method), ()) + (_target,)
# Every method name Android declares on a class the SDK knows whole. ``XposedBridge.hookAllMethods`` finds no
# method under another name: the SDK registers nothing and returns None, and so does the bridge.
DECLARED = {CALL_START.class_name: frozenset({
    "canRateCall", "doInitiateCall", "getDataSavingDefault", "getLogFile", "getLogFilePath", "getLogsDir",
    "initiateCall", "joinConference", "permissionDenied", "sendCallRating", "showCallDebugSettings",
    "showGroupCallAlert", "showRateAlert", "startCall"})}


def declares(class_name, method_name):
    """False only when Android's class is known to declare no method of that name."""
    return method_name in DECLARED.get(HOST_CLASSES.get(class_name, class_name), (method_name,))


# A host class whose objects are, for naming a hook target, instances of an Android class.
HOST_CLASSES = {"android.content.Context": "org.telegram.ui.LaunchActivity"}
_LIVE_RECEIVER = {target.method: target for overloads in TARGETS.values() for target in overloads if target.live_receiver}


def _lang():
    from _ayu_javalib import java_lang
    return java_lang


def _log(message):
    from android_utils import log
    log(message)


def android_class(value):
    """The Android class name of what a plugin passed as a class or ``java.lang.Class``, or None."""
    lang = _lang()
    if isinstance(value, lang.Class):
        name = value.getName()
    elif isinstance(value, type):
        name = _ayu_javalib.local_name(value)
    elif type(value).__name__ == "JavaClass":
        name = value._name
    elif type(value).__name__ == "RemoteObject":
        # A class handle and an instance carry the same class tag; only a class answers ``getName``.
        from ayu_bridge import BridgeError
        try:
            name = value._runtime.call("java.invoke", {"target": value, "name": "getName", "args": [], "kwargs": {}})
        except BridgeError:
            return None
    else:
        return None
    return HOST_CLASSES.get(name, name) if isinstance(name, str) else None


def mapped(class_name, method):
    """The targets of a class and method name, or None."""
    return TARGETS.get((HOST_CLASSES.get(class_name, class_name), method))


def _reflected(member):
    """The targets a ``java.lang.reflect.Method`` of the SDK's reflection names, or None."""
    reflected = _ayu_javalib.local_class("java.lang.reflect.Method")
    if reflected is None or not isinstance(member, reflected):
        return None
    class_name = android_class(member.getDeclaringClass())
    targets = None if class_name is None else mapped(class_name, member.getName())
    found = getattr(member, "_ayu_target", None)
    if targets is not None and found is not None:
        # Reflection selected one exact overload, including methods also exposed by a facade.
        targets = (found,) if found in targets else None
    return targets


def overload(class_name, method, types):
    """The target of a class and method name whose parameters are exactly ``types``, or None.

    ``types`` are what ``Class.getDeclaredMethod`` was given: classes, or Java type names.
    """
    names = [HOST_CLASSES.get(item, item) if isinstance(item, str) else android_class(item) for item in types]
    for target in mapped(class_name, method) or ():
        if [HOST_CLASSES.get(item, item) for item in target.parameters] == names:
            return target
    return None


def method_of(target):
    """The reflected ``Method`` of a target, as ``Class.getDeclaredMethod`` returns it; None without reflection."""
    from ayu_bridge import BridgeError, runtime
    lang = _lang()
    if target.point.name.startswith("python.ui."):
        from _ayu_javalib.java_reflect import Method
        return Method._selected_target(target.class_name, target, False)
    if target is ACCOUNT_NOTIFICATION:
        # A hook can describe this signature. The host does not expose a post method to invoke.
        return _ayu_javalib.local_class("java.lang.reflect.Method")._of(target.class_name, target.method, False)
    try:
        return runtime.jclass(target.class_name).getClass().getDeclaredMethod(target.method, *target.parameters)
    except (BridgeError, AttributeError, lang.Throwable):
        return None


@dataclass(frozen=True, eq=False)
class _ObjectExtra:
    """XCallback.Param wraps objects to distinguish them from plain Bundle values."""
    value: object


class MethodHookParam:
    """``XC_MethodHook.MethodHookParam`` built by the bridge for one firing of a point."""

    def __init__(self, method, this_object, args):
        self.method, self.thisObject, self.args = method, this_object, list(args)
        self._result, self._throwable, self._return_early, self._extra = None, None, False, None

    def getResult(self):
        return self._result

    def setResult(self, result):
        self._result, self._throwable, self._return_early = result, None, True

    def getThrowable(self):
        return self._throwable

    def hasThrowable(self):
        return self._throwable is not None

    def setThrowable(self, throwable):
        if throwable is not None and not isinstance(throwable, BaseException):
            raise TypeError("setThrowable takes an exception")
        self._throwable, self._result, self._return_early = throwable, None, True

    def getResultOrThrowable(self):
        if self._throwable is not None:
            raise self._throwable
        return self._result

    def getExtra(self):
        if self._extra is None:
            from ayu_bridge import runtime
            self._extra = runtime.jclass("android.os.Bundle")()
        return self._extra

    def setObjectExtra(self, key, value):
        self.getExtra().putSerializable(key, _ObjectExtra(value))

    def getObjectExtra(self, key):
        extra = self.getExtra().getSerializable(key)
        return extra.value if isinstance(extra, _ObjectExtra) else None


class _ContractArguments(list):
    """Fixed-arity arguments: an unsupported write must fail at the call site."""

    def __init__(self, values, writable):
        super().__init__(values)
        self._writable = frozenset(writable)

    def __setitem__(self, key, value):
        from ayu_bridge import UnsupportedAPI
        if type(key) is not int:
            raise UnsupportedAPI("This hook cannot resize or slice its arguments")
        index = key if key >= 0 else len(self) + key
        if not 0 <= index < len(self) or index not in self._writable:
            raise UnsupportedAPI("This hook cannot rewrite that argument")
        super().__setitem__(key, value)

    def _resize(self, *args, **kwargs):
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("This hook has a fixed argument list")

    __delitem__ = append = clear = extend = insert = pop = remove = _resize
    __iadd__ = __imul__ = reverse = sort = _resize


class _ContractParam(MethodHookParam):
    """Apply the same restricted callback contract to dynamically registered hooks."""

    def __init__(self, method, this_object, args, contract):
        self._contract = contract
        self._arguments = _ContractArguments(args, contract.writable)
        self.method, self.thisObject = method, this_object
        self._result, self._throwable, self._return_early, self._extra = None, None, False, None

    @property
    def args(self):
        return self._arguments

    @args.setter
    def args(self, value):
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("This hook cannot replace its argument list")

    def setResult(self, result):
        if not self._contract.result:
            from ayu_bridge import UnsupportedAPI
            raise UnsupportedAPI("This hook cannot replace the result or suppress the call")
        super().setResult(result)

    def setThrowable(self, throwable):
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("This hook cannot throw into the native caller")


@dataclass(frozen=True, eq=False)
class _Callback:
    """One Xposed callback per registration, shared by its overloads."""
    _handler: object
    priority: int

    PRIORITY_HIGHEST = 10000
    PRIORITY_DEFAULT = PRIORITY_DEFAULT
    PRIORITY_LOWEST = -10000

    def __getattr__(self, name):
        # Preserve access to the Python handler's attributes (e.g. BaseHook.plugin).
        return getattr(self._handler, name)


class Unhook:
    """``XC_MethodHook.Unhook``."""

    def __init__(self, hook):
        self._hook = hook

    def getHookedMethod(self):
        return method_of(self._hook.target)

    def getCallback(self):
        return self._hook.callback

    def unhook(self):
        hook = self._hook
        point = hook.target.point
        routed = point in _DISPATCHERS
        if hook.active and _lang().active_scope() is not None and hook.store is not _store():
            from ayu_bridge import BridgeError
            raise BridgeError("OWNERSHIP", "Hook belongs to another plugin generation")
        if hook.active and (point in (CHAT_LIFECYCLE, ACCOUNT_CHANGE, SEND_POINT) or routed or _is_override(hook.target)
                            or _ayu_xposed_screens.handles(hook.target)):
            from ayu_bridge import runtime
            import _ayu_threads
            if _ayu_threads.off_queue(runtime):
                return _ayu_threads.marshal(runtime, self.unhook)
            if not routed and hook.store is not _store():
                return
            if _is_override(hook.target):
                # Commit locally only after the host accepts the last removal.
                if runtime.require().state != "unloading":
                    _sync_override(point, hook.store, removing=hook)
            elif point is SEND_POINT:
                if runtime.require().state != "unloading":
                    _route_send(runtime.require().instance, hook.store, removing=hook)
            elif routed and hook.store is _store():
                _route(point, hook.store, removing=hook)
            elif not routed and len(hook.store[hook.target]) == 1 and runtime.require().state != "unloading":
                if point is ACCOUNT_CHANGE:
                    _unsubscribe_account()
                elif _ayu_xposed_screens.handles(hook.target):
                    _ayu_xposed_screens.unsubscribe(hook.target)
                else:
                    _unsubscribe_chat(hook.target)
        if hook.active:
            hook.active = False
            installed = hook.store.get(hook.target, [])
            if hook in installed:
                installed.remove(hook)

    cancel = dispose = unhook


class _Hook:
    __slots__ = ("target", "callback", "priority", "order", "before", "after", "before_filters", "after_filters",
                 "active", "store")


_order = itertools.count()


def _store():
    """Hooks of the current plugin generation by target, each list in firing order."""
    return _lang().scoped_store("xposed_hooks")


def _filters(source, hook):
    """Android's ``cast_to_array_list`` over a ``__hook_filters__`` value, as ``HookFilterData``."""
    from ayu_bridge import UnsupportedAPI
    from base_plugin import HookFilter, HookFilterData
    values = source(hook) if callable(source) else source
    result = []
    for item in values or ():
        item = item.filter_data if isinstance(item, HookFilter) else item
        if not isinstance(item, HookFilterData):
            raise TypeError("Expected HookFilter or HookFilterData")
        pending = [item]
        while pending:
            current = pending.pop()
            if current.filter_type == "condition" and _condition(current.mvel_expression) is ...:
                reason = _condition_error(current.mvel_expression)
                raise UnsupportedAPI(f"This MVEL hook filter condition is not evaluated ({reason}); filter in the callback")
            pending.extend(current.or_filters or ())
        result.append(item)
    return result


@functools.lru_cache(maxsize=256)
def _compiled(text):
    import _ayu_mvel
    try:
        return _ayu_mvel.compile(text, hook=True), None
    except _ayu_mvel.Unsupported as error:
        return ..., str(error)


def _condition(text):
    """The parsed expression of a condition filter; None where Android's filter never passes, ``...`` when unsupported."""
    # Android keeps only a string (``to_java_filter``) and answers false without one; a blank one evaluates to null.
    if not isinstance(text, str) or not text.strip():
        return None
    return _compiled(text)[0]


def _condition_error(text):
    return _compiled(text)[1]


def _passes_condition(item, param, is_before):
    import _ayu_mvel
    tree = _condition(item.mvel_expression)
    if tree is None or tree is ...:
        return False
    variables = {"param": param, "result": None if is_before else param.getResult(), "object": item.object}
    from ayu_bridge import BridgeError
    try:
        passes, known = _ayu_mvel.evaluate_filter(tree, variables, param.thisObject)
    except BridgeError:
        passes, known = False, False
    if not known:
        logged = _lang().scoped_store("xposed_unknown_filters")
        if item.mvel_expression not in logged and len(logged) < 64:
            # Once per expression: Android may run the hook where a model of the SDK could not answer.
            logged[item.mvel_expression] = True
            _log(f"A hook is skipped where its filter {item.mvel_expression!r} reads something the SDK does not model")
    return passes


def _is_instance(value, clazz):
    lang = _lang()
    if isinstance(clazz, lang.Class):
        return clazz.isInstance(value)
    if isinstance(clazz, type):
        return isinstance(value, clazz)
    name = getattr(clazz, "_name", None)
    return isinstance(name, str) and getattr(value, "_class_name", None) == name


def _passes(item, param, is_before):
    """``HookFilter.execute``."""
    kind = item.filter_type
    if kind == "or":
        return any(_passes(inner, param, is_before) for inner in item.or_filters or ())
    if kind == "condition":
        return _passes_condition(item, param, is_before)
    if kind.startswith("argument_"):
        index = item.arg_index
        if type(index) is not int or not 0 <= index < len(param.args):
            return False
        value = param.args[index]
    elif kind.startswith("result_"):
        if is_before:
            return False
        value = param.getResult()
    else:
        return False
    test = kind.partition("_")[2]
    if test == "equal":
        return value == item.object
    if test == "not_equal":
        return value != item.object
    if test == "is_instance_of":
        return item.instance_of is not None and _is_instance(value, item.instance_of)
    if test == "is_null":
        return value is None
    if test == "not_null":
        return value is not None
    if test == "is_true":
        return value is True
    if test == "is_false":
        return value is False
    return False


def _phases(plugin, xposed_hook, before, after, before_filters, after_filters, *, observer=False):
    """``(callback, before, after, before filters, after filters)`` as Android's ``__get_java_callback_instance``.

    None when the hook type cannot be determined, which Android logs before it returns None.
    """
    from base_plugin import BaseHook, MethodHook, MethodReplacement
    if xposed_hook is None and before is None and after is None:
        raise TypeError("xposed_hook or before or after cannot be None")
    if xposed_hook:
        hook = xposed_hook
        replace = getattr(hook, "replace_hooked_method", None)
        if isinstance(hook, MethodReplacement) or not isinstance(hook, MethodHook) and callable(replace):
            if observer:
                from ayu_bridge import UnsupportedAPI
                raise UnsupportedAPI("A lifecycle observer cannot replace a method")

            def replaced(param):
                # ``XC_MethodReplacement``: the returned value is the result and the original never runs.
                try:
                    param.setResult(replace(param))
                except BaseException as error:
                    _log(f"Method replacement failed: {type(error).__name__}")
                    param.setResult(None)
            return hook, replaced, None, [], []
        phases, filters = [], []
        for phase in ("before", "after"):
            name = phase + "_hooked_method"
            method = getattr(hook, name, None)
            implementation = getattr(method, "__func__", method)
            if not callable(method) or (isinstance(hook, MethodHook) and implementation is getattr(MethodHook, name)):
                phases.append(None)
                filters.append([])
                continue
            phases.append(method)
            # Android's BaseHook methods carry @fn_hook_filters. An override
            # instead uses its own decorator, even in a BaseHook subclass.
            source = (getattr(hook, phase + "_filters") if implementation is getattr(BaseHook, name)
                      else getattr(method, "__hook_filters__", None))
            filters.append(_filters(source, hook))
        if all(method is None for method in phases) and not isinstance(hook, MethodHook):
            return None
        return hook, *phases, *filters
    if not (before or after) or (before and not callable(before)) or (after and not callable(after)):
        raise TypeError("xposed_hook or before or after cannot be None")
    hook = BaseHook(plugin, before=before, after=after, before_filters=before_filters, after_filters=after_filters)
    return (hook, hook.before_hooked_method if before else None, hook.after_hooked_method if after else None,
            _filters(before_filters, hook) if before else [], _filters(after_filters, hook) if after else [])


def _install(plugin, targets, xposed_hook, priority, before, after, before_filters, after_filters):
    from ayu_bridge import BridgeError, runtime
    import _ayu_operations
    scope = runtime.require()
    point = targets[0].point
    screen = _ayu_xposed_screens.handles(targets[0])
    if point in (CHAT_LIFECYCLE, ACCOUNT_CHANGE, SEND_POINT) or point in _DISPATCHERS or screen or _is_override(targets[0]):
        import _ayu_threads
        if _ayu_threads.off_queue(runtime):
            return _ayu_threads.marshal(runtime, _install, plugin, targets, xposed_hook, priority, before, after,
                                        before_filters, after_filters)
    if scope.state == "unloading":
        raise BridgeError("PLUGIN_UNLOADING", "Cannot register during unload")
    if any(_local_target(target) for target in targets) and scope.metadata.get(LOCAL_SCOPE_KEY) != LOCAL_SCOPE:
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("Python-local helper hooks require explicit __ayu_hook_scope__ = 'python_local'")
    for target in targets:
        if target.point.operation is not None:
            _ayu_operations.require(target.point.operation, f"A hook on {target.label}")
    phases = _phases(plugin, xposed_hook, before, after, before_filters, after_filters,
                     observer=point in (ACTIVITY_LIFECYCLE, CHAT_LIFECYCLE, ACCOUNT_CHANGE) or screen)
    if phases is None:
        _log(f"Could not determine hook type for {type(xposed_hook).__name__}.")
        return None
    if point is SEND_POINT and phases[2] is not None:
        from ayu_bridge import UnsupportedAPI
        raise UnsupportedAPI("sendMessage only provides a before hook")
    if point is ACCOUNT_CHANGE:
        event = _account_filter(phases)
    priority = _ayu_javalib.unbox(priority)
    if priority is not None and type(priority) is not int:
        raise TypeError("priority must be an int")
    if priority is not None and not -2 ** 31 <= priority < 2 ** 31:
        raise ValueError("Hook priority must fit Int32")
    for target in targets:
        if target.contract is not None and not target.contract.before and phases[1] is not None:
            from ayu_bridge import UnsupportedAPI
            raise UnsupportedAPI(f"{target.method} only provides an after observer")
        if _is_override(target):
            _require_constant(target, phases)
        elif target.contract is not None and not target.contract.after and phases[2] is not None:
            from ayu_bridge import UnsupportedAPI
            raise UnsupportedAPI(f"{target.method} only provides a before hook")
    store = _store()
    if sum(len(items) for items in store.values()) + len(targets) > MAX_HOOKS:
        raise BridgeError("RESOURCE_LIMIT", "Method hook limit reached")
    # All overloads of a mapped method share one point. Publish its priority before
    # installing any callback so host refusal leaves the previous chain intact.
    priority = PRIORITY_DEFAULT if priority is None else priority
    if point in _DISPATCHERS:
        _route(point, store, adding=priority)
    elif point is SEND_POINT:
        _route_send(plugin, store, adding=priority)
    elif _is_override(targets[0]):
        _sync_override(point, store)
    callback = _Callback(phases[0], priority)
    unhooks = []
    for target in targets:
        hook = _Hook()
        hook.target, hook.store, hook.active = target, store, True
        hook.callback = callback
        hook.before, hook.after, hook.before_filters, hook.after_filters = phases[1:]
        hook.priority, hook.order = priority, next(_order)
        installed = store.setdefault(target, [])
        if target.point is CHAT_LIFECYCLE and not installed:
            _subscribe_chat(target)
        elif target.point is ACCOUNT_CHANGE and not installed:
            _subscribe_account(event)
        elif _ayu_xposed_screens.handles(target) and not installed:
            _ayu_xposed_screens.subscribe(target)
        installed.append(hook)
        # Xposed runs the higher priority first; equal priorities keep the order they were added in.
        installed.sort(key=lambda item: (-item.priority, item.order))
        unhooks.append(Unhook(hook))
    return unhooks


def _is_override(target):
    return target.contract is not None and target.contract.constant is not None


class _ProbeParam(MethodHookParam):
    """The param of a static override's one trial run: there is no call for it to describe."""

    def __init__(self, label):
        self._label = label
        self._result, self._throwable, self._return_early, self._extra = None, None, False, None

    def __getattr__(self, name):
        if name in ("args", "thisObject", "method"):
            from ayu_bridge import UnsupportedAPI
            raise UnsupportedAPI(f"A hook on {self._label} is served as a constant and cannot read param.{name}")
        raise AttributeError(name)


def _expected(contract):
    """The constant of a static override; one that lives in a provider is named by a function."""
    value = contract.constant[0]
    return value() if callable(value) else value


def _neutral(filters, contract):
    """Whether every filter is a condition under which the method answers the constant by itself."""
    return all(item.filter_type == "condition" and isinstance(item.mvel_expression, str)
               and " ".join(item.mvel_expression.split()) in contract.neutral_conditions for item in filters)


def _require_constant(target, phases):
    """Refuse a hook on a static-override target unless every phase of it sets the target's constant.

    The callback runs once, here, with a param that has no call to read; the host then holds a
    flag and the callback is never run again. A callback that reads the call, sets another value
    or sets it only after the method (where the method has side effects) cannot be served.
    """
    from ayu_bridge import BridgeError, UnsupportedAPI
    _, before, after, before_filters, after_filters = phases
    contract, expected = target.contract, _expected(target.contract)
    served = (_neutral(before_filters, contract) and _neutral(after_filters, contract)
              and (before is not None or after is not None))
    for function, allowed in ((before, True), (after, contract.after)):
        if function is None or not served:
            continue
        probe = _ProbeParam(target.label)
        try:
            function(probe)
        except BridgeError:
            served = False
            continue
        served = (allowed and probe._return_early and probe._throwable is None
                  and type(probe._result) is type(expected) and probe._result == expected)
    if not served:
        raise UnsupportedAPI(f"A hook on {target.label} is served only when it sets the constant {expected!r} "
                             "without reading the call")


def _sync_override(point, store, *, removing=None):
    """Tell the host whether this generation overrides ``point``: once when its first hook is added, once when the last goes."""
    if point.operation is None:
        return
    from ayu_bridge import runtime
    enabled = removing is None or any(hook.active and hook is not removing
                                      for target, hooks in store.items() if target.point is point for hook in hooks)
    state = _lang().scoped_store("xposed_override." + point.name)
    if state.get("enabled", False) != enabled:
        runtime.call(point.operation, {"enabled": enabled})
        state["enabled"] = enabled


def _account_filter(phases):
    from ayu_bridge import UnsupportedAPI, runtime
    import _ayu_operations
    for operation in _NOTIFICATION_OPS:
        _ayu_operations.require(operation, ACCOUNT_NOTIFICATION.label)
    entry = runtime.capabilities.get("members", {}).get(ACCOUNT_NOTIFICATION.class_name)
    if (not entry or "getGlobalInstance" not in entry["static_methods"] or "activeAccountChanged" not in entry["static_fields"]
            or not {"addObserver", "removeObserver"}.issubset(entry["methods"])
            or runtime.capabilities["proxy_interfaces"].get(_NOTIFICATION_DELEGATE) != ["didReceivedNotification"]):
        raise UnsupportedAPI("Global account notifications are unavailable")
    event = runtime.jclass(ACCOUNT_NOTIFICATION.class_name).activeAccountChanged
    filters = phases[4]
    if (phases[1] is not None or phases[2] is None or type(event) is not int or len(filters) != 1
            or filters[0].filter_type != "argument_equal" or type(filters[0].arg_index) is not int
            or filters[0].arg_index != 0 or type(filters[0].object) is not int or filters[0].object != event):
        raise UnsupportedAPI("Only an after observer filtered to activeAccountChanged is available")
    return event


def _subscribe_account(event):
    from ayu_bridge import ProtocolError, RemoteObject, runtime
    from client_utils import account_scope
    route = _lang().scoped_store("xposed_account_route")
    center = runtime.jclass(ACCOUNT_NOTIFICATION.class_name).getGlobalInstance()
    if not isinstance(center, RemoteObject) or center._class_name != ACCOUNT_NOTIFICATION.class_name:
        raise ProtocolError("Invalid global notification center")

    def changed(identifier, account, args):
        runtime.require(callback.scope)
        if (type(identifier) is not int or identifier != event or type(account) is not int
                or account != -1 or not isinstance(args, list) or len(args) != 1
                or type(args[0]) is not int or not 0 <= args[0] < 2 ** 63):
            raise ProtocolError("Invalid active account change")
        with account_scope(args[0]):
            fire(ACCOUNT_NOTIFICATION, center, [identifier, args])

    # Keep the precise callback reference to revoke queued events on the last unhook.
    callback = runtime.callback(changed)
    try:
        proxy = runtime.call("java.proxy", {"interfaces": [_NOTIFICATION_DELEGATE],
                                           "callbacks": {"didReceivedNotification": callback}})
        if not isinstance(proxy, RemoteObject) or proxy._class_name != _NOTIFICATION_DELEGATE:
            raise ProtocolError("Invalid notification delegate")
        center.addObserver(proxy, event)
    except BaseException:
        callback.scope.callbacks.pop(callback.callback_id, None)
        raise
    route.update(center=center, proxy=proxy, event=event, callback=callback)


def _unsubscribe_account():
    route = _lang().scoped_store("xposed_account_route")
    route["center"].removeObserver(route["proxy"], route["event"])
    callback = route["callback"]
    callback.scope.callbacks.pop(callback.callback_id, None)
    route.clear()


def _subscribe_chat(target):
    """One revocable callback per observed method, shared by all its priorities."""
    from ayu_bridge import runtime
    routes = _lang().scoped_store("xposed_chat_routes")
    callback = runtime.callback(functools.partial(_deliver_chat, target))
    try:
        runtime.call(CHAT_LIFECYCLE.operation, {"method": target.method, "callback": callback})
    except BaseException:
        callback.scope.callbacks.pop(callback.callback_id, None)
        raise
    routes[target] = callback


def _unsubscribe_chat(target):
    from ayu_bridge import runtime
    routes = _lang().scoped_store("xposed_chat_routes")
    runtime.call(CHAT_LIFECYCLE.operation, {"method": target.method, "callback": None})
    callback = routes.pop(target)
    # A queued notification must not reach a later subscription to the same method.
    callback.scope.callbacks.pop(callback.callback_id, None)


def _deliver_chat(target, identity, info):
    """Use the emitting controller's snapshot even if another chat is now on top."""
    from ayu_bridge import ProtocolError
    from _ayu_javalib.telegram_ui import ChatActivity
    if (not isinstance(identity, str) or not 1 <= len(identity) <= 64 or not isinstance(info, dict)
            or set(info) - {"thread_id"} != {"account", "dialog_id", "topic_id", "chat_mode"}
            or any(type(value) is not int for value in info.values())
            or ("thread_id" in info and (info["topic_id"] != 0 or not 0 < info["thread_id"] < 2 ** 63))
            or not 0 <= info["account"] < 2 ** 63 or not 0 < abs(info["dialog_id"]) < 2 ** 63
            or not -2 ** 31 <= info["topic_id"] < 2 ** 31 or info["chat_mode"] not in (0, 1, 2)):
        raise ProtocolError("Invalid chat visibility snapshot")
    screens = _lang().scoped_store("xposed_chat_screens")
    if "live" not in screens:
        screens["live"] = weakref.WeakValueDictionary()
    key = (identity, info["account"], info["dialog_id"], info["topic_id"], info["chat_mode"], info.get("thread_id"))
    chat = screens["live"].get(key)
    if chat is None:
        chat = ChatActivity()
        screens["live"][key] = chat
    chat._info = dict(info, kind="chat")
    from client_utils import account_scope
    with account_scope(info["account"]):
        fire(target, chat, [])


def _route_send(plugin, store, *, adding=None, removing=None):
    from _ayu_hooks import route_send_method
    priorities = [hook.priority for hook in store.get(SEND_MESSAGE, ()) if hook is not removing]
    if adding is not None:
        priorities.append(adding)
    route_send_method(plugin, max(priorities, default=None))


def _deliver_url(url, system_browser):
    """The host's ``hooks.url_open`` callback: ``{"url": ...}``, None for a cancelled opening."""
    return {"url": open_url(url, system_browser=system_browser is True) if isinstance(url, str) else url}


def _account_event(callback):
    @functools.wraps(callback)
    def scoped(account, *args):
        from client_utils import account_scope
        with account_scope(account):
            return callback(account, *args)
    return scoped


@_account_event
def _deliver_reaction(account, message, reactions, added, big, add_to_recent):
    """The host's ``hooks.reaction_send`` callback: ``{"big": ...}``, the flag the reaction is sent with."""
    return {"big": send_reaction(account, message, reactions, added, big, add_to_recent)}


@_account_event
def _deliver_copy(account, message, text):
    """The host's ``hooks.message_copy`` callback: ``{"text": ...}``, the text to put on the clipboard."""
    return {"text": copied_text(account, message, text)}


@_account_event
def _deliver_call(account, peer_id, video, confirmed, stage, invite=None):
    """The host's ``hooks.call_start`` callback: ``{"confirmed": ...}``, None for a call a hook skipped.

    ``stage`` is ``entry`` or ``confirmed`` for a call to a user, and ``join``, ``create`` or ``recreate``
    for a chat's voice chat, whose answer is true unless a hook skipped it.
    """
    if stage in GROUP_STAGES:
        return {"confirmed": True if start_group_call(account, peer_id, stage, invite) else None}
    if stage not in ("entry", "confirmed"):
        from ayu_bridge import ProtocolError
        raise ProtocolError("Host sent an invalid call event")
    return {"confirmed": start_call(account, peer_id, video, confirmed, entry=stage == "entry")}


# The function the host calls for a point it raises itself: one per plugin generation.
_DISPATCHERS = {URL_OPEN_POINT: _deliver_url, REACTION_SEND_POINT: _deliver_reaction, MESSAGE_COPY_POINT: _deliver_copy,
                CALL_START_POINT: _deliver_call}


def _route(point, store, *, adding=None, removing=None):
    """Give the host this generation's dispatcher of ``point``, at its highest hook priority.

    Xposed orders the callbacks of every plugin in one list; the host asks plugin by plugin, so a
    plugin stands where its highest-priority hook does.
    """
    from ayu_bridge import runtime
    priorities = [hook.priority for target, hooks in store.items() if target.point is point
                  for hook in hooks if hook is not removing]
    if adding is not None:
        priorities.append(adding)
    route = _lang().scoped_store("xposed_route." + point.name)
    if removing is not None and ("priority" not in route or runtime.require().state == "unloading"):
        return
    if not priorities:
        # Leave a pass-through for calls already queued. A new subscription
        # gets a fresh callback id so it cannot consume those old events.
        runtime.call(point.operation, {"priority": None, "callback": route["callback"]})
        route.pop("priority", None)
        return
    priority = max(priorities)
    if removing is not None and priority >= removing.priority:
        return
    if route.get("priority") == priority:
        return
    previous = route.get("callback")
    callback = previous if "priority" in route else runtime.callback(_DISPATCHERS[point])
    try:
        runtime.call(point.operation, {"priority": priority, "callback": callback})
    except BaseException:
        if callback is not previous:
            callback.scope.callbacks.pop(callback.callback_id, None)
        raise
    if previous and previous is not callback:
        previous.scope.callbacks.pop(previous.callback_id, None)
    route.update(priority=priority, callback=callback)


def hook_method(plugin, member, xposed_hook=None, priority=None, *, before=None, after=None,
                before_filters=None, after_filters=None):
    """``BasePlugin.hook_method`` for a reflected method a point serves; ``NotImplemented`` for any other member.

    Returns one ``Unhook``, or None when the hook type cannot be determined (Android logs and returns None).
    An exact reflected signature installs only that overload.
    """
    targets = _reflected(member)
    if targets is None or ACCOUNT_NOTIFICATION in targets:
        return NotImplemented
    unhooks = _install(plugin, list(targets), xposed_hook, priority, before, after, before_filters, after_filters)
    return unhooks[0] if unhooks else None


def hook_all_methods(plugin, hook_class, method_name, xposed_hook=None, priority=None, *, before=None, after=None,
                     before_filters=None, after_filters=None):
    """``BasePlugin.hook_all_methods`` for a mapped class and name: a list of ``Unhook``; else ``NotImplemented``."""
    class_name = android_class(hook_class)
    if class_name is not None and not declares(class_name, method_name):
        return None
    overloads = mapped(class_name, method_name) if class_name is not None else None
    if overloads is None or SEND_MESSAGE in overloads:
        return NotImplemented
    return _install(plugin, list(overloads), xposed_hook, priority, before, after, before_filters, after_filters)


def _run(function, filters, param, is_before, label):
    if function is None:
        return
    from ayu_bridge import BridgeError
    previous = param._result, param._throwable, param._return_early
    try:
        if not all(_passes(item, param, is_before) for item in filters):
            return
        function(param)
    except BridgeError as error:
        param._result, param._throwable, param._return_early = previous
        # ``PyMethodHook`` catches everything a callback throws; a bridge failure is still worth its code.
        if _lang().active_scope() is not None:
            _log(f"Hook callback on {label} failed: {error.code}")
    except BaseException as error:
        param._result, param._throwable, param._return_early = previous
        if _lang().active_scope() is not None:
            _log(f"Hook callback on {label} failed: {type(error).__name__}")


def fire(target, this_object, args, original=None):
    """Raise ``target`` for the current plugin generation, as ``XposedBridge.handleHookedMethod`` runs its hooks.

    Before hooks run from the highest priority down and stop after one that set a result or a
    throwable; the after hooks of those that ran follow in reverse. ``original`` stands for the
    hooked method where its result matters: it is called with the arguments the before hooks left,
    unless one of them skipped it, and what it returns is the result the after hooks see. A point
    without it has nothing to run between the phases. Returns the ``MethodHookParam``.
    """
    scope = _lang().active_scope()

    def generation_live():
        if scope is None:
            return True
        from ayu_bridge import runtime
        return scope.state in ("loading", "active") and runtime.scopes.get(scope.plugin_id) is scope

    hooks = [hook for hook in _store().get(target, ()) if hook.active] if generation_live() else []
    method = method_of(target) if hooks else None
    if target.contract is not None and target.contract.constant is None:
        param = _ContractParam(method, this_object, args, target.contract)
    else:
        param = MethodHookParam(method, this_object, args)
    ran = 0
    for hook in hooks:
        if not generation_live():
            break
        ran += 1
        _run(hook.before, hook.before_filters, param, True, target.label)
        if param._return_early:
            break
    # What the original method would have been called with, and whether Xposed would have skipped it.
    param._call_args, param._call_skipped = list(param.args), param._return_early
    if original is not None and not param._return_early:
        try:
            param._result = original(param._call_args)
        except Exception as error:
            # The after phase observes the original exception and may recover it.
            param._result, param._throwable = None, error
    # An individual unhook keeps this call's snapshot. Unloading revokes the whole generation immediately.
    for hook in reversed(hooks[:ran]):
        if not generation_live():
            break
        _run(hook.after, hook.after_filters, param, False, target.label)
    if original is None and param.hasThrowable() and generation_live():
        _log(f"A hook on {target.label} set {type(param.getThrowable()).__name__}; the bridge has no caller to throw it to")
    return param


def hook_count(target):
    return sum(1 for hook in _store().get(target, ()) if hook.active)


def activity_event(event, notify):
    """Wrap the plugin's normal app event with observers of the same transition."""
    from ayu_bridge import BridgeError, ProtocolError, RemoteObject, runtime
    target = ACTIVITY_EVENTS.get(event.value)
    if target is None or not hook_count(target):
        notify(event)
        return
    try:
        activity = runtime.call(ACTIVITY_LIFECYCLE.operation)
        if not isinstance(activity, RemoteObject) or activity._class_name != "android.content.Context":
            raise ProtocolError("Invalid lifecycle activity context")
    except BridgeError as error:
        # Losing an account must not take away the plugin's ordinary lifecycle callback.
        notify(event)
        if error.code != "ACCOUNT_UNAVAILABLE":
            raise
        _log("Activity hook skipped because no account is active")
        return

    def original(args):
        notify(event)

    fire(target, activity, [], original=original)


def open_url(url, context=None, system_browser=False):
    """Raise ``url.open`` for a URL the app is about to open: the URL to open, or None when a hook cancelled it.

    A before hook cancels by setting a result or a throwable (Xposed then skips the original) and
    rewrites by replacing ``args[1]``; ``Browser.openUrl`` itself returns at once for a null URL.
    The after phase runs before the app opens the URL: the method is void and nothing reads its result.
    """
    target = URL_OPEN_SYSTEM if system_browser else URL_OPEN
    if not hook_count(target):
        return url
    if context is None:
        from ayu_bridge import runtime
        context = runtime.jclass("org.telegram.messenger.ApplicationLoader").applicationContext
    param = fire(target, None, [context, url])
    if param._call_skipped or len(param._call_args) < 2 or param._call_args[1] is None:
        return None
    return str(param._call_args[1])


def start_call(account, user_id, video, confirmed, entry=True):
    """Raise ``call.start`` for a call to a user the person is starting: ``confirmed`` as the hooks left it, or None.

    ``entry`` is the tap that starts the call: Android enters through the overload without ``confirmed``,
    which is raised first; the call after the person confirmed goes straight to the other.

    None is a call a before hook or a replacement skipped: the app places none and asks nothing.
    False makes the app ask before it calls, as Android does without ``confirmed``; True places the call.
    The arguments are Android's: the user, whether it is a video call, whether the user takes video
    calls (false while the full user is not cached, as on Android), the activity, the cached full
    user or None, the account and ``confirmed``.
    """
    from ayu_bridge import BridgeError, ProtocolError, runtime
    if type(video) is not bool or type(confirmed) is not bool or type(user_id) is not int or type(account) is not int:
        raise ProtocolError("Host sent an invalid call event")
    if not hook_count(CALL_START) and not (entry and hook_count(CALL_ENTRY)):
        return confirmed
    from _ayu_javalib import telegram_messenger, telegram_tl
    try:
        user = telegram_messenger._peer(account, "user", user_id, telegram_tl.TLRPC.User)
    except BridgeError:
        user = None
    if user is None:
        _log("A call to a user the app cannot describe passes the hooks on " + CALL_START.label + " by")
        return confirmed
    try:
        full = telegram_messenger._peer(account, "user_full", user_id, telegram_tl.TLRPC.UserFull)
    except BridgeError:
        full = None
    args = [user, video, bool(full is not None and getattr(full, "video_calls_available", False)),
            runtime.jclass("org.telegram.messenger.ApplicationLoader").applicationContext, full,
            runtime.jclass("org.telegram.messenger.AccountInstance").getInstance(account), confirmed]
    if entry and fire(CALL_ENTRY, None, args[:6])._call_skipped:
        return None
    param = fire(CALL_START, None, args)
    if param._call_skipped:
        return None
    value = _ayu_javalib.unbox(param._call_args[6]) if len(param._call_args) > 6 else confirmed
    # Chaquopy turns a Python bool (or a ``Boolean`` box) into the Java ``boolean``; any other value fails the call on Android.
    return value if type(value) is bool else confirmed


GROUP_STAGES = ("join", "create", "recreate")


def start_group_call(account, chat_id, stage, invite=None):
    """Raise ``call.start`` for a chat's voice chat the person joins or creates: False when a hook skipped it.

    Android's order: creating goes through ``showGroupCallAlert`` (``recreate`` is true from the chat's
    service message) and then ``startCall`` with ``createCall`` set; joining is ``startCall`` with the
    invite hash of a link. The shorter ``startCall`` calls the longer with ``checkJoiner`` null. The
    fragment arguments are None: the bridge has no ``BaseFragment`` of the screen that asked.
    """
    from ayu_bridge import BridgeError, ProtocolError, runtime
    if type(account) is not int or type(chat_id) is not int or stage not in GROUP_STAGES or not (invite is None or isinstance(invite, str)):
        raise ProtocolError("Host sent an invalid call event")
    create = stage != "join"
    order = ((GROUP_CALL_ALERT,) if create else ()) + (GROUP_CALL_START, GROUP_CALL_CHECKED)
    if not any(hook_count(target) for target in order):
        return True
    from _ayu_javalib import telegram_messenger, telegram_tl
    try:
        chat = telegram_messenger._peer(account, "chat", chat_id, telegram_tl.TLRPC.Chat)
    except BridgeError:
        chat = None
    if chat is None:
        _log("A voice chat of a chat the app cannot describe passes the hooks on " + GROUP_CALL_START.label + " by")
        return True
    activity = runtime.jclass("org.telegram.messenger.ApplicationLoader").applicationContext
    instance = runtime.jclass("org.telegram.messenger.AccountInstance").getInstance(account)
    arguments = {GROUP_CALL_ALERT: [None, chat, None, stage == "recreate", instance],
                 GROUP_CALL_START: [chat, None, invite, create, activity, None, instance],
                 GROUP_CALL_CHECKED: [chat, None, invite, create, None, activity, None, instance]}
    return not any(fire(target, None, arguments[target])._call_skipped for target in order)


class _Applied:
    """The ``Runnable`` Android's chat screen passes to redraw the message once the server answered.

    The app redraws a message when its stored reactions change, so there is nothing left to run.
    """

    def run(self):
        return None


def _visible_reaction(value):
    """A ``VisibleReaction`` of the host's ``{"emoticon"}``, ``{"document_id"}`` or ``{"star"}`` description."""
    from ayu_bridge import ProtocolError, runtime
    reaction = runtime.jclass(_VISIBLE_REACTION)
    if isinstance(value, dict) and len(value) == 1:
        if isinstance(value.get("emoticon"), str):
            return reaction.fromEmojicon(value["emoticon"])
        if type(value.get("document_id")) is int:
            return reaction.fromCustomEmoji(value["document_id"])
        if value.get("star") is True:
            return reaction.asStar()
    raise ProtocolError("Host sent an invalid reaction")


def send_reaction(account, message, reactions, added, big, add_to_recent):
    """Raise ``reaction.send`` for a reaction the user is setting or removing: the ``big`` flag to send it with.

    ``reactions`` are the reactions the message will have chosen, ``added`` the one being set
    (None when one is removed), each as the host describes it. Only ``args[3]`` is read back: a
    hook that sets a result or a throwable cannot stop a reaction the app already shows, which
    static preflight refuses and this logs.
    """
    from ayu_bridge import BridgeError, ProtocolError, runtime
    if type(big) is not bool or type(add_to_recent) is not bool or not isinstance(reactions, list):
        raise ProtocolError("Host sent an invalid reaction event")
    if not hook_count(REACTION_SEND):
        return big
    import client_utils
    from _ayu_javalib import telegram_tl
    chosen = telegram_tl._array_list([_visible_reaction(item) for item in reactions])
    try:
        fragment = client_utils.get_last_fragment()
    except BridgeError:
        fragment = None
    args = [_message_object(account, message), chosen,
            None if added is None else _visible_reaction(added), big, add_to_recent, fragment, _Applied()]
    param = fire(REACTION_SEND, client_utils.get_send_messages_helper(account), args)
    if param._call_skipped:
        _log("A hook on " + REACTION_SEND.label + " skipped the call; the reaction is sent as the app set it")
        return big
    value = _ayu_javalib.unbox(param._call_args[3]) if len(param._call_args) > 3 else big
    # Chaquopy turns a Python bool (or a ``Boolean`` box) into the Java ``boolean``; any other value fails the call on Android.
    return value if type(value) is bool else big


def _message_object(account, message):
    from ayu_bridge import ProtocolError, runtime
    from _ayu_javalib import telegram_tl
    owner = telegram_tl.from_bridge(message, telegram_tl.TLRPC.Message)
    if owner is None:
        raise ProtocolError("Host sent a hook event without its message")
    return runtime.jclass("org.telegram.messenger.MessageObject")(account, owner)


def _builder(text):
    """The ``SpannableStringBuilder`` Android's method returns, as the SDK's own class: ``str()`` of it is the text."""
    from _ayu_javalib import android_text
    return android_text.SpannableStringBuilder(text)


def copied_text(account, message, text):
    """Raise ``message.copy`` for the text the app is about to copy for one message: the text to copy.

    Android's message menu calls ``getMessageContent(message, 0, false)`` only for a message
    without a caption (a caption is copied through ``getMessageCaption``), so a message with one
    passes untouched. ``text`` stands for what the method returns; the result the hooks leave is
    copied as plain text. A null result or a throwable copies ``text``: Android would fail there.
    """
    from ayu_bridge import ProtocolError
    if not isinstance(text, str):
        raise ProtocolError("Host sent an invalid copy event")
    if not hook_count(MESSAGE_CONTENT):
        return text
    item = _message_object(account, message)
    if item.caption is not None:
        return text
    param = fire(MESSAGE_CONTENT, None, [item, 0, False], original=lambda args: _builder(text))
    if param.hasThrowable() or param.getResult() is None:
        return text
    return str(param.getResult())


def message_content(message, previous_uid, name):
    """``ChatActivity.getMessageContent`` called by a plugin: the plugin's own hooks around Android's text.

    The text is the caption, else the message text. The sender's name line (``name``) and a
    restriction reason are not modelled and are refused.
    """
    from _ayu_javalib import telegram_tl

    def original(args):
        item, _, with_name = args
        if with_name:
            raise telegram_tl._unsupported("ChatActivity.getMessageContent with the sender's name")
        if item.messageOwner.restriction_reason:
            raise telegram_tl._unsupported("ChatActivity.getMessageContent of a restricted message")
        return _builder(item.caption if item.caption is not None else item.messageText)

    args = [message, previous_uid, name]
    if not hook_count(MESSAGE_CONTENT):
        return original(args)
    return fire(MESSAGE_CONTENT, None, args, original=original).getResultOrThrowable()


# --- static preflight ----------------------------------------------------------------------

_CLASS_FINDERS = frozenset({"find_class", "jclass"})
_METHOD_FINDERS = frozenset({"getDeclaredMethod", "getMethod"})
_PRIMITIVE_SPELLINGS = {"Boolean.TYPE": "boolean", "Integer.TYPE": "int", "Long.TYPE": "long", "Float.TYPE": "float",
                        "Double.TYPE": "double", "Short.TYPE": "short", "Byte.TYPE": "byte", "Character.TYPE": "char"}
_PRIMITIVE_CLASSES = {"java.lang." + name.partition(".")[0]: primitive
                      for name, primitive in _PRIMITIVE_SPELLINGS.items()}
_METHOD_LISTS = frozenset({"getDeclaredMethods", "getMethods"})
_ACTIVITY = "org.telegram.ui.LaunchActivity"
# ``MethodHookParam`` members a callback may use whatever the contract; the two setters are checked apart.
_PARAM_MEMBERS = frozenset({"args", "thisObject", "method", "getResult", "getResultOrThrowable", "getThrowable",
                            "hasThrowable", "getExtra", "getObjectExtra", "setObjectExtra", "setResult", "setThrowable"})
_MAX_DEPTH = 12
_MAX_STEPS = 20_000


class _Inspector:
    """What each hook call of a source names, read from the AST alone.

    Values are followed through single assignments, ``self`` attributes, loops over literal
    sequences and over ``getDeclaredMethods()`` narrowed by a ``getName()`` test. Anything else
    is unknown, and a hook whose target is unknown is not served.
    """

    def __init__(self, tree, *, allow_local_scope=True, capabilities=None):
        self.parents, self.bindings, self.steps = {}, {}, 0
        self.classes, self.functions = {}, {}
        self.local_scope = allow_local_scope and _local_scope(tree)
        self.capabilities = capabilities or {}
        for node in ast.walk(tree):
            if isinstance(node, ast.ClassDef):
                self.classes.setdefault(node.name, []).append(node)
        for node in tree.body if isinstance(tree, ast.Module) else ():
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                self.functions.setdefault(node.name, []).append(node)
        pending = [(tree, None)]
        while pending:
            node, scope = pending.pop()
            inner = node if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)) else scope
            if inner is not scope:
                arguments = node.args
                for item in arguments.posonlyargs + arguments.args + arguments.kwonlyargs + [arguments.vararg, arguments.kwarg]:
                    if item is not None:
                        self._bind((id(inner), item.arg), None)
            self._collect(node, scope)
            for child in ast.iter_child_nodes(node):
                self.parents[id(child)] = node
                pending.append((child, inner))
        self.scopes = {}
        pending = [(tree, None)]
        while pending:
            node, scope = pending.pop()
            self.scopes[id(node)] = scope
            inner = node if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)) else scope
            pending.extend((child, inner) for child in ast.iter_child_nodes(node))

    def _bind(self, key, value):
        self.bindings.setdefault(key, []).append(value)

    def _key(self, target, scope):
        if isinstance(target, ast.Name):
            return (id(scope) if scope is not None else None, target.id)
        if isinstance(target, ast.Attribute) and isinstance(target.value, ast.Name) and target.value.id == "self":
            return ("self", target.attr)
        return None

    def _bind_target(self, target, value, scope):
        key = self._key(target, scope)
        if key is not None:
            self._bind(key, value)
        elif isinstance(target, (ast.Tuple, ast.List, ast.Starred)):
            for item in ast.walk(target):
                if isinstance(item, (ast.Name, ast.Attribute)):
                    inner = self._key(item, scope)
                    if inner is not None:
                        self._bind(inner, None)

    def _collect(self, node, scope):
        if isinstance(node, ast.Assign):
            for target in node.targets:
                self._bind_target(target, ("value", node.value), scope)
        elif isinstance(node, (ast.AnnAssign, ast.NamedExpr)) and node.value is not None:
            self._bind_target(node.target, ("value", node.value), scope)
        elif isinstance(node, ast.AugAssign):
            self._bind_target(node.target, None, scope)
        elif isinstance(node, (ast.For, ast.AsyncFor, ast.comprehension)):
            self._bind_target(node.target, ("item", node.iter), scope)
        elif isinstance(node, (ast.With, ast.AsyncWith)):
            for item in node.items:
                if item.optional_vars is not None:
                    self._bind_target(item.optional_vars, None, scope)
        elif isinstance(node, ast.ExceptHandler) and node.name:
            self._bind((id(scope) if scope is not None else None, node.name), None)
        elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
            for alias in node.names:
                self._bind((id(scope) if scope is not None else None, alias.asname or alias.name),
                           ("class", node.module + "." + alias.name))
        elif isinstance(node, ast.Import):
            for alias in node.names:
                self._bind((id(scope) if scope is not None else None, (alias.asname or alias.name).split(".")[0]), None)
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            self._bind((id(scope) if scope is not None else None, node.name), None)

    def _lookup(self, node):
        """Bindings of a name or ``self`` attribute read at ``node``, or None when it has none here."""
        if isinstance(node, ast.Attribute):
            return self.bindings.get(("self", node.attr))
        scope = self.scopes.get(id(node))
        while True:
            found = self.bindings.get((id(scope) if scope is not None else None, node.id))
            if found is not None or scope is None:
                return found
            scope = self.scopes.get(id(scope))

    def _named(self, node, variable):
        """The one method name a ``getName()`` test around ``node`` leaves for the loop variable, or None."""
        names = set()
        current = node
        while id(current) in self.parents:
            parent = self.parents[id(current)]
            tests = []
            if isinstance(parent, ast.If) and current is not parent.test and current in parent.body:
                tests.append(parent.test)
            elif isinstance(parent, ast.IfExp) and current is parent.body:
                tests.append(parent.test)
            elif isinstance(parent, (ast.ListComp, ast.GeneratorExp, ast.SetComp)):
                tests.extend(test for generator in parent.generators for test in generator.ifs)
            elif isinstance(parent, ast.comprehension):
                tests.extend(parent.ifs)
            for test in tests:
                # Only a conjunction of tests narrows: ``or`` and ``not`` let other methods through.
                if any(isinstance(item, (ast.Or, ast.Not)) for item in ast.walk(test)):
                    return None
                for compare in ast.walk(test):
                    if not isinstance(compare, ast.Compare) or len(compare.ops) != 1 or not isinstance(compare.ops[0], ast.Eq):
                        continue
                    sides = [compare.left, compare.comparators[0]]
                    literal = [side.value for side in sides if isinstance(side, ast.Constant) and isinstance(side.value, str)]
                    reads = any(isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute)
                                and call.func.attr == "getName" and isinstance(call.func.value, ast.Name)
                                and call.func.value.id == variable for side in sides for call in ast.walk(side))
                    if len(literal) == 1 and reads:
                        names.add(literal[0])
            if isinstance(parent, (ast.For, ast.AsyncFor)) and self._key(parent.target, None) == (None, variable):
                break
            current = parent
        return names.pop() if len(names) == 1 else None

    def value(self, node, depth=0):
        """The set of things ``node`` can be, or None when that is not certain.

        ``("class", name)``, ``("mirror", name or None)`` (a ``java.lang.Class``), ``("instance", name)``,
        ``("method", class or None, name)``, ``("methods", class or None, name or None)`` and ``("str", text)``.
        """
        self.steps += 1
        if depth > _MAX_DEPTH or self.steps > _MAX_STEPS:
            return None
        if isinstance(node, ast.Constant):
            if node.value is None:
                return frozenset()
            return frozenset({("str", node.value)}) if isinstance(node.value, str) else None
        if isinstance(node, ast.Name) or (isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name)
                                           and node.value.id == "self"):
            bindings = self._lookup(node)
            if not bindings:
                return None
            found = set()
            for binding in bindings:
                if binding is None:
                    return None
                if binding[0] == "class":
                    found.add(binding)
                    continue
                values = self.value(binding[1], depth + 1)
                if values is None:
                    return None
                if binding[0] == "item":
                    values = self._items(values, node)
                    if values is None:
                        return None
                found |= values
            return frozenset(found)
        if isinstance(node, ast.Attribute):
            owners = self.value(node.value, depth + 1)
            if node.attr == "instance" and owners == {("class", _ACTIVITY)}:
                return frozenset({("instance", _ACTIVITY)})
            if owners and all(item[0] == "class" and item[1] is not None for item in owners):
                # A nested class is named only where a hook target is declared on it.
                nested = {("class", item[1] + "$" + node.attr) for item in owners}
                if all(any(key[0] == name for key in TARGETS) for _, name in nested):
                    return frozenset(nested)
            return None
        if isinstance(node, (ast.List, ast.Tuple)):
            found = set()
            for element in node.elts:
                values = self.value(element, depth + 1)
                if values is None:
                    return None
                found.add(("sequence", values))
            return frozenset(found)
        if isinstance(node, (ast.ListComp, ast.GeneratorExp)) and len(node.generators) == 1 and isinstance(node.elt, ast.Name):
            return self.value(node.elt, depth + 1)
        if isinstance(node, ast.Subscript):
            values = self.value(node.value, depth + 1)
            return self._items(values, node) if values is not None else None
        if isinstance(node, ast.IfExp):
            first, second = self.value(node.body, depth + 1), self.value(node.orelse, depth + 1)
            return None if first is None or second is None else first | second
        if isinstance(node, ast.Call):
            return self._call(node, depth)
        return None

    def _items(self, values, site):
        """Elements of a sequence value read at ``site`` (a loop variable or a subscript)."""
        found = set()
        for value in values:
            if value[0] == "sequence":
                found |= value[1]
            elif value[0] == "methods":
                name = value[2]
                if name is None and isinstance(site, ast.Name):
                    name = self._named(site, site.id)
                if name is None:
                    return None
                found.add(("method", value[1], name))
            elif value[0] == "method":
                # A comprehension over narrowed methods was evaluated through its element.
                found.add(value)
            else:
                return None
        return frozenset(found)

    def _classes(self, node, depth, mirrors):
        """Class names an expression denotes as a class proxy (or, with ``mirrors``, as a ``Class``)."""
        values = self.value(node, depth + 1)
        if not values:
            return None
        names = set()
        for value in values:
            if value[0] not in (("mirror",) if mirrors else ("class", "mirror")):
                return None
            names.add(value[1])
        return names

    def _reflection_classes(self, node, depth):
        """Class mirrors, plus direct host facades with the member model runtime reflects on."""
        values = self.value(node, depth + 1)
        if not values:
            return None
        capabilities = self.capabilities
        names = set()
        for kind, name, *rest in values:
            if kind != "mirror" and not (
                    kind == "class" and name in capabilities.get("classes", ())
                    and name not in capabilities.get("local_classes", ())
                    and name in (capabilities.get("members") or {})):
                return None
            names.add(name)
        return names

    def _parameter_names(self, node, depth):
        """Known Java parameter types, preserving their package and nested class names."""
        if depth > _MAX_DEPTH:
            return None
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return frozenset({node.value})
        if isinstance(node, ast.Attribute):
            if node.attr == "TYPE":
                owners = self._classes(node.value, depth + 1, False)
                if owners and all(owner in _PRIMITIVE_CLASSES for owner in owners):
                    return frozenset(_PRIMITIVE_CLASSES[owner] for owner in owners)
                return None
            if node.attr == "class_":
                return self._parameter_names(node.value, depth + 1)
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and node.func.attr == "getClass" and not node.args and not node.keywords):
            return self._parameter_names(node.func.value, depth + 1)
        names = self._classes(node, depth + 1, False)
        if names and None not in names:
            return frozenset(names)
        if isinstance(node, ast.Attribute):
            owners = self._classes(node.value, depth + 1, False)
            if owners and None not in owners:
                nested = frozenset(owner + "$" + node.attr for owner in owners)
                parameters = {parameter for targets in TARGETS.values() for target in targets
                              for parameter in target.parameters}
                if nested.intersection(parameters):
                    return nested
        return None

    def _call(self, node, depth):
        function = node.func
        name = function.attr if isinstance(function, ast.Attribute) else function.id if isinstance(function, ast.Name) else None
        first = node.args[0] if node.args else None
        literal = first.value if isinstance(first, ast.Constant) and isinstance(first.value, str) else None
        if name == "find_class" and literal in _ayu_hook_map.ABSENT_CLASSES:
            return frozenset()
        if name in _CLASS_FINDERS and literal is not None:
            return frozenset({("class", literal)})
        if name == "forName" and literal is not None:
            return frozenset({("mirror", literal)})
        if name in _CLASS_FINDERS and len(node.args) == 1 and not node.keywords and isinstance(first, (ast.Name, ast.Attribute)):
            # A class named through a constant or a loop over literal names.
            names = self.value(first, depth + 1)
            if names and all(item[0] == "str" for item in names):
                # ``find_class`` answers None for a class Android lacks: such a name leaves no class.
                return frozenset(("class", item[1]) for item in names
                                 if name != "find_class" or item[1] not in _ayu_hook_map.ABSENT_CLASSES)
            return None
        if name == "get_method" and len(node.args) >= 2:
            owners, names = self._classes(first, depth, False), self.value(node.args[1], depth + 1)
            if owners is None or not names or any(item[0] != "str" for item in names):
                return None
            # hook_utils.get_method refuses Python-local classes.
            if MESSAGE_CONTENT.class_name in owners and any(item[1] in CHAT_EVENTS for item in names):
                return None
            return frozenset(("method", owner, item[1]) for owner in owners for item in names)
        if not isinstance(function, ast.Attribute):
            return None
        if name == "getParentActivity" and not node.args:
            return frozenset({("instance", _ACTIVITY)})
        if name == "getClass" and not node.args:
            values = self.value(function.value, depth + 1)
            if values is None:
                # The class of an object inspection cannot type.
                return frozenset({("mirror", None)})
            if not values or any(value[0] not in ("class", "instance") for value in values):
                return None
            return frozenset(("mirror", value[1]) for value in values)
        if name in _METHOD_FINDERS and first is not None:
            owners, names = self._reflection_classes(function.value, depth), self.value(first, depth + 1)
            if owners is None or not names or any(item[0] != "str" for item in names):
                return None
            # The parameter types as the source spells them: they tell the overloads of a name apart.
            types = node.args[1:]
            if len(types) == 1 and isinstance(types[0], (ast.List, ast.Tuple)):
                types = types[0].elts
            if (SEND_MESSAGE.class_name in owners and any(item[1] == SEND_MESSAGE.method for item in names)
                    and (node.keywords or len(types) != 1 or self._classes(types[0], depth, True) != set(SEND_MESSAGE.parameters))):
                return None
            spelled = None if node.keywords or any(isinstance(item, ast.Starred) for item in types) else tuple(map(ast.unparse, types))
            signature = None if spelled is None else tuple(self._parameter_names(item, depth + 1) for item in types)
            return frozenset(("method", owner, item[1], spelled, signature) for owner in owners for item in names)
        if name in _METHOD_LISTS and not node.args:
            owners = self._reflection_classes(function.value, depth)
            return None if owners is None else frozenset(("methods", owner, None) for owner in owners)
        return None

    def _enclosing_class(self, node):
        current = node
        while id(current) in self.parents:
            current = self.parents[id(current)]
            if isinstance(current, ast.ClassDef):
                return current
        return None

    def _hook_class(self, node, depth=0):
        """The class definition an expression constructs (``Hook(self)``, ``self.Hook()``, a name bound to one), or None."""
        if depth > 4:
            return None
        if isinstance(node, ast.Call):
            function = node.func
            if isinstance(function, ast.Name):
                found = self.classes.get(function.id, ())
                bound = self._lookup(function)
                # The name must be the class and nothing else: one definition, never assigned.
                return found[0] if len(found) == 1 and bound == [None] else None
            if isinstance(function, ast.Attribute) and isinstance(function.value, ast.Name) and function.value.id == "self":
                owner = self._enclosing_class(node)
                nested = [item for item in (owner.body if owner is not None else ()) if isinstance(item, ast.ClassDef)
                          and item.name == function.attr]
                return nested[0] if len(nested) == 1 and ("self", function.attr) not in self.bindings else None
            return None
        if isinstance(node, ast.Name) or (isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name)
                                           and node.value.id == "self"):
            bindings = self._lookup(node)
            if not bindings or len(bindings) != 1 or bindings[0] is None or bindings[0][0] != "value":
                return None
            return self._hook_class(bindings[0][1], depth + 1)
        return None

    def _callable(self, node):
        """The function a ``before=``/``after=`` value names: ``(definition, index of its param)``, or None."""
        if isinstance(node, ast.Lambda):
            return node, 0
        if isinstance(node, ast.Name):
            found = self.functions.get(node.id, ())
            return (found[0], 0) if len(found) == 1 and self._lookup(node) == [None] and not found[0].decorator_list else None
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id == "self":
            owner = self._enclosing_class(node)
            found = [item for item in (owner.body if owner is not None else ()) if isinstance(item, ast.FunctionDef)
                     and item.name == node.attr]
            if len(found) != 1 or ("self", node.attr) in self.bindings or found[0].decorator_list:
                return None
            return found[0], 1
        return None

    def callbacks(self, api, positional, arguments):
        """``[(phase, definition, index of its param)]`` of one hook call, or None when they cannot be read.

        As ``_phases`` decides at run time: a hook object wins over ``before=``/``after=``; a
        ``MethodReplacement`` (or an object that only replaces) replaces, a ``MethodHook`` has the
        phases its class defines.
        """
        index = _ayu_hook_map.HOOK_ARGUMENT.get(api)
        hook = positional[index] if index is not None and len(positional) > index else arguments.get("xposed_hook")
        if hook is not None and not (isinstance(hook, ast.Constant) and hook.value is None):
            definition = self._hook_class(hook)
            if definition is None or definition.decorator_list or definition.keywords:
                return None
            bases = [base.id if isinstance(base, ast.Name) else None for base in definition.bases]
            if any(base not in ("MethodHook", "MethodReplacement", "XposedHook", "object") for base in bases):
                return None
            methods = {}
            for item in definition.body:
                if isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    if item.name in methods or item.decorator_list or isinstance(item, ast.AsyncFunctionDef):
                        return None
                    methods[item.name] = item
                elif isinstance(item, (ast.Assign, ast.AnnAssign, ast.ClassDef)):
                    # A phase could also be a class attribute; only plain definitions are read.
                    return None
            if "__getattr__" in methods or "__getattribute__" in methods:
                return None
            replace = methods.get("replace_hooked_method")
            if "MethodReplacement" in bases or (replace is not None and "MethodHook" not in bases):
                return [("replace", replace, 1)] if replace is not None else None
            found = [(phase, methods[phase + "_hooked_method"], 1) for phase in ("before", "after")
                     if phase + "_hooked_method" in methods]
            return found or None
        found = []
        for phase in ("before", "after"):
            value = arguments.get(phase)
            if value is None or (isinstance(value, ast.Constant) and value.value is None):
                continue
            resolved = self._callable(value)
            if resolved is None:
                return None
            found.append((phase,) + resolved)
        return found or None

    @staticmethod
    def _neutral_filters(node, contract):
        """Whether a ``before_filters``/``after_filters`` value keeps a static override what it is.

        No filters, or a literal list of ``HookFilter.Condition("<text>")`` whose texts are conditions
        under which the method answers the constant by itself. The override is a flag: no filter is
        evaluated for it.
        """
        if node is None or (isinstance(node, ast.Constant) and node.value is None):
            return True
        if not isinstance(node, (ast.List, ast.Tuple)):
            return False
        for item in node.elts:
            if not (isinstance(item, ast.Call) and not item.keywords and len(item.args) == 1
                    and isinstance(item.func, ast.Attribute) and item.func.attr == "Condition"
                    and ast.unparse(item.func.value).rpartition(".")[2] == "HookFilter"
                    and isinstance(item.args[0], ast.Constant) and isinstance(item.args[0].value, str)
                    and " ".join(item.args[0].value.split()) in contract.neutral_conditions):
                return False
        return True

    def _constant_violation(self, phase, definition, index, contract):
        """Why a callback is not "set this constant and nothing else"; None when it is exactly that.

        Accepted: ``param.setResult(<literal>)`` (``return <literal>`` in a replacement) as the one
        statement that does anything, optionally inside a ``try`` whose handlers never touch the
        param. Nothing else is: the callback runs once when the hook is added, not per call.
        """
        if phase == "after" and not contract.after:
            return "runs after the method"
        parameters = definition.args.posonlyargs + definition.args.args
        if len(parameters) <= index or definition.args.vararg is not None or definition.args.kwarg is not None:
            return "takes its param in a way inspection cannot read"
        name, replace = parameters[index].arg, phase == "replace"
        if isinstance(definition.body, list):
            body = definition.body
        else:
            body = [ast.Return(definition.body) if replace else ast.Expr(definition.body)]
        values, expected = [], _expected(contract)

        def spelled(node):
            # An enum constant has no literal: the dotted name the import gives it stands for it.
            return isinstance(node, ast.Attribute) and ast.unparse(node) in contract.spellings

        def walk(statements):
            for position, statement in enumerate(statements):
                if isinstance(statement, ast.Pass) or (isinstance(statement, ast.Expr) and isinstance(statement.value, ast.Constant)):
                    continue
                if isinstance(statement, ast.Try) and not statement.orelse and not statement.finalbody:
                    if any(isinstance(node, ast.Name) and node.id == name for handler in statement.handlers for node in ast.walk(handler)):
                        return False
                    if not walk(statement.body):
                        return False
                    continue
                last = position == len(statements) - 1
                if replace:
                    if isinstance(statement, ast.Return) and isinstance(statement.value, ast.Constant) and last:
                        values.append(statement.value.value)
                        continue
                    if isinstance(statement, ast.Return) and statement.value is not None and last and spelled(statement.value):
                        values.append(expected)
                        continue
                    return False
                if isinstance(statement, ast.Return) and last and (statement.value is None or (
                        isinstance(statement.value, ast.Constant) and statement.value.value is None)):
                    continue
                call = statement.value if isinstance(statement, ast.Expr) else None
                if (isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute) and call.func.attr == "setResult"
                        and isinstance(call.func.value, ast.Name) and call.func.value.id == name and len(call.args) == 1
                        and not call.keywords and (isinstance(call.args[0], ast.Constant) or spelled(call.args[0]))):
                    values.append(call.args[0].value if isinstance(call.args[0], ast.Constant) else expected)
                    continue
                return False
            return True

        if not walk(body) or len(values) != 1:
            return "does more than set a constant"
        if type(values[0]) is not type(expected) or values[0] != expected:
            return "sets " + repr(values[0]) + " where the point holds " + repr(expected)
        return None

    def violation(self, phase, definition, index, contract):
        """What a callback does that ``contract`` cannot honour, as a short phrase; None when it stays inside.

        The param may only be used through its members; ``param.args`` (also under a name it was
        assigned to) may be indexed, measured and iterated, and assigned at the writable indices.
        """
        if contract.constant is not None:
            return self._constant_violation(phase, definition, index, contract)
        if phase == "replace" and not contract.result:
            return "replaces the method"
        if phase == "before" and not contract.before:
            return "runs before the method"
        if phase == "after" and not contract.after:
            return "runs after the method"
        parameters = definition.args.posonlyargs + definition.args.args
        if len(parameters) <= index or definition.args.vararg is not None or definition.args.kwarg is not None:
            return "takes its param in a way inspection cannot read"
        name = parameters[index].arg
        body = definition.body if isinstance(definition.body, list) else [definition.body]
        nodes = [node for statement in body for node in ast.walk(statement)]
        parents = {id(child): node for node in nodes for child in ast.iter_child_nodes(node)}

        if contract.receiver_reads is not None:
            # The snapshot has no delegated host members or view hierarchy. Check direct
            # reads and simple aliases without inferring other callbacks' receiver types.
            receivers = {id(item) for item in nodes if isinstance(item, ast.Attribute) and item.attr == "thisObject"
                         and isinstance(item.value, ast.Name) and item.value.id == name}
            names = {item.targets[0].id for item in nodes if isinstance(item, ast.Assign) and len(item.targets) == 1
                     and isinstance(item.targets[0], ast.Name) and id(item.value) in receivers}
            for item in nodes:
                if not isinstance(item, ast.Attribute) or not (id(item.value) in receivers or
                        isinstance(item.value, ast.Name) and item.value.id in names):
                    continue
                if not isinstance(item.ctx, ast.Load) or item.attr not in contract.receiver_reads:
                    return "uses an unavailable snapshot member"

        def is_args(node):
            return isinstance(node, ast.Attribute) and node.attr == "args" and isinstance(node.value, ast.Name) and node.value.id == name

        aliases = {node.targets[0].id for node in nodes if isinstance(node, ast.Assign) and len(node.targets) == 1
                   and isinstance(node.targets[0], ast.Name) and is_args(node.value)}
        if name in aliases:
            return "rebinds its param"
        for node in nodes:
            parent = parents.get(id(node))
            if isinstance(node, ast.arg) and node.arg in aliases | {name}:
                return "rebinds its param"
            if isinstance(node, ast.Name) and node.id == name:
                if not isinstance(node.ctx, ast.Load):
                    return "rebinds its param"
                if not isinstance(parent, ast.Attribute) or not isinstance(parent.ctx, ast.Load):
                    return "passes its param on"
                if parent.attr in ("setResult", "setThrowable") and not contract.result:
                    return "sets a result"
                if parent.attr == "setThrowable":
                    return "sets a throwable"
                if parent.attr not in _PARAM_MEMBERS:
                    return "reads param." + parent.attr
            listed = is_args(node) or (isinstance(node, ast.Name) and node.id in aliases)
            if not listed:
                continue
            if isinstance(node, ast.Name) and not isinstance(node.ctx, ast.Load):
                if isinstance(parent, ast.Assign) and is_args(parent.value) and parent.targets == [node]:
                    continue
                return "rebinds the arguments"
            if isinstance(parent, ast.Subscript) and parent.value is node:
                if contract.empty_args:
                    return "indexes the empty argument list"
                if contract is ACCOUNT_NOTIFICATION.contract:
                    if (not isinstance(parent.slice, ast.Constant) or type(parent.slice.value) is not int
                            or parent.slice.value not in (0, 1)):
                        return "indexes an unknown notification argument"
                    if parent.slice.value == 1 and isinstance(parents.get(id(parent)), ast.Subscript):
                        return "indexes the empty notification payload"
                if isinstance(parent.ctx, ast.Load):
                    continue
                position = parent.slice.value if isinstance(parent.slice, ast.Constant) else None
                if isinstance(parent.ctx, ast.Store) and type(position) is int and position in contract.writable:
                    continue
                return "writes args[" + (str(position) if type(position) is int else "?") + "]"
            if isinstance(parent, ast.Assign) and parent.value is node and len(parent.targets) == 1 \
                    and isinstance(parent.targets[0], ast.Name):
                continue
            if isinstance(parent, ast.Call) and isinstance(parent.func, ast.Name) and parent.func.id == "len" \
                    and parent.args == [node] and not parent.keywords:
                continue
            if isinstance(parent, (ast.For, ast.comprehension)) and parent.iter is node:
                continue
            return "passes the arguments on"
        return None

    @staticmethod
    def _target(owner, name):
        """Labels of the mapped overloads of a method, or None when it is not mapped."""
        if owner is None:
            target = _LIVE_RECEIVER.get(name)
            return None if target is None else {target.label}
        overloads = TARGETS.get((HOST_CLASSES.get(owner, owner), name))
        return None if overloads is None else {target.label for target in overloads}

    @staticmethod
    def _overloads(owner, name, spelled, signature=None):
        """The overloads of a mapped name that parameter types spelled in the source can mean.

        A type inspection cannot place fits any parameter. A known class must match its full
        Java name; a fully known wrong signature cannot fall back to all mapped overloads.
        """
        overloads = TARGETS[(HOST_CLASSES.get(owner, owner), name)]
        if spelled is None:
            return overloads

        def simple(parameter):
            return parameter.rpartition(".")[2].rpartition("$")[2]

        named = [_PRIMITIVE_SPELLINGS.get(text, text.rpartition(".")[2]) for text in spelled]
        same = [target for target in overloads if len(target.parameters) == len(named)]
        if signature is not None:
            same = [target for target in same if all(
                known is None or HOST_CLASSES.get(parameter, parameter) in {HOST_CLASSES.get(item, item) for item in known}
                for parameter, known in zip(target.parameters, signature))]
        fitting = tuple(target for target in same if not any(
            simple(target.parameters[index]) != text and any(simple(other.parameters[index]) == text for other in same)
            for index, text in enumerate(named)))
        return fitting

    def _account_observer(self, api, call, arguments, callbacks):
        # Require the actual SDK constant in the filter, not an integer that happens
        # to match the current host's id. No other notification is delivered here.
        filters = arguments.get("after_filters")
        if (api != "hook_all_methods" or len(call.args) > 2 or "xposed_hook" in arguments or "after" not in arguments
                or [phase for phase, _, _ in callbacks] != ["after"]
                or not isinstance(filters, (ast.List, ast.Tuple)) or len(filters.elts) != 1):
            return False
        item = filters.elts[0]
        if (not isinstance(item, ast.Call) or item.keywords or len(item.args) != 2
                or not isinstance(item.func, ast.Attribute) or item.func.attr != "ArgumentEqual"
                or self.value(item.func.value) != {("class", "base_plugin.HookFilter")}):
            return False
        index, event = item.args
        return (isinstance(index, ast.Constant) and type(index.value) is int and index.value == 0
                and isinstance(event, ast.Attribute) and event.attr == "activeAccountChanged"
                and self.value(event.value) == {("class", ACCOUNT_NOTIFICATION.class_name)})

    def site(self, api, call):
        """Labels of the mapped targets one hook call names, or None when it names anything else.

        A target with a contract whose callback steps outside it, or cannot be read, is listed as
        ``<label>: <what the callback does>``, which ``requirement`` keeps a ``hooks.java_method``.
        """
        self._narrowed = {}
        labels = self._site(api, call)
        if not labels:
            return labels
        arguments = {keyword.arg: keyword.value for keyword in call.keywords if keyword.arg}
        callbacks, checked = ..., set()
        for label in labels:
            class_name, _, method = label.rpartition(".")
            reasons = set()
            for target in self._narrowed.get(label) or TARGETS[(class_name, method)]:
                if _local_target(target) and not self.local_scope:
                    reasons.add("requires explicit python_local hook scope; application calls are not intercepted")
                    continue
                if target.contract is None:
                    continue
                if callbacks is ...:
                    callbacks = self.callbacks(api, list(call.args), arguments)
                if callbacks is None:
                    reasons.add("a callback inspection cannot read")
                    continue
                if target is ACCOUNT_NOTIFICATION and not self._account_observer(api, call, arguments, callbacks):
                    reasons.add("requires an after observer filtered to activeAccountChanged")
                reasons.update(filter(None, (self.violation(phase, definition, index, target.contract)
                                             for phase, definition, index in callbacks)))
                if target.contract.constant is not None and not all(
                        self._neutral_filters(arguments.get(name), target.contract) for name in ("before_filters", "after_filters")):
                    reasons.add("filters its calls")
            checked.add(label + ": " + sorted(reasons)[0] if reasons else label)
        return checked

    def _site(self, api, call):
        arguments = {keyword.arg: keyword.value for keyword in call.keywords if keyword.arg}
        positional = list(call.args)
        if any(isinstance(item, ast.Starred) for item in positional) or any(keyword.arg is None for keyword in call.keywords):
            return None
        labels = set()
        if _ayu_hook_map.static_undetermined(api, positional, arguments):
            # Android registers nothing for this call, whatever target it names.
            return labels
        if api == "hook_method":
            member = positional[0] if positional else arguments.get("method_or_constructor")
            values = self.value(member) if member is not None else None
            if not values:
                return None
            for value in values:
                found = self._target(value[1], value[2]) if value[0] == "method" else None
                if found is None:
                    return None
                if SEND_MESSAGE.label in found and (len(value) < 4 or value[3] is None):
                    return None
                if (found.intersection(target.label for target in (*CHAT_EVENTS.values(), *ACTIVITY_EVENTS.values()))
                        and len(value) > 3):
                    if value[3] not in ((), ("[]",), ("()",)):
                        return None
                if value[1] is not None:
                    # One reflected method is one overload: its callback answers to that overload's contract.
                    fitting = self._overloads(value[1], value[2], value[3] if len(value) > 3 else None,
                                             value[4] if len(value) > 4 else None)
                    if not fitting:
                        return None
                    for label in found:
                        self._narrowed[label] = tuple(dict.fromkeys(self._narrowed.get(label, ()) + fitting))
                labels |= found
            return labels
        if api == "hook_all_methods":
            owner = positional[0] if positional else arguments.get("hook_class")
            method = positional[1] if len(positional) > 1 else arguments.get("method_name")
            names = self.value(method) if method is not None else None
            if owner is None or not names or any(item[0] != "str" for item in names):
                return None
            owners = self.value(owner)
            if owners is None:
                owners = {("mirror", None)}
            if not owners:
                # The class is certainly null (a lookup of a class Android lacks): Android registers nothing.
                return labels
            if any(item[0] not in ("class", "mirror") for item in owners):
                return None
            for item in owners:
                for method_name in names:
                    if item[1] is not None and not declares(item[1], method_name[1]):
                        # Android's class has no method of that name: nothing is registered.
                        continue
                    found = self._target(item[1], method_name[1])
                    if found is None or SEND_MESSAGE.label in found:
                        return None
                    labels |= found
            return labels
        return None


def static_targets(tree, *, allow_local_scope=True, capabilities=None):
    """Per hook API a source calls: the sorted labels of the mapped targets it names, or None.

    The list is empty when every call of the API is one Android drops (``_ayu_hook_map``).

    None means at least one call of that API names a target inspection cannot resolve or the
    table does not list; such a source needs ``hooks.java_method``.

    Archive modules cannot opt into a scope the package metadata loader does not preserve.
    Direct host facades require the caller's validated capabilities; no live runtime is read.
    """
    calls = [node for node in ast.walk(tree) if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
             and node.func.attr in APIS]
    if not calls:
        return {}
    inspector = _Inspector(tree, allow_local_scope=allow_local_scope, capabilities=capabilities)
    found = {}
    for call in calls:
        api = call.func.attr
        labels = inspector.site(api, call)
        if labels is None or found.get(api, set()) is None:
            found[api] = None
        else:
            found.setdefault(api, set()).update(labels)
    return {api: None if labels is None else sorted(labels) for api, labels in found.items()}


def requirement(label):
    """The operation requirement of a mapped target label, as ``_ayu_operations`` groups.

    A label that carries what its callback does outside the target's contract needs the reserved
    ``hooks.java_method``: no point serves that hook.
    """
    if ": " in label:
        return (("hooks.java_method",),)
    if label == ACCOUNT_NOTIFICATION.label:
        return (_NOTIFICATION_OPS,)
    class_name, _, method = label.rpartition(".")
    return tuple(dict.fromkeys((target.point.operation,) for target in TARGETS[(class_name, method)]
                               if target.point.operation is not None))
