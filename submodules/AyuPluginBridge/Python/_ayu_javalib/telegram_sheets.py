"""Telegram's ``BottomSheet``, its ``Builder`` and ``QRCodeBottomSheet`` over the host's sheet, and the
SDK half of the two ``NumberPicker`` classes.

A sheet is a description until ``show``: the host then presents one native sheet (``ui.present`` with
kind ``sheet``) holding the title and either the plugin's view tree, the item rows or a QR code, and
reports when it is gone. The dismiss listeners run on that report, as Android runs them after the
closing animation. What the host sheet has no counterpart for (the container views, cells, delegates,
nested-scroll switches, item icons) is not defined, so preflight reports it and a call raises.

The pickers are host views. Their ``Formatter`` is a Python-local interface and ``setFormatter`` is
served here: main never waits for Python, so the host asks for the labels of a window of values and
the SDK answers with ``setFormattedValues``.
"""
from __future__ import annotations

import functools
import inspect

from . import telegram_messenger as messenger
from . import returns, unbox, with_receiver

PACKAGE = "org.telegram.ui."
_l = messenger._l
_unsupported = _l.unsupported
_CONTEXT = "android.content.Context"
_MAX_ITEMS = 64
_MAX_LABEL_BYTES = 512


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _flag(value, what):
    value = unbox(value)
    if type(value) is not bool:
        raise TypeError(f"{what} takes a boolean")
    return value


def _color(value, what):
    if not _l.is_int(value) or not -(2 ** 31) <= value < 2 ** 32:
        raise TypeError(f"{what} takes a colour int")
    return _l.i32(value)


def _text(value, what):
    """A ``CharSequence`` argument as the plain text the host draws; ``None`` stays ``None``."""
    if value is None:
        return None
    if isinstance(value, (bool, int, float)):
        raise TypeError(f"{what} takes a CharSequence")
    return value if isinstance(value, str) else str(value)


def _host_view(view, what):
    from ayu_bridge import RemoteObject
    if view is not None and not isinstance(view, RemoteObject):
        raise _unsupported(f"{what} takes a view owned by the native host")
    return view


def _no_provider(provider, what):
    if provider is not None:
        raise _unsupported(f"{what} with a Theme.ResourcesProvider")


def _theme_colors(keys):
    """Colours of the app's theme by config key; a host without a bound theme keeps the system colours."""
    from ayu_bridge import BridgeError
    runtime, found = _runtime(), {}
    try:
        theme = runtime.jclass(PACKAGE + "ActionBar.Theme")
    except BridgeError:
        return found
    for key, name in keys.items():
        try:
            color = theme.getColor(getattr(theme, name))
        except (BridgeError, AttributeError):
            continue
        if _l.is_int(color):
            found[key] = _l.i32(color)
    return found


def _notify(listener, sheet):
    """Run a dismiss listener: ``OnDismissListener.onDismiss(dialog)``, a ``Runnable`` or a Python callable."""
    if listener is None:
        return
    for method, arguments in (("onDismiss", (sheet,)), ("run", ())):
        bound = getattr(listener, method, None) if not isinstance(listener, type) else None
        if callable(bound) and hasattr(type(listener), method):
            bound(*arguments)
            return
    try:
        parameters = inspect.signature(listener).parameters.values()
        takes_dialog = any(item.kind in (item.POSITIONAL_ONLY, item.POSITIONAL_OR_KEYWORD, item.VAR_POSITIONAL)
                           for item in parameters)
    except (TypeError, ValueError):
        takes_dialog = True
    listener(sheet) if takes_dialog else listener()


def _listener(listener, what):
    if listener is not None and not callable(listener) and not any(
            callable(getattr(listener, name, None)) for name in ("onDismiss", "run")):
        raise TypeError(f"{what} takes a listener")
    return listener


class _Shown:
    """One presentation of a sheet: the host's reference and the callbacks registered for it."""

    def __init__(self):
        self.native, self.callback_ids, self.closing = None, [], False


class _SheetDecor(_l.Object):
    """The decor view of a sheet's window, as far as a sheet has one here: its visibility."""
    VISIBLE, INVISIBLE, GONE = 0, 4, 8

    def __init__(self, *args):
        raise _unsupported("A decor view comes from Window.getDecorView()")

    def setVisibility(self, visibility):
        """``VISIBLE`` brings a hidden sheet back as ``show()`` does; ``INVISIBLE`` and ``GONE`` hide it as ``hide()`` does."""
        visibility = unbox(visibility)
        if type(visibility) is not int or visibility not in (self.VISIBLE, self.INVISIBLE, self.GONE):
            raise TypeError("setVisibility takes View.VISIBLE, INVISIBLE or GONE")
        sheet = self._sheet
        if visibility != self.VISIBLE:
            sheet.hide()
        elif sheet._hidden:
            sheet.show()

    def getVisibility(self):
        return self.GONE if self._sheet._hidden else self.VISIBLE


