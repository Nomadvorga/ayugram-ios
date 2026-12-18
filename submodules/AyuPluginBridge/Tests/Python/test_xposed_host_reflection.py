"""Exact overload reflection over authored host classes and synthetic hook targets."""
import json
from unittest import mock

from pymembers_fixtures import HostCase, entry
from test_bridge import source
import _ayu_javalib as javalib
import _ayu_xposed as points
import _ayu_xposed_helpers as helpers
import ayu_bridge as bridge
from _ayu_javalib import android_text, java_lang, java_reflect, java_util, telegram_messenger as messenger

HOST = "org.sample.HookedHost"
ALIAS = "org.sample.HookHostAlias"
ARGUMENT = "org.sample.HostArgument"
BARE = "org.sample.HostWithoutMembers"
MISSING = "org.sample.UndeclaredHost"
CLASS = "java.lang.Class"


class HostReflectionTests(HostCase):
    def setUp(self):
        super().setUp()

        def for_name(target, args):
            if len(args) != 1 or args[0] not in self.host.capabilities["classes"]:
                raise bridge.UnsupportedAPI("Undeclared class")
            return {"$handle": "class:" + args[0], "$class": args[0]}

        def class_name(target, args):
            if not target.get("$handle", "").startswith("class:"):
                raise bridge.UnsupportedAPI("Not a class object")
            return target["$class"]

        def is_primitive(target, args):
            class_name(target, args)
            return False

        self.declare(CLASS, {"forName": for_name}, entry(static_methods=["forName"]))
        self.declare(HOST, {
            "run": lambda target, args: args[0],
            "plain": lambda target, args: len(args),
            "create": lambda target, args: {"$handle": "instance", "$class": HOST},
            "getName": class_name,
            "isPrimitive": is_primitive,
        }, entry(methods=["run", "plain"], static_methods=["create"]))
        self.declare(ALIAS, self.script[HOST], entry(methods=["run"]))
        self.declare(ARGUMENT, {"getName": class_name, "isPrimitive": is_primitive}, entry())
        self.declare(BARE)
        self.scope = self.load()
        self.point = points.HookPoint("test.host_reflection", None)
        self.integer = points.Target(HOST, "run", ("int",), "int", self.point)
        self.string = points.Target(HOST, "run", ("java.lang.String",), "java.lang.String", self.point)
        self.host_argument = points.Target(HOST, "run", (ARGUMENT,), "void", self.point)
        self.hook_only = (
            points.Target(HOST, "observe", ("int",), "void", self.point),
            points.Target(HOST, "observe", ("java.lang.String",), "boolean", self.point),
        )
        self.static = points.Target(HOST, "create", (), HOST, self.point)
        mapping = mock.patch.dict(points.TARGETS, {
            (HOST, "run"): (self.integer, self.string, self.host_argument),
            (HOST, "observe"): self.hook_only,
            (HOST, "create"): (self.static,),
            (BARE, "run"): (points.Target(BARE, "run", ("int",), "void", self.point),),
            (MISSING, "run"): (points.Target(MISSING, "run", ("int",), "void", self.point),),
        })
        mapping.start()
        self.addCleanup(mapping.stop)

    def mirrors(self):
        facade = bridge.runtime.jclass(HOST)
        return (facade, facade.getClass(), java_lang.Class.forName(HOST))

    def test_preflight_reflection_uses_its_hosts_capabilities_without_loading(self):
        for lookup in ("getDeclaredMethod('run', 'int')", "getMethod('run', 'int')",
                       "getDeclaredMethods()", "getMethods()"):
            selected = f"jclass('{HOST}').{lookup}"
            if lookup.endswith("Methods()"):
                selected = f"[method for method in {selected} if method.getName() == 'run'][0]"
            text = source(imports="from java import jclass\n", body=(
                "    def on_plugin_load(self):\n"
                f"        self.hook_method({selected}, before=lambda param: None)\n"))
            for stale in (None, {"classes": [], "members": {}, "local_classes": ()}):
                with self.subTest(lookup=lookup, stale=stale), mock.patch.object(bridge.runtime, "capabilities", stale):
                    fresh = bridge.Runtime()
                    report = json.loads(fresh.preflight_plugin_json(text))
                    self.assertEqual(report["blockers"], [])
                    self.assertIsNone(fresh.capabilities)
                    self.assertEqual(fresh.scopes, {})
                    self.assertIs(bridge.runtime.capabilities, stale)

    def test_inspection_without_host_capabilities_keeps_direct_reflection_unresolved(self):
        text = source(imports="from java import jclass\n", body=(
            "    def on_plugin_load(self):\n"
            f"        member = jclass('{HOST}').getDeclaredMethod('run', 'int')\n"
            "        self.hook_method(member, before=lambda param: None)\n"))
        with mock.patch.object(bridge.runtime, "capabilities", None):
            report = json.loads(bridge.Runtime().inspect_plugin_json(text))
        self.assertEqual(report["sdk_requirements"]["hook_method()"], [["hooks.java_method"]])

    def test_host_lookup_keeps_exact_metadata_and_signature_equality(self):
        with bridge.runtime.context(self.scope):
            for mirror in self.mirrors():
                for lookup in (mirror.getDeclaredMethod, mirror.getMethod):
                    with self.subTest(mirror=type(mirror).__name__, lookup=lookup):
                        integer = lookup("run", java_lang.Integer.TYPE)
                        string = lookup("run", java_lang.String)
                        self.assertIsInstance(integer, java_reflect.Method)
                        self.assertEqual(integer._owner, HOST)
                        self.assertEqual(points._reflected(integer), (self.integer,))
                        self.assertEqual(points._reflected(string), (self.string,))
                        self.assertEqual(integer.getParameterCount(), 1)
                        self.assertEqual([item.getName() for item in integer.getParameterTypes()], ["int"])
                        self.assertEqual(integer.getReturnType().getName(), "int")
                        self.assertEqual(string.getReturnType().getName(), "java.lang.String")
                        self.assertEqual(integer.getDeclaringClass().getName(), HOST)
                        self.assertFalse(java_lang.Modifier.isStatic(integer.getModifiers()))
                        self.assertNotEqual(integer, string)
                        self.assertEqual(integer, lookup("run", "int"))
                        self.assertEqual(len({integer, string, lookup("run", ["int"])}), 2)
            facade = bridge.runtime.jclass(HOST)
            static = facade.getDeclaredMethod("create")
            self.assertTrue(java_lang.Modifier.isStatic(static.getModifiers()))
            self.assertEqual(static.getParameterCount(), 0)
            self.assertEqual(static.getReturnType().getName(), HOST)
            self.assertEqual(static.invoke(None)._class_name, HOST)
            self.assertEqual(facade.getMethod("run", "int").invoke(self.reference(HOST), 7), 7)

    def test_host_parameter_types_accept_the_existing_class_forms(self):
        with bridge.runtime.context(self.scope):
            mirror = bridge.runtime.jclass(HOST)
            parameter = bridge.runtime.jclass(ARGUMENT)
            forms = (ARGUMENT, parameter, parameter.getClass(), java_lang.Class.forName(ARGUMENT),
                     [parameter], (ARGUMENT,))
            for form in forms:
                with self.subTest(form=form):
                    method = mirror.getDeclaredMethod("run", form)
                    self.assertEqual(points._reflected(method), (self.host_argument,))
                    self.assertEqual([item.getName() for item in method.getParameterTypes()], [ARGUMENT])
                    self.assertEqual(method.getReturnType().getName(), "void")

    def test_wrong_types_and_arity_cannot_fall_back_to_host_name_only_lookup(self):
        with bridge.runtime.context(self.scope):
            wrong = ((), ("int", "int"), ("int", "int", "int"), (java_lang.Boolean.TYPE,),
                     (java_lang.Integer,), (None,), (3,), ("org.sample.MissingArgument",),
                     ([java_lang.Boolean.TYPE],), (("int", "int"),))
            for mirror in self.mirrors():
                for lookup in (mirror.getDeclaredMethod, mirror.getMethod):
                    for arguments in wrong:
                        with self.subTest(mirror=type(mirror).__name__, arguments=arguments):
                            with self.assertRaises(java_lang.NoSuchMethodException):
                                lookup("run", *arguments)
            self.assertEqual(points.hook_count(self.integer), 0)
            self.assertEqual(points.hook_count(self.string), 0)
            self.assertEqual(points.hook_count(self.host_argument), 0)
        self.assertFalse(self.host.tokens)
        self.assertFalse(any(name in {"getDeclaredMethod", "getMethod"}
                             for _, name in self.host_requests("java.invoke")))

    def test_lookup_install_fire_and_unhook_are_isolated_per_overload(self):
        seen = []

        def observed(param):
            seen.append((param.method, list(param.args), param.thisObject))

        with bridge.runtime.context(self.scope):
            mirror = bridge.runtime.jclass(HOST)
            receiver = self.reference(HOST)
            integer = mirror.getDeclaredMethod("run", "int")
            string = mirror.getDeclaredMethod("run", "java.lang.String")
            handle = self.scope.instance.hook_method(integer, before=observed)
            self.assertEqual([points.hook_count(target) for target in (self.integer, self.string, self.host_argument)],
                             [1, 0, 0])
            self.assertEqual(handle.getHookedMethod(), integer)
            points.fire(self.string, receiver, ["unhooked"])
            points.fire(self.host_argument, receiver, [None])
            self.assertEqual(seen, [])
            points.fire(self.integer, receiver, [42])
            self.assertEqual(seen, [(integer, [42], receiver)])
            second = self.scope.instance.hook_method(string, before=observed)
            self.assertEqual([points.hook_count(target) for target in (self.integer, self.string)], [1, 1])
            handle.unhook()
            points.fire(self.integer, receiver, [43])
            points.fire(self.string, receiver, ["selected"])
            self.assertEqual(seen, [(integer, [42], receiver), (string, ["selected"], receiver)])
            self.assertEqual([points.hook_count(target) for target in (self.integer, self.string)], [0, 1])
            second.unhook()

    def test_listings_keep_overloads_distinct_and_match_exact_lookup(self):
        with bridge.runtime.context(self.scope):
            for mirror in self.mirrors():
                for listing in (mirror.getDeclaredMethods, mirror.getMethods):
                    with self.subTest(mirror=type(mirror).__name__, listing=listing):
                        methods = [method for method in listing() if method.getName() == "run"]
                        self.assertEqual(len(methods), 3)
                        self.assertEqual(len(set(methods)), 3)
                        self.assertEqual({points._reflected(method)[0] for method in methods},
                                         {self.integer, self.string, self.host_argument})
                        for method in methods:
                            self.assertEqual(method, mirror.getDeclaredMethod("run", method.getParameterTypes()))
            method = methods[0]
            handle = self.scope.instance.hook_method(method, before=lambda param: None)
            self.assertEqual(sum(points.hook_count(target)
                                 for target in (self.integer, self.string, self.host_argument)), 1)
            self.assertEqual(handle.getHookedMethod(), method)

    def test_hook_only_methods_are_consistent_in_lookup_preflight_and_listing(self):
        with bridge.runtime.context(self.scope):
            self.assertTrue(java_reflect.has_member(HOST, 1, "observe"))
            self.assertFalse(java_reflect.has_member(HOST, 0, "observe"))
            self.assertFalse(java_reflect.has_member(HOST, 1, "unmappedMissing"))
            for mirror in self.mirrors():
                method = mirror.getDeclaredMethod("observe", "int")
                self.assertEqual(points._reflected(method), (self.hook_only[0],))
                self.assertEqual(method.getReturnType().getName(), "void")
                listed = [item for item in mirror.getDeclaredMethods() if item.getName() == "observe"]
                self.assertEqual(set(listed), {method, mirror.getMethod("observe", "java.lang.String")})
                with self.assertRaises(java_lang.NoSuchMethodException):
                    mirror.getDeclaredMethod("observe", "boolean")
                # A method name supplied only by a hook does not add a callable host API.
                with self.assertRaises(bridge.UnsupportedAPI):
                    method.invoke(self.reference(HOST), 1)
            handle = self.scope.instance.hook_method(method, before=lambda param: None)
            self.assertEqual([points.hook_count(target) for target in self.hook_only], [1, 0])
            handle.unhook()
        for mirror in (f"jclass('{HOST}')", f"jclass('{HOST}').getClass()", f"Class.forName('{HOST}')"):
            for lookup in (f"{mirror}.getDeclaredMethod('observe', Integer.TYPE)",
                           f"[method for method in {mirror}.getDeclaredMethods() if method.getName() == 'observe'][0]"):
                with self.subTest(lookup=lookup):
                    blockers = self.blockers(imports="from java import jclass\nfrom java.lang import Integer, Class\n", body=(
                        "    def on_plugin_load(self):\n"
                        f"        selected = {lookup}\n"
                        "        self.hook_method(selected, before=self.observed)\n"
                        "    def observed(self, param):\n        pass\n"))
                    self.assertEqual(blockers, [])

    def test_exact_lookup_keeps_each_overloads_host_operation_requirement(self):
        required = points.Target(HOST, "run", ("int",), "int",
                                 points.HookPoint("test.requires_host", "hooks.url_open"))
        with mock.patch.dict(points.TARGETS, {(HOST, "run"): (required, self.string)}):
            with bridge.runtime.context(self.scope):
                self.assertNotIn("hooks.url_open", bridge.runtime.capabilities["operations"])
                mirror = bridge.runtime.jclass(HOST)
                integer = mirror.getDeclaredMethod("run", "int")
                self.assertEqual(points._reflected(integer), (required,))
                with self.assertRaises(bridge.UnsupportedAPI) as refusal:
                    self.scope.instance.hook_method(integer, before=lambda param: None)
                self.assertIn("hooks.url_open", str(refusal.exception))
                self.assertEqual(points.hook_count(required), 0)
                string = mirror.getDeclaredMethod("run", "java.lang.String")
                handle = self.scope.instance.hook_method(string, before=lambda param: None)
                self.assertEqual(points.hook_count(self.string), 1)
                handle.unhook()
            for mirror in (f"jclass('{HOST}')", f"jclass('{HOST}').getClass()"):
                with self.subTest(mirror=mirror):
                    blockers = self.blockers(imports="from java import jclass\nfrom java.lang import Integer\n", body=(
                        "    def on_plugin_load(self):\n"
                        f"        method = {mirror}.getDeclaredMethod('run', Integer.TYPE)\n"
                        "        self.hook_method(method, before=lambda param: None)\n"))
                    self.assertEqual(blockers, [("OPERATION", f"hooks.url_open (hook_method(): {HOST}.run)")])

    def test_host_class_aliases_use_the_same_exact_signatures_and_listings(self):
        with mock.patch.dict(points.HOST_CLASSES, {ALIAS: HOST}), bridge.runtime.context(self.scope):
            for mirror in (bridge.runtime.jclass(ALIAS), java_lang.Class.forName(ALIAS)):
                method = mirror.getDeclaredMethod("run", "int")
                self.assertEqual(points._reflected(method), (self.integer,))
                listed = [item for item in mirror.getDeclaredMethods() if item.getName() == "observe"]
                self.assertEqual({points._reflected(item)[0] for item in listed}, set(self.hook_only))
                self.assertTrue(java_reflect.has_member(ALIAS, 1, "observe"))
                with self.assertRaises(java_lang.NoSuchMethodException):
                    mirror.getDeclaredMethod("run", "boolean")
            handle = self.scope.instance.hook_method(method, before=lambda param: None)
            self.assertEqual([points.hook_count(target) for target in (self.integer, self.string)], [1, 0])
            handle.unhook()

    def test_local_hook_only_lookup_and_listing_keep_the_same_exact_methods(self):
        class Local(java_lang.Object):
            pass

        name = java_lang.java_name(Local)
        targets = tuple(points.Target(name, "observe", target.parameters, target.result, self.point)
                        for target in self.hook_only)
        with mock.patch.dict(points.TARGETS, {(name, "observe"): targets}), bridge.runtime.context(self.scope):
            mirror = java_lang.Class._of(Local)
            method = mirror.getDeclaredMethod("observe", "int")
            self.assertTrue(java_reflect.has_member(Local, 1, "observe"))
            self.assertEqual(points._reflected(method), (targets[0],))
            listed = [item for item in mirror.getDeclaredMethods() if item.getName() == "observe"]
            self.assertEqual(set(listed), {method, mirror.getMethod("observe", "java.lang.String")})
            with self.assertRaises(java_lang.NoSuchMethodException):
                mirror.getDeclaredMethod("observe", "boolean")

    def test_mapped_targets_never_create_a_missing_host_member_model_or_class(self):
        with bridge.runtime.context(self.scope):
            classes = list(bridge.runtime.capabilities["classes"])
            for owner in (BARE, MISSING):
                for member, args in (("getDeclaredMethod", ("run", "int")), ("getMethod", ("run", "int")),
                                     ("getDeclaredMethods", ()), ("getMethods", ())):
                    with self.subTest(owner=owner, member=member), self.assertRaises(bridge.UnsupportedAPI):
                        java_reflect.reflect(owner, member, args)
                self.assertIsNone(java_reflect.has_member(owner, 1, "run"))
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass(BARE).getDeclaredMethod("run", "int")
            with self.assertRaises(bridge.UnsupportedAPI):
                bridge.runtime.jclass(MISSING)
            self.assertEqual(bridge.runtime.capabilities["classes"], classes)
        for owner in (BARE, MISSING):
            with self.subTest(owner=owner):
                blockers = self.blockers(imports="from java import jclass\n", body=(
                    "    def on_plugin_load(self):\n"
                    f"        selected = jclass('{owner}').getDeclaredMethod('run', 'int')\n"
                    "        self.hook_method(selected, before=lambda param: None)\n"))
                self.assertTrue(any(code == "OPERATION" and "hooks.java_method" in detail
                                    for code, detail in blockers), blockers)

    def test_unmapped_methods_keep_the_existing_host_model_limits(self):
        with bridge.runtime.context(self.scope):
            mirror = bridge.runtime.jclass(HOST)
            ordinary = mirror.getDeclaredMethod("plain", "int", "java.lang.String")
            self.assertIsNone(points._reflected(ordinary))
            self.assertEqual(ordinary.invoke(self.reference(HOST), 1, "two"), 2)
            for metadata in (ordinary.getParameterCount, ordinary.getParameterTypes, ordinary.getReturnType):
                with self.subTest(metadata=metadata), self.assertRaises(bridge.UnsupportedAPI):
                    metadata()
            with self.assertRaises(java_lang.NoSuchMethodException):
                mirror.getDeclaredMethod("unknown", "int")
            with self.assertRaises(java_lang.NoSuchFieldException):
                mirror.getDeclaredField("run")
            self.assertEqual(mirror.getDeclaredFields(), [])


