#if targetEnvironment(simulator)
import Foundation
import UIKit
import AsyncDisplayKit
import Display
import NavigationBarNode
import ChatAvatarNavigationNode
import MoreHeaderButton
import MediaPickerUI
import ChatListUI
import ChatEntityKeyboardInputNode
import AccountContext
import AyuPluginBridge
import AyuPluginTelegramAdapter

@MainActor enum AyuSimulatorProbe {
    private final class HeaderCompletion {
        private var continuation: CheckedContinuation<Bool, Never>?

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func finish(_ settled: Bool) {
            guard let continuation = self.continuation else { return }
            self.continuation = nil
            continuation.resume(returning: settled)
        }
    }

    private static func chatHeader(window: UIWindow, width: CGFloat, dark: Bool) async throws -> [String: Any] {
        let page = UIViewController()
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = page
        page.view.backgroundColor = .systemGroupedBackground
        window.layoutIfNeeded()
        let ink: UIColor = dark ? .white : .black
        let theme = NavigationBarTheme(overallDarkAppearance: dark, buttonColor: ink, disabledButtonColor: .gray,
            primaryTextColor: ink, badgeBackgroundColor: .systemBlue, badgeTextColor: .white,
            accentButtonColor: .systemBlue, accentDisabledButtonColor: .gray, accentForegroundColor: .white)
        let bar = NavigationBarNode(presentationData: NavigationBarPresentationData(theme: theme,
            strings: NavigationBarStrings(back: "Назад", close: "Закрыть", more: "Ещё")))
        let title = UILabel()
        title.text = "Обсуждение обновлений и настроек приложения"
        title.textColor = ink
        title.font = .boldSystemFont(ofSize: 17)
        title.textAlignment = .center
        title.lineBreakMode = .byTruncatingTail
        let item = UINavigationItem()
        item.titleView = title
        let avatarNode = ChatAvatarNavigationNode()
        avatarNode.contextActionIsEnabled = true
        let diameter: CGFloat = width == 320 ? (dark ? 40 : 10) : (dark ? 30 : 38)
        avatarNode.updateAvatarDiameter(diameter)
        avatarNode.avatarNode.backgroundColor = .systemBlue
        avatarNode.avatarNode.cornerRadius = diameter / 2
        let moreNode = MoreHeaderButton(color: ink)
        moreNode.isUserInteractionEnabled = true
        moreNode.setContent(.more(MoreHeaderButton.optionsCircleImage(color: ink)))
        let avatar = UIBarButtonItem(customDisplayNode: avatarNode)!
        let more = UIBarButtonItem(customDisplayNode: moreNode)!
        more.accessibilityLabel = "Ещё"
        let cancel = UIBarButtonItem(title: "Отмена", style: .plain, target: nil, action: nil)
        let buttons = ayuChatHeaderItems([avatar], avatar: avatar, more: more, searching: false, selecting: false)
        item.setRightBarButtonItems(buttons, animated: false)
        bar.previousItem = .item(UINavigationItem(title: "Чаты"))
        bar.item = item
        let size = CGSize(width: width, height: 64)
        bar.frame = CGRect(origin: CGPoint(x: floor((window.bounds.width - width) / 2), y: window.safeAreaInsets.top + 12), size: size)
        page.view.addSubview(bar.view)
        // Show the message avatar in its fixed column, independently of navigation transitions.
        let column = UIView(frame: CGRect(x: bar.frame.minX + 7, y: bar.frame.maxY + 30, width: 34, height: 34))
        page.view.addSubview(column)
        let messageAvatar = UIView()
        messageAvatar.backgroundColor = .systemBlue
        let marker = UIView()
        marker.backgroundColor = .systemGreen
        marker.layer.borderColor = page.view.backgroundColor?.resolvedColor(with: page.traitCollection).cgColor
        marker.layer.borderWidth = 1
        column.addSubview(messageAvatar)
        messageAvatar.addSubview(marker)
        let body = UILabel(frame: CGRect(x: column.frame.maxX + 10, y: column.frame.minY, width: width - 68, height: 34))
        body.text = "Проверка мини-аватара"
        body.textColor = ink
        page.view.addSubview(body)
        func updateMessageAvatar(_ offset: Int) {
            messageAvatar.frame = AyuProfileTools.messageAvatarFrame(side: 34, size: 16, x: offset, y: -offset)
            messageAvatar.layer.cornerRadius = messageAvatar.bounds.width / 2
            marker.frame = AyuProfileTools.onlineMarkerFrame(diameter: messageAvatar.bounds.width)
            marker.layer.cornerRadius = marker.bounds.width / 2
        }
        updateMessageAvatar(-48)
        bar.updateLayout(size: size, defaultHeight: 60, additionalTopHeight: 0, additionalContentHeight: 0,
            additionalBackgroundHeight: 0, leftInset: 0, rightInset: 0, appearsHidden: false, transition: .immediate)

        func snapshot(_ items: [UIBarButtonItem]) -> [String: Any] {
            bar.view.layoutIfNeeded()
            func rect(_ frame: CGRect) -> [CGFloat] { [frame.minX, frame.minY, frame.width, frame.height] }
            var frames = [rect(bar.backButtonFrame(in: bar.view) ?? .zero), rect(title.convert(title.bounds, to: bar.view))]
            var hits = [Bool]()
            for button in items {
                guard let view = bar.rightButtonView(for: button) else { continue }
                let frame = view.convert(view.bounds, to: bar.view)
                frames.append(rect(frame))
                for x in [frame.minX + 1, frame.midX, frame.maxX - 1] {
                    let hit = bar.view.hitTest(CGPoint(x: x, y: frame.midY), with: nil)
                    hits.append(hit?.isDescendant(of: view) == true)
                }
            }
            let allButtons: [UIBarButtonItem] = [avatar, more, cancel]
            let hidden = allButtons.filter { candidate in !items.contains(where: { $0 === candidate }) }
            let visible = !title.isHidden && title.window === window && title.intrinsicContentSize.width > title.bounds.width
            let image = avatarNode.avatarNode.view
            let picture = items.contains(where: { $0 === avatar }) ? rect(image.convert(image.bounds, to: bar.view)) : []
            return ["frames": frames, "hits": hits, "truncated": visible, "settled": true,
                "avatar": picture,
                "removed": hidden.allSatisfy { bar.rightButtonView(for: $0) == nil }]
        }
        func settledSnapshot(_ items: [UIBarButtonItem], minimumDelay: UInt64) async throws -> [String: Any] {
            // Keep the visual hold, then wait for the actual glass springs rather than measuring
            // their residual scale at a fixed deadline. A stuck animation fails the fixture.
            try await Task.sleep(nanoseconds: minimumDelay)
            let settled = await withCheckedContinuation { continuation in
                let completion = HeaderCompletion(continuation)
                bar.afterInPlaceAnimations { completion.finish(true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak completion] in
                    completion?.finish(false)
                }
            }
            guard settled else { throw AyuPluginService.Failure.protocolError }
            try Task.checkCancellation()
            return snapshot(items)
        }
        let before = try await settledSnapshot([avatar, more], minimumDelay: 650_000_000)
        updateMessageAvatar(48)
        item.setRightBarButtonItems(ayuChatHeaderItems([cancel], avatar: avatar, more: more, searching: false, selecting: true), animated: true)
        bar.view.layoutIfNeeded()
        let selection = try await settledSnapshot([cancel], minimumDelay: 800_000_000)
        updateMessageAvatar(-48)
        item.setRightBarButtonItems(buttons, animated: true)
        bar.view.layoutIfNeeded()
        let after = try await settledSnapshot([avatar, more], minimumDelay: 800_000_000)
        return ["width": width, "dark": dark, "before": before, "selection": selection, "after": after]
    }