class _SheetWindow(_l.Object):
    """``BottomSheet.getWindow()``: the decor view only; the host lays the sheet out."""

    def __init__(self, *args):
        raise _unsupported("A window comes from getWindow()")

    @classmethod
    def _of(cls, sheet):
        window = object.__new__(cls)
        window._decor = object.__new__(_SheetDecor)
        window._decor._sheet = sheet
        return window

    def getDecorView(self):
        return self._decor


_DEFAULT_TITLE_SIZE = object()


class BottomSheet(_l.Object):
    """``org.telegram.ui.ActionBar.BottomSheet``."""
    __ayu_requires__ = ("ui.present",)

    def __init__(self, context, needFocus, *rest):
        # (Context, boolean), (Context, boolean, ResourcesProvider), (Context, boolean, edgeToEdge, ResourcesProvider)
        if len(rest) > 2:
            raise TypeError("BottomSheet takes (Context, boolean needFocus[, ResourcesProvider])")
        _no_provider(rest[-1] if rest else None, "BottomSheet")
        self._scope = _runtime().require()
        self._context = context
        self._focusable = _flag(needFocus, "BottomSheet needFocus")
        self._view = self._title = self._items = self._on_click = None
        self._big_title = False
        self._top_padding = self._bottom_padding = True
        self._dim = self._swipe = self._outside = True
        self._dim_alpha = None
        self._cancelable = True
        self._background = None
        self._on_dismiss = self._on_hide = None
        self._shown = None
        self._dismissed = self._hidden = False
        self._window = None

    @staticmethod
    def __ayu_constructs__(arguments):
        return 2 <= len(arguments) <= 4 and all(item is ... or item is None for item in arguments[2:][-1:])

    # Description

    def _edit(self):
        _runtime().require(self._scope)
        if self._shown is not None and not self._shown.closing:
            raise _unsupported("Changing a sheet that is on screen requires a native adapter")

    def getContext(self):
        return self._context

    def setCustomView(self, view):
        self._edit()
        self._view = _host_view(view, "BottomSheet.setCustomView")

    def setTitle(self, value, big=_DEFAULT_TITLE_SIZE):
        if big is _DEFAULT_TITLE_SIZE:
            return self.setTitle(value, False)
        self._set_title(value, big)

    # Telegram's Builder writes these fields directly. Share validation without
    # reporting a call to the sheet's public setter for a builder edit.
    def _set_title(self, value, big):
        self._edit()
        self._title, self._big_title = _text(value, "BottomSheet.setTitle"), _flag(big, "BottomSheet.setTitle big")

    def setApplyTopPadding(self, value):
        self._set_top_padding(value)

    def _set_top_padding(self, value):
        self._edit()
        self._top_padding = _flag(value, "BottomSheet.setApplyTopPadding")

    def setApplyBottomPadding(self, value):
        self._set_bottom_padding(value)

    def _set_bottom_padding(self, value):
        self._edit()
        self._bottom_padding = _flag(value, "BottomSheet.setApplyBottomPadding")

    def setItems(self, items, *arguments):
        # (CharSequence[] items, OnClickListener) and (items, int[] icons, OnClickListener)
        if len(arguments) not in (1, 2):
            raise TypeError("BottomSheet.setItems takes (items[, icons], listener)")
        self._edit()
        if len(arguments) == 2 and arguments[0] is not None:
            raise _unsupported("BottomSheet item icons require a native adapter")
        labels = None if items is None else [_text(item, "BottomSheet.setItems") for item in items]
        if labels is not None and not (1 <= len(labels) <= _MAX_ITEMS and any(label is not None for label in labels)):
            raise ValueError(f"BottomSheet.setItems takes 1 to {_MAX_ITEMS} items")
        from .telegram_ui import _dialog_listener
        self._items, self._on_click = labels, _dialog_listener(arguments[-1], "onClick")

    def setDimBehind(self, value):
        return self._set_dim(value)

    def _set_dim(self, value):
        self._edit()
        self._dim = _flag(value, "BottomSheet.setDimBehind")
        return self

    def setDimBehindAlpha(self, value):
        self._edit()
        if not _l.is_int(value) or not 0 <= value <= 255:
            raise TypeError("BottomSheet.setDimBehindAlpha takes an alpha from 0 to 255")
        self._dim_alpha = value

    def setCancelable(self, flag):
        # ``Dialog.setCancelable`` decides what Android's back key does to a sheet; iOS has no back key,
        # and the outside tap and the swipe have their own switches on both platforms.
        _runtime().require(self._scope)
        self._cancelable = _flag(flag, "BottomSheet.setCancelable")

    def setCanDismissWithSwipe(self, value):
        self._edit()
        self._swipe = _flag(value, "BottomSheet.setCanDismissWithSwipe")

    def setCanDismissWithTouchOutside(self, value):
        self._edit()
        self._outside = _flag(value, "BottomSheet.setCanDismissWithTouchOutside")

    def setBackgroundColor(self, color):
        self._edit()
        self._background = _color(color, "BottomSheet.setBackgroundColor")

    def setFocusable(self, value):
        # Android's switch lets the sheet's window take the keyboard; a field in the host's sheet always can.
        _runtime().require(self._scope)
        self._focusable = _flag(value, "BottomSheet.setFocusable")

    def isFocusable(self):
        return self._focusable

    def fixNavigationBar(self, *color):
        # Colours Android's system navigation bar below the sheet; iOS draws none.
        if len(color) > 1 or color and not _l.is_int(color[0]):
            raise TypeError("BottomSheet.fixNavigationBar takes ([int bgColor])")

    def setOnDismissListener(self, listener):
        self._on_dismiss = _listener(listener, "BottomSheet.setOnDismissListener")

    def setOnHideListener(self, listener):
        self._on_hide = _listener(listener, "BottomSheet.setOnHideListener")

    # Presentation

    _TITLE_KEYS = {False: "key_dialogTextGray2", True: "key_dialogTextBlack"}

    def _content(self, config):
        """The content entries of the host configuration and the theme keys their colours come from."""
        keys = {}
        if self._view is not None:
            config["view"] = self._view
        elif self._items is not None:
            config["items"] = self._items
            keys["text_color"] = "key_dialogTextBlack"
        return keys

    def _configuration(self):
        config = {"context": self._context}
        keys = self._content(config)
        if self._title is not None:
            config["title"], config["big_title"] = self._title, self._big_title
            keys["title_color"] = self._TITLE_KEYS[self._big_title]
        if len(config) == 1:
            raise _unsupported("A BottomSheet without a title, a custom view or items")
        keys["background"] = "key_dialogBackground"
        config.update(_theme_colors(keys))
        if self._background is not None:
            config["background"] = self._background
        for key, value in (("apply_top_padding", self._top_padding), ("apply_bottom_padding", self._bottom_padding),
                           ("dim", self._dim), ("swipe_dismiss", self._swipe), ("outside_dismiss", self._outside)):
            if not value:
                config[key] = False
        if self._dim_alpha is not None:
            config["dim_alpha"] = self._dim_alpha
        return config

    def _forget(self, shown):
        scope = _runtime().require(self._scope)
        for callback_id in shown.callback_ids:
            scope.callbacks.pop(callback_id, None)
        shown.callback_ids = []

    def isShowing(self):
        _runtime().require(self._scope)
        shown = self._shown
        return shown is not None and not shown.closing and bool(shown.native.isShowing())

    def isDismissed(self):
        return self._dismissed

    def show(self):
        runtime = _runtime()
        runtime.require(self._scope)
        if self.isShowing():
            return
        if self._shown is not None:
            # The host removed that sheet without a report (the app was locked or left the screen).
            self._forget(self._shown)
            self._shown = None
        config, shown = self._configuration(), _Shown()
        callbacks = {"on_dismiss": functools.partial(self._host_dismissed, shown)}
        if "items" in config:
            callbacks["on_item"] = functools.partial(self._host_item, shown)
        for key, function in callbacks.items():
            config[key] = runtime.callback(function)
            shown.callback_ids.append(config[key].callback_id)
        try:
            shown.native = runtime.call("ui.present", {"kind": "sheet", "config": config})
        except BaseException:
            self._forget(shown)
            raise
        self._shown, self._dismissed, self._hidden = shown, False, False

    def hide(self):
        """``Dialog.hide()``: the sheet leaves the screen undismissed. No listener hears of it, its views keep
        their state, ``isShowing()`` answers false and ``show()`` presents it again. The host takes the sheet
        off the screen (sliding it away), so what is under it is used as on Android."""
        _runtime().require(self._scope)
        shown = self._shown
        if shown is None or shown.closing:
            return
        self._shown, self._hidden = None, True
        shown.native.dismiss()

    def getWindow(self):
        """The sheet's own window: its decor view, whose visibility is the sheet's."""
        _runtime().require(self._scope)
        if self._window is None:
            self._window = _SheetWindow._of(self)
        return self._window

    def dismiss(self):
        _runtime().require(self._scope)
        if self._hidden:
            # Nothing is on screen: Android removes the hidden window and posts the dismiss listener.
            self._hidden, self._dismissed = False, True
            from .android_window import _post
            try:
                _notify(self._on_hide, self)
            finally:
                _post(lambda: _notify(self._on_dismiss, self))
            return
        shown = self._shown
        if shown is None or shown.closing:
            return
        shown.closing = self._dismissed = True
        # Android: the hide listener at once, the dismiss listener when the sheet is gone.
        try:
            _notify(self._on_hide, self)
        finally:
            shown.native.dismiss()

    def _host_item(self, shown, index):
        if self._shown is shown and self._on_click is not None:
            self._on_click(self, index)

    def _host_dismissed(self, shown):
        """The host's report that the sheet left the screen, whoever closed it."""
        self._forget(shown)
        if self._shown is not shown:
            return
        by_user = not shown.closing
        self._shown, self._dismissed = None, True
        if by_user:
            _notify(self._on_hide, self)
        _notify(self._on_dismiss, self)


