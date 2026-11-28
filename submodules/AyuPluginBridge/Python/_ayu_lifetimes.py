"""Lifetimes of host objects and callbacks (``objects.sync``; "Object lifetimes" in ``protocol.md``).

A Java object lives while anything refers to it, and the plugin's Python reference is one such
owner among others: a view also belongs to its parent, a listener to its view, a dialog's content
to the dialog on screen. The host knows those owners; this module tells it about the Python one.

* Every host object has at most one facade (``RemoteObject``) per plugin generation. When the last
  Python reference to it goes, the handle is queued and sent in a batch with a later request. The
  queue is filled from weak reference callbacks, which may run inside any allocation and on any
  thread: they only append to a list. Everything else happens on the interpreter queue, between
  requests.
* A facade made again for an object the host still has (``getParent()``, the view given to
  ``onClick``) carries the same handle, so it is equal to and hashes like the one that was dropped.
* The host frees an object when neither Python nor anything on its side holds it, and then reports
  the callbacks only that object owned; their functions are forgotten here.
* A listener usually closes over its view: the function keeps the reference that keeps the view
  that keeps the function. Only Python's collector can see that nothing else leads there, so for
  callbacks whose owners nothing but Python keeps alive, ``collect`` hangs the functions on the
  facades instead of the registry, collects, and lets the host free what was dropped.
"""
from __future__ import annotations

import gc
import time
import weakref

OPERATION = "objects.sync"
# The host's two quota messages that a collection can answer; the request is then repeated once.
RECLAIMABLE = frozenset({"Remote object quota exceeded", "Callback registry quota exceeded"})
# Dropped references are sent this many at a time: a loop that makes and drops objects costs one
# extra request per FLUSH_AT objects, and the host holds at most that much garbage it was not told of.
FLUSH_AT = 64
# New references and callbacks after which the host is asked what it forgot and whether it is filling up.
CHECK_EVERY = 256
# Handles in one request, well inside its 262,144 bytes.
_CHUNK = 4096


class _Reference(weakref.ref):
    """The weak reference to a facade; it outlives the facade and still names its handle."""
    __slots__ = ("handle",)


class Lifetimes:
    """What one plugin generation knows about its host objects. Used on the interpreter queue only,
    except ``dead``, which weak reference callbacks append to."""
    __slots__ = ("facades", "dead", "pending", "urgent", "created", "auto", "keep", "made", "depth", "collecting", "closed")

    def __init__(self):
        self.facades = {}      # handle -> _Reference
        self.dead = []         # references whose facade is gone, in the order they died
        self.pending = {}      # handle -> True (Python took a reference the host does not count yet) / False (dropped)
        self.urgent = False    # a True entry waits: it is sent before anything else
        self.created = 0       # facades and callbacks made since the host was last asked
        self.auto = set()      # callback ids the SDK made for a function it was handed; nobody can send them again
        self.keep = []         # facades named by the request under construction
        self.made = []         # callback ids registered while it is built
        self.depth = 0
        self.collecting = False
        self.closed = False

    def facade(self, handle):
        reference = self.facades.get(handle)
        return None if reference is None else reference()

    def adopt(self, facade, handle, retain):
        """Registers the only facade of ``handle``. ``retain``: the host does not know Python holds
        the object (it named it in a callback, which may never have arrived)."""
        reference = _Reference(facade, self.dead.append)
        reference.handle = handle
        self.facades[handle] = reference
        self.created += 1
        if retain:
            self.pending[handle] = True
            self.urgent = True
        else:
            # The answer that named it made the host count the reference again.
            self.pending.pop(handle, None)

    def drain(self):
        """Queues the handles of the facades that died, unless a new facade took the handle since."""
        dead, facades, pending = self.dead, self.facades, self.pending
        while dead:
            reference = dead.pop()
            if facades.get(reference.handle) is reference:
                del facades[reference.handle]
                if not self.closed:
                    pending[reference.handle] = False

    def close(self):
        """The generation ended: the host dropped everything, nothing is reported any more."""
        self.closed = True
        self.facades.clear()
        self.pending.clear()
        self.auto.clear()
        self.keep.clear()
        del self.made[:]
        del self.dead[:]
        self.urgent = False


def _enabled(runtime):
    capabilities = runtime.capabilities
    return capabilities is not None and OPERATION in capabilities["operations"]


def before_call(runtime, scope):
    """At the start of an outermost request, before anything of it is encoded."""
    state = scope.lifetimes
    if state.dead:
        state.drain()
    if state.urgent:
        state.urgent = True in state.pending.values()
    if state.urgent or len(state.pending) >= FLUSH_AT or state.created >= CHECK_EVERY:
        flush(runtime, scope)


def after_entry(runtime, scope):
    """After a callback ran: a reference it took from its arguments is reported before the host
    stops holding those arguments for the delivery."""
    state = scope.lifetimes
    if state.dead:
        state.drain()
    # A reference the callback only looked at is dropped again: nothing the host has to hear now.
    if state.urgent and not state.closed and True in state.pending.values():
        flush(runtime, scope)


