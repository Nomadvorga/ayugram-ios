"""Authored lifecycle observers over a synthetic host; supplied plugins are never executed."""
import gc
import json
from pathlib import Path
from unittest.mock import patch

from pymembers_fixtures import HostCase
import ayu_bridge as bridge
import _ayu_xposed as xposed
import _ayu_xposed_screens as screens


IMPORTS = 'from hook_utils import find_class\nfrom client_utils import get_hook_account\n'
BODY = '''    def on_plugin_load(self):
        self.seen = []
        dialogs = find_class("org.telegram.ui.DialogsActivity")
        profile = find_class("org.telegram.ui.ProfileActivity")
        self.first = self.hook_method(dialogs.getClass().getDeclaredMethod("onResume"),
                                      priority=90, before=self.begin, after=self.record)
        self.second = self.hook_all_methods(dialogs, "onResume", before=self.inner, after=self.outer)[0]
        for name in ("onBecomeFullyVisible", "onPause", "onBecomeFullyHidden"):
            self.hook_all_methods(dialogs, name, after=self.record)
        for name in ("onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden"):
            self.hook_all_methods(profile, name, after=self.record)
    def begin(self, param):
        self.seen.append(("begin", len(param.args)))
    def inner(self, param):
        self.seen.append("inner")
    def outer(self, param):
        self.seen.append("outer")
    def record(self, param):
        self.seen.append((param.method.getDeclaringClass().getName(), param.method.getName(),
                          param.thisObject, get_hook_account(), param.getResult()))
    def on_app_event(self, event):
        self.seen.append(event.value)
'''
ACCOUNT = dict(account=3, account_identity="account-a")
PROFILE = dict(ACCOUNT, dialog_id=-9007199254740993)


class ScreenHost(HostCase):
    def setUp(self):
        super().setUp()
        self.operations(screens.OPERATION, "telegram.screen", "telegram.navigation.open", "telegram.peer")
        self.routes = {}
        perform = self.host.perform

        def dispatch(request):
            if request["operation"] != screens.OPERATION:
                return perform(request)
            args = request["arguments"]
            key = request["plugin_id"], args["kind"], args["method"]
            if args["callback"] is None:
                self.routes.pop(key, None)
            else:
                self.routes[key] = args["callback"]["$callback"]

        self.host.perform = dispatch

    def send(self, kind, method, info=None, identity="controller-a", owner="sample", callback=None):
        if info is None:
            info = PROFILE if kind == "profile" else ACCOUNT
        return bridge.invoke_callback_json(json.dumps(dict(version=1, plugin_id=owner,
            callback_id=callback or self.routes[owner, kind, method], arguments=[identity, info])))

    @staticmethod
    def target(kind, method):
        return xposed.TARGETS[screens.CLASSES[kind], method][0]


