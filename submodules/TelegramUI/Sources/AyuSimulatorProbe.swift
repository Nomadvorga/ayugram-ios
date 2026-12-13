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
    class Probe(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook(priority=10)
        def on_send_message_hook(self, account, params):
            if params.message == 'stop':
                return HookResult(strategy=HookStrategy.CANCEL)
            params.message = params.message.upper()
            return HookResult(strategy=HookStrategy.MODIFY, params=params)
    """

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
                } catch { report["hookError"] = (error as? AyuPluginService.Failure)?.localizedDescription ?? "fixture failed" }
                if service.plugins.contains(where: { $0.id == "ayu_ci_probe" }) { try await service.delete("ayu_ci_probe") }
                try save("batch")
                let urls = try manager.contentsOfDirectory(at: dir.appendingPathComponent("corpus"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                let summary = try await service.importBatch(from: urls)
                report["batch"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary))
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
                let controller = AyuPluginManagerViewController(service: service)
                window.rootViewController = UINavigationController(rootViewController: controller)
                window.windowLevel = .alert + 1
                window.overrideUserInterfaceStyle = .light
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                try save("manager")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let table = controller.tableView!
                let start = table.contentOffset
                table.setContentOffset(CGPoint(x: start.x, y: start.y + 400), animated: true)
                try await Task.sleep(nanoseconds: 1_000_000_000)
                report["scrolled"] = table.contentOffset.y > start.y + 350
                window.overrideUserInterfaceStyle = .dark
                try await Task.sleep(nanoseconds: 800_000_000)
                table.setContentOffset(start, animated: true)
                try await Task.sleep(nanoseconds: 1_000_000_000)
                report["returned"] = abs(table.contentOffset.y - start.y) < 2
            }
            try save("done")
        } catch {
            report["error"] = (error as? AyuPluginService.Failure)?.localizedDescription ?? "probe failed"
            try? save("failed")
        }
    }
}
#endif
