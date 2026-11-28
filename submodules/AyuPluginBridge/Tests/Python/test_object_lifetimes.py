"""Lifetimes of host objects and callbacks (``_ayu_lifetimes``, ``objects.sync``).

A synthetic host models what the Swift host does: an object lives while the plugin's Python side holds
it or something the host keeps leads to it, and a callback while its owner does. No attached/user
plugin is read or executed.
"""
from __future__ import annotations

import gc
import json
from pathlib import Path
import sys
import threading
import types
import unittest
import weakref

SDK = Path(__file__).resolve().parents[2] / "Python"
sys.path.insert(0, str(SDK))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import _ayu_lifetimes as lifetimes
import ayu_bridge as bridge
from java import dynamic_proxy
from test_bridge import FakeHost, source

VIEW, LISTENER = "example.View", "example.Listener"


class LifetimeHost:
    """Views with children, a parent, one listener slot and a place on screen; listener proxies with callbacks."""

    def __init__(self, capacity=1 << 30):
        self.requests = []
        self.objects = {}      # handle -> {"class", "held", "children", "parent", "slot", "callbacks", "shown"}
        self.callbacks = set()  # registered ids
        self.owned = set()     # ids an object owns: a proxy's methods, a view's direct listener
        self.forgotten = []
        self.capacity = capacity
        self.serial = 0
        self.active = set()
        self.during_dispatch = None
        self.capabilities = {
            "operations": ["plugin.activate", "settings.get", "settings.set", "settings.all", "log.write", "scheduler.schedule",
                           "scheduler.cancel", "java.member", "java.construct", "java.invoke", "java.proxy", "objects.sync"],
            "classes": [VIEW, LISTENER], "modules": [], "proxy_interfaces": {LISTENER: ["onClick"]}}

    # Transport

    def dispatch(self, text):
        request = json.loads(text)
        self.requests.append(request)
        if self.during_dispatch is not None:
            self.during_dispatch(request)
        try:
            result = self.perform(request)
            self.hold(result)
            return json.dumps({"version": 1, "id": request["id"], "result": result})
        except bridge.BridgeError as error:
            return json.dumps({"version": 1, "id": request["id"], "error": {"code": error.code, "message": error.message}})

    def hold(self, value):
        if isinstance(value, list):
            for item in value:
                self.hold(item)
        elif isinstance(value, dict):
            if "$handle" in value:
                self.objects[value["$handle"]]["held"] = True
            else:
                for item in value.values():
                    self.hold(item)

    def sent(self, operation):
        return [request["arguments"] for request in self.requests if request["operation"] == operation]

    # Model

    def store(self, class_name, **fields):
        if len(self.objects) >= self.capacity:
            raise bridge.BridgeError("RESOURCE_LIMIT", "Remote object quota exceeded")
        self.serial += 1
        handle = f"h{self.serial}"
        self.objects[handle] = {"class": class_name, "held": False, "children": [], "parent": None, "slot": None,
                                "callbacks": [], "shown": False, **fields}
        return {"$handle": handle, "$class": class_name}

    def target(self, value):
        handle = value.get("$handle") if isinstance(value, dict) else None
        if handle not in self.objects:
            raise bridge.BridgeError("INVALID_HANDLE", "Unknown handle for this plugin")
        return handle

    def reference(self, handle):
        return {"$handle": handle, "$class": self.objects[handle]["class"]}

    def edges(self, handle):
        record = self.objects[handle]
        handles = list(record["children"]) + [record["parent"]]
        callbacks = list(record["callbacks"])
        slot = record["slot"]
        if isinstance(slot, dict) and "$handle" in slot:
            handles.append(slot["$handle"])
        elif isinstance(slot, dict):
            callbacks.append(slot["$callback"])
        return [item for item in handles if item in self.objects], callbacks

    def reach(self, roots, outside=()):
        reached, pending = set(), list(roots)
        while pending:
            handle = pending.pop()
            if handle in reached or handle in outside or handle not in self.objects:
                continue
            reached.add(handle)
            pending.extend(self.edges(handle)[0])
        return reached

    def collect(self, trial):
        rooted = self.reach([handle for handle, record in self.objects.items() if record["shown"]])
        dependent = self.reach([handle for handle, record in self.objects.items() if record["held"]], rooted)
        for handle in [handle for handle in self.objects if handle not in rooted and handle not in dependent]:
            del self.objects[handle]
        shown = {identifier for handle in rooted for identifier in self.edges(handle)[1]}
        named = shown | {identifier for handle in dependent for identifier in self.edges(handle)[1]}
        for identifier in sorted(self.owned - named):
            self.owned.discard(identifier)
            self.callbacks.discard(identifier)
            self.forgotten.append(identifier)
        if not trial:
            return None
        order = sorted(dependent)
        index = {handle: position for position, handle in enumerate(order)}
        return [[handle if self.objects[handle]["held"] else None,
                 [index[target] for target in self.edges(handle)[0] if target in index],
                 [identifier for identifier in self.edges(handle)[1] if identifier in self.owned and identifier not in shown]]
                for handle in order]

    def register(self, value):
        if isinstance(value, dict) and "$callback" in value:
            self.callbacks.add(value["$callback"])
        elif isinstance(value, dict) and "$handle" in value:
            self.target(value)
        elif isinstance(value, dict):
            for item in value.values():
                self.register(item)
        elif isinstance(value, list):
            for item in value:
                self.register(item)

    def perform(self, request):
        owner, operation, arguments = request["plugin_id"], request["operation"], request["arguments"]
        if operation == "runtime.capabilities":
            return self.capabilities
        if operation == "plugin.authorize":
            return True
        if operation == "plugin.activate":
            self.active.add(owner)
            return None
        if operation == "plugin.deactivate":
            self.active.discard(owner)
            self.objects.clear()
            self.callbacks.clear()
            self.owned.clear()
            self.forgotten.clear()
            return None
        if owner not in self.active:
            raise bridge.BridgeError("UNAUTHORIZED", "Authorize plugin before using host APIs")
        self.register(arguments)
        if operation == "objects.sync":
            for handle in arguments.get("released", []):
                if handle in self.objects:
                    self.objects[handle]["held"] = False
            for handle in arguments.get("retained", []):
                if handle in self.objects:
                    self.objects[handle]["held"] = True
            mode = arguments.get("mode", "note")
            graph = self.collect(mode == "trial") if mode != "note" else None
            forgotten, self.forgotten = self.forgotten, []
            return {"forgotten": forgotten, "more": False, "objects": len(self.objects), "views": 0,
                    "callbacks": len(self.callbacks), "pressure": len(self.objects) * 2 >= self.capacity, "graph": graph}
        if operation == "java.construct":
            return self.store(arguments["class_name"])
        if operation == "java.proxy":
            identifiers = [value["$callback"] for value in arguments["callbacks"].values()]
            self.owned.update(identifiers)
            return self.store(LISTENER, callbacks=identifiers)
        if operation == "java.member":
            return {"kind": "method"}
        if operation == "java.invoke":
            handle, name, args = self.target(arguments["target"]), arguments["name"], arguments["args"]
            record = self.objects[handle]
            if name == "add":
                child = self.target(args[0])
                record["children"].append(child)
                self.objects[child]["parent"] = handle
                return None
            if name == "remove":
                child = self.target(args[0])
                record["children"].remove(child)
                self.objects[child]["parent"] = None
                return None
            if name == "child":
                return self.reference(record["children"][args[0]])
            if name == "parent":
                return None if record["parent"] is None else self.reference(record["parent"])
            if name == "listen":
                record["slot"] = args[0]
                if isinstance(args[0], dict) and "$callback" in args[0]:
                    self.owned.add(args[0]["$callback"])
                return None
            if name == "same":
                return self.reference(handle)
            if name == "touch":
                return [self.target(value) for value in args]
            if name in ("show", "hide"):
                record["shown"] = name == "show"
                return None
        raise bridge.UnsupportedAPI("Unimplemented fake host operation")


