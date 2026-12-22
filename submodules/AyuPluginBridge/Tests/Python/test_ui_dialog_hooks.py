"""Synthetic python_local calls through the plugin UI providers to the host boundary."""
from test_bottom_sheets import Case, SHEET
import ayu_bridge as bridge


class DialogHookTests(Case):
    def setUp(self):
        super().setUp()
        scope = self.load(imports="__ayu_hook_scope__ = 'python_local'\n")
        self.enterContext(bridge.runtime.context(scope))
        self.hook = scope.instance.hook_all_methods
        self.alert = bridge.runtime.jclass("android.app.AlertDialog")
        self.sheet = bridge.runtime.jclass(SHEET)

    def test_alert_builder_show_uses_create_result_and_dialog_edits(self):
        builder = self.alert.Builder(None)
        other = self.alert.Builder(None).setPositiveButton("OK", None).create()
        events = []

        def redirect(param):
            events.append((param.thisObject, param.getResult()))
            param.setResult(other)

        for name in ("setTitle", "setMessage"):
            self.hook(self.alert, name, before=lambda p: p.args.__setitem__(0, "edited " + p.args[0]),
                      after=lambda p: events.append((p.thisObject, p.getResult())))
        other.setTitle("title")
        other.setMessage("message")
        initial = builder.create()
        self.hook(self.alert.Builder, "create", after=redirect)
        self.hook(self.alert.Builder, "show", before=lambda p: events.append(p.thisObject),
                  after=lambda p: events.append(p.getResult()))
        self.assertIs(builder.show(), other)
        self.assertEqual(events, [(other, None), (other, None), builder, (builder, initial), other])
        config, = self.host.presented()
        self.assertEqual((config["title"], config["message"]), ("edited title", "edited message"))

    def test_alert_fluent_edits_reach_host(self):
        builder = self.alert.Builder(None).setPositiveButton("OK", None)
        results = []
        for name, value, changed in (("setTitle", "a", "b"), ("setMessage", "c", "d"),
                                     ("setCancelable", True, False)):
            self.hook(self.alert.Builder, name, before=lambda p, v=changed: p.args.__setitem__(0, v),
                      after=lambda p: results.append(p.getResult()))
            self.assertIs(getattr(builder, name)(value), builder)
        builder.show()
        self.assertEqual(results, [builder] * 3)
        config, = self.host.presented()
        self.assertEqual((config["title"], config["message"], config["cancelable"]), ("b", "d", False))

    def test_sheet_builder_overloads_and_direct_field_writes(self):
        builder = self.sheet.Builder(None)
        events = []

        def title(param):
            events.append((param.thisObject, list(param.args)))
            param.args[-1] = "updated" if len(param.args) == 1 else True

        for owner in (self.sheet.Builder, self.sheet):
            self.hook(owner, "setTitle", before=title)
            for name in ("setApplyTopPadding", "setApplyBottomPadding", "setDimBehind"):
                self.hook(owner, name, before=lambda p: p.args.__setitem__(0, not p.args[0]),
                          after=lambda p: events.append(p.getResult()))
        for owner, name in ((self.sheet.Builder, "create"), (self.sheet.Builder, "show"), (self.sheet, "show")):
            self.hook(owner, name, after=lambda p: events.append((p.thisObject, p.getResult())))
        sheet = builder.setTitle("title").setApplyTopPadding(True).setApplyBottomPadding(True).setDimBehind(True)
        self.assertIs(builder.create(), sheet)
        self.assertIs(builder.show(), sheet)
        self.assertEqual(events, [(builder, ["title"]), (builder, ["updated", False]), builder, builder, sheet,
                                  (builder, sheet), (sheet, None), (builder, sheet)])
        config, = self.host.sheets()
        self.assertEqual((config["title"], config["big_title"]), ("updated", True))
        self.assertEqual([config[k] for k in ("apply_top_padding", "apply_bottom_padding", "dim")], [False] * 3)

    def test_sheet_edits_and_cancelled_dismissal(self):
        sheet = self.sheet(None, False)
        edits = (("setDimBehindAlpha", 51, "dim_alpha", 129), ("setBackgroundColor", -1, "background", -2),
                 ("setCanDismissWithSwipe", True, "swipe_dismiss", False),
                 ("setCanDismissWithTouchOutside", True, "outside_dismiss", False),
                 ("setApplyTopPadding", True, "apply_top_padding", False),
                 ("setApplyBottomPadding", True, "apply_bottom_padding", False),
                 ("setDimBehind", True, "dim", False))
        seen = []
        for name, value, key, changed in edits:
            self.hook(self.sheet, name, before=lambda p, v=changed: p.args.__setitem__(0, v),
                      after=lambda p: seen.append(p.thisObject))
            getattr(sheet, name)(value)
        self.assertEqual(seen, [sheet] * len(edits))
        self.hook(self.sheet, "setTitle", before=lambda p: p.args.__setitem__(-1, "new" if len(p.args) == 1 else True))
        sheet.setTitle("old")
        sheet.show()
        config, = self.host.sheets()
        self.assertEqual((config["title"], config["big_title"]), ("new", True))
        for _, _, key, changed in edits:
            self.assertEqual(config[key], changed, key)
        handle, = self.hook(self.sheet, "dismiss", before=lambda p: p.setResult(None))
        sheet.dismiss()
        self.assertTrue(sheet.isShowing())
        self.assertFalse(self.host.dismissed)
        handle.unhook()
        sheet.dismiss()
        self.assertEqual(len(self.host.dismissed), 1)