class HelperReflectionTests(HostCase):
    def setUp(self):
        super().setUp()
        self.operations("telegram.peer", "telegram.files.path", "telegram.files.load")
        self.targets = helpers.targets(points.Target, points.HookPoint, points.Contract)
        mapping = {}
        for target in self.targets:
            key = (target.class_name, target.method)
            mapping[key] = mapping.get(key, ()) + (target,)
        patcher = mock.patch.dict(points.TARGETS, mapping)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.scope = self.load(imports="__ayu_hook_scope__ = 'python_local'\n")

    def test_all_helper_signatures_keep_exact_staticness_in_lookup_and_listing(self):
        with bridge.runtime.context(self.scope):
            listings = {}
            for target in self.targets:
                with self.subTest(target=target):
                    mirror = javalib.local_class(target.class_name).getClass()
                    method = mirror.getDeclaredMethod(target.method, *target.parameters)
                    self.assertEqual(points._reflected(method), (target,))
                    self.assertEqual(java_lang.Modifier.isStatic(method.getModifiers()), helpers.is_static(target))
                    self.assertEqual(method.getParameterCount(), len(target.parameters))
                    self.assertEqual(tuple(kind.getName() for kind in method.getParameterTypes()), target.parameters)
                    self.assertEqual(method.getReturnType().getName(), target.result)
                    if target.class_name not in listings:
                        listings[target.class_name] = {
                            item._ayu_target: item for item in mirror.getDeclaredMethods()
                            if getattr(item, "_ayu_target", None) is not None}
                    listed = listings[target.class_name][target]
                    self.assertEqual(listed, method)
                    self.assertEqual(java_lang.Modifier.isStatic(listed.getModifiers()), helpers.is_static(target))

    def test_mixed_static_and_instance_helpers_invoke_once_before_generic_receiver_lookup(self):
        from test_telegram_messenger import message

        owner = message()
        instance, seen = messenger.MessageObject(0, owner), []

        def after(param):
            seen.append((param.method, param.thisObject, list(param.args)))
            param.setResult(param.getResult() - 1)

        with bridge.runtime.context(self.scope):
            mirror = messenger.MessageObject.getClass()
            local = mirror.getDeclaredMethod("getDialogId")
            static = mirror.getDeclaredMethod("getDialogId", "org.telegram.tgnet.TLRPC$Message")
            self.scope.instance.hook_method(local, after=after)
            self.scope.instance.hook_method(static, after=after)
            with mock.patch.object(java_reflect.Method, "_receiver", side_effect=AssertionError("Generic receiver used")):
                self.assertEqual(local.invoke(instance), -79)
                self.assertEqual(static.invoke(None, owner), -78)
                self.assertEqual(static.invoke(object(), owner), -78)
            self.assertEqual(seen, [(static, None, [owner]), (local, instance, []),
                                    (static, None, [owner]), (static, None, [owner])])

    def test_reflected_helper_retains_selected_null_overload(self):
        seen = []
        with bridge.runtime.context(self.scope):
            mirror = messenger.DialogObject.getClass()
            peer = mirror.getDeclaredMethod("getPeerDialogId", "org.telegram.tgnet.TLRPC$Peer")
            input_peer = mirror.getDeclaredMethod("getPeerDialogId", "org.telegram.tgnet.TLRPC$InputPeer")

            def after(param):
                seen.append((param.method, param.thisObject, list(param.args), param.getResult()))
                param.setResult(10 if param.method == peer else 20)

            self.scope.instance.hook_method(peer, after=after)
            self.scope.instance.hook_method(input_peer, after=after)
            self.assertEqual(input_peer.invoke(None, None), 20)
            self.assertEqual(peer.invoke(None, None), 10)
            self.assertEqual(seen, [(input_peer, None, [None], 0), (peer, None, [None], 0)])

    def test_reflected_join_retains_array_or_iterable_selection_and_mutated_arguments(self):
        seen = []

        def before(param):
            seen.append(param.method)
            param.args[0] = "/"

        with bridge.runtime.context(self.scope):
            mirror = android_text.TextUtils.getClass()
            array = mirror.getDeclaredMethod("join", "java.lang.CharSequence", "[Ljava.lang.Object;")
            iterable = mirror.getDeclaredMethod("join", "java.lang.CharSequence", "java.lang.Iterable")
            self.scope.instance.hook_method(array, before=before)
            self.scope.instance.hook_method(iterable, before=before)
            self.assertEqual(iterable.invoke(None, "|", ["a", "b"]), "a/b")
            self.assertEqual(array.invoke(None, "|", ["a", "b"]), "a/b")
            with self.assertRaises(java_lang.IllegalArgumentException):
                array.invoke(None, "|", java_util.ArrayList(["a", "b"]))
            self.assertEqual(seen, [iterable, array])

    def test_reflected_helper_wraps_java_throwables_and_preserves_bridge_failures(self):
        from test_telegram_messenger import message

        instance = messenger.MessageObject(0, message())
        with bridge.runtime.context(self.scope):
            method = instance.getClass().getDeclaredMethod("getId")
            java_failure = java_lang.IllegalStateException("authored failure")
            handle = self.scope.instance.hook_method(method, before=lambda param: param.setThrowable(java_failure))
            with self.assertRaises(java_reflect.InvocationTargetException) as caught:
                method.invoke(instance)
            self.assertIs(caught.exception.getCause(), java_failure)
            handle.unhook()
            bridge_failure = bridge.UnsupportedAPI("authored failure")
            self.scope.instance.hook_method(method, before=lambda param: param.setThrowable(bridge_failure))
            with self.assertRaises(bridge.UnsupportedAPI) as caught:
                method.invoke(instance)
            self.assertIs(caught.exception, bridge_failure)

    def test_invalid_helper_invocation_does_not_guess_a_different_overload(self):
        seen = []
        with bridge.runtime.context(self.scope):
            mirror = messenger.MessageObject.getClass()
            method = mirror.getDeclaredMethod("getDialogId")
            self.scope.instance.hook_all_methods(messenger.MessageObject, "getDialogId", before=lambda param: seen.append(1))
            for receiver, arguments, failure in (
                    (None, (), java_lang.NullPointerException),
                    (object(), (), java_lang.IllegalArgumentException),
                    (None, (None,), java_lang.NullPointerException)):
                with self.subTest(receiver=receiver, arguments=arguments), self.assertRaises(failure):
                    method.invoke(receiver, *arguments)
            self.assertEqual(seen, [])
