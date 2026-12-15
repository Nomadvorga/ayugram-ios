import Foundation
import UIKit

/// What `plugins.list` reports about one installed plugin.
public struct AyuPluginRegistryRecord: Sendable, Equatable {
    public let id: String
    public let name: String
    public var version: String?
    public var description: String?
    public var author: String?
    public var icon: String?
    public var isEnabled: Bool
    public var isBusy: Bool
    /// Android's `Plugin.hasError`: the plugin failed and is not running.
    public var hasError: Bool

    public init(id: String, name: String, version: String? = nil, description: String? = nil, author: String? = nil,
                icon: String? = nil, isEnabled: Bool = false, isBusy: Bool = false, hasError: Bool = false) {
        self.id = id; self.name = name; self.version = version; self.description = description; self.author = author
        self.icon = icon; self.isEnabled = isEnabled; self.isBusy = isBusy; self.hasError = hasError
    }
}

/// `plugins.list` and `plugins.settings`. Calls arrive on the host worker and read a snapshot the
/// plugin service replaces on main; screens change on main after the call has returned, so main
/// never waits for Python.
public final class AyuPluginRegistryBridge: AyuPluginHostProvider, @unchecked Sendable {
    /// Main-thread effects supplied by the plugin service.
    public struct Screens: Sendable {
        public let canOpenSettings: @MainActor @Sendable () -> Bool
        /// `linkAlias` is the alias path of the row to show; empty for the page itself.
        public let openSettings: @MainActor @Sendable (_ pluginID: String, _ linkAlias: [String]) -> Void
        public let reloadSettings: @MainActor @Sendable (_ pluginID: String) -> Void
        /// Shows the list of installed plugins (Android's `PluginsActivity`).
        public let openManager: @MainActor @Sendable () -> Void
        /// Shows the application's import screen for a plugin file (Android's `showInstallDialog`): the file is
        /// inspected there, and installed only when the user asks for it on that screen.
        public let openInstall: @MainActor @Sendable (_ file: URL) -> Void
        public init(canOpenSettings: @escaping @MainActor @Sendable () -> Bool,
                    openSettings: @escaping @MainActor @Sendable (_ pluginID: String, _ linkAlias: [String]) -> Void,
                    reloadSettings: @escaping @MainActor @Sendable (_ pluginID: String) -> Void,
                    openManager: @escaping @MainActor @Sendable () -> Void = {},
                    openInstall: @escaping @MainActor @Sendable (_ file: URL) -> Void = { _ in }) {
            self.canOpenSettings = canOpenSettings; self.openSettings = openSettings; self.reloadSettings = reloadSettings
            self.openManager = openManager; self.openInstall = openInstall
        }
    }

    public let capabilities = ["plugins.list", "plugins.settings"]
    static let maximumRecords = 1024
    /// Leaves room for the response envelope inside the host's 256 KiB response quota.
    static let maximumListBytes = 196_608
    static let maximumAliasBytes = 512
    /// Sub-page callbacks stay registered for the eight most recently opened pages.
    static let maximumAliasDepth = 8
    private let lock = NSLock()
    private var records: [AyuPluginRegistryRecord] = []
    private var revision: Int64 = 0
    private var screens: Screens?

    public init() {}

    public func update(_ records: [AyuPluginRegistryRecord]) {
        self.lock.lock()
        self.records = records
        self.revision &+= 1
        self.lock.unlock()
    }

    public func bind(_ screens: Screens?) {
        self.lock.lock(); self.screens = screens; self.lock.unlock()
    }

    public func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        guard operation == "plugins.list" else { throw AyuBridgeFailure.unsupported(operation) }
        self.lock.lock(); let records = self.records; let revision = self.revision; self.lock.unlock()
        guard records.count <= Self.maximumRecords else { throw AyuBridgeFailure("resource_limit", "Too many installed plugins") }
        var offset = 0
        if !arguments.isEmpty {
            guard arguments.count == 2, case let .integer(start)? = arguments["offset"],
                  start > 0, start < Int64(Self.maximumRecords), case let .integer(expected)? = arguments["revision"] else {
                throw Self.invalid("Invalid plugin list continuation")
            }
            guard expected == revision else { throw AyuBridgeFailure("stale_registry", "Installed plugins changed") }
            guard start < Int64(records.count) else { throw Self.invalid("Invalid plugin list offset") }
            offset = Int(start)
        }

