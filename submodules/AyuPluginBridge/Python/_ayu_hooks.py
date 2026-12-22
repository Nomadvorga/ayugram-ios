"""Typed host routes for ``BasePlugin`` request/update hooks, the send-message hook and menu items.

``BasePlugin`` uses these when the host declares the corresponding operation of
``protocol-telegram.md`` and keeps its ``hooks.register``/``menus.register`` forms otherwise.
Hook dispatch follows exteraGram's ``PythonPluginsEngine.executeHook``. ``CANCEL`` drops the
object and ``MODIFY_FINAL`` stops the chain on the host. Hooks can also edit the objects
they were handed, even if they never return replacements.
"""
from __future__ import annotations

import uuid

import _ayu_mvel
import _ayu_operations
import _ayu_threads
from ayu_bridge import BridgeError, DeliveryExpired, ProtocolError, Registration, UnsupportedAPI, runtime, void

SEND_MESSAGE_HOOK = "send_message_hook"
HOOKS = "telegram.hooks.set"
SEND_HOOK = "telegram.hooks.send_message"
MENUS = "menus.add"
MAX_HOOK_CONSTRUCTORS = 4096
MENU_TYPES = ("message_context_menu", "drawer_menu", "main_menu", "chat_action_menu", "profile_action_menu")


def _tl():
    from _ayu_javalib import telegram_tl
    return telegram_tl


def _log(message):
    from android_utils import log
    log(message)


class _State:
    def __init__(self):
        self.events = {}        # (name, match_substring) -> (priority, resolved constructors)
        self.handles = {}
        self.references = None  # callback references of the four TL hook kinds
        self.targets = {}       # last committed constructor sets
        self.send = None        # the exact send_message_hook record
        self.send_match = None  # (maximum substring priority, registration)
        self.send_method = None  # reflected sendMessage(SendMessageParams)
        self.menus = {}         # item id -> Registration


def _state(plugin):
    state = plugin.__dict__.get("_ayu_hook_state")
    if state is None:
        state = plugin.__dict__["_ayu_hook_state"] = _State()
    return state


class _SendRegistration(Registration):
    """A refused unregister leaves the host token and its callback live for retry."""

    def cancel(self):
        if _ayu_threads.off_queue(runtime):
            return _ayu_threads.marshal(runtime, self.cancel)
        if not self.closed:
            runtime.require(self.scope)
            runtime.call("hooks.unregister", {"token": self.token})
            self._forget()

    unhook = dispose = cancel


def _register(operation, config, kind):
    """``Runtime.register`` for an operation that returns a token ``hooks``/``menus.unregister`` accepts."""
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, _register, operation, config, kind)
    scope = runtime.require()
    if scope.state == "unloading":
        raise BridgeError("PLUGIN_UNLOADING", "Cannot register during unload")
    if len(scope.registrations) >= 1024:
        raise BridgeError("RESOURCE_LIMIT", "Plugin registration limit reached")
    before = set(scope.callbacks)
    try:
        token = runtime.call(operation, config)
        if not isinstance(token, str) or not token:
            raise ProtocolError("Expected registration token")
        registration = _SendRegistration if operation == SEND_HOOK else Registration
        return registration(runtime, scope, kind, token, set(scope.callbacks) - before)
    except Exception:
        for callback_id in set(scope.callbacks) - before:
            scope.callbacks.pop(callback_id, None)
        raise


def _strategy(result):
    """Android reads ``str(result.strategy)`` and tests its suffix."""
    from base_plugin import HookStrategy
    value = getattr(result, "strategy", None)
    if isinstance(value, HookStrategy):
        return value
    import _ayu_javalib
    value = _ayu_javalib.unbox(value)
    if type(value) is int and 0 <= value <= 3:
        return HookStrategy(value)
    text = str(getattr(value, "name", value))
    for name in ("CANCEL", "MODIFY_FINAL", "MODIFY"):
        if text.endswith(name):
            return HookStrategy[name]
    return HookStrategy.DEFAULT


def _invoke(plugin, method, account, arguments):
    from client_utils import account_scope
    try:
        with account_scope(account):
            return getattr(plugin, method)(*arguments)
    except BridgeError:
        raise
    except Exception as error:
        # Android logs the failure and continues with the object passed to the hook.
        _log(f"Failed to execute {method}: {type(error).__name__}")
        return None