    private static let fixture = """
    __id__ = 'ayu_ci_probe'
    __name__ = 'Simulator hook probe'
    __version__ = '1.0'
    from base_plugin import BasePlugin, HookResult, HookStrategy, MenuItemData, MenuItemType
    from ui.settings import Input, Switch, Text
    class Probe(BasePlugin):
        active = False
        def toggle(self, view, checked):
            assert view is None and type(checked) is bool
            self.active = checked
        def create_settings(self):
            return [Text(text='Nested', create_sub_fragment=self.page),
                    Switch(text='Live', get_value=lambda: self.active, on_change=self.toggle),
                    Switch(text='Mirror', get_value=lambda: self.active)]
        def page(self):
            return [Input(key='label', text='Label', default='')]
        def on_plugin_load(self):
            self.add_on_send_message_hook(priority=10)
            self.add_menu_item(MenuItemData(MenuItemType.CHAT_ACTION_MENU, 'Second', self.unexpected, item_id='second', priority=-1))
            self.add_menu_item(MenuItemData(MenuItemType.CHAT_ACTION_MENU, 'Hidden', self.unexpected, item_id='hidden', condition=lambda ctx: False))
            self.add_menu_item(MenuItemData(MenuItemType.CHAT_ACTION_MENU, 'Chat', self.chat_tap, item_id='chat', priority=9, condition='user != null && user.id == 77'))
            self.add_menu_item(MenuItemData(MenuItemType.PROFILE_ACTION_MENU, 'Profile', self.unexpected, item_id='profile', on_long_click=self.profile_hold))
        def unexpected(self, ctx):
            self.set_setting('unexpected', True)
        def chat_tap(self, ctx):
            self.set_setting('chatTap', [ctx['account'], ctx['dialog_id'], ctx['userId']])
        def profile_hold(self, ctx):
            self.set_setting('profileHold', [ctx['account'], ctx['dialog_id'], ctx['userId']])
        def on_send_message_hook(self, account, params):
            if params.message == 'stop':
                return HookResult(strategy=HookStrategy.CANCEL)
            params.message = params.message.upper()
            return HookResult(strategy=HookStrategy.MODIFY, params=params)
    """

