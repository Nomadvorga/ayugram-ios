"""Account-scoped ``org.telegram.messenger.NotificationCenter`` served in Python.

The host adapts the global centre only. ``NotificationCenter.getInstance(account)`` returns a
per-account centre that delivers plugin posts to plugin observers, synchronously on the posting
thread like Android.

Only ids in ``_SERVED`` exist. On Android the app's screens observe ``dialogsNeedReload``,
``dialogsUnreadCounterChanged`` and ``updateInterfaces`` to re-read data that is already stored; the
iOS views are reactive and show stored data without being told, so a post of these ids has no app-side
effect to reproduce and the only observers left are plugin ones: an observer hears plugin posts, never
the app's own (Android posts all three itself as well). An id whose observers expect events the app originates
(``didReceiveNewMessages``...) has no constant here and stays a preflight blocker.

``fileLoaded``, ``fileLoadFailed`` and ``fileLoadProgressChanged`` are raised for the downloads a plugin
started itself with ``FileLoader.loadFile``: the host starts a download and delivers nothing, so the SDK polls
``telegram.files.path`` and the status form of ``telegram.files.load`` on the host scheduler until the file is
complete or the download has failed.
"""
from __future__ import annotations

import os
import threading

from . import returns
from . import java_lang as _l
from .java_lang import Object

_CENTER = "org.telegram.messenger.NotificationCenter"
_MAX_ACCOUNTS = 16
# Android's values (``NotificationCenter.java`` counts from 1 in declaration order).
_FILE_PROGRESS, _FILE_LOADED, _FILE_FAILED = 141, 142, 143
_SERVED = {"updateInterfaces": 3, "dialogsNeedReload": 4, "dialogsUnreadCounterChanged": 147, "fileLoadProgressChanged": _FILE_PROGRESS,
           "fileLoaded": _FILE_LOADED, "fileLoadFailed": _FILE_FAILED}
_IDS = frozenset(_SERVED.values())
_POLL_MS = 250
_lock = threading.Lock()
_centers = {}
_loads = {}
_polling = []


def _event(value):
    try:
        event = int(value)
    except (TypeError, ValueError):
        raise TypeError("NotificationCenter id must be an int") from None
    if event not in _IDS:
        raise _l.unsupported(f"NotificationCenter id {event} is not served for an account centre")
    return event


class AccountNotificationCenter(Object):
    def __init__(self, account):
        self._account = account
        self._observers = {}

    def addObserver(self, observer, id):
        event = _event(id)
        if not callable(getattr(observer, "didReceivedNotification", None)):
            raise TypeError("addObserver needs a NotificationCenterDelegate")
        with _lock:
            observers = self._observers.setdefault(event, [])
            if not any(item is observer for item in observers):
                observers.append(observer)

    def removeObserver(self, observer, id):
        event = _event(id)
        with _lock:
            self._observers[event] = [item for item in self._observers.get(event, ()) if item is not observer]

    def hasObservers(self, id):
        event = _event(id)
        with _lock:
            return bool(self._observers.get(event))

    def postNotificationName(self, id, *args):
        event = _event(id)
        with _lock:
            observers = list(self._observers.get(event, ()))
        for observer in observers:
            dispatch = getattr(observer, "_dispatch_notification", None) or observer.didReceivedNotification
            dispatch(event, self._account, list(args))


class SelectedNotificationCenter(Object):
    """``client_utils.get_notification_center()``: Android returns the selected account's centre.

    The ids an account centre serves go to it; any other id goes to the host's adapter of the global centre.
    """

    def __init__(self, account, host):
        self._account, self._host = account, host

    def _center(self, id):
        return _get_instance(self._account) if type(id) is int and id in _IDS else None

    def addObserver(self, observer, id):
        center = self._center(id)
        return center.addObserver(observer, id) if center is not None else self._host.addObserver(observer, id)

    def removeObserver(self, observer, id):
        center = self._center(id)
        return center.removeObserver(observer, id) if center is not None else self._host.removeObserver(observer, id)

    def hasObservers(self, id):
        return _get_instance(self._account).hasObservers(id)

    def postNotificationName(self, id, *args):
        return _get_instance(self._account).postNotificationName(id, *args)