class LifetimeCase(unittest.TestCase):
    capacity = 1 << 30

    def setUp(self):
        self.host = LifetimeHost(self.capacity)
        self.old_host = sys.modules.get("_ayu_host")
        sys.modules["_ayu_host"] = types.SimpleNamespace(dispatch=self.host.dispatch)
        bridge.runtime.scopes.clear()
        bridge.runtime.capabilities = None
        bridge.runtime.thread_id = None
        bridge.load_plugin(source("sample"), expected_id="sample")
        self.scope = bridge.runtime.scopes["sample"]
        self.state = self.scope.lifetimes
        self.entered = bridge.runtime.context(self.scope)
        self.entered.__enter__()

    def tearDown(self):
        self.entered.__exit__(None, None, None)
        for plugin_id in list(bridge.runtime.scopes):
            try:
                bridge.unload_plugin(plugin_id)
            except Exception:
                pass
        if self.old_host is None:
            sys.modules.pop("_ayu_host", None)
        else:
            sys.modules["_ayu_host"] = self.old_host

    def view(self):
        return bridge.runtime.jclass(VIEW)()

    def deliver(self, identifier, *arguments):
        return json.loads(bridge.runtime.invoke_callback_json(json.dumps({
            "version": 1, "plugin_id": "sample", "callback_id": identifier, "arguments": list(arguments)})))

    def flush(self):
        lifetimes.flush(bridge.runtime, self.scope)

    def collect(self):
        return lifetimes.collect(bridge.runtime, self.scope)