class ScreenLifecycleTests(ScreenHost):
    def test_reflected_instance_registration_and_invocation_use_emitting_account(self):
        from _ayu_javalib.java_lang import IllegalArgumentException, Modifier, NullPointerException
        from client_utils import account_scope, get_hook_account

        scope = self.load()
        seen = []

        def record(param):
            seen.append((param.method, param.thisObject, get_hook_account()))

        with bridge.runtime.context(scope), account_scope(7):
            for kind, name in screens.CLASSES.items():
                cls = bridge.runtime.jclass(name).getClass()
                declared = {m.getName(): m for m in cls.getDeclaredMethods()}
                for method in screens.METHODS_BY_KIND[kind]:
                    with self.subTest(kind=kind, method=method):
                        reflected = cls.getDeclaredMethod(method)
                        self.assertEqual(reflected, cls.getMethod(method))
                        for member in (reflected, declared[method]):
                            self.assertFalse(member.getModifiers() & Modifier.STATIC)
                        handle = scope.instance.hook_method(reflected, after=record)
                        self.send(kind, method)
                        receiver = seen[-1][1]
                        self.assertEqual(receiver.getClass(), cls)
                        with self.assertRaises(NullPointerException):
                            reflected.invoke(None)
                        with self.assertRaises(IllegalArgumentException):
                            reflected.invoke(object())
                        self.assertIsNone(declared[method].invoke(receiver))
                        self.assertEqual(seen, [(reflected, receiver, 3)] * 2)
                        self.assertEqual(get_hook_account(), 7)
                        handle.unhook()
                        seen.clear()
        self.assertFalse(self.routes)
        self.assertFalse(scope.callbacks)
        self.assertFalse(any(r["operation"] in ("telegram.screen", "client.call") for r in self.host.requests))

    def test_exact_targets_signatures_and_facade_reflection(self):
        generated = screens.targets(xposed.Target, xposed.HookPoint, xposed.Contract)
        self.assertEqual(len(generated), 198)
        self.assertEqual({(t.class_name, t.method) for t in generated},
                         {(c, m) for k, c in screens.CLASSES.items() for m in screens.METHODS_BY_KIND[k]})
        scope = self.load()
        with bridge.runtime.context(scope):
            from _ayu_javalib.java_lang import NoSuchMethodException
            for target in generated:
                self.assertEqual(target.parameters, ())
                self.assertEqual(target.result, "void")
                self.assertEqual(target.point.operation, screens.OPERATION)
                self.assertFalse(target.live_receiver)
                reflected = xposed.method_of(target)
                self.assertEqual(len(reflected.getParameterTypes()), 0)
                self.assertEqual(reflected.getReturnType().getName(), "void")
                self.assertEqual(reflected.getDeclaringClass().getName(), target.class_name)
                with self.assertRaises(NoSuchMethodException):
                    bridge.runtime.jclass(target.class_name).getClass().getDeclaredMethod(target.method, "int")

    def test_emitting_receivers_accounts_identity_and_order(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        self.assertEqual(len(self.routes), 8)
        self.assertEqual(sum(r["operation"] == screens.OPERATION for r in self.host.requests), 8)
        bridge.emit_event_json(json.dumps(dict(version=1, plugin_id="sample", generation=scope.generation,
                                               name="app", arguments=["RESUME"])))
        for kind in ("dialogs", "profile"):
            for method in screens.METHODS:
                self.assertEqual(self.send(kind, method), "null")
        seen = scope.instance.seen
        self.assertEqual(seen[:4], ["RESUME", ("begin", 0), "inner", "outer"])
        dialogs, profile = seen[4][2], seen[8][2]
        self.assertEqual(seen[4:8], [(screens.CLASSES["dialogs"], name, dialogs, 3, None) for name in screens.METHODS])
        self.assertEqual(seen[8:], [(screens.CLASSES["profile"], name, profile, 3, None) for name in screens.METHODS])
        self.assertIsNot(dialogs, profile)
        self.assertEqual(dialogs.getCurrentAccount(), 3)
        self.assertEqual(profile.getDialogId(), -9007199254740993)
        # The same opaque controller id in another account identity cannot alias an old receiver.
        self.send("profile", "onPause", dict(PROFILE, account_identity="account-b"))
        self.assertIsNot(profile, seen[-1][2])
        self.send("profile", "onPause", identity="controller-b")
        self.assertIsNot(profile, seen[-1][2])
        self.send("profile", "onPause")
        self.assertIs(profile, seen[-1][2])
        self.assertFalse(any(r["operation"] in ("telegram.screen", "client.call") for r in self.host.requests))
        with bridge.runtime.context(scope):
            self.assertEqual(dialogs.getClass().getName(), screens.CLASSES["dialogs"])
            with self.assertRaises(bridge.UnsupportedAPI):
                profile.to_bridge()
            with self.assertRaises(bridge.UnsupportedAPI):
                profile.getActionBar()
        with self.assertRaises(TypeError):
            profile._info["dialog_id"] = 17

    def test_readonly_params_reject_dynamic_result_argument_and_throwable_changes(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            param = screens.deliver(self.target("dialogs", "onResume"), "controller", dict(ACCOUNT))
            for change in (lambda: param.setResult(None), lambda: param.setThrowable(ValueError()),
                           lambda: param.args.append(1), lambda: setattr(param, "args", [1])):
                with self.subTest(change=change), self.assertRaises(bridge.UnsupportedAPI):
                    change()
            self.assertEqual(param.args, [])
            from base_plugin import MethodReplacement

            class Replace(MethodReplacement):
                def replace_hooked_method(self, param):
                    return None

            with self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_all_methods(bridge.runtime.jclass(screens.CLASSES["profile"]), "onPause", Replace())
        self.assertFalse(self.routes)

    def test_last_unhook_releases_callback_and_queued_event_cannot_reach_resubscription(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        old = self.routes["sample", "dialogs", "onResume"]
        with bridge.runtime.context(scope):
            scope.instance.first.unhook()
        self.send("dialogs", "onResume")
        self.assertEqual(scope.instance.seen, ["inner", "outer"])
        with bridge.runtime.context(scope):
            scope.instance.second.unhook()
            scope.instance.second.unhook()
            self.assertNotIn(old, scope.callbacks)
            self.assertNotIn(("sample", "dialogs", "onResume"), self.routes)
            scope.instance.hook_method(scope.instance.first.getHookedMethod(), after=scope.instance.record)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("dialogs", "onResume", callback=old)
        self.send("dialogs", "onResume")
        self.assertEqual(scope.instance.seen[-1][1], "onResume")

    def test_generation_and_owner_rejection_and_unload(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        other = self.load("other", imports=IMPORTS, body=BODY)
        old = self.routes["sample", "profile", "onPause"]
        self.assertTrue(old.startswith(scope.generation + ":"))
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("profile", "onPause", owner="other", callback=old)
        with bridge.runtime.context(other), self.assertRaises(bridge.BridgeError) as caught:
            scope.instance.first.unhook()
        self.assertEqual(caught.exception.code, "OWNERSHIP")
        bridge.unload_plugin("sample")
        self.assertFalse(scope.callbacks)
        new = self.load(imports=IMPORTS, body=BODY)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("profile", "onPause", callback=old)
        self.send("profile", "onPause", owner="other")
        self.assertEqual(len(other.instance.seen), 1)
        self.assertEqual(new.instance.seen, [])

    def test_bad_snapshots_fail_before_hooks(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        for kind, valid in (("dialogs", ACCOUNT), ("profile", PROFILE)):
            invalid = [{}, dict(valid, account=True), dict(valid, account=-1), dict(valid, account=2**63),
                       dict(valid, account_identity=""), dict(valid, account_identity=1), dict(valid, extra=1)]
            invalid += [dict(valid, dialog_id=0), dict(valid, dialog_id=True), dict(valid, dialog_id=-2**63)] if kind == "profile" else [dict(valid, dialog_id=1)]
            for info in invalid:
                with self.subTest(kind=kind, info=info), self.assertRaises(bridge.ProtocolError):
                    self.send(kind, "onResume", info)
            for identity in ("", "x" * 65, 1, True):
                with self.subTest(identity=identity), self.assertRaises(bridge.ProtocolError):
                    self.send(kind, "onResume", identity=identity)
        self.assertEqual(scope.instance.seen, [])

    def test_subscription_and_removal_failure_preserve_registration_state(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            clazz = bridge.runtime.jclass(screens.CLASSES["dialogs"])
            fail = bridge.BridgeError("RESOURCE_LIMIT", "authored host refusal")
            with patch.object(self.host, "perform", side_effect=fail), self.assertRaises(bridge.BridgeError):
                scope.instance.hook_all_methods(clazz, "onResume", after=lambda p: None)
            self.assertFalse(scope.callbacks)
            self.assertEqual(xposed.hook_count(self.target("dialogs", "onResume")), 0)
            handle = scope.instance.hook_all_methods(clazz, "onResume", after=lambda p: None)[0]
            old = self.routes["sample", "dialogs", "onResume"]
            with patch.object(self.host, "perform", side_effect=fail), self.assertRaises(bridge.BridgeError):
                handle.unhook()
            self.assertIn(old, scope.callbacks)
            self.assertEqual(xposed.hook_count(self.target("dialogs", "onResume")), 1)
        self.send("dialogs", "onResume")

    def test_receiver_cache_is_bounded_and_releases_unretained_snapshots(self):
        scope = self.load(imports=IMPORTS, body=BODY)
        with patch.object(screens, "MAX_RECEIVERS", 2):
            self.send("profile", "onPause", identity="a")
            self.send("profile", "onPause", identity="b")
            with self.assertRaises(bridge.BridgeError) as caught:
                self.send("profile", "onPause", identity="c")
            self.assertEqual(caught.exception.code, "RESOURCE_LIMIT")
            scope.instance.seen.clear()
            gc.collect()
            self.send("profile", "onPause", identity="c")
            self.assertEqual(len(scope.instance.seen), 1)

    def test_preflight_accepts_observers_and_refuses_views_other_methods_and_overloads(self):
        self.assertEqual(self.blockers(IMPORTS, BODY), [])
        for replacement in ('param.thisObject.getActionBar()', 'screen = param.thisObject\n        screen.getFragmentView()',
                            'param.setResult(None)', 'param.setThrowable(None)', 'param.args[0]',
                            'param.thisObject.currentAccount = 1', 'param.thisObject.getDialogId()'):
            body = BODY.replace('self.seen.append("inner")', replacement)
            with self.subTest(replacement=replacement):
                self.assertTrue(any(x.startswith("hooks.java_method") for x in self.blockers(IMPORTS, body, "OPERATION")))
        for body in (BODY.replace('"onResume")', '"onResume", "int")'),
                     BODY.replace('"onPause"', '"onFragmentDestroy"'),
                     BODY.replace('"onPause"', '"createView"'),
                     BODY.replace('.DialogsActivity', '.TopicsFragment'),
                     BODY.replace('.DialogsActivity', '.ActionBar.BaseFragment')):
            with self.subTest(body=body):
                self.assertTrue(self.blockers(IMPORTS, body))
        self.operations(remove=[screens.OPERATION])
        self.assertTrue(any(x.startswith(screens.OPERATION) for x in self.blockers(IMPORTS, BODY, "OPERATION")))

    def test_profile_dialog_read_is_allowed_and_no_generic_base_fragment_alias_exists(self):
        body = '''    def on_plugin_load(self):
        profile = find_class("org.telegram.ui.ProfileActivity")
        self.hook_all_methods(profile, "onPause", after=self.read)
    def read(self, param):
        profile = param.thisObject
        self.last = profile.getDialogId()
'''
        self.assertEqual(self.blockers(IMPORTS, body), [])
        for method in screens.METHODS:
            self.assertIsNone(xposed.TARGETS.get(("org.telegram.ui.ActionBar.BaseFragment", method)))

    def test_native_sources_capture_only_real_visibility_callbacks(self):
        root = Path(__file__).resolve().parents[2]
        provider = (root / "Integration/AyuPluginScreenLifecycle.swift").read_text(encoding="utf-8")
        paths = (("dialogs", root.parent / "ChatListUI/Sources/ChatListController.swift", "pluginDialogsVisibility", "pluginDialogs"),
                 ("profile", root.parent / "TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift", "pluginProfileVisibility", "pluginProfile"))
        for kind, path, helper, state in paths:
            source = path.read_text(encoding="utf-8")
            for method, phase in (("viewDidAppear", "appeared"), ("viewWillDisappear", "leaving"), ("viewDidDisappear", "disappeared")):
                body = source.split("override public func " + method + "(", 1)[1].split("\n    }", 1)[0]
                self.assertIn(f'self.{helper}("{phase}")', body)
                self.assertIn(f"self.{state}DidAppear = {'true' if phase == 'appeared' else 'false'}", body)
            entering = source.split("override public func viewWillAppear(", 1)[1].split("\n    }", 1)[0]
            self.assertIn(f"self.{state}DidAppear = false", entering)
            self.assertIn(f"private lazy var {state}Identity = UUID()", source)
            self.assertIn(f'"identity": self.{state}Identity', source)
            self.assertIn('"kind": "' + kind + '"', source)
            self.assertIn("accounts.primary === self.context", source)
            self.assertIn("permitted = !locked &&", source)
            self.assertIn('object: self, userInfo:', source)
            self.assertIn('"account_key": self.context.account.id.int64', source)
            recapture = source.split("@MainActor public func ayuPluginRecaptureVisibleAppearance(account: AccountContext)", 1)[1].split("\n    }", 1)[0]
            for guard in ("self.context === account", f"self.{state}DidAppear", "self.isNodeLoaded",
                          "let view = self.viewIfLoaded", "view.window != nil", "!view.isHidden", "view.alpha > 0.01",
                          "self.transitionCoordinator == nil", "!self.isBeingPresented", "!self.isBeingDismissed",
                          "!self.isMovingToParent", "!self.isMovingFromParent"):
                self.assertIn(guard, recapture)
            self.assertIn(f'self.{helper}("appeared")', recapture)
            for forbidden in ("self.viewDidAppear(", "self.viewWillAppear(", "loadViewIfNeeded(", "loadDisplayNode(", "createView(", "UUID()"):
                self.assertNotIn(forbidden, recapture)
        for invariant in ("try context.callback(reference)", 'subscription.callback.id.hasPrefix(generation + ":")',
                          "state.generations[owner] == generation", "previous.generations == eligible",
                          "let eligible = generations.filter { owner, generation in",
                          'subscriptions.values.contains { $0[owner]?.callback.id.hasPrefix(generation + ":") == true }',
                          "guard !eligible.isEmpty",
                          "previous.controller === controller", "previous.account == account", "previous.kind == kind",
                          "previous.dialogID == dialogID", "let controller = notification.object as? UIViewController",
                          'let identity = info["identity"] as? UUID', 'let dialogID = info["dialog_id"] as? Int64',
                          "currentEnvironment()?.account(account.index) == account", '"account_identity": .string(account.identity.uuidString)',
                          'payload["dialog_id"] = .integer(dialogID)', "weak var controller", "self.tracked.count < 64",
                          "let epoch = snapshot.epoch, subscriptionEpoch = subscription.epoch",
                          "subscription.callback.send(arguments, ifCurrent: { epoch.isCurrent && subscriptionEpoch.isCurrent })"):
            self.assertIn(invariant, provider)
        epoch = provider.split("private final class Epoch:", 1)[1].split("private struct Subscription:", 1)[0]
        self.assertIn("self.lock.lock(); defer { self.lock.unlock() }", epoch)
        self.assertIn("return self.live", epoch)
        self.assertIn("self.lock.lock(); self.live = false; self.lock.unlock()", epoch)
        reset = provider.split("@MainActor func reset()", 1)[1].split("\n    }", 1)[0]
        for invariant in ("self.tracked.removeAll()", "self.deliveryEpoch.revoke()", "self.deliveryEpoch = Epoch()"):
            self.assertIn(invariant, reset)
        self.assertNotIn("self.observers", reset)
        replacement = provider.split("private func replace(", 1)[1].split("\n    }", 1)[0]
        self.assertIn("guard previous?.callback.id != callback?.id", replacement)
        self.assertIn("previous?.epoch.revoke()", replacement)
        self.assertIn("Subscription(callback: $0)", replacement)
        self.assertIn("previous?.callback.release()", replacement)
        receive = provider.split("@MainActor func receive(", 1)[1].split("\n    }", 1)[0]
        self.assertNotIn(".revoke()", receive)
        binding = (root.parent / "TelegramUI/Sources/AyuPluginApplicationBinding.swift").read_text(encoding="utf-8")
        recapture = binding.split("private func recaptureVisibleScreen()", 1)[1].split("\n    }", 1)[0]
        for invariant in ("self.accountContexts[id]", "self.visibleController()", "as? ChatListControllerImpl",
                          "as? PeerInfoScreenImpl", "dialogs.ayuPluginRecaptureVisibleAppearance(account: account)",
                          "profile.ayuPluginRecaptureVisibleAppearance(account: account)"):
            self.assertIn(invariant, recapture)
        for invariant in ("self.publishAccounts()\n            if primaryChanged { self.recaptureVisibleScreen() }",
                          "} else if wasLocked {\n                    self.recaptureVisibleScreen()",
                          "if self.active && !wasActive { self.recaptureVisibleScreen() }",
                          "if appearing && self.visibleController()?.1 !== controller { return nil }"):
            self.assertIn(invariant, binding)


NEW_KINDS = tuple(k for k in screens.CLASSES if k not in screens.LEGACY_KINDS)
NEW_BODY = '''    def on_plugin_load(self):
        self.seen = []
''' + ''.join(
    f'        screen_{i} = find_class("{screens.CLASSES[kind]}")\n' + ''.join(
        f'        self.hook_all_methods(screen_{i}, "{method}", after=self.record)\n'
        for method in screens.METHODS_BY_KIND[kind]) for i, kind in enumerate(NEW_KINDS)
) + '''    def record(self, param):
        self.seen.append((param.method.getDeclaringClass().getName(), param.method.getName(),
                          param.thisObject, get_hook_account(), len(param.args), param.getResult()))
'''


class AdditionalScreenLifecycleTests(ScreenHost):
    def test_first_after_callback_does_not_index_sdk_source(self):
        import _ayu_members as members
        body = '''    def on_plugin_load(self):
        self.seen = []
        screen = find_class("com.exteragram.messenger.reactions.ReactionsEditActivity")
        self.hook_all_methods(screen, "onResume", after=self.record)
    def record(self, param):
        self.seen.append((param.method.getDeclaringClass().getName(), param.method.getName()))
'''
        with patch.object(members, "_locals", {}):
            members._source.cache_clear()
            scope = self.load(imports=IMPORTS, body=body)
            with patch.object(members.ast, "parse", wraps=members.ast.parse) as parse:
                self.assertEqual(self.send("chat_reactions", "onResume"), "null")
                parse.assert_not_called()
            self.assertEqual(scope.instance.seen, [("com.exteragram.messenger.reactions.ReactionsEditActivity", "onResume")])

    def test_all_after_observers_deliver_typed_stable_account_snapshots(self):
        self.assertEqual(self.blockers(IMPORTS, NEW_BODY), [])
        scope = self.load(imports=IMPORTS, body=NEW_BODY)
        self.assertEqual(len(self.routes), 190)
        for kind in NEW_KINDS:
            before = len(scope.instance.seen)
            for method in screens.METHODS_BY_KIND[kind]:
                self.assertEqual(self.send(kind, method), "null")
            seen = scope.instance.seen[before:]
            receiver = seen[0][2]
            self.assertEqual(seen, [(screens.CLASSES[kind], m, receiver, 3, 0, None)
                                    for m in screens.METHODS_BY_KIND[kind]])
            self.assertEqual(receiver.getCurrentAccount(), 3)
            with bridge.runtime.context(scope):
                self.assertEqual(receiver.getClass().getName(), screens.CLASSES[kind])
                with self.assertRaises(bridge.UnsupportedAPI):
                    receiver.getFragmentView()
            with self.assertRaises(TypeError):
                receiver._info["account"] = 7
            self.send(kind, "onFragmentDestroy", dict(ACCOUNT, account_identity="another-account"))
            self.assertIsNot(receiver, scope.instance.seen[-1][2])
        self.assertFalse(any(r["operation"] in ("telegram.screen", "client.call") for r in self.host.requests))

    def test_all_observer_only_before_phases_are_blocked_by_static_preflight(self):
        for kind in NEW_KINDS:
            for method in screens.METHODS_BY_KIND[kind]:
                body = f'''    def on_plugin_load(self):
        screen = find_class("{screens.CLASSES[kind]}")
        self.hook_all_methods(screen, "{method}", before=self.read)
    def read(self, param):
        self.account = param.thisObject.getCurrentAccount()
'''
                with self.subTest(kind=kind, method=method):
                    self.assertTrue(any(b.startswith("hooks.java_method") for b in self.blockers(IMPORTS, body, "OPERATION")))

    def test_before_and_replacement_forms_are_rejected_before_any_registration(self):
        from base_plugin import MethodHook, MethodReplacement

        class Before(MethodHook):
            def before_hooked_method(self, param):
                pass

        class Replace(MethodReplacement):
            def replace_hooked_method(self, param):
                return None

        scope = self.load()
        with bridge.runtime.context(scope):
            for kind in NEW_KINDS:
                clazz = bridge.runtime.jclass(screens.CLASSES[kind])
                for method in screens.METHODS_BY_KIND[kind]:
                    for options in ({"before": lambda p: None}, {"xposed_hook": Before()},
                                    {"before": lambda p: None, "after": lambda p: None},
                                    {"xposed_hook": Replace()}):
                        with self.subTest(kind=kind, method=method, options=tuple(options)), self.assertRaises(bridge.UnsupportedAPI):
                            scope.instance.hook_all_methods(clazz, method, **options)
                    self.assertEqual(xposed.hook_count(self.target(kind, method)), 0)
        self.assertFalse(self.routes)
        self.assertFalse(scope.callbacks)

    def test_destroy_receiver_has_no_mutable_result_arguments_or_dialog_id(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            for kind in NEW_KINDS:
                param = screens.deliver(self.target(kind, "onFragmentDestroy"), "dead-controller", dict(ACCOUNT))
                for change in (lambda: param.setResult(None), lambda: param.setThrowable(ValueError()),
                               lambda: param.args.append(1), lambda: setattr(param, "args", [1])):
                    with self.subTest(kind=kind), self.assertRaises(bridge.UnsupportedAPI):
                        change()
                with self.assertRaises(bridge.ProtocolError):
                    screens.deliver(self.target(kind, "onFragmentDestroy"), "dead-controller", dict(ACCOUNT, dialog_id=1))

    def test_destroy_callbacks_are_revoked_on_unhook_unload_and_generation_change(self):
        scope = self.load(imports=IMPORTS, body=NEW_BODY)
        previous = {}
        with bridge.runtime.context(scope):
            for kind in NEW_KINDS:
                target = self.target(kind, "onFragmentDestroy")
                previous[kind] = self.routes["sample", kind, "onFragmentDestroy"]
                xposed_handle = scope.instance.hook_all_methods(bridge.runtime.jclass(target.class_name),
                                                               target.method, after=lambda p: None)[0]
                xposed_handle.unhook()
                # NEW_BODY still owns its original hook and native callback.
                self.assertIn(previous[kind], scope.callbacks)
        bridge.unload_plugin("sample")
        self.assertFalse(scope.callbacks)
        current = self.load(imports=IMPORTS, body=NEW_BODY)
        for kind, callback in previous.items():
            with self.subTest(kind=kind), self.assertRaises(bridge.DeliveryExpired):
                self.send(kind, "onFragmentDestroy", callback=callback)
            self.send(kind, "onFragmentDestroy")
        self.assertEqual(len(current.instance.seen), 38)


class ScreenTransportTests(ScreenHost):
    """The module seam can be tested before the central target table is wired."""

    @staticmethod
    def target(kind, method):
        return next(t for t in screens.targets(xposed.Target, xposed.HookPoint, xposed.Contract)
                    if t.class_name == screens.CLASSES[kind] and t.method == method)

    def test_subscriptions_are_idempotent_separate_and_generation_owned(self):
        scope = self.load()
        with bridge.runtime.context(scope):
            for kind in screens.CLASSES:
                for method in screens.METHODS_BY_KIND[kind]:
                    screens.subscribe(self.target(kind, method))
                    screens.subscribe(self.target(kind, method))
        self.assertEqual(len(self.routes), 198)
        self.assertEqual(len(scope.callbacks), 198)
        self.assertEqual(sum(r["operation"] == screens.OPERATION for r in self.host.requests), 198)
        self.assertTrue(all(reference.startswith(scope.generation + ":") for reference in self.routes.values()))

    def test_registration_rejects_changed_contract_or_missing_reflection_before_publish(self):
        from dataclasses import replace

        scope = self.load()
        target = self.target("contacts", "onPause")
        with bridge.runtime.context(scope):
            for altered in (replace(target, contract=replace(target.contract, before=True)),
                            replace(target, point=xposed.HookPoint("unmapped", screens.OPERATION))):
                with self.assertRaises(bridge.UnsupportedAPI):
                    screens.subscribe(altered)
            clazz = bridge.runtime.jclass(target.class_name)
            with patch.object(xposed, "method_of", return_value=None), self.assertRaises(bridge.UnsupportedAPI):
                scope.instance.hook_all_methods(clazz, target.method, after=lambda p: None)
            self.assertEqual(xposed.hook_count(target), 0)
            self.assertFalse(scope.callbacks)
            self.assertFalse(any(r["operation"] == screens.OPERATION for r in self.host.requests))
            handle = scope.instance.hook_all_methods(clazz, target.method, after=lambda p: None)[0]
            self.assertEqual(len(self.routes), 1)
            handle.unhook()

    def test_wire_callbacks_dispatch_the_emitting_snapshot_under_its_account(self):
        scope = self.load()
        target = self.target("profile", "onPause")
        with bridge.runtime.context(scope):
            screens.subscribe(target)
        original = xposed.fire
        seen = []

        def fired(target, receiver, arguments):
            from client_utils import get_hook_account
            seen.append((target.method, receiver, get_hook_account(), arguments))
            return original(target, receiver, arguments)

        with patch.object(xposed, "fire", side_effect=fired):
            self.send("profile", "onPause")
            self.send("profile", "onPause")
        self.assertEqual([row[0] for row in seen], ["onPause", "onPause"])
        self.assertIs(seen[0][1], seen[1][1])
        self.assertEqual((seen[0][1].getDialogId(), seen[0][2], seen[0][3]), (-9007199254740993, 3, []))
        with self.assertRaises(TypeError):
            seen[0][1]._info["account"] = 1
        self.assertFalse(any(r["operation"] in ("telegram.screen", "client.call") for r in self.host.requests))

    def test_revoked_callback_cannot_dispatch_after_resubscribe_or_reload(self):
        scope = self.load()
        target = self.target("dialogs", "onResume")
        with bridge.runtime.context(scope):
            screens.subscribe(target)
            old = self.routes["sample", "dialogs", "onResume"]
            screens.unsubscribe(target)
            screens.unsubscribe(target)
            screens.subscribe(target)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("dialogs", "onResume", callback=old)
        stale = self.routes["sample", "dialogs", "onResume"]
        bridge.unload_plugin("sample")
        new = self.load()
        with bridge.runtime.context(new):
            screens.subscribe(target)
        with self.assertRaises(bridge.DeliveryExpired):
            self.send("dialogs", "onResume", callback=stale)
        self.assertEqual(self.send("dialogs", "onResume"), "null")

    def test_failed_host_calls_leave_no_leaked_callback_or_lost_subscription(self):
        scope = self.load()
        target = self.target("dialogs", "onResume")
        fail = bridge.BridgeError("RESOURCE_LIMIT", "authored refusal")
        with bridge.runtime.context(scope):
            with patch.object(self.host, "perform", side_effect=fail), self.assertRaises(bridge.BridgeError):
                screens.subscribe(target)
            self.assertFalse(scope.callbacks)
            screens.subscribe(target)
            reference = self.routes["sample", "dialogs", "onResume"]
            with patch.object(self.host, "perform", side_effect=fail), self.assertRaises(bridge.BridgeError):
                screens.unsubscribe(target)
            self.assertIn(reference, scope.callbacks)
        self.assertEqual(self.send("dialogs", "onResume"), "null")

    def test_invalid_snapshot_and_unmapped_targets_never_dispatch(self):
        scope = self.load()
        with bridge.runtime.context(scope), patch.object(xposed, "fire", wraps=xposed.fire) as fire:
            for kind, valid in (("dialogs", ACCOUNT), ("profile", PROFILE)):
                target = self.target(kind, "onPause")
                for info in ({}, dict(valid, account=True), dict(valid, account_identity=""), dict(valid, extra=1)):
                    with self.subTest(kind=kind, info=info), self.assertRaises(bridge.ProtocolError):
                        screens.deliver(target, "controller", info)
            target = xposed.Target(screens.CLASSES["profile"], "createView", ("android.content.Context",),
                                   "android.view.View", xposed.HookPoint("unmapped", screens.OPERATION))
            with self.assertRaises(bridge.UnsupportedAPI):
                screens.subscribe(target)
            fire.assert_not_called()

    def test_retained_receiver_limit_and_account_identity_separate_snapshots(self):
        scope = self.load()
        target = self.target("profile", "onPause")
        with bridge.runtime.context(scope), patch.object(screens, "MAX_RECEIVERS", 2):
            a = screens.deliver(target, "same-controller", dict(PROFILE))
            b = screens.deliver(target, "same-controller", dict(PROFILE, account_identity="new-account"))
            self.assertIsNot(a.thisObject, b.thisObject)
            with self.assertRaises(bridge.BridgeError) as caught:
                screens.deliver(target, "another-controller", dict(PROFILE))
            self.assertEqual(caught.exception.code, "RESOURCE_LIMIT")
            del a, b
            gc.collect()
            screens.deliver(target, "another-controller", dict(PROFILE))
