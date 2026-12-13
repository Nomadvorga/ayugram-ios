#if targetEnvironment(simulator)
import Foundation
import AyuPluginBridge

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
                var message = AyuPluginTelegramHookedMessage(peer: 123)
                message.message = text
                bridge.interceptSendMessage(account: 0, message: message) { decision in
                    switch decision {
                    case let .send(result, _): continuation.resume(returning: (result.message, false))
                    case .cancel: continuation.resume(returning: (nil, true))
                    }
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
            try save("done")
        } catch {
            report["error"] = (error as? AyuPluginService.Failure)?.localizedDescription ?? "probe failed"
            try? save("failed")
        }
    }
}
#endif