def flush(runtime, scope):
    """Sends what is queued; collects when the host says it is filling up."""
    state = scope.lifetimes
    if state.closed or not _enabled(runtime):
        state.pending.clear()
        state.urgent, state.created = False, 0
        return
    result = sync(runtime, scope, "note")
    if result is not None and result.get("pressure") is True:
        collect(runtime, scope)


def sync(runtime, scope, mode):
    """One ``objects.sync``: Python's retained and dropped handles go out, the callbacks the host
    forgot come back. Returns the host's answer, or None when it could not be asked."""
    state = scope.lifetimes
    state.drain()
    pending, state.pending = state.pending, {}
    state.urgent, state.created = False, 0
    retained = [handle for handle, kept in pending.items() if kept]
    released = [handle for handle, kept in pending.items() if not kept]
    result = None
    try:
        for _ in range(64):
            # All handles first, then the request that asks for `mode`, then whatever the host has left to report.
            partial = len(retained) > _CHUNK or len(released) > _CHUNK
            answer = runtime._dispatch(scope.plugin_id, OPERATION, {
                "retained": retained[:_CHUNK], "released": released[:_CHUNK],
                "mode": "note" if partial or result is not None else mode})
            del retained[:_CHUNK], released[:_CHUNK]
            if not isinstance(answer, dict) or not isinstance(answer.get("forgotten"), list):
                break
            _forget(scope, answer["forgotten"])
            if partial:
                continue
            if result is None:
                result = answer
            if answer.get("more") is not True:
                break
        return result
    except Exception:
        # Nothing is lost: what was not sent waits for the next request.
        for handle in retained:
            state.pending.setdefault(handle, True)
            state.urgent = True
        for handle in released:
            state.pending.setdefault(handle, False)
        return None


def _forget(scope, identifiers):
    """The host removed these callbacks: their owners are gone. A function the SDK registered on its
    own behalf stays, since its reference can be sent again."""
    auto, callbacks = scope.lifetimes.auto, scope.callbacks
    for identifier in identifiers:
        if identifier in auto:
            auto.discard(identifier)
            callbacks.pop(identifier, None)


def reclaimable(error):
    return getattr(error, "code", None) == "RESOURCE_LIMIT" and getattr(error, "message", None) in RECLAIMABLE


def collect(runtime, scope):
    """A collection across both sides. True when it ran (the caller may then repeat a refused request)."""
    state = scope.lifetimes
    if state.collecting or state.closed or not _enabled(runtime):
        return False
    state.collecting = True
    started = time.thread_time()
    try:
        result = sync(runtime, scope, "trial")
        graph = result.get("graph") if result is not None else None
        weakened = _attach(scope, graph) if isinstance(graph, list) and graph else None
        del graph, result
        gc.collect()
        if weakened is not None:
            _restore(scope, weakened)
        state.drain()
        if state.pending or weakened is not None:
            sync(runtime, scope, "collect")
        return True
    finally:
        state.collecting = False
        runtime.collection_time += time.thread_time() - started


def _attach(scope, graph):
    """Mirrors the host's objects that only Python keeps alive: each becomes a list of the functions
    of its callbacks and of the lists it leads to, hung on its facade. The registry lets go of those
    functions, so one stays exactly while a facade that leads to its owner does."""
    state, callbacks = scope.lifetimes, scope.callbacks
    nodes = [[] for _ in graph]
    weakened = {}
    attached = []
    for node, entry in zip(nodes, graph):
        if not isinstance(entry, list) or len(entry) != 3:
            continue
        handle, targets, identifiers = entry
        for index in targets if isinstance(targets, list) else ():
            if type(index) is int and 0 <= index < len(nodes):
                node.append(nodes[index])
        for identifier in identifiers if isinstance(identifiers, list) else ():
            registered = callbacks.get(identifier)
            if registered is None or identifier not in state.auto:
                continue
            if identifier not in weakened:
                try:
                    weakened[identifier] = (weakref.ref(registered[0]), registered[1])
                except TypeError:
                    continue  # a callable that cannot be watched stays registered
            node.append(registered[0])
        facade = state.facade(handle) if isinstance(handle, str) else None
        if facade is not None:
            object.__setattr__(facade, "_ayu_keep", node)
            attached.append(weakref.ref(facade))
    for identifier in weakened:
        del callbacks[identifier]
    return weakened, attached


def _restore(scope, weakened):
    weakened, attached = weakened
    state, callbacks = scope.lifetimes, scope.callbacks
    for identifier, (reference, once) in weakened.items():
        function = reference()
        if function is None:
            state.auto.discard(identifier)
        else:
            callbacks[identifier] = (function, once)
    for reference in attached:
        facade = reference()
        if facade is not None:
            try:
                object.__delattr__(facade, "_ayu_keep")
            except AttributeError:
                pass