    private static func checkDynamicSwitch(_ service: AyuPluginService) async throws -> Bool {
        let id = "ayu_ci_probe"
        let root = try await service.settings(id)
        guard root.count == 3, root[1].key == nil, root[1].value == .bool(false), root[2].value == .bool(false) else { return false }
        do {
            try await service.set(root[2], value: .bool(true), pluginID: id)
            return false
        } catch AyuPluginService.Failure.operation("SETTING_DISABLED") {}
        try await service.set(root[1], value: .bool(true), pluginID: id)
        let changed = try await service.settings(id)
        return changed.count == 3 && changed[1].value == .bool(true) && changed[2].value == .bool(true)
    }

    private static func checkSettingsRestart(_ service: AyuPluginService) async throws -> Bool {
        let id = "ayu_ci_probe"
        func openPage() async throws -> (String, AyuPluginSetting) {
            let root = try await service.settings(id)
            guard let callback = root.first?.descriptor["create_sub_fragment"]["$callback"].string,
                  let row = try await service.subpage(pluginID: id, callbackID: callback).first,
                  row.key == "label" else { throw AyuPluginService.Failure.protocolError }
            return (callback, row)
        }
        try await service.enable(id)
        let (callback, old) = try await openPage()
        try await service.set(old, value: .string("Привет 👋"), pluginID: id)
        try await service.disable(id)
        try await service.enable(id)
        do {
            try await service.set(old, value: .string("stale"), pluginID: id)
            return false
        } catch AyuPluginService.Failure.operation("STALE_SETTING") {}
        do {
            _ = try await service.subpage(pluginID: id, callbackID: callback)
            return false
        } catch AyuPluginService.Failure.operation("STALE_SETTING") {}
        let (_, fresh) = try await openPage()
        guard fresh.value == .string("Привет 👋") else { return false }
        try await service.set(fresh, value: .string("updated"), pluginID: id)
        let (_, checked) = try await openPage()
        try await service.disable(id)
        return checked.value == .string("updated")
    }

    // Run before importing the corpus, on the fresh CI simulator only. Each owner
    // writes to the same key so lost isolation is visible at every checkpoint.
    private static func loadProbe(_ service: AyuPluginService, file: URL) async throws -> [[String: Int]] {
        guard service.plugins.isEmpty else { throw AyuPluginService.Failure.busy }
        var samples: [[String: Int]] = []
        var owners: [String] = []
        defer { try? FileManager.default.removeItem(at: file) }
        for count in [10, 50, 100, 192] {
            let start = ProcessInfo.processInfo.systemUptime
            while owners.count < count {
                let id = "ayu_ci_load_\(owners.count)"
                let source = """
                __id__ = '\(id)'
                __name__ = 'Synthetic load test'
                __version__ = '1.0'
                from base_plugin import BasePlugin
                from ui.settings import Input
                class Probe(BasePlugin):
                    def on_plugin_load(self):
                        self.set_setting('owner', __id__)
                    def create_settings(self):
                        return [Input(key='owner', text='Owner', default='')]
                """
                try source.write(to: file, atomically: true, encoding: .utf8)
                try await service.importPlugin(from: file)
                try await service.enable(id)
                owners.append(id)
            }
            let loaded = ProcessInfo.processInfo.systemUptime
            let active = service.plugins.filter(\.isEnabled).map(\.id)
            guard Set(active) == Set(owners) else { throw AyuPluginService.Failure.identity }
            for id in owners {
                let rows = try await service.settings(id)
                guard rows.count == 1, rows[0].key == "owner", rows[0].value == .string(id) else {
                    throw AyuPluginService.Failure.protocolError
                }
            }
            let checked = ProcessInfo.processInfo.systemUptime
            samples.append(["active": active.count, "verified": owners.count,
                            "addMs": Int((loaded - start) * 1000), "readMs": Int((checked - loaded) * 1000)])
        }
        for id in owners.reversed() { try await service.delete(id) }
        guard service.plugins.isEmpty else { throw AyuPluginService.Failure.busy }
        return samples
    }