class BatchingTests(LifetimeCase):
    def test_a_dropped_reference_sends_nothing_by_itself(self):
        view = self.view()
        handle = view._handle
        before = len(self.host.requests)
        del view
        gc.collect()
        self.assertEqual(len(self.host.requests), before, "a finalizer never talks to the host")
        self.assertEqual(len(self.state.dead), 1)
        self.state.drain()
        self.assertEqual(self.state.pending, {handle: False})
        self.assertTrue(self.host.objects[handle]["held"], "not yet told")

    def test_dropped_references_go_out_in_one_request_once_enough_wait(self):
        kept = self.view()
        handles = []
        for _ in range(lifetimes.FLUSH_AT - 1):
            handles.append(self.view()._handle)
        self.assertEqual(self.host.sent("objects.sync"), [], "below the batch size nothing is sent")
        handles.append(self.view()._handle)
        self.assertEqual(self.host.sent("objects.sync"), [], "and nothing from inside the request that crossed it")
        kept.same()
        sent = self.host.sent("objects.sync")
        self.assertEqual(len(sent), 1)
        self.assertEqual(sorted(sent[0]["released"]), sorted(handles))
        self.assertEqual(sent[0]["retained"], [])
        self.assertEqual(sent[0]["mode"], "note")
        self.assertEqual(self.state.pending, {})
        self.assertEqual([request["operation"] for request in self.host.requests[-3:]], ["objects.sync", "java.member", "java.invoke"],
                         "the batch goes before the request, never inside it")

    def test_more_handles_than_a_request_holds_are_sent_in_parts(self):
        handles = [f"x{index}" for index in range(lifetimes._CHUNK + 10)]
        self.state.pending.update(dict.fromkeys(handles, False))
        self.flush()
        sent = self.host.sent("objects.sync")
        self.assertEqual([len(item["released"]) for item in sent], [lifetimes._CHUNK, 10])
        self.assertEqual(sorted(handle for item in sent for handle in item["released"]), sorted(handles))

    def test_a_host_without_the_operation_is_never_asked(self):
        self.entered.__exit__(None, None, None)
        bridge.unload_plugin("sample")
        plain = FakeHost()
        sys.modules["_ayu_host"] = types.SimpleNamespace(dispatch=plain.dispatch)
        bridge.runtime.capabilities = None
        bridge.load_plugin(source("sample"), expected_id="sample")
        scope = bridge.runtime.scopes["sample"]
        self.entered = bridge.runtime.context(scope)
        self.entered.__enter__()
        for _ in range(lifetimes.CHECK_EVERY + lifetimes.FLUSH_AT):
            bridge.runtime.jclass("example.Native")()
        self.assertNotIn("objects.sync", [request["operation"] for request in plain.requests])
        self.assertLess(len(scope.lifetimes.pending), lifetimes.FLUSH_AT, "what cannot be reported is not kept either")
        self.assertFalse(lifetimes.collect(bridge.runtime, scope))