@returns(AccountNotificationCenter)
def _get_instance(*args):
    if len(args) != 1:
        raise TypeError("NotificationCenter.getInstance takes (account)")
    try:
        account = int(args[0])
    except (TypeError, ValueError):
        raise TypeError("NotificationCenter.getInstance account must be an int") from None
    if isinstance(args[0], bool) or not 0 <= account < _MAX_ACCOUNTS:
        raise _l.ArrayIndexOutOfBoundsException(f"account {account}")
    with _lock:
        center = _centers.get(account)
        if center is None:
            center = _centers[account] = AccountNotificationCenter(account)
        return center


class _Load:
    __slots__ = ("account", "name", "target", "scope", "total", "reported", "status")

    def __init__(self, account, name, target, scope, total):
        self.account, self.name, self.target, self.scope, self.total = account, name, target, scope, total
        self.reported, self.status = 0, True


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _post(account, event, *args):
    _get_instance(account).postNotificationName(event, *args)


def _arm(scope, delay):
    try:
        _runtime().schedule(lambda: _poll(scope), queue="main", delay=delay)
    except Exception:
        with _lock:
            _polling[:] = [item for item in _polling if item is not scope]
            for key in [key for key, load in _loads.items() if load.scope is scope]:
                del _loads[key]
        raise


def _status(runtime, load):
    """``failed``, or the bytes downloaded so far when the host tells them, else None."""
    if not load.status:
        return None
    try:
        answer = runtime.call("telegram.files.load", {"account": load.account, "target": load.target, "status": True})
    except Exception:
        # A host that cannot tell is not asked again; completion is still seen through the path.
        load.status = False
        return None
    state = answer.get("state") if isinstance(answer, dict) else None
    if state == "failed":
        return "failed"
    progress = answer.get("progress") if state == "loading" else None
    if type(progress) in (int, float) and 0 <= progress <= 1 and load.total > 0:
        return int(progress * load.total)
    return None


def _poll(scope):
    runtime = _runtime()
    with _lock:
        mine = [load for load in _loads.values() if load.scope is scope]
    try:
        for load in mine:
            try:
                path = runtime.call("telegram.files.path", {"account": load.account, "target": load.target,
                                                            "cache": False})
                size = os.path.getsize(path) if isinstance(path, str) and os.path.isfile(path) else None
            except Exception:
                path = size = None
            state = _status(runtime, load) if path is not None and size is None else None
            if path is not None and size is None and state != "failed":
                if state is not None and state > load.reported:
                    load.reported = state
                    _post(load.account, _FILE_PROGRESS, load.name, state, load.total)
                continue
            with _lock:
                if _loads.get((load.account, load.name)) is not load:
                    continue
                del _loads[(load.account, load.name)]
            if size is None:
                # Android's reason 0: the download failed, or it can no longer be observed.
                _post(load.account, _FILE_FAILED, load.name, 0)
            else:
                if load.reported != size:
                    _post(load.account, _FILE_PROGRESS, load.name, size, size)
                _post(load.account, _FILE_LOADED, load.name, runtime.jclass("java.io.File")(path))
    finally:
        with _lock:
            pending = any(load.scope is scope for load in _loads.values())
            if not pending:
                _polling[:] = [item for item in _polling if item is not scope]
        if pending:
            _arm(scope, _POLL_MS)


def file_load_started(account, name, target, total=0):
    """``FileLoader.loadFile`` was accepted by the host for the file Android names ``name``."""
    if not name:
        return
    scope = _runtime().require()
    with _lock:
        _loads[(account, name)] = _Load(account, name, target, scope, total if type(total) is int and total > 0 else 0)
        armed = any(item is scope for item in _polling)
        if not armed:
            _polling.append(scope)
    if not armed:
        _arm(scope, 0)


def file_load_cancelled(account, name):
    with _lock:
        load = _loads.pop((account, name), None)
    if load is not None:
        # Android posts the failure from the UI queue, after ``cancelLoadFile`` has returned.
        _runtime().schedule(lambda: _post(account, _FILE_FAILED, name, 1), queue="main", delay=0)


def is_loading_file(account, name):
    with _lock:
        load = _loads.get((account, name))
        if load is not None and load.scope.state not in ("loading", "active"):
            del _loads[(account, name)]
            load = None
    return load is not None


HOST_MEMBERS = {_CENTER: {"getInstance": _get_instance, **_SERVED}}
# Not an Android name: the preflight needs a registered class to check the members of what ``getInstance`` returns.
CLASSES = {"com.ayugram.bridge.AccountNotificationCenter": AccountNotificationCenter}
_l.register(CLASSES)