class _BottomSheetBuilder(_l.Object):
    """``BottomSheet.Builder``: every setter fills the sheet ``create`` returns."""
    __ayu_requires__ = ("ui.present",)
    CELL_TYPE_CALL = 4

    def __init__(self, context, *arguments):
        # (Context), (Context, int bgColor), (Context, boolean needFocus), (Context, boolean, int bgColor),
        # (Context, boolean, ResourcesProvider), (Context, boolean, ResourcesProvider, int bgColor)
        focus, provider, color = False, None, None
        rest = list(map(unbox, arguments))
        if rest and type(rest[0]) is bool:
            focus = rest.pop(0)
            if rest and not _l.is_int(rest[0]):
                provider = rest.pop(0)
        if rest and _l.is_int(rest[0]) and type(rest[0]) is not bool:
            color = rest.pop(0)
        if rest:
            raise TypeError("BottomSheet.Builder takes (Context[, boolean needFocus[, ResourcesProvider]][, int bgColor])")
        self.bottomSheet = BottomSheet(context, focus, provider)
        if color is not None:
            self.bottomSheet.setBackgroundColor(color)

    @staticmethod
    def __ayu_constructs__(arguments):
        return 1 <= len(arguments) <= 4

    def setItems(self, items, *arguments):
        self.bottomSheet.setItems(items, *arguments)
        return self

    def setCustomView(self, view, *gravity):
        # The view fills the sheet's width and is as tall as its content, so a gravity places nothing.
        if len(gravity) > 1 or gravity and not _l.is_int(gravity[0]):
            raise TypeError("BottomSheet.Builder.setCustomView takes (View[, int gravity])")
        self.bottomSheet.setCustomView(view)
        return self

    def getCustomView(self):
        return self.bottomSheet._view

    def setTitle(self, title, big=_DEFAULT_TITLE_SIZE):
        if big is _DEFAULT_TITLE_SIZE:
            return self.setTitle(title, False)
        self.bottomSheet._set_title(title, big)
        return self

    def setApplyTopPadding(self, value):
        self.bottomSheet._set_top_padding(value)
        return self

    def setApplyBottomPadding(self, value):
        self.bottomSheet._set_bottom_padding(value)
        return self

    @returns(BottomSheet)
    def setDimBehind(self, value):
        return self.bottomSheet._set_dim(value)

    def setOnPreDismissListener(self, onDismissListener):
        self.bottomSheet.setOnHideListener(onDismissListener)
        return self

    @returns(BottomSheet)
    def create(self):
        return self.bottomSheet

    @returns(BottomSheet)
    def show(self):
        self.bottomSheet.show()
        return self.bottomSheet


