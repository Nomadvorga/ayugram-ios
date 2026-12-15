#if targetEnvironment(simulator)
import Foundation

@MainActor public enum AyuSpecialAdapterProbe {
    public static func run() -> [[String: String]] {
        let suite = "ayu.special.probe." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return [] }
        defer { defaults.removePersistentDomain(forName: suite) }
        let features = Set(AyuFeatureCatalog.plugins.map(\.sha256))
        var results: [[String: String]] = []
        for item in AyuNativePluginCatalog.plugins where !features.contains(item.sha256) {
            let adapter = item.make(defaults, AyuNativePluginReporter { _ in })
            let replacement = item.make(defaults, AyuNativePluginReporter { _ in })
            let passed = (try? check(adapter, replacement: replacement)) == true
            results.append(["id": item.id, "sha256": item.sha256, "result": passed ? "passed" : "failed"])
        }
        let snow = AyuAtmosphericPluginAdapter(defaults: defaults)
        let passed = (try? checkSnow(snow)) == true
        results.append(["id": AyuAtmosphericPluginAdapter.pluginID, "sha256": AyuAtmosphericPluginAdapter.sourceSHA256,
                        "result": passed ? "passed" : "failed"])
        return results
    }

    private static func check(_ adapter: AyuNativePluginAdapter, replacement: AyuNativePluginAdapter) throws -> Bool {
        defer { adapter.disable() }
        try adapter.enable()
        let rows = try adapter.boundSettings()
        guard !rows.isEmpty, rows.allSatisfy({ adapter.owns($0) && !replacement.owns($0) }) else { return false }
        switch adapter {
        case let pull as AyuPullNextChatAdapter:
            guard pull.policy(forSourceKind: .privateChat) == nil,
                  pull.policy(forSourceKind: .group)?.targetKinds == ["group"],
                  let mode = rows.first(where: { $0.key == "target_mode" }) else { return false }
            try pull.set(mode, value: .integer(1))
            return pull.policy(forSourceKind: .group)?.targetKinds == ["channel"]
        case let cards as AyuPremiumDialogCardsAdapter:
            return try cards.probeStyle()
        case let privacy as AyuScreenshotPrivacyAdapter:
            return try privacy.probeCaptureMode()
        case is AyuBallAdapter:
            return AyuBallViewController.probeTilt()
        case is AyuSandBoxAdapter:
            let source = "GAME_HTML = \"\"\"<!DOCTYPE html><html>__GW__:__SP__</html>\"\"\""
            return AyuSandBoxAdapter.gameHTML(from: source) == "<!DOCTYPE html><html>150:1</html>"
                && AyuSandBoxAdapter.gameHTML(from: source + source) == nil
        default:
            return false
        }
    }

    private static func checkSnow(_ snow: AyuAtmosphericPluginAdapter) throws -> Bool {
        defer { snow.disable() }
        try snow.enable()
        guard let row = try snow.settings().first(where: { $0.type == "Switch" }),
              case let .bool(value) = row.value else { return false }
        try snow.set(row, value: .bool(!value))
        snow.disable()
        try snow.enable()
        guard try snow.settings().first(where: { $0.key == row.key })?.value == .bool(!value) else { return false }
        do {
            try snow.set(row, value: .bool(value))
            return false
        } catch AyuPluginService.Failure.inactive {
            return true
        }
    }
}
#endif