    static func run() async {
        let manager = FileManager.default
        let dir = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let service = AyuPluginService.shared
        let bridge = AyuPluginTelegramBridge.shared
        var report: [String: Any] = [:]
        func save(_ phase: String) throws {
            report["phase"] = phase
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: dir.appendingPathComponent("probe.json"), options: .atomic)
        }
        func send(_ text: String) async -> (String?, Bool) {
            await withCheckedContinuation { continuation in
                AyuPluginTelegramAdapter.shared.probeSendHooks(text) { result, cancelled in
                    continuation.resume(returning: (result, cancelled))
                }
            }
        }
        do {
            if CommandLine.arguments.contains("--ayu-qr-preview") {
                let window: UIWindow
                if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                    window = UIWindow(windowScene: scene)
                } else {
                    window = UIWindow(frame: UIScreen.main.bounds)
                }
                window.rootViewController = UIViewController()
                window.windowLevel = .alert + 1
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                try save("qrSheet")
                report["qrSheets"] = try await AyuBridgeQRCodeProbe.preview(window: window)
                try save("done")
                return
            }
            try save("prepare")
            try await service.prepare()
            if !ProcessInfo.processInfo.arguments.contains("--ayu-restore") {
                guard service.plugins.isEmpty else { throw AyuPluginService.Failure.busy }
                try save("composer")
                report["composer"] = ayuComposerProbe()
                try save("behavior")
                report["behavior"] = [
                    "commands": ayuCommandBehaviorProbe(),
                    "history": ayuHistoryBehaviorProbe(),
                    "messages": ayuMessageBehaviorProbe(),
                    "media": await ayuMediaBehaviorProbe(),
                    "appearance": ayuAppearanceBehaviorProbe().merging(["shareui_bettersearch": AyuPluginManagerViewController.betterSearchProbe()]) { _, value in value }
                ]
                try save("localScan")
                report["localScan"] = await ayuScanLoadProbe()
                try save("specialAdapters")
                report["specialAdapters"] = AyuSpecialAdapterProbe.run()
                let file = dir.appendingPathComponent("probe.plugin")
                try fixture.write(to: file, atomically: true, encoding: .utf8)
                try save("hookImport")
                do {
                    try await service.importPlugin(from: file)
                    try save("hookEnable")
                    try await service.enable("ayu_ci_probe")
                    report["legacyRegistered"] = service.hasSendHooks
                    report["registered"] = bridge.hasSendMessageHooks
                    try save("hookDispatch")
                    let edit = await send("hello")
                    report["editResult"] = edit.0 ?? "<nil>"
                    report["modify"] = edit.0 == "HELLO" && !edit.1
                    let cancel = await send("stop")
                    report["stopResult"] = cancel.0 ?? "<nil>"
                    report["cancel"] = cancel.1
                    try save("dynamicSwitch")
                    report["dynamicSwitch"] = try await checkDynamicSwitch(service)
                    try save("actionMenus")
                    var menuChecks = await AyuActionMenuProbe.run()
                    try await service.disable("ayu_ci_probe")
                    menuChecks["unloaded"] = AyuActionMenuProbe.unloaded
                    report["actionMenus"] = menuChecks
                    let disabled = await send("hello")
                    report["legacyAfterDisable"] = service.hasSendHooks
                    report["registeredAfterDisable"] = bridge.hasSendMessageHooks
                    report["unload"] = disabled.0 == "hello" && !disabled.1 && !service.hasSendHooks && !bridge.hasSendMessageHooks
                    try save("settingsRestart")
                    report["settingsRestart"] = try await checkSettingsRestart(service)
                } catch { report["hookError"] = (error as? AyuPluginService.Failure)?.localizedDescription ?? "fixture failed" }
                if service.plugins.contains(where: { $0.id == "ayu_ci_probe" }) { try await service.delete("ayu_ci_probe") }
                try save("loadProbe")
                report["loadSamples"] = try await loadProbe(service, file: file)
                try save("batch")
                let urls = try manager.contentsOfDirectory(at: dir.appendingPathComponent("corpus"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                let summary = try await service.importBatch(from: urls)
                report["batch"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary))
                try save("nativeSettings")
                report["featureProbes"] = await AyuFeatureProbe.run()
            }
            report["ids"] = service.plugins.map(\.id).sorted()
            report["blocked"] = service.plugins.filter { !$0.blockers.isEmpty }.map(\.id).sorted()
            report["native"] = service.plugins.filter { $0.nativeAdapter != nil }.map(\.id).sorted()
            report["active"] = service.plugins.filter { $0.isEnabled }.count
            if CommandLine.arguments.contains("--ayu-manager-preview") {
                let window: UIWindow
                if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                    window = UIWindow(windowScene: scene)
                } else {
                    window = UIWindow(frame: UIScreen.main.bounds)
                }
                let suite = "ayu.manager.preview." + UUID().uuidString
                guard let defaults = UserDefaults(suiteName: suite) else { throw AyuPluginService.Failure.storage }
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(true, forKey: AyuPluginManagerViewController.engineKey)
                let controller = AyuPluginManagerViewController(service: service, defaults: defaults)
                window.rootViewController = AyuPluginScreenNavigationController(rootViewController: controller)
                window.windowLevel = .alert + 1
                window.overrideUserInterfaceStyle = .light
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                try save("manager")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let table = controller.tableView!
                func cards() throws -> [IndexPath] {
                    table.layoutIfNeeded()
                    let paths = (table.indexPathsForVisibleRows ?? []).filter { $0.section == 1 || $0.section == 2 }.sorted()
                    guard !paths.isEmpty, !service.plugins.contains(where: { $0.isEnabled }),
                          table.numberOfRows(inSection: 1) + table.numberOfRows(inSection: 2) == service.plugins.count else {
                        throw AyuPluginService.Failure.protocolError
                    }
                    for path in paths {
                        guard let cell = table.cellForRow(at: path) else { throw AyuPluginService.Failure.protocolError }
                        var views = [cell.contentView]
                        var labels = 0
                        while let view = views.popLast() {
                            if view.isHidden || view.alpha == 0 { continue }
                            if let label = view as? UILabel, label.accessibilityIdentifier == "AyuPluginCompatibility",
                               !label.bounds.isEmpty, label.text?.isEmpty == false { labels += 1 }
                            views.append(contentsOf: view.subviews)
                        }
                        guard labels == 1 else { throw AyuPluginService.Failure.protocolError }
                    }
                    return paths
                }
                let initial = try cards()
                let start = table.contentOffset
                table.setContentOffset(CGPoint(x: start.x, y: start.y + 400), animated: true)
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let down = try cards()
                report["scrolled"] = abs(table.contentOffset.y - start.y - 400) < 2 && !Set(down).isSubset(of: Set(initial))
                window.overrideUserInterfaceStyle = .dark
                try await Task.sleep(nanoseconds: 800_000_000)
                let dark = try cards()
                table.setContentOffset(start, animated: true)
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let restored = try cards()
                report["returned"] = abs(table.contentOffset.y - start.y) < 2 && restored == initial
                report["managerCards"] = [initial.count, down.count, dark.count, restored.count]
                try save("chatHeader")
                var headers = [[String: Any]]()
                for width in [CGFloat(320), window.bounds.width] {
                    for isDark in [false, true] {
                        headers.append(try await chatHeader(window: window, width: width, dark: isDark))
                        report["chatHeaders"] = headers
                        try save("chatHeader")
                    }
                }
                try save("todoEditor")
                report["todoEditor"] = try await ayuTodoPreview(window)
                try save("resultGrid")
                report["resultGrid"] = try await AyuResultGrid.preview(window)
                try save("recordingProgress")
                report["recordingProgress"] = try await AyuRecordingProgress.preview(window)
                try save("subtitleOverlay")
                report["subtitleOverlay"] = try await AyuSubtitleOverlay.preview(window)
                try save("pickerPeek")
                let pickerChecks = try await ayuPickerPeekPreview(window)
                report["pickerPeekChecks"] = pickerChecks
                report["pickerPeek"] = !pickerChecks.isEmpty && pickerChecks.values.allSatisfy { $0 }
                try save("inviteReport")
                report["inviteReport"] = try await AyuInviteInfoButton.preview(window)
                try save("pillHeader")
                report["pillHeader"] = try await ayuPillHeaderPreview(window)
                try save("mediaFolders")
                report["mediaFolders"] = try await ayuMediaFoldersKeyboardPreview(window)
            }
            try save("done")
        } catch {
            report["error"] = (error as? AyuPluginService.Failure)?.localizedDescription
                ?? (error as? AyuBridgeQRCodeProbe.Failure)?.rawValue ?? "probe failed"
            try? save("failed")
        }
    }
}
#endif