        // Count the actual wire bytes once per row, including JSON escapes and array separators.
        var page: [AyuBridgeValue] = []
        func result() -> AyuBridgeValue {
            .object(["revision": .integer(revision), "offset": .integer(Int64(offset)),
                     "total": .integer(Int64(records.count)), "records": .array(page)])
        }
        var bytes = try AyuBridgeJSON.encode(result()).count
        for record in records.dropFirst(offset) {
            let row = Self.wire(record, caller: pluginID)
            bytes += try AyuBridgeJSON.encode(row).count + (page.isEmpty ? 0 : 1)
            guard bytes <= Self.maximumListBytes else {
                guard !page.isEmpty else { throw AyuBridgeFailure("resource_limit", "Plugin record exceeds the page quota") }
                break
            }
            page.append(row)
        }
        return page.count == records.count ? .array(page) : result()
    }

    public func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard operation == "plugins.settings" else {
            return AyuBridgeProviderResult(.value(try self.call(pluginID: pluginID, operation: operation, arguments: arguments)))
        }
        if arguments["action"]?.string == "manager" {
            guard arguments.count == 1 else { throw Self.invalid("Unknown plugins.settings argument") }
            self.lock.lock(); let screens = self.screens; self.lock.unlock()
            guard let screens else { throw AyuBridgeFailure.unsupported(operation) }
            guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
            guard DispatchQueue.main.sync(execute: { screens.canOpenSettings() }) else {
                throw AyuBridgeFailure("screen_unavailable", "No visible screen can show the plugin list")
            }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in Task { @MainActor in screens.openManager() } })
        }
        if arguments["action"]?.string == "install" {
            guard Set(arguments.keys) == ["action", "path"] else { throw Self.invalid("Unknown plugins.settings argument") }
            // Only a file of the plugin storage, which is what the plugin can have written or read itself.
            let file = try AyuPluginIntentBridge.sharedFile(arguments["path"] ?? .null)
            guard (["plugin"] + AyuPluginService.packageExtensions).contains(file.pathExtension.lowercased()) else {
                throw Self.invalid("The file is not a plugin file")
            }
            self.lock.lock(); let screens = self.screens; self.lock.unlock()
            guard let screens else { throw AyuBridgeFailure.unsupported(operation) }
            guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
            guard DispatchQueue.main.sync(execute: { screens.canOpenSettings() }) else {
                throw AyuBridgeFailure("screen_unavailable", "No visible screen can show the plugin import")
            }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in Task { @MainActor in screens.openInstall(file) } })
        }
        guard let action = arguments["action"]?.string, let target = arguments["plugin_id"]?.string,
              !target.isEmpty, target.utf8.count <= 64 else { throw Self.invalid("plugins.settings needs an action and a plugin id") }
        self.lock.lock(); let screens = self.screens; let record = self.records.first { $0.id == target }; self.lock.unlock()
        switch action {
        case "reload":
            guard Set(arguments.keys) == ["action", "plugin_id"] else { throw Self.invalid("Unknown plugins.settings argument") }
            guard target == pluginID else { throw AyuBridgeFailure.unsupported("reloading the settings of another plugin") }
            guard let screens else { throw AyuBridgeFailure.unsupported(operation) }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in Task { @MainActor in screens.reloadSettings(target) } })
        case "open":
            guard Set(arguments.keys).isSubset(of: ["action", "plugin_id", "link_alias"]) else { throw Self.invalid("Unknown plugins.settings argument") }
            let alias = try Self.aliasPath(arguments["link_alias"])
            guard let record else { throw Self.invalid("No installed plugin has this id") }
            guard record.isEnabled, !record.isBusy else { throw AyuBridgeFailure("invalid_state", "Plugin is not enabled") }
            guard let screens else { throw AyuBridgeFailure.unsupported(operation) }
            guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
            guard DispatchQueue.main.sync(execute: { screens.canOpenSettings() }) else {
                throw AyuBridgeFailure("screen_unavailable", "No visible screen can show plugin settings")
            }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in Task { @MainActor in screens.openSettings(target, alias) } })
        default:
            throw Self.invalid("plugins.settings action must be reload, open, manager or install")
        }
    }

    public func detach(pluginID: String) {}

    /// Android's alias path: `a:b` is row `b` on the sub-page of row `a`. An empty alias names no row.
    static func aliasPath(_ value: AyuBridgeValue?) throws -> [String] {
        guard let value else { return [] }
        guard let alias = value.string, alias.utf8.count <= self.maximumAliasBytes else { throw self.invalid("Invalid link alias") }
        if alias.isEmpty { return [] }
        let path = alias.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard path.count <= self.maximumAliasDepth, !path.contains("") else { throw self.invalid("Invalid link alias") }
        return path
    }

    /// The calling plugin is running, whatever the manager's row says while it loads.
    private static func wire(_ record: AyuPluginRegistryRecord, caller: String) -> AyuBridgeValue {
        let isCaller = record.id == caller
        var fields: [String: AyuBridgeValue] = ["id": .string(record.id), "name": .string(record.name), "enabled": .bool(record.isEnabled || isCaller)]
        if record.hasError && !isCaller { fields["error"] = .bool(true) }
        if let version = record.version { fields["version"] = .string(version) }
        if let author = record.author { fields["author"] = .string(author) }
        if let icon = record.icon { fields["icon"] = .string(icon) }
        if let description = record.description { fields["description"] = .string(description) }
        return .object(fields)
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// Puts the registry operations in front of the application's provider.
final class AyuPluginRegistryHostProvider: AyuPluginHostProvider, AyuPluginDialogHost, @unchecked Sendable {
    private let base: AyuPluginHostProvider
    private let registry: AyuPluginRegistryBridge

    init(base: AyuPluginHostProvider, registry: AyuPluginRegistryBridge) { self.base = base; self.registry = registry }

    var capabilities: [String] { self.base.capabilities + self.registry.capabilities }
    func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        try self.provider(operation).call(pluginID: pluginID, operation: operation, arguments: arguments)
    }
    func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        try self.provider(operation).prepareCall(pluginID: pluginID, operation: operation, arguments: arguments, context: context)
    }
    func detach(pluginID: String) { self.registry.detach(pluginID: pluginID); self.base.detach(pluginID: pluginID) }

    func reserveDialogToken(_ token: String, pluginID: String) throws {
        try self.dialogHost().reserveDialogToken(token, pluginID: pluginID)
    }
    @MainActor func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
        try self.dialogHost().presentBridgeDialog(controller, token: token, pluginID: pluginID)
    }
    func dismissBridgeDialog(token: String, pluginID: String) {
        (self.base as? AyuPluginDialogHost)?.dismissBridgeDialog(token: token, pluginID: pluginID)
    }

    private func provider(_ operation: String) -> AyuPluginHostProvider {
        self.registry.capabilities.contains(operation) ? self.registry : self.base
    }
    private func dialogHost() throws -> AyuPluginDialogHost {
        guard let host = self.base as? AyuPluginDialogHost else { throw AyuBridgeFailure.unsupported("dialog host") }
        return host
    }
}

