"""Python-local ``com.exteragram.messenger.plugins`` classes.

``PluginsConstants`` mirrors the Android constants. ``PluginsController`` reads the installed
plugin list and asks the host to reload or open a plugin's settings; managing other plugins
(enabling, deleting, installing, engines) is the host manager's job and is not exposed.
"""
from __future__ import annotations

import os

from . import telegram_messenger as messenger
from . import telegram_tl as tl

PACKAGE = "com.exteragram.messenger.plugins."
_unsupported = tl._unsupported
_Java = messenger._Java
MAX_PLUGINS = 1024
# AyuPluginService.root and AyuPluginService.packageExtensions (Integration/AyuPluginService.swift).
_SERVICE_STORAGE = "AyuPlugins"
_PACKAGE_EXTENSIONS = (".elyx", ".eaf")


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _protocol(message):
    from ayu_bridge import ProtocolError
    return ProtocolError(message)


class PluginsConstants:
    PYTHON = "python"
    SEND_MESSAGE_HOOK = "send_message_hook"
    STRATEGY, PARAMS, UPDATE, UPDATES, REQUEST, RESPONSE, ERROR = (
        "strategy", "params", "update", "updates", "request", "response", "error")
    PLUGINS, PLUGINS_EXT, PLUGINS_SDK = "plugins", ".plugin", "plugins-sdk"
    CREATE_SETTINGS = "create_settings"
    APP_START, APP_STOP, APP_PAUSE, APP_RESUME = "app_start", "app_stop", "app_pause", "app_resume"
    ON_APP_EVENT, ON_PLUGIN_LOAD, ON_PLUGIN_UNLOAD = "on_app_event", "on_plugin_load", "on_plugin_unload"

    class Settings:
        TYPE, KEY, TEXT, SUBTEXT, ICON, ACCENT, RED = "type", "key", "text", "subtext", "icon", "accent", "red"
        ON_CLICK, DEFAULT, ITEMS, HINT, MULTILINE = "on_click", "default", "items", "hint", "multiline"
        MAX_LENGTH, MASK, ON_CHANGE = "max_length", "mask", "on_change"
        TYPE_SWITCH, TYPE_INPUT, TYPE_SELECTOR, TYPE_HEADER = "switch", "input", "selector", "header"
        TYPE_DIVIDER, TYPE_TEXT, TYPE_EDIT_TEXT, TYPE_CUSTOM = "divider", "text", "edit_text", "custom"
        VIEW, ITEM, FACTORY, FACTORY_ARGS = "view", "item", "factory", "factory_args"
        CREATE_SUB_FRAGMENT, ON_LONG_CLICK, LINK_ALIAS = "create_sub_fragment", "on_long_click", "link_alias"

    class Strategy:
        MODIFY, CANCEL, DEFAULT, MODIFY_FINAL = "MODIFY", "CANCEL", "DEFAULT", "MODIFY_FINAL"

    class Xposed:
        REPLACE_HOOKED_METHOD = "replace_hooked_method"
        BEFORE_HOOKED_METHOD = "before_hooked_method"
        AFTER_HOOKED_METHOD = "after_hooked_method"
        HOOK_FILTERS = "__hook_filters__"

    class DevServer:
        MODULE, CLASS, START_SERVER, STOP_SERVER = "dev_server", "DevServer", "start_server", "stop_server"

    class MenuItemTypes:
        MESSAGE_CONTEXT_MENU, DRAWER_MENU, MAIN_MENU = "message_context_menu", "drawer_menu", "main_menu"
        CHAT_ACTION_MENU, PROFILE_ACTION_MENU = "chat_action_menu", "profile_action_menu"

    class MenuItemProperties:
        MENU_TYPE, ITEM_ID, TEXT, SUBTEXT, ICON = "menu_type", "item_id", "text", "subtext", "icon"
        ON_CLICK, ON_LONG_CLICK, CONDITION, PRIORITY = "on_click", "on_long_click", "condition", "priority"

    class HookFilterTypes:
        RESULT_IS_NULL, RESULT_IS_TRUE, RESULT_IS_FALSE = "result_is_null", "result_is_true", "result_is_false"
        RESULT_NOT_NULL, RESULT_IS_INSTANCE_OF = "result_not_null", "result_is_instance_of"
        RESULT_EQUAL, RESULT_NOT_EQUAL = "result_equal", "result_not_equal"
        ARGUMENT_IS_NULL, ARGUMENT_IS_TRUE, ARGUMENT_IS_FALSE = "argument_is_null", "argument_is_true", "argument_is_false"
        ARGUMENT_NOT_NULL, ARGUMENT_IS_INSTANCE_OF = "argument_not_null", "argument_is_instance_of"
        ARGUMENT_EQUAL, ARGUMENT_NOT_EQUAL, CONDITION, OR = "argument_equal", "argument_not_equal", "condition", "or"