def _outcome(result, fields):
    """Wire result of one hook call; ``fields`` maps a ``HookResult`` field to its accepted class."""
    from base_plugin import HookStrategy
    wire = {"strategy": 0}
    wire.update({name: None for name in fields})
    if result is None:
        return wire
    strategy = _strategy(result)
    if strategy is HookStrategy.CANCEL:
        wire["strategy"] = int(strategy)
    elif strategy in (HookStrategy.MODIFY, HookStrategy.MODIFY_FINAL):
        wire["strategy"] = int(strategy)
        for name, accepted in fields.items():
            value = getattr(result, name, None)
            if isinstance(value, accepted):
                wire[name] = value
            elif value is not None:
                _log(f"Bad {name} type from a plugin hook: {type(value).__name__}")
    return wire


def _check_account(account):
    if type(account) is not int or not 0 <= account < 2 ** 63:
        raise ProtocolError("Invalid hook account index")


def _hook_function(cls):
    # Only functions of the main session. Keep the SDK's Java names in sync with
    # AyuPluginTelegramRefusedFunctions, including the nested auth/account classes.
    tl = _tl()
    if not tl.is_function(cls):
        return False
    name = tl.simple_name(cls)
    return not name.startswith(("TL_auth_", "TL_upload_", "TL_invoke")) and name not in (
        "initPasskeyLogin", "finishPasskeyLogin", "TL_checkPaidAuth", "resetPassword",
        "TL_account_deleteAccount", "updatePasswordSettings", "resetAuthorization")


def _tl_hook_outcome(plugin, method, account, arguments, fields):
    """Carry Android's shared TL objects across one asynchronous host callback.

    Snapshot serialized values, including nested objects and vectors. Android keeps
    edits to the delivered objects after DEFAULT, a missing/bad replacement or an
    ordinary exception. Only CANCEL discards them; post-request CANCEL is ignored.
    """
    before = {name: value.to_bridge() if value is not None else None
              for name, (value, _) in fields.items()}
    wire = {"strategy": 0, **dict.fromkeys(fields)}
    selected = {}
    result = _invoke(plugin, method, account, arguments)
    try:
        strategy = _strategy(result)
        if strategy == 1 and method != "post_request_hook":
            return {**wire, "strategy": 1}
        if strategy in (2, 3):
            for name, (_, accepted) in fields.items():
                value = getattr(result, name, None)
                if isinstance(value, accepted) and (name != "request" or _hook_function(type(value))):
                    selected[name] = value
                elif value is not None:
                    _log(f"Bad {name} type from a plugin hook: {type(value).__name__}")
            # Android only marks the result final after reading its fields succeeds.
            wire["strategy"] = int(strategy)
    except BridgeError:
        raise
    except Exception as error:
        _log(f"Failed to read {method} result: {type(error).__name__}")
    for name, (original, accepted) in fields.items():
        value = selected.get(name, original)
        if (not isinstance(value, accepted)
                or (name == "request" and not _hook_function(type(value)))):
            continue
        encoded = value.to_bridge()
        if name in selected or encoded != before[name]:
            wire[name] = encoded
    if wire["strategy"] == 0 and any(wire[name] is not None for name in fields):
        wire["strategy"] = 2
    return wire


def _resolve(name, substring):
    tl = _tl()
    for cls in tl.classes_named(name, substring):
        if _hook_function(cls):
            kind = "requests"
        elif issubclass(cls, tl.TLRPC.Update):
            kind = "updates"
        elif issubclass(cls, tl.TLRPC.Updates):
            kind = "containers"
        else:
            continue
        yield kind, cls.constructor & 0xFFFFFFFF


