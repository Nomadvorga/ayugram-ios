"""``get_private_field`` of a host object whose public getter holds the same value.

Plugins read ``LocaleController.currentLocale`` by reflection to learn the interface language; the host serves
``getCurrentLocale()``. The host is synthetic and plugin sources are test-authored.
"""
from __future__ import annotations

import unittest

from pymembers_fixtures import HostCase, bridge, entry

CONTROLLER, LOCALE = "org.telegram.messenger.LocaleController", "java.util.Locale"
BODY = """    def on_plugin_load(self):
        controller = find_class("org.telegram.messenger.LocaleController")
        locale = get_private_field(controller.getInstance(), "currentLocale")
        self.language = locale.getLanguage()
"""


class PrivateFieldGetterTests(HostCase):
    def test_legacy_locale_reads_the_first_configuration_language(self):
        config, locales = "android.content.res.Configuration", "android.os.LocaleList"
        self.declare(config, {"getLocales": lambda target, args: {"$handle": "langs", "$class": locales}},
                     entry(methods=["getLocales"], results={"getLocales": locales}))
        self.declare(locales, {"get": lambda target, args: {"$handle": "first", "$class": LOCALE} if args == [0] else None},
                     entry(methods=["get"], results={"get": LOCALE}))
        self.declare(LOCALE, {"getLanguage": lambda target, args: "uk"}, entry(methods=["getLanguage"]))
        with bridge.runtime.context(self.load()):
            snapshot = self.reference(config)
            self.assertEqual(snapshot.locale.getLanguage(), "uk")
            self.assertEqual(snapshot.locale, snapshot.getLocales().get(0))

    def test_the_current_locale_is_read_through_its_getter(self):
        self.declare(CONTROLLER, {"getInstance": lambda target, args: {"$handle": "controller", "$class": CONTROLLER},
                                  "getCurrentLocale": lambda target, args: {"$handle": "locale", "$class": LOCALE}})
        self.declare(LOCALE, {"getLanguage": lambda target, args: "ru"})
        scope = self.load("locale", BODY, "from hook_utils import find_class, get_private_field\n")
        self.assertEqual(scope.instance.language, "ru")
        self.assertEqual(self.host_requests("java.get_private_field"), [])


if __name__ == "__main__":
    unittest.main()
