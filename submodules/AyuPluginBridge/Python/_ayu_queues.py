"""Android's named background queues (``run_on_queue``) as serial worker threads of a plugin.

On Android ``Utilities.pluginsQueue`` and its siblings are ``DispatchQueue`` threads. A task posted with
``run_on_queue(fn, queue, delay)`` runs there in posting order, a delayed one once its delay has passed, with no
time limit (the watchdog only marks a plugin as not responding after 5 seconds), and reaches the UI through
``run_on_ui_thread``. Here every plugin generation has its own worker per queue name. It is started by the first
post through the plugin thread model of ``_ayu_threads``, so its bridge calls are marshalled to the Python queue,
the thread caps apply, and it is outside the cooperative callback budget. A worker that has had nothing to do
for ``IDLE_SECONDS`` ends and gives its thread back; the next post starts another.

A task that raises is logged and the queue goes on, as ``ManagedCallback`` does on Android.

Unload follows ``extera_utils.lifecycle``. Tasks posted before unload began are cancelled (``PluginScope.close``);
the one that is running cannot be stopped. A task posted from ``on_plugin_unload`` is a cleanup task and still
runs: Android runs it after unload returns, without a limit. Here the Python queue waits for such tasks for at
most ``UNLOAD_GRACE`` seconds before the generation is deactivated, serving their bridge calls meanwhile. After
that a cleanup task that has not started is not run, and one that is still running goes on without the bridge:
its bridge calls raise ``PLUGIN_UNLOADED``.
"""
from __future__ import annotations

import _thread
import heapq
import itertools
import math
import sys
import threading
import time

import _ayu_threads

# ``org.telegram.messenger.Utilities``: the queues ``client_utils`` names. ``main`` is the UI thread, not one of them.
QUEUES = ("pluginsQueue", "globalQueue", "stageQueue", "cacheClearQueue", "searchQueue", "phoneBookQueue",
          "themeQueue", "externalNetworkQueue")
MAX_PENDING = 1024
IDLE_SECONDS = 1.0
UNLOAD_GRACE = 2.0
_STATE = "_ayu_queue_state"
_order = itertools.count()


def _release(lock):
    try:
        lock.release()
    except RuntimeError:
        pass


class Task:
    """What ``run_on_queue`` returns: Android's cancellable callback."""

    __slots__ = ("_function", "_cleanup", "_state", "closed", "cancelled", "__weakref__")

    def __init__(self, function, cleanup, state):
        self._function, self._cleanup, self._state = function, cleanup, state
        self.closed = self.cancelled = False

    def cancel(self):
        """Drop the task unless it has started; a started task runs to its end."""
        if not self.closed:
            self.closed = self.cancelled = True
            self._function = None
            _release(self._state.done)

    unhook = dispose = cancel


class _Queue:
    def __init__(self, name):
        self.name = name
        self.lock = _thread.allocate_lock()
        self.items = []
        self.thread = None
        # Held while nothing new has been posted since the worker last looked.
        self.signal = _thread.allocate_lock()
        self.signal.acquire()


class _State:
    """The queues of one plugin generation."""

    def __init__(self, scope):
        self.scope = scope
        self.lock = _thread.allocate_lock()
        self.queues = {}
        self.closed = False
        # Tasks, and cleanup tasks among them, taken off their queue and not finished yet.
        self.running = 0
        self.running_cleanup = 0
        # Released whenever a task ends or is cancelled: the unload grace waits on it.
        self.done = _thread.allocate_lock()
        self.done.acquire()

    def queue(self, name):
        with self.lock:
            queue = self.queues.get(name)
            if queue is None:
                queue = self.queues[name] = _Queue(name)
            return queue

    def stopped(self):
        return self.scope.state not in ("loading", "active")

    def cleanup_pending(self):
        """Whether a task posted from ``on_plugin_unload`` is still waiting or running."""
        with self.lock:
            if self.running_cleanup:
                return True
            queues = list(self.queues.values())
        for queue in queues:
            with queue.lock:
                if any(task._cleanup and not task.closed for _, _, task in queue.items):
                    return True
        return False

    def busy(self):
        """Whether any task is still waiting (also for its delay) or running."""
        with self.lock:
            if self.running:
                return True
            queues = list(self.queues.values())
        for queue in queues:
            with queue.lock:
                if any(not task.closed for _, _, task in queue.items):
                    return True
        return False

    def close(self):
        self.closed = True
        with self.lock:
            queues = list(self.queues.values())
        for queue in queues:
            _release(queue.signal)