def _callbacks(plugin):
    tl = _tl()
    root = tl.TLRPC

    def check(account, kind, constructor=None):
        plugin._scope()
        _check_account(account)
        # Recheck the original selection after the asynchronous delivery queue.
        active = _state(plugin).targets.get(kind)
        if not active or (constructor is not None and constructor not in active):
            raise DeliveryExpired("CALLBACK_EXPIRED", "Hook subscription was removed")

    def event_name(account, kind, value, original):
        # Swift supplies the original constructor when a previous hook changed
        # the object's class. Android passes the same event name down the chain.
        if original is None:
            cls = type(value)
            # Older request hosts did not identify cross-class replacements.
            check(account, kind, None if kind == "requests" else cls.constructor & 0xffffffff)
        else:
            cls = tl.class_for(original) if type(original) is int and 0 <= original < 2 ** 32 else None
            if cls is None:
                raise ProtocolError("Host named an unknown hook constructor")
            check(account, kind, original)
        return tl.simple_name(cls)

    def pre(account, request, original=None):
        value = tl.from_bridge(request)
        if not _hook_function(type(value)):
            raise ProtocolError("Expected a TL request")
        name = event_name(account, "requests", value, original)
        return _tl_hook_outcome(plugin, "pre_request_hook", account, (name, account, value),
                                {"request": (value, tl.TLObject)})

    def post(account, constructor, response, error):
        cls = tl.class_for(constructor) if type(constructor) is int and 0 <= constructor < 2 ** 32 else None
        if not _hook_function(cls):
            raise ProtocolError("Host named an unknown request constructor")
        check(account, "requests", constructor)
        value = tl.response_from_bridge(cls, response)
        failure = tl.from_bridge(error, root.TL_error)
        return _tl_hook_outcome(plugin, "post_request_hook", account, (tl.simple_name(cls), account, value, failure),
                                {"response": (value, tl.TLObject), "error": (failure, root.TL_error)})

    def update(account, value, original=None):
        value = tl.from_bridge(value, root.Update)
        if value is None:
            raise ProtocolError("Missing TL update")
        name = event_name(account, "updates", value, original)
        return _tl_hook_outcome(plugin, "on_update_hook", account, (name, account, value),
                                {"update": (value, root.Update)})

    def updates(account, value, original=None):
        value = tl.from_bridge(value, root.Updates)
        if value is None:
            raise ProtocolError("Missing TL container")
        name = event_name(account, "containers", value, original)
        return _tl_hook_outcome(plugin, "on_updates_hook", account, (name, account, value),
                                {"updates": (value, root.Updates)})

    return {"on_request": pre, "on_response": post, "on_update": update, "on_updates": updates}


def _hook_config(targets):
    return {kind: [[constructor, priority] for constructor, priority in sorted(items.items())]
            for kind, items in targets.items()}


def _sync(plugin, state):
    """Replace the generation's TL hook set: one priority per constructor, as Android's per-event maximum."""
    targets = {"requests": {}, "updates": {}, "containers": {}}
    for priority, constructors in state.events.values():
        for kind, constructor in constructors:
            targets[kind][constructor] = max(targets[kind].get(constructor, priority), priority)
    if sum(len(items) for items in targets.values()) > MAX_HOOK_CONSTRUCTORS:
        raise BridgeError("RESOURCE_LIMIT", "Hook names match too many TL constructors")
    # Reserve the substring send hook before committing the TL set. A rejected
    # registration must leave both of the previous subscriptions in place.
    priority = max((p for (name, substring), (p, _) in state.events.items() if substring and name in SEND_MESSAGE_HOOK),
                   default=None)
    old = state.send_match
    new = old
    references = {}
    try:
        if state.references is None:
            for name, function in _callbacks(plugin).items():
                references[name] = runtime.callback(function)
        if priority != (old[0] if old else None):
            new = None if priority is None else (priority, _register_send(plugin, priority))
        changed = state.targets != targets
        if changed:
            runtime.call(HOOKS, {**_hook_config(targets), **(state.references or references)})
        if old and old is not new:
            try:
                old[1].cancel()
            except BaseException:
                if changed:
                    runtime.call(HOOKS, {**_hook_config(state.targets), **state.references})
                raise
    except BaseException:
        for callback in references.values():
            callback.scope.callbacks.pop(callback.callback_id, None)
        if new and new is not old:
            new[1].cancel()
        raise
    state.references = state.references or references
    state.targets = targets
    state.send_match = new


class EventHook:
    """Handle of one ``add_hook`` name; Android itself returns nothing."""

    def __init__(self, plugin, key):
        self._plugin, self._key = plugin, key

    def cancel(self):
        if _ayu_threads.off_queue(runtime):
            return _ayu_threads.marshal(runtime, self.cancel)
        state = _state(self._plugin)
        if state.handles.get(self._key) is self:
            _remove_events(self._plugin, state, [self._key])

    unhook = dispose = cancel


def typed_hooks():
    return _ayu_operations.declared(HOOKS)


