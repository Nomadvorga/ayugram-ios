"""Calendar dates formatted through a synthetic Telegram locale controller."""
import unittest

from pymembers_fixtures import HostCase, bridge, entry
from _ayu_javalib.java_util import Calendar


class DayMonthTests(HostCase):
    def setUp(self):
        super().setUp()
        self.language = "ru"
        self.controller = "org.telegram.messenger.LocaleController"
        locale = "java.util.Locale"
        self.declare(self.controller, {
            "getCurrentLocale": lambda target, args: {"$handle": "language", "$class": locale},
        }, entry(methods=["getCurrentLocale"], results={"getCurrentLocale": locale}))
        self.declare(locale, {"getLanguage": lambda target, args: self.language}, entry(methods=["getLanguage"]))

    def test_date_and_millis_follow_controller_locale_at_creation(self):
        with bridge.runtime.context(self.load()):
            controller = self.reference(self.controller)
            calendar = Calendar.getInstance()
            calendar.set(2024, Calendar.FEBRUARY, 29, 0, 0, 0)
            russian = controller.getFormatterDayMonth()
            self.language = "en"
            english = controller.getFormatterDayMonth()
            self.assertEqual(russian.format(calendar.getTime()), "29 февр.")
            self.assertEqual(english.format(calendar.getTimeInMillis()), "29 Feb")
            calendar.add(Calendar.DATE, 1)
            self.assertEqual(english.format(calendar.getTime()), "01 Mar")

    def test_missing_month_names_are_explicit(self):
        self.language = "de"
        with bridge.runtime.context(self.load()):
            with self.assertRaises(bridge.UnsupportedAPI):
                self.reference(self.controller).getFormatterDayMonth()


if __name__ == "__main__":
    unittest.main()