BottomSheet.Builder = _BottomSheetBuilder

_QR_STRINGS = {"en": ("Share QR Code", "Share Link"), "ru": ("Поделиться QR-кодом", "Поделиться ссылкой")}


def _language():
    """The app's interface language, ``en`` when the host cannot say."""
    from ayu_bridge import BridgeError
    try:
        locale = _runtime().jclass("org.telegram.messenger.LocaleController").getInstance().getCurrentLocale()
        return str(locale.getLanguage()).lower()[:2]
    except (BridgeError, AttributeError):
        return "en"


class QRCodeBottomSheet(BottomSheet):
    """``org.telegram.ui.Components.QRCodeBottomSheet``: the QR code of a link with its share buttons.

    The host draws the code and the buttons itself; the centre image and animation are not defined.
    """

    def __init__(self, context, title, link, helpMessage, includeShareLink, resourcesProvider=None):
        from ayu_bridge import RemoteObject
        if not isinstance(context, RemoteObject) or context._class_name != _CONTEXT:
            raise TypeError("QRCodeBottomSheet takes (Context, String title, String link, String helpMessage, boolean includeShareLink)")
        if not isinstance(link, str) or (title is not None and not isinstance(title, str)) or (
                helpMessage is not None and not isinstance(helpMessage, str)):
            raise TypeError("QRCodeBottomSheet takes (Context, String title, String link, String helpMessage, boolean includeShareLink)")
        if not link:
            raise _unsupported("A QRCodeBottomSheet of an empty link")
        BottomSheet.__init__(self, context, False, resourcesProvider)
        self._link, self._help = link, helpMessage or ""
        self._share_link = _flag(includeShareLink, "QRCodeBottomSheet includeShareLink")
        self._title, self._big_title = title, True

    @staticmethod
    def __ayu_constructs__(arguments):
        return 5 <= len(arguments) <= 6 and all(item is ... or item is None for item in arguments[5:])

    def setCustomView(self, view):
        raise _unsupported("QRCodeBottomSheet.setCustomView: the sheet draws its own content")

    def setItems(self, items, *arguments):
        raise _unsupported("QRCodeBottomSheet.setItems: the sheet draws its own content")

    def _content(self, config):
        share, share_link = _QR_STRINGS.get(_language(), _QR_STRINGS["en"])
        config["qr"] = {"link": self._link, "help": self._help, "share_title": share}
        if self._share_link:
            config["qr"]["share_link_title"] = share_link
        return {"secondary_text_color": "key_windowBackgroundWhiteGrayText", "accent": "key_featuredStickers_addButton",
                "accent_text": "key_featuredStickers_buttonText"}

    _TITLE_KEYS = {False: "key_windowBackgroundWhiteBlackText", True: "key_windowBackgroundWhiteBlackText"}