extension AyuPluginRegistryRecord {
    init(_ plugin: AyuInstalledPlugin) {
        func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        self.init(id: plugin.id, name: plugin.name, version: plugin.version == AyuPluginService.missingVersion ? nil : plugin.version,
                  description: text(plugin.description), author: text(plugin.author), icon: text(plugin.icon),
                  isEnabled: plugin.isEnabled, isBusy: plugin.isBusy, hasError: plugin.error != nil && !plugin.isEnabled)
    }
}

extension AyuPluginService {
    public func handleManagerCommand(_ text: String, insert: (String) -> Void) -> Bool {
        let key = "ayu.plugin.runtime.qmrrchh_plugins_manager"
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: key), text.hasPrefix(".p") else { return false }
        let parts = text.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard let command = parts.first?.lowercased() else { return false }
        switch command {
        case ".plist":
            let limit = [5, 10, 15, 20, 30, 40, 50][max(0, min(6, defaults.integer(forKey: key + ".max_plugins_count")))]
            let rows = self.plugins.prefix(limit).map { plugin in
                let state = defaults.bool(forKey: key + ".plist_plugin_state") ? (plugin.isEnabled ? "● " : "○ ") : ""
                let suffix = defaults.bool(forKey: key + ".plist_plugin_id") ? " [\(plugin.id)]" : ""
                return state + plugin.name + suffix
            }
            insert(String(rows.joined(separator: "\n").prefix(4000)))
        case ".phelp": insert(".plist — список плагинов\n.pdl, .pdle — выбрать файл для установки\n.pen ID — включить\n.pdis ID — выключить\n.pdel ID — удалить")
        case ".pen", ".pdis", ".pdel", ".pdl", ".pdle":
            guard let presenter = Self.settingsPresenter() else { return true }
            let argument = parts.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let manager = AyuPluginManagerViewController(service: self)
            insert("")
            presenter.present(AyuPluginScreenNavigationController(rootViewController: manager), animated: true) {
                manager.runPluginCommand(command, argument: argument)
            }
        default: return false
        }
        return true
    }
    func registryScreens() -> AyuPluginRegistryBridge.Screens {
        AyuPluginRegistryBridge.Screens(
            canOpenSettings: { Self.settingsPresenter() != nil },
            openSettings: { [weak self] pluginID, linkAlias in self?.openSettings(pluginID: pluginID, linkAlias: linkAlias) },
            reloadSettings: { [weak self] pluginID in self?.reloadSettings(pluginID: pluginID) },
            openManager: { [weak self] in self?.openManager() },
            openInstall: { [weak self] file in self?.openInstall(file) })
    }

    /// The plugin manager's top screen while it is visible, otherwise the application's visible
    /// controller. Both are the explicit presenters the application registered.
    static func settingsPresenter() -> UIViewController? {
        for source in [AyuNativePluginRuntime.shared.feedbackPresenter, AyuNativePluginRuntime.shared.presenter] {
            if let controller = source?(), controller.viewIfLoaded?.window != nil, controller.presentedViewController == nil { return controller }
        }
        return nil
    }

    /// The plugin list: the one already in the visible stack of plugin screens, else a new one over the application.
    public func openManager(focusSearch: Bool = false, from source: UIViewController? = nil) {
        guard let presenter = source ?? Self.settingsPresenter(), presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
        if let navigation = presenter.navigationController, let manager = navigation.viewControllers.compactMap({ $0 as? AyuPluginManagerViewController }).last {
            if focusSearch { manager.requestSearchFocus() }
            if navigation.topViewController !== manager {
                navigation.popToViewController(manager, animated: true)
            }
            return
        }
        let manager = AyuPluginManagerViewController(service: self)
        if focusSearch { manager.requestSearchFocus() }
        if let navigation = presenter.navigationController, navigation.viewControllers.contains(where: {
            $0 is AyuPluginDetailViewController || $0 is AyuPluginSettingsViewController
        }) {
            navigation.pushViewController(manager, animated: true)
            return
        }
        let navigation = AyuPluginScreenNavigationController(rootViewController: manager)
        navigation.overrideUserInterfaceStyle = presenter.overrideUserInterfaceStyle
        presenter.present(navigation, animated: true)
    }

    /// The import screen of a plugin file, the one a `.plugin` attachment opens: it only inspects the file, and
    /// Install, with the consent that follows it, is the user's own step there.
    func openInstall(_ file: URL) {
        guard let presenter = Self.settingsPresenter() else { return }
        let detail = AyuPluginDetailViewController(sourceURL: file, service: self)
        if let navigation = presenter.navigationController, navigation.viewControllers.contains(where: {
            $0 is AyuPluginManagerViewController || $0 is AyuPluginDetailViewController || $0 is AyuPluginSettingsViewController
        }) {
            navigation.pushViewController(detail, animated: true)
        } else {
            let navigation = AyuPluginScreenNavigationController(rootViewController: detail)
            navigation.overrideUserInterfaceStyle = presenter.overrideUserInterfaceStyle
            presenter.present(navigation, animated: true)
        }
    }

    /// The screen appears without its rows; they are serialized afterwards, as for a screen the user opens.
    public func presentQuickSettings(from presenter: UIViewController, inChat: Bool) {
        let key = "ayu.plugin.runtime.quick_settings_menu"
        guard UserDefaults.standard.bool(forKey: key) else { return }
        Task { @MainActor [weak presenter] in
            let list = UIAlertController(title: "Быстрые настройки", message: nil, preferredStyle: .actionSheet)
            let showDisabled = UserDefaults.standard.bool(forKey: key + ".show_disabled_plugins")
            let showAll = UserDefaults.standard.bool(forKey: key + ".show_plugins_without_settings")
            let action = inChat ? UserDefaults.standard.integer(forKey: key + ".chat_menu_action") : 0
            for plugin in self.plugins.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                guard !plugin.isBusy, plugin.isEnabled || showDisabled else { continue }
                if plugin.isEnabled && !showAll && action != 1 {
                    guard let rows = try? await self.settings(plugin.id), !rows.isEmpty else { continue }
                }
                list.addAction(UIAlertAction(title: plugin.name + (plugin.isEnabled ? "" : " · выкл."), style: .default) { [weak presenter] _ in
                    guard let presenter, UserDefaults.standard.bool(forKey: key) else { return }
                    let manager = AyuPluginManagerViewController(service: self)
                    @MainActor func show(_ page: UIViewController) {
                        let nav = AyuPluginScreenNavigationController(rootViewController: page)
                        presenter.present(nav, animated: true)
                    }
                    @MainActor func toggle() {
                        let nav = AyuPluginScreenNavigationController(rootViewController: manager)
                        presenter.present(nav, animated: true) { manager.toggleFromQuickSettings(plugin.id) }
                    }
                    if action == 1 { toggle() }
                    else if action == 2 {
                        let menu = UIAlertController(title: plugin.name, message: plugin.description, preferredStyle: .alert)
                        if plugin.isEnabled { menu.addAction(UIAlertAction(title: "Настройки", style: .default) { _ in show(AyuPluginSettingsViewController(service: self, plugin: plugin)) }) }
                        menu.addAction(UIAlertAction(title: plugin.isEnabled ? "Выключить" : "Включить", style: .default) { _ in toggle() })
                        menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                        presenter.present(menu, animated: true)
                    } else if plugin.isEnabled { show(AyuPluginSettingsViewController(service: self, plugin: plugin)) }
                    else { show(manager) }
                })
            }
            guard let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil, UserDefaults.standard.bool(forKey: key) else { return }
            if list.actions.isEmpty { list.message = "Нет доступных настроек" }
            list.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
            list.popoverPresentationController?.sourceView = presenter.view
            list.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.safeAreaInsets.top, width: 1, height: 1)
            presenter.present(list, animated: true)
        }
    }

    public func openSettings(pluginID: String, linkAlias: [String] = [], from source: UIViewController? = nil) {
        guard let plugin = self.plugins.first(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy }),
              let presenter = source ?? Self.settingsPresenter(), presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil else { return }
        let controller = AyuPluginSettingsViewController(service: self, plugin: plugin, linkAlias: linkAlias)
        // Only a stack of plugin screens is a UIKit stack; the application's own navigation is not.
        if let navigation = presenter.navigationController, navigation.viewControllers.contains(where: {
            $0 is AyuPluginManagerViewController || $0 is AyuPluginDetailViewController || $0 is AyuPluginSettingsViewController
        }) {
            navigation.pushViewController(controller, animated: true)
        } else {
            let navigation = AyuPluginScreenNavigationController(rootViewController: controller)
            navigation.overrideUserInterfaceStyle = presenter.overrideUserInterfaceStyle
            presenter.present(navigation, animated: true)
        }
    }
}

extension AyuPluginRegistryHostProvider: AyuPluginOverlayHost {
    @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { (self.base as? AyuPluginOverlayHost)?.bridgeOverlayParent(pluginID: pluginID) }
}

extension AyuPluginRegistryHostProvider: AyuPluginWindowSnapshotHost {
    var bridgeWindowSnapshotAvailable: Bool { (self.base as? AyuPluginWindowSnapshotHost)?.bridgeWindowSnapshotAvailable == true }
    @MainActor func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage {
        guard let base = self.base as? AyuPluginWindowSnapshotHost else { throw AyuBridgeFailure.unsupported("window.snapshot") }
        return try base.bridgeWindowSnapshot(pluginID: pluginID, source: source, size: size)
    }
}