class ReentrancyTests(LifetimeCase):
    def test_a_collection_inside_a_request_does_not_start_another_request(self):
        view = self.view()
        nested = []

        def during(request):
            before = len(self.host.requests)
            gc.collect()
            nested.append(len(self.host.requests) - before)

        gc.disable()
        try:
            # Reference cycles that only the collector frees; it runs while the next request is in the host.
            for _ in range(lifetimes.FLUSH_AT * 2):
                cycle = [self.view()]
                cycle.append(cycle)
            del cycle
            self.assertEqual(self.state.dead, [])
            self.host.during_dispatch = during
            view.same()
        finally:
            self.host.during_dispatch = None
            gc.enable()
        self.assertEqual(set(nested), {0}, "the collector ran inside a request and sent nothing")
        # `same` is two requests: the facades died inside the first and were reported before the second.
        self.assertEqual([request["operation"] for request in self.host.requests[-3:]], ["java.member", "objects.sync", "java.invoke"])
        self.assertEqual(len(self.host.sent("objects.sync")[-1]["released"]), lifetimes.FLUSH_AT * 2)
        self.assertEqual([handle for handle, record in self.host.objects.items() if record["held"]], [view._handle])
        self.collect()
        self.assertEqual(list(self.host.objects), [view._handle])

    def test_an_object_made_while_a_request_is_built_stays_until_the_request_is_sent(self):
        case = self
        parent = self.view()

        class Made:
            """A value whose wire form is a host object it makes on the spot and keeps no reference to."""
            def to_bridge(self):
                # Everything queued so far is reported from inside this nested request's collection.
                made = case.view()
                lifetimes.collect(bridge.runtime, case.scope)
                return made

        for _ in range(lifetimes.FLUSH_AT):
            self.view()
        parent.add(Made())
        child = parent.child(0)
        self.assertEqual(self.host.objects[parent._handle]["children"], [child._handle])
        self.assertEqual(self.state.keep, [], "nothing is kept past the request")
        self.assertEqual(self.state.depth, 0)

    def test_a_bound_method_keeps_its_object(self):
        method = self.view().same
        self.collect()
        self.assertEqual(len(self.host.objects), 1)
        self.assertEqual(method()._class_name, VIEW)

    def test_a_reference_dropped_on_another_thread_is_reported_from_the_queue(self):
        box = [self.view()]
        handle = box[0]._handle
        requests = len(self.host.requests)
        thread = threading.Thread(target=box.clear)
        thread.start()
        thread.join()
        self.assertEqual(len(self.host.requests), requests)
        self.assertEqual([reference.handle for reference in self.state.dead], [handle])
        self.collect()
        self.assertNotIn(handle, self.host.objects)