class _Formatter(_l.Object):
    """``NumberPicker.Formatter`` (both classes): ``String format(int value)``."""

    def format(self, value):
        raise _l.missing_member(type(self), "format")


class _TelegramFormatter(_Formatter):
    pass


def _label(text):
    # Android skips a null or empty label; an oversized one is cut where the host's limit is.
    text = "" if text is None else str(text)
    data = text.encode("utf-8", "replace")
    return text if len(data) <= _MAX_LABEL_BYTES else data[:_MAX_LABEL_BYTES].decode("utf-8", "ignore")


@with_receiver
def _set_formatter(picker, formatter):
    """``NumberPicker.setFormatter``: the host asks for the labels of a window of values and gets them back."""
    runtime = _runtime()
    scope = runtime.require()
    if formatter is None:
        format_value = None
    elif hasattr(type(formatter), "format") and callable(getattr(formatter, "format", None)):
        format_value = formatter.format
    elif callable(formatter) and not isinstance(formatter, type):
        format_value = formatter
    else:
        raise TypeError("NumberPicker.setFormatter takes a NumberPicker.Formatter")
    store = _l.scoped_store("number_picker_formatters")
    previous = store.pop(picker._handle, None)
    if format_value is None:
        picker.setFormatterSource(None)
    else:
        def window(view, first, count, token):
            view.setFormattedValues(first, [_label(format_value(value)) for value in range(first, first + count)], token)

        reference = runtime.callback(window)
        try:
            picker.setFormatterSource(reference)
        except BaseException:
            scope.callbacks.pop(reference.callback_id, None)
            if previous is not None:
                store[picker._handle] = previous
            raise
        store[picker._handle] = reference.callback_id
    if previous is not None:
        scope.callbacks.pop(previous, None)


_PICKERS = ("android.widget.NumberPicker", PACKAGE + "Components.NumberPicker")
HOST_MEMBERS = {name: {"setFormatter": _set_formatter} for name in _PICKERS}

CLASSES = {
    PACKAGE + "ActionBar.BottomSheet": BottomSheet,
    PACKAGE + "ActionBar.BottomSheet$Builder": _BottomSheetBuilder,
    PACKAGE + "Components.QRCodeBottomSheet": QRCodeBottomSheet,
    "android.widget.NumberPicker$Formatter": _Formatter,
    PACKAGE + "Components.NumberPicker$Formatter": _TelegramFormatter,
}
_l.register(CLASSES)

import _ayu_xposed_helpers
_ayu_xposed_helpers.install(CLASSES)
