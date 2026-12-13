import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `plugins.list` and `plugins.settings` through a native host: validation, ownership, bounds and
/// the main-thread effects, with synthetic records and no interpreter.
@MainActor
final class AyuPluginRegistryBridgeTests: XCTestCase {
    private struct Opened: Equatable { let pluginID: String; let alias: [String] }

    private func host(_ registry: AyuPluginRegistryBridge, base: AyuPluginHostProvider = AyuUnsupportedPluginHostProvider()) -> AyuPluginNativeHost {
        AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuPluginRegistryBridgeTests." + UUID().uuidString)!,
            provider: AyuPluginRegistryHostProvider(base: base, registry: registry), trustedOwner: { "alpha" }, callback: { _, _, _ in })
    }

    private func call(_ host: AyuPluginNativeHost, _ operation: String, owner: String = "alpha", _ arguments: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
        let request = AyuBridgeValue.object(["version": .integer(1), "id": .string("1"), "plugin_id": .string(owner),
            "operation": .string(operation), "arguments": .object(arguments)])
        let text = String(data: try JSONEncoder().encode(request), encoding: .utf8)!
        let response: String = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: host.dispatch(text, owner: owner)) }
        }
        return try JSONDecoder().decode(AyuBridgeValue.self, from: Data(response.utf8))
    }

    private func authorize(_ host: AyuPluginNativeHost, owner: String = "alpha") async throws {
        let result = try await self.call(host, "plugin.authorize", owner: owner, ["metadata": .object(["id": .string(owner)]), "classes": .array([]),
            "requirements": .array([]), "imports": .array([])])
        XCTAssertEqual(result["result"], .bool(true))
    }

    private func settings(_ host: AyuPluginNativeHost, _ action: String, _ pluginID: String, _ rest: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
        var arguments = rest
        arguments["action"] = .string(action); arguments["plugin_id"] = .string(pluginID)
        return try await self.call(host, "plugins.settings", arguments)
    }

    /// Effects are queued on main after the call returned.
    private func settle() async { for _ in 0..<5 { await Task.yield() }; try? await Task.sleep(nanoseconds: 20_000_000) }

    func testListReportsEveryPluginAndTheCallerAsRunning() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        let unauthorized = try await self.call(host, "plugins.list")
        XCTAssertEqual(unauthorized["error"]["code"], .string("UNAUTHORIZED"))
        try await self.authorize(host)
        let capabilities = try await self.call(host, "runtime.capabilities")
        let operations = capabilities["result"]["operations"].array ?? []
        XCTAssertTrue(operations.contains(.string("plugins.list")) && operations.contains(.string("plugins.settings")))

        let empty = try await self.call(host, "plugins.list")
        XCTAssertEqual(empty["result"], .array([]))
        registry.update([
            AyuPluginRegistryRecord(id: "alpha", name: "Alpha", version: "1.2", isBusy: true, hasError: true),
            AyuPluginRegistryRecord(id: "beta", name: "Beta", version: "2.0", description: "About beta", author: "@beta", icon: "pack/3", isEnabled: true),
            AyuPluginRegistryRecord(id: "gamma", name: "Gamma", hasError: true),
        ])
        let listed = try await self.call(host, "plugins.list")
        XCTAssertEqual(listed["result"], .array([
            .object(["id": .string("alpha"), "name": .string("Alpha"), "version": .string("1.2"), "enabled": .bool(true)]),
            .object(["id": .string("beta"), "name": .string("Beta"), "version": .string("2.0"), "description": .string("About beta"),
                     "author": .string("@beta"), "icon": .string("pack/3"), "enabled": .bool(true)]),
            .object(["id": .string("gamma"), "name": .string("Gamma"), "enabled": .bool(false), "error": .bool(true)]),
        ]))
        let withArguments = try await self.call(host, "plugins.list", ["enabled": .bool(true)])
        XCTAssertEqual(withArguments["error"]["code"], .string("INVALID_ARGUMENTS"))
    }

    func testPagedListPreservesMetadataAndLastSettingsTarget() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        let name = String(repeating: "Ж", count: 500)
        let description = String(repeating: "\u{1}Ж\"\n/🌳", count: 256)
        let opened = AyuTestBox<[String]>([])
        registry.bind(.init(canOpenSettings: { true }, openSettings: { id, _ in opened.update { $0.append(id) } }, reloadSettings: { _ in }))
        for count in [514, 1024] {
            registry.update((0..<count).map {
                AyuPluginRegistryRecord(id: "plugin\($0)", name: name, version: "1.0", description: description,
                                        author: "@author", icon: "pack/1", isEnabled: $0 == count - 1)
            })
            var arguments: [String: AyuBridgeValue] = [:]
            var offset = 0
            while offset < count {
                let response = try await self.call(host, "plugins.list", arguments)
                let page = response["result"]
                XCTAssertLessThanOrEqual(try AyuBridgeJSON.encode(page).count, 196_608)
                XCTAssertEqual(page["offset"], .integer(Int64(offset)))
                XCTAssertEqual(page["total"], .integer(Int64(count)))
                let rows = try XCTUnwrap(page["records"].array)
                guard !rows.isEmpty else { return XCTFail("Empty page") }
                for row in rows {
                    XCTAssertEqual(row, .object(["id": .string("plugin\(offset)"), "name": .string(name), "version": .string("1.0"),
                        "description": .string(description), "author": .string("@author"), "icon": .string("pack/1"), "enabled": .bool(offset == count - 1)]))
                    offset += 1
                }
                arguments = ["offset": .integer(Int64(offset)), "revision": page["revision"]]
            }
            XCTAssertEqual(offset, count)
            let openedLast = try await self.settings(host, "open", "plugin\(count - 1)")
            XCTAssertEqual(openedLast["result"], .null)
            await self.settle()
        }
        XCTAssertEqual(opened.value, ["plugin513", "plugin1023"])
    }

    func testListRejectsStaleAndInvalidContinuationsAndOverflow() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        let rows = (0..<50).map { AyuPluginRegistryRecord(id: "p\($0)", name: "P", description: String(repeating: "d", count: 4000)) }
        registry.update(rows)
        let first = try await self.call(host, "plugins.list")
        let revision = first["result"]["revision"]
        for offset in [AyuBridgeValue.integer(0), .integer(-1), .integer(50), .integer(.max), .bool(true)] {
            let bad = try await self.call(host, "plugins.list", ["revision": revision, "offset": offset])
            XCTAssertEqual(bad["error"]["code"], .string("INVALID_ARGUMENTS"))
        }
        registry.update([])
        let stale = try await self.call(host, "plugins.list", ["revision": revision, "offset": .integer(49)])
        XCTAssertEqual(stale["error"]["code"], .string("STALE_REGISTRY"))
        registry.update([AyuPluginRegistryRecord(id: "huge", name: "P", description: String(repeating: "d", count: 196_608))])
        let tooLarge = try await self.call(host, "plugins.list")
        XCTAssertEqual(tooLarge["error"]["code"], .string("RESOURCE_LIMIT"))
        registry.update((0..<1025).map { AyuPluginRegistryRecord(id: "p\($0)", name: "P") })
        let tooMany = try await self.call(host, "plugins.list")
        XCTAssertEqual(tooMany["error"]["code"], .string("RESOURCE_LIMIT"))
    }

    func testReloadIsLimitedToTheCallerAndRunsOnMainAfterTheCall() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        registry.update([AyuPluginRegistryRecord(id: "alpha", name: "Alpha", isEnabled: true), AyuPluginRegistryRecord(id: "beta", name: "Beta", isEnabled: true)])
        let unbound = try await self.settings(host, "reload", "alpha")
        XCTAssertEqual(unbound["error"]["code"], .string("UNSUPPORTED_API"))

        let reloaded = AyuTestBox<[String]>([])
        registry.bind(AyuPluginRegistryBridge.Screens(canOpenSettings: { false }, openSettings: { _, _ in },
            reloadSettings: { id in XCTAssertTrue(Thread.isMainThread); reloaded.update { $0.append(id) } }))
        let own = try await self.settings(host, "reload", "alpha")
        XCTAssertEqual(own["result"], .null)
        await self.settle()
        XCTAssertEqual(reloaded.value, ["alpha"])

        let foreign = try await self.settings(host, "reload", "beta")
        XCTAssertEqual(foreign["error"]["code"], .string("UNSUPPORTED_API"))
        let extra = try await self.settings(host, "reload", "alpha", ["link_alias": .string("row")])
        XCTAssertEqual(extra["error"]["code"], .string("INVALID_ARGUMENTS"))
        for arguments: [String: AyuBridgeValue] in [[:], ["action": .string("reload")], ["plugin_id": .string("alpha")],
                                                    ["action": .string("close"), "plugin_id": .string("alpha")],
                                                    ["action": .string("reload"), "plugin_id": .integer(1)],
                                                    ["action": .string("reload"), "plugin_id": .string("")]] {
            let malformed = try await self.call(host, "plugins.settings", arguments)
            XCTAssertEqual(malformed["error"]["code"], .string("INVALID_ARGUMENTS"), "\(arguments)")
        }
        await self.settle()
        XCTAssertEqual(reloaded.value, ["alpha"], "A rejected call has no effect")
    }

    func testTheManagerActionShowsThePluginListFromAVisibleScreen() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        let unbound = try await self.call(host, "plugins.settings", ["action": .string("manager")])
        XCTAssertEqual(unbound["error"]["code"], .string("UNSUPPORTED_API"))

        let visible = AyuTestBox(false)
        let opened = AyuTestBox(0)
        registry.bind(AyuPluginRegistryBridge.Screens(canOpenSettings: { XCTAssertTrue(Thread.isMainThread); return visible.value },
            openSettings: { _, _ in XCTFail("The list is not a settings screen") }, reloadSettings: { _ in XCTFail("Nothing is reloaded") },
            openManager: { XCTAssertTrue(Thread.isMainThread); opened.update { $0 += 1 } }))
        let hidden = try await self.call(host, "plugins.settings", ["action": .string("manager")])
        XCTAssertEqual(hidden["error"]["code"], .string("SCREEN_UNAVAILABLE"))
        visible.value = true
        let shown = try await self.call(host, "plugins.settings", ["action": .string("manager")])
        XCTAssertEqual(shown["result"], .null)
        await self.settle()
        XCTAssertEqual(opened.value, 1)
        // The list belongs to no plugin: an id with it is a malformed call, and nothing opens.
        let extra = try await self.call(host, "plugins.settings", ["action": .string("manager"), "plugin_id": .string("alpha")])
        XCTAssertEqual(extra["error"]["code"], .string("INVALID_ARGUMENTS"))
        await self.settle()
        XCTAssertEqual(opened.value, 1)
    }

    func testTheInstallActionShowsTheImportScreenForAFileOfThePluginStorage() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        let storage = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AyuPluginFiles/registry-tests-" + UUID().uuidString, isDirectory: true)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("registry-tests-" + UUID().uuidString, isDirectory: true)
        for directory in [storage, outside] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { for directory in [storage, outside] { try? FileManager.default.removeItem(at: directory) } }
        let update = storage.appendingPathComponent("link_guard_1_8_0.plugin"), notes = storage.appendingPathComponent("notes.txt")
        let foreign = outside.appendingPathComponent("foreign.plugin"), link = storage.appendingPathComponent("link.plugin")
        for file in [update, notes, foreign] { try Data("__id__ = \"sample\"\n".utf8).write(to: file) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: foreign)
        func install(_ path: String, _ rest: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
            var arguments = rest
            arguments["action"] = .string("install"); arguments["path"] = .string(path)
            return try await self.call(host, "plugins.settings", arguments)
        }

        let unbound = try await install(update.path)
        XCTAssertEqual(unbound["error"]["code"], .string("UNSUPPORTED_API"))
        let visible = AyuTestBox(false)
        let opened = AyuTestBox<[URL]>([])
        registry.bind(AyuPluginRegistryBridge.Screens(canOpenSettings: { XCTAssertTrue(Thread.isMainThread); return visible.value },
            openSettings: { _, _ in XCTFail("No settings screen") }, reloadSettings: { _ in XCTFail("Nothing is reloaded") },
            openManager: { XCTFail("Not the list") },
            openInstall: { file in XCTAssertTrue(Thread.isMainThread); opened.update { $0.append(file) } }))
        let hidden = try await install(update.path)
        XCTAssertEqual(hidden["error"]["code"], .string("SCREEN_UNAVAILABLE"))
        visible.value = true

        // Only a regular plugin file of the plugin storage: not one outside it (also behind a link), not another
        // kind of file, not a missing one, and nothing else rides along.
        for (path, code) in [(foreign.path, "UNSUPPORTED_API"), (link.path, "UNSUPPORTED_API"), (notes.path, "INVALID_ARGUMENTS"),
                             (storage.appendingPathComponent("missing.plugin").path, "INVALID_ARGUMENTS"), (storage.path, "INVALID_ARGUMENTS"),
                             ("link_guard_1_8_0.plugin", "INVALID_ARGUMENTS")] {
            let refused = try await install(path)
            XCTAssertEqual(refused["error"]["code"], .string(code), path)
        }
        let extra = try await install(update.path, ["plugin_id": .string("alpha")])
        XCTAssertEqual(extra["error"]["code"], .string("INVALID_ARGUMENTS"))
        await self.settle()
        XCTAssertEqual(opened.value, [])

        let shown = try await install(update.path)
        XCTAssertEqual(shown["result"], .null)
        await self.settle()
        XCTAssertEqual(opened.value.map(\.lastPathComponent), ["link_guard_1_8_0.plugin"])
        XCTAssertEqual(opened.value.first?.resolvingSymlinksInPath().path, update.resolvingSymlinksInPath().path)
    }

    func testOpenNeedsAnEnabledPluginAndAVisibleScreen() async throws {
        let registry = AyuPluginRegistryBridge()
        let host = self.host(registry)
        try await self.authorize(host)
        registry.update([
            AyuPluginRegistryRecord(id: "alpha", name: "Alpha", isEnabled: true), AyuPluginRegistryRecord(id: "beta", name: "Beta", isEnabled: true),
            AyuPluginRegistryRecord(id: "idle", name: "Idle"), AyuPluginRegistryRecord(id: "busy", name: "Busy", isEnabled: true, isBusy: true),
        ])
        let visible = AyuTestBox(false)
        let opened = AyuTestBox<[Opened]>([])
        registry.bind(AyuPluginRegistryBridge.Screens(canOpenSettings: { XCTAssertTrue(Thread.isMainThread); return visible.value },
            openSettings: { id, alias in XCTAssertTrue(Thread.isMainThread); opened.update { $0.append(Opened(pluginID: id, alias: alias)) } },
            reloadSettings: { _ in }))

        let hidden = try await self.settings(host, "open", "beta")
        XCTAssertEqual(hidden["error"]["code"], .string("SCREEN_UNAVAILABLE"))
        visible.value = true
        let unknown = try await self.settings(host, "open", "missing")
        XCTAssertEqual(unknown["error"]["code"], .string("INVALID_ARGUMENTS"))
        for id in ["idle", "busy"] {
            let inactive = try await self.settings(host, "open", id)
            XCTAssertEqual(inactive["error"]["code"], .string("INVALID_STATE"), id)
        }
        let extra = try await self.settings(host, "open", "beta", ["animated": .bool(true)])
        XCTAssertEqual(extra["error"]["code"], .string("INVALID_ARGUMENTS"))
        let aliases: [AyuBridgeValue] = [.integer(1), .string(":row"), .string("page::row"), .string("row:"),
            .string(String(repeating: "a", count: AyuPluginRegistryBridge.maximumAliasBytes + 1)),
            .string(Array(repeating: "p", count: AyuPluginRegistryBridge.maximumAliasDepth + 1).joined(separator: ":"))]
        for alias in aliases {
            let malformed = try await self.settings(host, "open", "beta", ["link_alias": alias])
            XCTAssertEqual(malformed["error"]["code"], .string("INVALID_ARGUMENTS"), "\(alias)")
        }
        await self.settle()
        XCTAssertEqual(opened.value, [], "A rejected call opens nothing")

        // Another enabled plugin's screen may be opened; the alias path reaches the screen as written.
        let plain = try await self.settings(host, "open", "beta")
        XCTAssertEqual(plain["result"], .null)
        let empty = try await self.settings(host, "open", "alpha", ["link_alias": .string("")])
        XCTAssertEqual(empty["result"], .null)
        let nested = try await self.settings(host, "open", "beta", ["link_alias": .string("page:row")])
        XCTAssertEqual(nested["result"], .null)
        await self.settle()
        XCTAssertEqual(opened.value, [Opened(pluginID: "beta", alias: []), Opened(pluginID: "alpha", alias: []), Opened(pluginID: "beta", alias: ["page", "row"])])
    }

    func testProviderInFrontKeepsTheApplicationProviderAndItsDialogs() async throws {
        let menus = AyuPluginMenuBridge()
        let registry = AyuPluginRegistryBridge()
        let provider = AyuPluginRegistryHostProvider(base: menus, registry: registry)
        XCTAssertEqual(provider.capabilities, menus.capabilities + ["plugins.list", "plugins.settings"])
        XCTAssertThrowsError(try provider.reserveDialogToken("token", pluginID: "alpha")) {
            XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "UNSUPPORTED_API")
        }
        let host = self.host(registry, base: menus)
        try await self.authorize(host)
        let activated = try await self.call(host, "plugin.activate", ["generation": .string("registry-test-generation")])
        XCTAssertEqual(activated["result"], .null)
        let registered = try await self.call(host, "menus.register", ["type": .string("MESSAGE_CONTEXT_MENU"), "text": .string("Row"),
            "priority": .integer(1), "on_click": .object(["$callback": .string("registry-test-generation:click")])])
        XCTAssertNotNil(registered["result"].string, "\(registered)")
    }

    func testInstalledRecordsMapToAndroidPluginState() {
        var plugin = AyuInstalledPlugin(id: "sample", name: "Sample", version: AyuPluginService.missingVersion, blockers: [], nativeAdapter: nil)
        plugin.author = ""; plugin.description = "About"; plugin.icon = "pack/1"
        XCTAssertEqual(AyuPluginRegistryRecord(plugin), AyuPluginRegistryRecord(id: "sample", name: "Sample", description: "About", icon: "pack/1"))
        plugin = AyuInstalledPlugin(id: "sample", name: "Sample", version: "2.1", blockers: [], nativeAdapter: nil)
        plugin.error = "load failed"
        XCTAssertEqual(AyuPluginRegistryRecord(plugin), AyuPluginRegistryRecord(id: "sample", name: "Sample", version: "2.1", hasError: true))
        // A handler error leaves the plugin running: Android has no such state, so it is not an error there.
        plugin.isEnabled = true; plugin.isBusy = true
        XCTAssertEqual(AyuPluginRegistryRecord(plugin), AyuPluginRegistryRecord(id: "sample", name: "Sample", version: "2.1", isEnabled: true, isBusy: true))
    }

    func testLinkAliasNamesTheFirstRowThatCarriesIt() {
        func row(_ alias: String?) -> AyuPluginSetting {
            var descriptor: [String: AyuBridgeValue] = ["type": .string("Text"), "text": .string("Row")]
            if let alias { descriptor["link_alias"] = .string(alias) }
            return AyuPluginSetting(descriptor: .object(descriptor), value: .null)
        }
        let rows = [row(nil), row("first"), row("target"), row("target")]
        XCTAssertEqual(AyuPluginSettingsViewController.linkAliasRow("target", in: rows), 2)
        XCTAssertNil(AyuPluginSettingsViewController.linkAliasRow("absent", in: rows))
        XCTAssertEqual(try AyuPluginRegistryBridge.aliasPath(.string("page:row")), ["page", "row"])
        XCTAssertEqual(try AyuPluginRegistryBridge.aliasPath(nil), [])
    }
}