def add_hook(plugin, name, match_substring, priority):
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, add_hook, plugin, name, match_substring, priority)
    if plugin._scope().state == 'unloading':
        raise BridgeError('PLUGIN_UNLOADING', 'Cannot register during unload')
    state = _state(plugin)
    key = (name, match_substring)
    # ``EventHookRecord`` equality ignores priority: registering the same name again changes nothing.
    if key not in state.events:
        if len(state.events) >= 1024:
            raise BridgeError("RESOURCE_LIMIT", "Hook subscription limit reached")
        if not -2 ** 31 <= priority < 2 ** 31:
            raise ValueError("Hook priority must fit Int32")
        constructors = tuple(_resolve(name, match_substring))
        if not constructors and not (match_substring and name in SEND_MESSAGE_HOOK):
            raise UnsupportedAPI("No typed hook matches this event")
        state.events[key] = (priority, constructors)
        try:
            _sync(plugin, state)
        except BaseException:
            state.events.pop(key, None)
            raise
        state.handles[key] = EventHook(plugin, key)
    return state.handles[key]


def _remove_events(plugin, state, keys):
    plugin._scope()
    removed = {key: state.events.pop(key) for key in keys}
    try:
        _sync(plugin, state)
    except BaseException:
        state.events.update(removed)
        raise
    for key in keys:
        del state.handles[key]


def remove_hook(plugin, name):
    """Android's ``removeEventHook``: every record of that name, whatever its match mode."""
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, remove_hook, plugin, name)
    state = _state(plugin)
    removed = [key for key in state.events if key[0] == name]
    if removed:
        _remove_events(plugin, state, removed)
    if name == SEND_MESSAGE_HOOK and state.send is not None:
        state.send.cancel()
        state.send = None


def typed_send_hook():
    return _ayu_operations.declared(SEND_HOOK)


def add_send_hook(plugin, priority):
    if _ayu_threads.off_queue(runtime):
        return _ayu_threads.marshal(runtime, add_send_hook, plugin, priority)
    state = _state(plugin)
    if state.send is None or state.send.closed:
        state.send = _register_send(plugin, priority)
    return state.send


def _register_send(plugin, priority):
    if typed_send_hook():
        return _register_typed_send(plugin, priority)
    return _register_legacy_send(plugin, priority)


def _send_outcome(plugin, account, value, accepted):
    result = _invoke(plugin, "on_send_message_hook", account, (account, value))
    try:
        if accepted is dict and isinstance(result, dict):
            # The three-field route also accepts a result that is already a mapping.
            from types import SimpleNamespace
            result = SimpleNamespace(strategy=result.get("strategy"), params=result.get("params"))
        return _outcome(result, {"params": accepted})
    except BridgeError:
        raise
    except Exception as error:
        # executeHook also catches failures while reading a plugin's result properties.
        _log(f"Failed to read on_send_message_hook result: {type(error).__name__}")
        return {"strategy": 0, "params": None}


def _register_legacy_send(plugin, priority):
    from base_plugin import _SendMessageParams

    def callback(account, params):
        plugin._scope()
        _check_account(account)
        if not isinstance(params, dict):
            raise ProtocolError("Host sent invalid send-message parameters")
        value = _SendMessageParams(params)
        wire = _send_outcome(plugin, account, value, dict)
        if wire["strategy"] != 1 and wire["params"] is None:
            changes = {name: item for name, item in value.items() if item != params.get(name)}
            if changes:
                wire["strategy"], wire["params"] = wire["strategy"] or 2, changes
        return wire

    return runtime.register("hook", {"kind": "send_message", "priority": priority, "callback": callback})


def _send_baseline(value):
    """Reply ids and entity fields can change behind the same Python references."""
    before = vars(value).copy()
    for name in ("replyToMsg", "replyToTopMsg"):
        if before[name] is not None:
            before[name] = before[name].getId()
    entities = {id(item): (item, index, vars(item).copy()) for index, item in enumerate(value.entities or ())}
    return before, entities


def _same_entity(item, snapshot):
    """A shallow comparison is conclusive only for flat entities. Re-encode nested TL objects."""
    original, _, fields = snapshot
    if item is not original or vars(item) != fields:
        return False
    for field in fields.values():
        if field is not None and type(field) not in (int, bool, str, float):
            return False
    return True