class Plugin(_Java):
    """``Plugin``: a read-only record of an installed plugin, as the host lists it."""
    _FIELDS = ("id", "name", "version", "description", "author", "icon", "enabled", "error")

    def __init__(self, id, name):
        if not isinstance(id, str) or not isinstance(name, str):
            raise TypeError("Plugin(id, name)")
        self.__dict__["_record"] = {"id": id, "name": name, "version": "1.0", "description": None, "author": None,
                                    "icon": None, "enabled": False, "error": False}

    @staticmethod
    def _ayu_from_wire(record):
        if (not isinstance(record, dict) or not set(record) <= set(Plugin._FIELDS)
                or not isinstance(record.get("id"), str) or not isinstance(record.get("name"), str)
                or type(record.get("enabled")) is not bool):
            raise _protocol("Host returned an invalid plugin record")
        plugin = Plugin(record["id"], record["name"])
        plugin._record.update(record)
        return plugin

    def getId(self):
        return self._record["id"]

    def getName(self):
        return self._record["name"]

    def getVersion(self):
        return self._record["version"]

    def getDescription(self):
        return self._record["description"]

    def getAuthor(self):
        return self._record["author"]

    def getIcon(self):
        return self._record["icon"]

    def hasError(self):
        return bool(self._record["error"])

    def isEnabled(self):
        return not self.hasError() and self._record["enabled"]

    def getEngine(self):
        return PluginsConstants.PYTHON


def _plugin_records():
    runtime = _runtime()
    page = runtime.call("plugins.list", {})
    if isinstance(page, list) and len(page) <= MAX_PLUGINS:
        return page

    records = []
    while True:
        if (not isinstance(page, dict) or set(page) != {"revision", "offset", "total", "records"}
                or any(type(page[key]) is not int for key in ("revision", "offset", "total"))
                or not isinstance(page["records"], list) or not page["records"]):
            raise _protocol("Host returned an invalid plugin list page")
        if not records:
            revision, total = page["revision"], page["total"]
        if (page["revision"] != revision or page["total"] != total or page["offset"] != len(records)
                or not len(records) + len(page["records"]) <= total <= MAX_PLUGINS):
            raise _protocol("Host returned inconsistent plugin list pages")
        records.extend(page["records"])
        if len(records) == total:
            return records
        page = runtime.call("plugins.list", {"revision": revision, "offset": len(records)})


def _is_plugin_file(name):
    return isinstance(name, str) and name.lower().endswith((".plugin",) + _PACKAGE_EXTENSIONS)


class PluginsEngine(_Java):
    """``PluginsEngine``: what ``getPluginEngine`` answers, with its questions only.

    ``isPlugin(file[, message])`` and ``getPluginPath(id)``. Loading, enabling, deleting and installing through
    the engine are not defined: a plugin's code runs only after the user's consent in the application.
    """
    __ayu_requires__ = ("plugins.list",)

    def isPlugin(self, file, messageObject=None):
        return isinstance(file, messenger.File) and _is_plugin_file(file.getName())

    def getPluginPath(self, id=None):
        return PluginsController().getPluginPath(id)