class IdentityTests(LifetimeCase):
    def family(self):
        parent, child = self.view(), self.view()
        parent.add(child)
        return parent, child

    def test_a_reference_received_again_is_the_same_object_while_it_lives(self):
        parent, child = self.family()
        self.assertIs(parent.child(0), child)
        self.assertIs(child.parent(), parent)
        self.assertEqual({child: "kept"}[parent.child(0)], "kept")

    def test_a_view_the_plugin_dropped_and_the_host_kept_comes_back_equal(self):
        parent, child = self.family()
        handle, old_hash, old_id = child._handle, hash(child), id(child)
        seen = {child._handle: "tagged"}
        del child
        self.collect()
        self.assertIn(handle, self.host.objects, "its parent keeps it")
        self.assertFalse(self.host.objects[handle]["held"])
        again = parent.child(0)
        self.assertEqual((again._handle, hash(again)), (handle, old_hash))
        self.assertEqual(seen[again._handle], "tagged")
        self.assertEqual(again, parent.child(0))
        self.assertIs(again, parent.child(0))
        self.assertTrue(self.host.objects[handle]["held"], "the plugin holds it again")
        self.assertEqual(again.parent(), parent)
        # It still works, and stays the plugin's through later reports.
        again.same()
        self.collect()
        self.assertTrue(self.host.objects[handle]["held"])
        del old_id

    def test_a_drop_not_yet_reported_is_cancelled_when_the_object_comes_back(self):
        parent, child = self.family()
        handle = child._handle
        del child
        self.state.drain()
        self.assertEqual(self.state.pending, {handle: False})
        again = parent.child(0)
        self.assertEqual(self.state.pending, {}, "the answer made the host count the reference again")
        self.flush()
        self.assertTrue(self.host.objects[handle]["held"])
        del again
        self.collect()
        self.assertFalse(self.host.objects[handle]["held"])

    def test_a_view_the_host_names_in_a_callback_is_retained_when_the_plugin_keeps_it(self):
        parent, child = self.family()
        parent.show()
        handle = child._handle
        seen = []
        child.listen(lambda view: seen.append(view) or True)
        identifier = self.host.objects[handle]["slot"]["$callback"]
        del child
        self.collect()
        self.assertFalse(self.host.objects[handle]["held"])
        before = len(self.host.sent("objects.sync"))
        self.assertIs(self.deliver(identifier, self.host.reference(handle)), True)
        self.assertEqual(seen[0]._handle, handle)
        retained = self.host.sent("objects.sync")[before:]
        self.assertEqual([item["retained"] for item in retained], [[handle]], "reported before the delivery ends")
        self.assertTrue(self.host.objects[handle]["held"])

    def test_a_view_the_plugin_only_looks_at_in_a_callback_costs_no_request(self):
        parent, child = self.family()
        parent.show()
        handle = child._handle
        child.listen(lambda view: view is not None)
        identifier = self.host.objects[handle]["slot"]["$callback"]
        del child
        self.collect()
        before = len(self.host.requests)
        self.assertIs(self.deliver(identifier, self.host.reference(handle)), True)
        self.assertEqual(len(self.host.requests), before)
        self.assertFalse(self.host.objects[handle]["held"])
        self.assertEqual(self.state.pending, {handle: False})

    def test_a_delivery_for_a_forgotten_callback_takes_no_reference(self):
        view = self.view()
        with self.assertRaises(bridge.DeliveryExpired):
            self.deliver("sample:unknown", self.host.reference(view._handle))
        self.assertEqual(self.state.pending, {})