def _send_range_mapper(old, new):
    """Compare scalars, but take and return Telegram UTF-16 ranges. Never split a surrogate pair."""
    def boundaries(text):
        units = [0]
        for char in text:
            units.append(units[-1] + (2 if ord(char) > 0xffff else 1))
        return units

    a, b = boundaries(old), boundaries(new)
    indices = {unit: index for index, unit in enumerate(a)}
    prefix = suffix = 0
    limit = min(len(old), len(new))
    while prefix < limit and old[prefix] == new[prefix]:
        prefix += 1
    while suffix < limit - prefix and old[-1 - suffix] == new[-1 - suffix]:
        suffix += 1
    end = len(old) - suffix
    delta = b[-1] - a[-1]

    def move(item):
        start = indices.get(item.offset)
        stop = indices.get(item.offset + item.length)
        if start is None or stop is None or stop <= start:
            return None
        if stop <= prefix:
            return item.offset, item.length
        if start >= end:
            return item.offset + delta, item.length
        # Two edits can surround an intact label. Only relocate an unambiguous match.
        label = old[start:stop]
        position = new.find(label)
        # Any part of the label in the unchanged prefix or suffix anchors its position.
        if (position >= 0 and (start >= prefix or position == start)
                and (stop <= end or b[position] == item.offset + delta)
                and new.find(label, position + 1) < 0 and old.find(label) == old.rfind(label)):
            return b[position], item.length
        # A style covering the entire edit follows the replacement. Never transfer a
        # hidden URL, mention or custom emoji to unrelated replacement text.
        if start <= prefix and stop >= end and item.length + delta > 0 and type(item).__name__ in (
                'TL_messageEntityBold', 'TL_messageEntityItalic', 'TL_messageEntityUnderline',
                'TL_messageEntityStrike', 'TL_messageEntitySpoiler', 'TL_messageEntityCode',
                'TL_messageEntityPre', 'TL_messageEntityBlockquote'):
            return item.offset, item.length + delta
        return None

    return move


def _send_fields(value, snapshot, incoming):
    fields = value._ayu_to_wire()
    # The host replaces the whole vector. Reuse its TL bytes for each unchanged element, even if
    # another changed. _ayu_to_wire gave us a new list, separate from the plugin's ArrayList.
    key = 'message' if incoming.get('message') is not None else 'caption'
    old, new = incoming.get(key), fields[key]
    move = None
    # Avoid building offset tables for an oversized answer the native bridge will reject.
    if (snapshot and fields['entities'] and isinstance(new, str) and isinstance(old, str)
            and max(len(old), len(new)) <= 65_536 and old != new):
        move = _send_range_mapper(old, new)
    entities = []
    for item in fields['entities'] or ():
        previous = snapshot.get(id(item))
        if previous and _same_entity(item, previous):
            encoded = incoming['entities'][previous[1]]
        else:
            encoded = item.to_bridge() if isinstance(item, _tl().TLObject) else item
        if move and previous and encoded == incoming['entities'][previous[1]]:
            span = move(item)
            if span is None:
                continue
            if span != (item.offset, item.length):
                # Do not mutate an object retained by the plugin after its callback.
                copy = _tl().from_bridge(encoded)
                copy.offset, copy.length = span
                encoded = copy.to_bridge()
        entities.append(encoded)
    fields['entities'] = entities or None
    # Once an earlier hook changes a reply id, the host no longer has a TL message to show us for it.
    for name in ("replyToMsg", "replyToTopMsg"):
        if name not in incoming and fields[name] is None:
            del fields[name]
    return fields


def _send_changes(value, before, snapshot, incoming):
    """Only the edits to apply to the current chain state, including explicit clears."""
    if (not snapshot and not value.entities and value.webPage is None and value.mediaWebPage is None
            and value.replyQuote is None and vars(value) == before):
        return {}
    fields = _send_fields(value, snapshot, incoming)
    before["entities"] = incoming.get("entities") or None
    # The facade already compares the file, preview and quote with their delivered values.
    return {name: item for name, item in fields.items()
            if name in ("path", "mediaWebPage", "replyQuote") or item != before[name]}