class PluginsController(_Java):
    """``PluginsController``: the installed plugins, the settings screen of a plugin and the import screen of a file."""
    __ayu_requires__ = ("plugins.list", "plugins.settings")

    @staticmethod
    def getInstance():
        return PluginsController()

    @staticmethod
    def isPluginEngineAvailable():
        return True

    @staticmethod
    def isPluginEngineSupported():
        return True

    def isInitialized(self):
        # The caller is a plugin the engine has loaded.
        return True

    @staticmethod
    def runOnPluginsQueue(runnable):
        """Post a ``Runnable`` (or a callable) to the plugins queue."""
        import client_utils
        run = getattr(runnable, "run", None)
        client_utils.run_on_queue(run if callable(run) else runnable, client_utils.PLUGINS_QUEUE)

    @property
    def plugins(self):
        """A snapshot ``HashMap`` of plugin id to ``Plugin``; changing it does not manage plugins."""
        from ayu_bridge import BridgeError
        from . import java_util
        try:
            records = _plugin_records()
        except BridgeError as error:
            if error.code != "STALE_REGISTRY":
                raise
            records = _plugin_records()
        result = java_util.HashMap()
        for record in records:
            plugin = Plugin._ayu_from_wire(record)
            if plugin.getId() in result:
                raise _protocol("Host returned duplicate plugin ids")
            result[plugin.getId()] = plugin
        return result

    def getPlugins(self):
        return self.plugins

    @staticmethod
    def _setting(plugin_id, key, default):
        # Android reads any plugin's preferences; the host hands a plugin its own alone.
        if plugin_id != _runtime().require().plugin_id:
            raise _unsupported("PluginsController reads and writes the settings of the calling plugin only")
        import plugin_settings
        return plugin_settings.get_setting(key, default)

    def getPluginSettingBoolean(self, pluginId, key, defaultValue):
        if not pluginId or not key:
            return defaultValue
        value = self._setting(pluginId, key, defaultValue)
        return value if isinstance(value, bool) else defaultValue

    def getPluginSettingString(self, pluginId, key, defaultValue):
        if not pluginId or not key:
            return defaultValue
        value = self._setting(pluginId, key, defaultValue)
        if value is None:
            return defaultValue
        return ("true" if value else "false") if isinstance(value, bool) else str(value)

    def getPluginSettingInt(self, pluginId, key, defaultValue):
        if not pluginId or not key:
            return defaultValue
        value = self._setting(pluginId, key, defaultValue)
        return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else defaultValue

    def setPluginSetting(self, pluginId, key, value):
        if not pluginId or not key:
            return None
        self._setting(pluginId, key, None)
        import plugin_settings
        plugin_settings.set_setting(key, value)

    @property
    def pluginsDir(self):
        """The directory plugin files have on Android: ``plugins`` below ``ApplicationLoader.getFilesDirFixed()``."""
        import file_utils
        return messenger.File(file_utils.get_plugins_dir())

    def getPluginPath(self, id=None):
        """The source file of an installed plugin, or ``None`` for an empty or unknown id.

        Android answers ``pluginsDir/<id>.py``; the iOS service keeps the file it installed as
        ``Application Support/AyuPlugins/<id>.plugin`` (a package keeps its archive extension).
        """
        if id is None or id == "":
            return None
        if not isinstance(id, str):
            raise TypeError("getPluginPath(String)")
        if self.plugins.get(id) is None:
            return None
        import file_utils
        root = file_utils._location("Library", "Application Support", _SERVICE_STORAGE)
        paths = [os.path.join(root, id + extension) for extension in (".plugin",) + _PACKAGE_EXTENSIONS]
        return next((path for path in paths if os.path.isfile(path)), paths[0])

    @staticmethod
    def _id(value):
        value = value.getId() if isinstance(value, Plugin) else value
        if not isinstance(value, str) or not value:
            raise TypeError("A plugin id is required")
        return value

    def isPluginActive(self, plugin):
        found = self.plugins.get(self._id(plugin))
        return found is not None and found.isEnabled()

    @staticmethod
    def getPluginEngine(target=None):
        """``getPluginEngine(File)`` (static: the engine that takes the file, by its name) and ``getPluginEngine(id)``."""
        if target is None or target == "":
            return None
        if isinstance(target, messenger.File):
            return PluginsEngine() if _is_plugin_file(target.getName()) else None
        if not isinstance(target, str):
            raise TypeError("getPluginEngine(File | String)")
        return PluginsEngine() if PluginsController().plugins.get(target) is not None else None

    def showInstallDialog(self, fragment, filePath=None, trusted=False):
        """``showInstallDialog(fragment, filePath[, trusted])``: the application's import screen for the file.

        The host inspects the file and shows it; installing, and the trust consent before the plugin first runs,
        stay the user's steps on that screen. As on Android nothing happens without a fragment, without a path or
        for a file no engine takes. The file must be a regular file of the plugin storage; the host refuses any
        other. The overload that takes a ``MessageObject`` (an attachment the user has not opened) is not defined.
        """
        if filePath is not None and not isinstance(filePath, str):
            raise _unsupported("PluginsController.showInstallDialog of a message attachment")
        if fragment is None or not filePath or not _is_plugin_file(filePath):
            return
        _runtime().call("plugins.settings", {"action": "install", "path": filePath})

    def loadPluginSettings(self, pluginId=None):
        """Rebuild the settings rows of the calling plugin; the host refuses another plugin's id."""
        scope = _runtime().require()
        _runtime().call("plugins.settings", {"action": "reload",
                                             "plugin_id": scope.plugin_id if pluginId is None else self._id(pluginId)})

    @staticmethod
    def openPluginSettings(plugin, fragment=None):
        """``openPluginSettings(id | Plugin[, fragment | linkAlias])``; static on Android, so the class can call it."""
        arguments = {"action": "open", "plugin_id": PluginsController._id(plugin)}
        if isinstance(fragment, str):
            arguments["link_alias"] = fragment
        _runtime().call("plugins.settings", arguments)