class CallbackTests(LifetimeCase):
    def listener(self, view):
        """A listener object that, like most, refers to the view it is set on."""
        calls = []

        class Listener(dynamic_proxy(bridge.runtime.jclass(LISTENER))):
            def __init__(self, target):
                super().__init__()
                self.target = target

            def onClick(self, *arguments):
                calls.append(self.target._handle)
                return len(calls)

        return Listener(view), calls

    def test_a_listener_of_a_shown_view_stays_callable_after_the_plugin_dropped_everything(self):
        view = self.view()
        view.show()
        handle = view._handle
        listener, calls = self.listener(view)
        view.listen(listener)
        watch = weakref.ref(listener)
        identifier = next(iter(self.host.owned))
        del view, listener
        self.collect()
        self.assertIsNotNone(watch(), "the host can still call it")
        self.assertIn(identifier, self.scope.callbacks)
        self.assertEqual(self.deliver(identifier), 1)
        self.assertEqual(calls, [handle])

    def test_it_is_freed_with_its_function_once_the_view_left_the_screen(self):
        view = self.view()
        view.show()
        listener, _ = self.listener(view)
        view.listen(listener)
        watch = weakref.ref(listener)
        identifier = next(iter(self.host.owned))
        handle = view._handle
        del view, listener
        self.collect()
        self.assertIsNotNone(watch())
        # The host takes the view off the screen (its dialog was dismissed).
        self.host.objects[handle]["shown"] = False
        self.collect()
        self.assertIsNone(watch(), "the listener object is gone")
        self.assertEqual(self.host.objects, {})
        self.assertEqual(self.scope.callbacks, {})
        self.assertEqual(self.state.auto, set())
        with self.assertRaises(bridge.DeliveryExpired):
            self.deliver(identifier)

    def test_a_view_the_plugin_still_holds_keeps_its_listener_through_a_collection(self):
        view = self.view()
        listener, calls = self.listener(view)
        view.listen(listener)
        identifier = next(iter(self.host.owned))
        del listener
        self.collect()
        self.collect()
        self.assertEqual(len(self.host.objects), 2)
        self.assertEqual(self.deliver(identifier), 1)
        self.assertFalse(hasattr(view, "_ayu_keep"), "the collection leaves nothing on the reference")
        del view
        self.collect()
        self.assertEqual(self.host.objects, {})
        self.assertEqual(self.scope.callbacks, {})

    def test_a_child_the_plugin_holds_keeps_the_listener_of_its_parent(self):
        parent, child = self.view(), self.view()
        parent.add(child)
        listener, _ = self.listener(parent)
        parent.listen(listener)
        identifier = next(iter(self.host.owned))
        del parent, listener
        self.collect()
        self.assertEqual(len(self.host.objects), 3, "the child leads to its parent, the parent to its listener")
        self.assertEqual(self.deliver(identifier), 1)
        del child
        self.collect()
        self.assertEqual(self.host.objects, {})

    def test_a_function_passed_as_a_listener_goes_with_the_view(self):
        view = self.view()
        calls = []

        def clicked(*arguments):
            calls.append(view._handle)
            return True

        view.listen(clicked)
        watch = weakref.ref(clicked)
        identifier = self.host.objects[view._handle]["slot"]["$callback"]
        del clicked
        self.collect()
        self.assertIsNotNone(watch(), "the plugin holds the view")
        self.assertIs(self.deliver(identifier), True)
        del view
        self.collect()
        self.assertIsNone(watch())
        self.assertEqual(self.host.objects, {})
        self.assertEqual(self.scope.callbacks, {})

    def test_a_replaced_listener_is_forgotten_and_the_new_one_works(self):
        view = self.view()
        view.show()
        first, second = (lambda *arguments: 1), (lambda *arguments: 2)
        view.listen(first)
        old = self.host.objects[view._handle]["slot"]["$callback"]
        view.listen(second)
        new = self.host.objects[view._handle]["slot"]["$callback"]
        watch = weakref.ref(first)
        del first, second
        self.collect()
        self.assertIsNone(watch())
        self.assertEqual(list(self.scope.callbacks), [new])
        self.assertEqual(self.deliver(new), 2)
        with self.assertRaises(bridge.DeliveryExpired):
            self.deliver(old)

    def test_a_callback_the_sdk_registered_itself_is_never_taken_away(self):
        view = self.view()
        reference = bridge.runtime.callback(lambda *arguments: "sdk")
        view.listen(reference)
        del view
        self.collect()
        self.assertEqual(self.host.objects, {})
        self.assertIn(reference.callback_id, self.scope.callbacks, "its reference can be sent again")
        other = self.view()
        other.listen(reference)
        self.assertEqual(self.deliver(reference.callback_id), "sdk")

    def test_a_callback_of_a_failed_request_is_not_kept(self):
        view = self.view()
        with self.assertRaises(bridge.BridgeError):
            view.touch({"$missing": 1}, lambda: None)
        self.assertEqual(self.scope.callbacks, {})
        self.assertEqual(self.state.auto, set())
        self.assertEqual(self.state.made, [])