def _send_replacement(value, replacement):
    """Validate a separate SendMessageParams against this delivery without altering the plugin's object."""
    candidate = type(value)()
    original = value.__dict__
    # A fresh object (e.g. SendMessageParams.of) also holds Java defaults for fields omitted by the host.
    delivered = {**candidate.__dict__, **original["_ayu_delivered"]}
    candidate.__dict__.update(vars(replacement))
    candidate.__dict__.update(_ayu_delivered=delivered, _ayu_preview=original["_ayu_preview"],
                              _ayu_quote=original["_ayu_quote"])
    return candidate


def route_send_method(plugin, priority):
    state = _state(plugin)
    old = state.send_method
    if priority == (old[0] if old else None):
        return
    new = None if priority is None else (priority, _register_typed_send(plugin, priority))
    try:
        if old:
            old[1].cancel()
    except BaseException:
        if new:
            new[1].cancel()
        raise
    state.send_method = new


def _check_send_params(params):
    if (not isinstance(params, dict) or type(params.get("peer")) is not int
            or not 0 < abs(params["peer"]) < 2 ** 63):
        raise ProtocolError("Invalid outgoing message peer")
    for key in ("message", "caption", "path"):
        if params.get(key) is not None and not isinstance(params[key], str):
            raise ProtocolError("Invalid outgoing message text or path")
    for key in ("notify", "searchLinks", "invert_media", "hasMediaSpoilers"):
        if key in params and type(params[key]) is not bool:
            raise ProtocolError("Invalid outgoing message flag")
    for key in ("scheduleDate", "scheduleRepeatPeriod", "quick_reply_shortcut_id", "effect_id", "monoForumPeer", "payStars"):
        limit = 2 ** 63 if key in ("effect_id", "monoForumPeer", "payStars") else 2 ** 31
        if key in params and (type(params[key]) is not int or not -limit <= params[key] < limit):
            raise ProtocolError("Invalid outgoing message integer")
    entities = params.get("entities")
    if entities is not None and (not isinstance(entities, list) or any(item is None for item in entities)):
        raise ProtocolError("Invalid outgoing message entities")


def _register_typed_send(plugin, priority):
    if not -2 ** 31 <= priority < 2 ** 31:
        raise ValueError("Hook priority must fit Int32")
    params_class = runtime.jclass("org.telegram.messenger.SendMessagesHelper$SendMessageParams")

    replaced = ()

    def callback(account, params):
        nonlocal replaced
        replaced = ()
        plugin._scope()
        _check_account(account)
        _check_send_params(params)
        value = params_class._ayu_from_wire(params, account)
        before, entities = _send_baseline(value)
        try:
            # Swift asks only the highest-priority registration of this owner.
            # Every registration therefore runs the same two phases exactly once.
            state = _state(plugin)
            if state.send_method:
                import _ayu_xposed
                from client_utils import account_scope, get_send_messages_helper
                with account_scope(account):
                    param = _ayu_xposed.fire(_ayu_xposed.SEND_MESSAGE, get_send_messages_helper(account), [value])
                if param._call_skipped:
                    return {"strategy": 1, "params": None}
            if state.send_match or (state.send and not state.send.closed):
                wire = _send_outcome(plugin, account, value, params_class)
            else:
                wire = {"strategy": 0, "params": None}
        finally:
            # A failure during the call or later, while encoding the answer, must still protect a replaced file.
            # Keep only the names, never the previous message or its attachments, between deliveries.
            replaced = value._ayu_media_replaced()
        if wire["strategy"] == 1:
            return wire
        selected = wire["params"]
        if selected is None:
            # Android keeps the very object passed in, including writes before an ordinary plugin exception.
            changes = _send_changes(value, before, entities, params)
            if changes:
                wire["strategy"], wire["params"] = wire["strategy"] or 2, changes
        else:
            if selected is not value:
                selected = _send_replacement(value, selected)
                replaced = selected._ayu_media_replaced() or replaced
            wire["params"] = _send_fields(selected, entities, params)
        return wire

    def fallback(error):
        """The answer when the callback failed (``EXECUTION_TIMEOUT`` included): cancel after a media replacement."""
        if not replaced:
            return None
        reason = getattr(error, "code", type(error).__name__)
        try:
            _log(f"on_send_message_hook replaced SendMessageParams.{replaced[0]} and the change cannot be sent ({reason}). "
                 "The message is cancelled to keep the original from being sent in its place.")
        except Exception:
            # A failed diagnostic must not turn cancellation into a failed callback (send original).
            pass
        return {"strategy": 1, "params": None}

    callback.__ayu_fallback__ = fallback
    return _register(SEND_HOOK, {"priority": priority, "callback": callback}, "hook")