def serves(name):
    """Whether ``name`` is one of Android's background queues."""
    return name in QUEUES


def _state(scope):
    state = getattr(scope, _STATE, None)
    if state is None:
        # ``add_closer`` refuses a generation that is gone; the state is published only when it is registered.
        state = _State(scope)
        _ayu_threads.add_closer(state.close)
        existing = scope.__dict__.setdefault(_STATE, state)
        if existing is not state:
            _ayu_threads.remove_closer(state.close)
            state = existing
    return state


def post(runtime, name, function, delay=0):
    """Queue ``function`` on the calling plugin's ``name`` worker after ``delay`` milliseconds."""
    scope = runtime.require()
    if isinstance(delay, bool) or not isinstance(delay, (int, float)) or delay < 0 or not math.isfinite(delay):
        raise ValueError("Invalid queue or delay")
    state = _state(scope)
    queue = state.queue(name)
    task = Task(function, scope.state == "unloading", state)
    item = (time.monotonic() + delay / 1000.0, next(_order), task)
    thread = None
    with queue.lock:
        if sum(1 for _, _, pending in queue.items if not pending.closed) >= MAX_PENDING:
            bridge = sys.modules["ayu_bridge"]
            raise bridge.BridgeError("RESOURCE_LIMIT", "Plugin queue limit reached")
        heapq.heappush(queue.items, item)
        if queue.thread is None:
            thread = queue.thread = threading.Thread(target=_run, args=(state, queue), name="ayu-queue-" + name, daemon=True)
    if thread is None:
        _release(queue.signal)
        return task
    try:
        thread.start()
    except BaseException:
        with queue.lock:
            queue.thread = None
            task.cancel()
        raise
    return task


def _next(state, queue, idle_since):
    """The task to run now, or how long to wait; ``(None, None)`` ends the worker."""
    with queue.lock:
        while queue.items and queue.items[0][2].closed:
            heapq.heappop(queue.items)
        if state.stopped():
            # Unload began: what was posted before it is cancelled, cleanup tasks stay.
            kept = [item for item in queue.items if item[2]._cleanup]
            if len(kept) != len(queue.items):
                for item in queue.items:
                    if not item[2]._cleanup:
                        item[2].cancel()
                queue.items[:] = kept
                heapq.heapify(queue.items)
        now = time.monotonic()
        if queue.items:
            due = queue.items[0][0]
            if due <= now:
                task = heapq.heappop(queue.items)[2]
                with state.lock:
                    state.running += 1
                    state.running_cleanup += bool(task._cleanup)
                return task, None
            return None, due - now
        if state.closed or now - idle_since >= IDLE_SECONDS:
            queue.thread = None
            return None, None
        return None, IDLE_SECONDS - (now - idle_since)


def _run(state, queue):
    idle_since = time.monotonic()
    while True:
        task, wait = _next(state, queue, idle_since)
        if task is None:
            if wait is None:
                return
            queue.signal.acquire(True, max(0.0, min(wait, IDLE_SECONDS)))
            continue
        function = task._function
        try:
            if function is not None and not task.closed:
                function()
        except BaseException as error:
            _ayu_threads.report_failure(error, threading.current_thread().name)
        finally:
            task.closed, task._function = True, None
            with state.lock:
                state.running -= 1
                state.running_cleanup -= bool(task._cleanup)
            _release(state.done)
            idle_since = time.monotonic()


def settle(scope, timeout=10.0):
    """Queue thread: wait until no task of ``scope`` is waiting or running, serving their bridge calls. For tests."""
    state = getattr(scope, _STATE, None)
    if state is None:
        return True

    def attempt(seconds):
        if not state.busy():
            return True
        if seconds > 0:
            state.done.acquire(True, min(seconds, 0.01))
        return not state.busy()

    return bool(_ayu_threads.wait_serving(scope, attempt, timeout))


def finish(scope):
    """Queue thread, after ``on_plugin_unload``: give the cleanup tasks it posted their bounded time."""
    state = getattr(scope, _STATE, None)
    if state is None or not state.cleanup_pending():
        return

    def attempt(seconds):
        if not state.cleanup_pending():
            return True
        if seconds > 0:
            state.done.acquire(True, seconds)
        return not state.cleanup_pending()

    try:
        _ayu_threads.wait_serving(scope, attempt, UNLOAD_GRACE)
    except BaseException:
        pass