class PressureTests(LifetimeCase):
    capacity = 40

    def test_a_full_table_is_collected_and_the_request_repeated(self):
        kept = [self.view() for _ in range(10)]
        for _ in range(200):
            # Each round leaves a view and its listener that only a collection across both sides frees.
            view = self.view()
            view.listen(lambda *arguments, view=view: view)
        del view
        self.assertLessEqual(len(self.host.objects), self.capacity)
        self.assertLessEqual(len(self.scope.callbacks), self.capacity)
        self.assertEqual([item._class_name for item in kept], [VIEW] * 10)
        modes = [item["mode"] for item in self.host.sent("objects.sync")]
        self.assertIn("trial", modes)
        self.assertGreater(bridge.runtime.collection_time, 0)

    def test_a_table_full_of_what_the_plugin_holds_is_an_explicit_error(self):
        kept = [self.view() for _ in range(self.capacity)]
        with self.assertRaises(bridge.BridgeError) as raised:
            self.view()
        self.assertEqual((raised.exception.code, raised.exception.message), ("RESOURCE_LIMIT", "Remote object quota exceeded"))
        self.assertEqual(len(kept), len(self.host.objects))

    def test_time_spent_collecting_is_not_the_plugins(self):
        before = bridge.runtime.collection_time
        with bridge.runtime.budget(self.scope, "callback"):
            bridge.runtime.collection_time += 10.0
        self.assertEqual(bridge.runtime.collection_time, before + 10.0)


class ShutdownTests(LifetimeCase):
    def test_nothing_is_sent_for_a_generation_that_ended(self):
        views = [self.view() for _ in range(lifetimes.FLUSH_AT * 2)]
        listener = lambda *arguments: views  # noqa: E731
        views[0].listen(listener)
        self.entered.__exit__(None, None, None)
        bridge.unload_plugin("sample")
        self.entered = bridge.runtime.context(self.scope)
        self.entered.__enter__()
        requests = len(self.host.requests)
        self.assertTrue(self.state.closed)
        del views, listener
        gc.collect()
        self.state.drain()
        self.assertEqual(self.state.pending, {})
        lifetimes.flush(bridge.runtime, self.scope)
        self.assertFalse(lifetimes.collect(bridge.runtime, self.scope))
        lifetimes.after_entry(bridge.runtime, self.scope)
        self.assertEqual(len(self.host.requests), requests, "no finalizer and no flush reaches the host after unload")

    def test_a_reload_starts_clean_and_the_old_references_do_not_touch_it(self):
        old = [self.view() for _ in range(lifetimes.FLUSH_AT + 8)]
        old_handles = {view._handle for view in old}
        self.entered.__exit__(None, None, None)
        bridge.unload_plugin("sample")
        self.assertEqual(self.host.objects, {})
        bridge.load_plugin(source("sample"), expected_id="sample")
        scope = bridge.runtime.scopes["sample"]
        self.assertIsNot(scope.lifetimes, self.state)
        self.entered = bridge.runtime.context(scope)
        self.entered.__enter__()
        fresh = [bridge.runtime.jclass(VIEW)() for _ in range(4)]
        del old
        gc.collect()
        for _ in range(lifetimes.CHECK_EVERY):
            fresh[0].same()
        released = {handle for item in self.host.sent("objects.sync") for handle in item["released"]}
        self.assertEqual(released & {view._handle for view in fresh}, set())
        self.assertEqual(len(self.host.objects), 4)
        self.assertEqual(scope.lifetimes.pending, {})
        with self.assertRaises(bridge.BridgeError):
            bridge.runtime.encode(bridge.RemoteObject(bridge.runtime, self.scope, next(iter(old_handles)), VIEW))

    def test_load_use_unload_repeated_leaves_nothing_behind(self):
        self.entered.__exit__(None, None, None)
        for _ in range(5):
            bridge.unload_plugin("sample")
            bridge.load_plugin(source("sample"), expected_id="sample")
            scope = bridge.runtime.scopes["sample"]
            with bridge.runtime.context(scope):
                view = bridge.runtime.jclass(VIEW)()
                view.listen(lambda *arguments, view=view: view)
                del view
                self.assertTrue(lifetimes.collect(bridge.runtime, scope))
                self.assertEqual(self.host.objects, {})
                self.assertEqual(scope.callbacks, {})
        self.entered = bridge.runtime.context(bridge.runtime.scopes["sample"])
        self.entered.__enter__()


if __name__ == "__main__":
    unittest.main()
