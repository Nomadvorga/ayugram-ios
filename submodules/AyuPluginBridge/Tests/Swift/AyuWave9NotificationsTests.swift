import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `notifications.*` with a stand-in notification center: nothing is posted and no interpreter runs.
final class AyuWave9NotificationsTests: XCTestCase {
    private let log = AyuTestBox<[String]>([])
    private let enabled = AyuTestBox(true)
    private let shown = AyuTestBox<[String]>([])

    private func bridge() -> AyuPluginNotificationsBridge {
        let log = self.log, enabled = self.enabled, shown = self.shown
        return AyuPluginNotificationsBridge(environment: .init(
            enabled: { enabled.value },
            post: { note in log.update { $0.append("post \(note.identifier) [\(note.pluginID)] \(note.title)|\(note.text)|\(note.subtitle ?? "-")|\(note.group ?? "-")|\(note.sound)") } },
            remove: { identifiers in log.update { $0.append("remove " + identifiers.joined(separator: ",")) } },
            removeAll: { prefix in log.update { $0.append("removeAll " + prefix) } },
            active: { prefix in shown.value.filter { $0.hasPrefix(prefix) } }))
    }

    /// One call as the host worker makes it; the center is reached only when the call commits.
    private func call(_ bridge: AyuPluginNotificationsBridge, _ operation: String, _ arguments: [String: AyuBridgeValue] = [:], owner: String = "alpha", commit: Bool = true) async throws -> AyuBridgeValue {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let prepared = try bridge.prepareCall(pluginID: owner, operation: "notifications." + operation, arguments: arguments)
                    guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Expected a value") }
                    if commit { prepared.commit(value) }
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func failure(_ bridge: AyuPluginNotificationsBridge, _ operation: String, _ arguments: [String: AyuBridgeValue]) async -> String? {
        do { _ = try await self.call(bridge, operation, arguments); return nil } catch let error as AyuBridgeFailure { return error.code } catch { return "\(error)" }
    }

    private func post(id: Int64 = 7, tag: AyuBridgeValue = .null, title: String = "Title", text: String = "Text") -> [String: AyuBridgeValue] {
        ["id": .integer(id), "tag": tag, "title": .string(title), "text": .string(text), "subtitle": .null, "group": .null, "sound": .bool(true)]
    }

    func testANotificationIsNamedByItsPluginTagAndId() async throws {
        let bridge = self.bridge()
        let alpha = AyuPluginNotificationsBridge.prefix("alpha")
        XCTAssertEqual(alpha, "ayu-plugin.YWxwaGE=.")
        let posted = try await self.call(bridge, "post", self.post())
        XCTAssertEqual(posted, .null)
        var tagged = self.post(tag: .string(""))
        tagged["subtitle"] = .string("Sub"); tagged["group"] = .string("g"); tagged["sound"] = .bool(false)
        _ = try await self.call(bridge, "post", tagged)
        _ = try await self.call(bridge, "post", self.post(id: -1, tag: .string("a.b")), owner: "beta")
        let beta = AyuPluginNotificationsBridge.prefix("beta")
        XCTAssertEqual(self.log.value, [
            "post \(alpha)n.7 [alpha] Title|Text|-|-|true",
            "post \(alpha)t.7 [alpha] Title|Text|Sub|g|false",
            "post \(beta)tYS5i.-1 [beta] Title|Text|-|-|true",
        ])
        XCTAssertFalse(beta.hasPrefix(alpha))
        self.log.update { $0.removeAll() }

        _ = try await self.call(bridge, "cancel", ["id": .integer(7), "tag": .null])
        _ = try await self.call(bridge, "cancel", ["id": .integer(7), "tag": .null], owner: "beta")
        _ = try await self.call(bridge, "cancel_all")
        XCTAssertEqual(self.log.value, ["remove \(alpha)n.7", "remove \(beta)n.7", "removeAll \(alpha)"])
        self.log.update { $0.removeAll() }

        // A call that is rolled back posts nothing.
        _ = try await self.call(bridge, "post", self.post(), commit: false)
        XCTAssertEqual(self.log.value, [])
    }

    func testEnabledIsTheUsersAnswerAndPostingDoesNotPretend() async throws {
        let bridge = self.bridge()
        let allowed = try await self.call(bridge, "enabled")
        self.enabled.update { $0 = false }
        let denied = try await self.call(bridge, "enabled")
        XCTAssertEqual([allowed, denied], [.bool(true), .bool(false)])
        XCTAssertEqual(AyuPluginNotificationsBridge.operations, bridge.capabilities)
        XCTAssertEqual(AyuPluginNotificationsBridge.userInfoKey, "ayuPluginNotification")
    }

    func testAPluginShowsFiftyAtATimeAsAnAndroidPackageDoes() async throws {
        let bridge = self.bridge()
        XCTAssertEqual(AyuPluginNotificationsBridge.maximumActive, 50)
        let alpha = AyuPluginNotificationsBridge.prefix("alpha")
        self.shown.update { $0 = (0..<49).map { "\(alpha)n.\($0)" } + ["\(AyuPluginNotificationsBridge.prefix("beta"))n.1"] }
        _ = try await self.call(bridge, "post", self.post(id: 49))
        XCTAssertEqual(self.log.value.count, 1)
        self.shown.update { $0.append("\(alpha)n.49") }
        // The fifty-first is dropped without an error, as Android drops it; a shown one is still replaced.
        let dropped = try await self.call(bridge, "post", self.post(id: 50))
        XCTAssertEqual(dropped, .null)
        XCTAssertEqual(self.log.value.count, 1)
        _ = try await self.call(bridge, "post", self.post(id: 3, title: "Again"))
        _ = try await self.call(bridge, "post", self.post(id: 50), owner: "beta")
        XCTAssertEqual(self.log.value.count, 3)
        // The user dismissed one: there is room again.
        self.shown.update { $0.removeFirst() }
        _ = try await self.call(bridge, "post", self.post(id: 50))
        XCTAssertEqual(self.log.value.last, "post \(alpha)n.50 [alpha] Title|Text|-|-|true")
    }

    func testMalformedCallsAreRefused() async throws {
        let bridge = self.bridge()
        var missing = self.post(); missing["group"] = nil
        var extra = self.post(); extra["when"] = .integer(1)
        var sound = self.post(); sound["sound"] = .integer(1)
        var subtitle = self.post(); subtitle["subtitle"] = .integer(1)
        let long = String(repeating: "x", count: 1025)
        for arguments in [missing, extra, sound, subtitle, self.post(id: 1 << 31), self.post(tag: .integer(1)), self.post(tag: .string(String(repeating: "t", count: 257))),
                          self.post(title: long), self.post(text: long)] {
            let code = await self.failure(bridge, "post", arguments)
            XCTAssertEqual(code, "INVALID_ARGUMENTS")
        }
        _ = try await self.call(bridge, "post", self.post(title: String(repeating: "x", count: 1024)))
        for (operation, arguments) in [("enabled", ["x": AyuBridgeValue.null]), ("cancel", ["id": .integer(1)]), ("cancel", ["id": .string("1"), "tag": .null]), ("cancel_all", ["id": .integer(1)])] {
            let code = await self.failure(bridge, operation, arguments)
            XCTAssertEqual(code, "INVALID_ARGUMENTS", operation)
        }
        let unknown = await self.failure(bridge, "schedule", [:])
        XCTAssertNotNil(unknown)
        XCTAssertEqual(self.log.value.count, 1)
    }
}