def typed_menus():
    return _ayu_operations.declared(MENUS)


def _menu_context(wire):
    """Android's ``MenuContextBuilder`` map from the host's bounded context object."""
    import client_utils
    tl = _tl()
    root = tl.TLRPC
    if not isinstance(wire, dict) or type(wire.get("account")) is not int:
        raise ProtocolError("Menu context must name its account")
    account = wire["account"]
    context = {"account": account}
    if type(wire.get("dialog_id")) is int:
        context["dialog_id"] = wire["dialog_id"]
    for key, name, expected in (("user", "user", root.User), ("chat", "chat", root.Chat),
                                ("user_full", "userFull", root.UserFull), ("chat_full", "chatFull", root.ChatFull),
                                ("encrypted_chat", "encryptedChat", root.EncryptedChat)):
        value = tl.from_bridge(wire.get(key), expected)
        if value is not None:
            context[name] = value
            if key in ("user", "chat"):
                context[name + "Id"] = value.id
    message = tl.from_bridge(wire.get("message"), root.Message)
    if message is not None:
        message_class = runtime.jclass("org.telegram.messenger.MessageObject")
        context["message"] = message_class(account, message, False, False)
    with client_utils.account_scope(account):
        fragment = client_utils.get_last_fragment()
    if fragment is not None:
        context["fragment"] = fragment
        context["context"] = fragment.getParentActivity()
    return context


def _mvel_condition(compiled, text):
    logged = []

    def condition(context):
        shown, known = _ayu_mvel.evaluate(compiled, context)
        if not known and not logged:
            # Once per item: Android may show it where a model of the SDK could not answer.
            logged.append(True)
            _log(f"Menu item {text!r} is hidden where its condition reads something the SDK does not model")
        return shown
    return condition


def add_menu_item(plugin, item):
    """``PluginsController.addMenuItem``: returns the item id, replacing this plugin's item of that id."""
    from client_utils import account_scope
    state = _state(plugin)
    menu_type = str(getattr(item.menu_type, "value", item.menu_type)).lower()
    if menu_type not in MENU_TYPES:
        raise UnsupportedAPI(f"Unknown menu type: {menu_type}")
    condition = item.condition
    if isinstance(condition, str):
        # Android's form: an MVEL expression over the context map (``MenuItemRecord.checkCondition``).
        try:
            compiled = _ayu_mvel.compile(condition)
        except _ayu_mvel.Unsupported as error:
            raise UnsupportedAPI(f"This MVEL menu condition is not evaluated ({error}); pass a Python callable") from None
        condition = None if compiled is None else _mvel_condition(compiled, item.text)
    if condition is not None and not callable(condition):
        raise TypeError("condition must be a string or callable")
    if item.icon is not None and not isinstance(item.icon, str):
        raise TypeError("icon must be a drawable name")
    if item.subtext is not None and not isinstance(item.subtext, str):
        raise TypeError("subtext must be a string")
    item_id = item.item_id if isinstance(item.item_id, str) and item.item_id else str(uuid.uuid4())

    def bound(function, default=None):
        def callback(wire):
            context = _menu_context(wire)
            try:
                with account_scope(context["account"]):
                    return function(context)
            except BridgeError:
                raise
            except Exception as error:
                _log(f"Menu item callback failed: {type(error).__name__}")
                return default
        return callback

    config = {"type": menu_type, "item_id": item_id, "text": item.text, "priority": item.priority,
              "on_click": void(bound(item.on_click))}
    if item.icon:
        config["icon"] = item.icon
    if item.subtext:
        config["subtext"] = item.subtext
    if item.on_long_click is not None:
        config["on_long_click"] = void(bound(item.on_long_click))
    if condition is not None:
        config["condition"] = bound(lambda context: bool(condition(context)), False)
    previous = state.menus.pop(item_id, None)
    if previous is not None:
        previous.cancel()
    state.menus[item_id] = _register(MENUS, config, "menu")
    return item_id


def remove_menu_item(plugin, item_id):
    registration = _state(plugin).menus.pop(item_id, None) if isinstance(item_id, str) else None
    if registration is None:
        return False
    registration.cancel()
    return True
