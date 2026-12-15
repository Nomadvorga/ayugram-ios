#if targetEnvironment(simulator)
import Foundation
import UIKit
import AyuPluginBridge
import AyuPluginTelegramAdapter

@MainActor enum AyuSimulatorProbe {
    private static let fixture = """
    __id__ = 'ayu_ci_probe'
    __name__ = 'Simulator hook probe'
    __version__ = '1.0'
    from base_plugin import BasePlugin, HookResult, HookStrategy
    from ui.settings import Input, Text
    class Probe(BasePlugin):
        def create_settings(self):
            return [Text(text='Nested', create_sub_fragment=self.page)]
        def page(self):
            return [Input(key='label', text='Label', default='')]
        def on_plugin_load(self):
            self.add_on_send_message_hook(priority=10)
        def on_send_message_hook(self, account, params):
            if params.message == 'stop':
                return HookResult(strategy=HookStrategy.CANCEL)
            params.message = params.message.upper()
            return HookResult(strategy=HookStrategy.MODIFY, params=params)
    """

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
                    "media": ayuMediaBehaviorProbe(),
                    "appearance": ayuAppearanceBehaviorProbe()
                ]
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
                    try await service.disable("ayu_ci_probe")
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
                window.rootViewController = UINavigationController(rootViewController: controller)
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
            }
            try save("done")
        } catch {
            report["error"] = (error as? AyuPluginService.Failure)?.localizedDescription ?? "probe failed"
            try? save("failed")
        }
    }
}
#endif