PluginsController.PluginsEngine = PluginsEngine
# For the static inspection: what the plugin calls on the answer is checked against the engine's members.
PluginsController.getPluginEngine.__ayu_returns__ = PluginsEngine


class PluginSettingsActivity(_Java):
    """``PluginSettingsActivity(plugin[, targetSettingName])``: a settings screen to hand to ``presentFragment``."""
    __ayu_requires__ = ("plugins.list", "plugins.settings")

    def __init__(self, plugin, *rest):
        if not isinstance(plugin, Plugin):
            raise TypeError("PluginSettingsActivity needs a Plugin")
        if len(rest) > 1 or (rest and rest[0] is not None and not isinstance(rest[0], str)):
            raise _unsupported("PluginSettingsActivity sub-pages are not implemented")
        self.__dict__["_plugin"], self.__dict__["_target"] = plugin, rest[0] if rest else None

    def _ayu_present(self, account):
        PluginsController.openPluginSettings(self._plugin, self._target)


class PluginsActivity(_Java):
    """``PluginsActivity()``: the list of installed plugins, a screen to hand to ``presentFragment``."""
    __ayu_requires__ = ("plugins.settings",)

    def __init__(self, *args):
        if args:
            raise TypeError("PluginsActivity takes no arguments")

    def _ayu_present(self, account):
        _runtime().call("plugins.settings", {"action": "manager"})


class FeedAdController(messenger._l.Object):
    """``feed.ads.FeedAdController``: a name for hook targets only (``_ayu_xposed``); the iOS feed has no promotional posts."""

    def __init__(self, *args):
        raise _unsupported("FeedAdController is not modelled: the iOS feed inserts no promotional posts")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False


CLASSES = {
    "com.exteragram.messenger.feed.ads.FeedAdController": FeedAdController,
    PACKAGE + "PluginsConstants": PluginsConstants,
    PACKAGE + "Plugin": Plugin,
    PACKAGE + "PluginsController": PluginsController,
    PACKAGE + "PluginsController$PluginsEngine": PluginsEngine,
    PACKAGE + "ui.PluginSettingsActivity": PluginSettingsActivity,
    PACKAGE + "ui.PluginsActivity": PluginsActivity,
}
CLASSES.update({PACKAGE + "PluginsConstants$" + name: value for name, value in vars(PluginsConstants).items()
                if isinstance(value, type)})
messenger._l.register(CLASSES)

from _ayu_ui_settings import CLASSES as _settings_classes
CLASSES.update(_settings_classes)
