import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Capability-only backend, following the Telegram bridge's native test fixtures.
/// An unexpected request fails explicitly; no interpreter, account or network is used.
private final class ScreenLifecycleBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = ["telegram.screen", "telegram.navigation.open", "telegram.peer"]
    let sendMessageParameters: Set<String> = []
    let sendHookMutableFields: Set<String> = []

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("request")
    }
    func connectionState(account: AyuPluginTelegramAccount, completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("connection")))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("send")))
    }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("edit")))
    }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("peer")))
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("messages")))
    }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("navigate")))
    }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool, completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("path")))
    }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("load")))
    }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("cancel")))
    }
    func player(action: AyuPluginTelegramPlayerAction, completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("player")))
    }
}

/// Exercise the embedded interpreter and real SDK registration, using synthetic
/// UIKit notifications in place of authenticated Telegram screens.
@MainActor
final class AyuPluginEndToEndScreenTests: XCTestCase {
    func test150ScreenObserversReachTheEmbeddedPlugin() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication(dialogID: nil)
        let backend = ScreenLifecycleBackend()
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        stack.service.applicationDidChange(inForeground: true, isActive: true)
        defer {
            stack.service.applicationDidChange(inForeground: false, isActive: false)
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
        }
        let account = try XCTUnwrap(AyuPluginTelegramBridge.shared.currentEnvironment()?.account(0))
        let mappings: [(AyuPluginScreenLifecycle.Kind, String)] = [
            (.privacy_settings, "PrivacySettingsActivity"), (.privacy_control, "PrivacyControlActivity"),
            (.passcode_settings, "PasscodeActivity"), (.installed_stickers, "StickersActivity"),
            (.featured_stickers, "FeaturedStickersActivity"), (.archived_stickers, "ArchivedStickersActivity"),
            (.proxy_list, "ProxyListActivity"), (.data_usage, "DataUsage2Activity"), (.storage_usage, "CacheControlActivity"),
            (.appearance, "ThemeActivity"), (.wallpapers, "WallpapersListActivity"), (.chat_folders, "FiltersSetupActivity"),
            (.admin_rights, "ChatRightsEditActivity"), (.channel_members, "ChatUsersActivity"),
            (.channel_visibility, "ChatEditTypeActivity"), (.invite_links, "ManageLinksActivity"),
            (.invite_link_edit, "LinkEditActivity"), (.join_requests, "MemberRequestsActivity"),
            (.discussion_link, "ChatLinkActivity"), (.chat_reactions, "com.exteragram.messenger.reactions.ReactionsEditActivity"),
            (.secret_key, "IdenticonActivity"), (.proxy_edit, "ProxySettingsActivity"),
            (.auto_download, "DataAutoDownloadActivity"), (.power_settings, "LiteModeSettingsActivity"),
            (.username, "ChangeUsernameActivity"), (.auto_delete, "AutoDeleteMessagesActivity"),
            (.archive_settings, "ArchiveSettingsActivity"), (.folder_edit, "FilterCreateActivity"),
            (.admin_log, "ChannelAdminLogActivity"), (.notification_category, "NotificationsCustomSettingsActivity")
        ]
        let methods = ["onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden", "onFragmentDestroy"]
        let names = mappings.map { $0.1.contains(".") ? $0.1 : "org.telegram.ui." + $0.1 }
        XCTAssertEqual(Set(names).count * methods.count, 150)
        var lines = ["from base_plugin import BasePlugin", "from hook_utils import find_class", "from client_utils import get_hook_account",
                     "class ScreenPlugin(BasePlugin):", "    def on_plugin_load(self):", "        self.events = []"]
        for (index, name) in names.enumerated() {
            lines.append("        screen_\(index) = find_class('\(name)')")
            for method in methods {
                lines.append("        self.hook_all_methods(screen_\(index), '\(method)', after=self.record)")
            }
        }
        lines.append("""
            def record(self, param):
                self.events.append([param.method.getDeclaringClass().getName(), param.method.getName(), get_hook_account(), len(param.args)])
                if len(self.events) == 5:
                    self.set_setting(self.events[0][0].split('.')[-1], self.events)
                    self.events = []
        """)
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_screen_hooks", lines.joined(separator: "\n")))
        // Drain each lifetime before starting the next; keep well below the
        // bounded native pending-callback queue, even on a slow simulator.
        for (index, mapping) in mappings.enumerated() {
            let controller = UIViewController(), identity = UUID()
            for phase in ["appeared", "leaving", "disappeared", "destroyed"] {
                let notification = Notification(name: Notification.Name("AyuPluginScreenVisibility"),
                    object: phase == "destroyed" ? nil : controller,
                    userInfo: ["kind": mapping.0.rawValue, "identity": identity, "phase": phase, "account_key": Int64(9_007_199_254_740_993)])
                stack.service.screenVisibility(notification) { _, _, _ in account }
            }
            let events = await stack.waitForStored(id, String(names[index].split(separator: ".").last ?? ""))
            XCTAssertEqual(events, .array(methods.map { .array([.string(names[index]), .string($0), .integer(0), .integer(0)]) }), mapping.0.rawValue)
            if events == .null { break }
        }
        await stack.remove(id)
    }
}

/// A callback at the end of the same host worker/delivery queues provides a fence.
/// Negative assertions consequently do not depend on a sleep or an inverted timeout.
private final class ScreenLifecycleHostProvider: AyuPluginHostProvider, @unchecked Sendable {
    // The host forwards declared telegram.* operations to its provider.
    static let fenceOperation = "telegram.tests.screen_lifecycle.fence"
    let fences = AyuTestBox<[String: XCTestExpectation]>([:])
    let detached = AyuTestBox<[String]>([])
    var capabilities: [String] { AyuPluginTelegramBridge.shared.capabilities + [Self.fenceOperation] }

    func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        throw AyuBridgeFailure.unsupported(operation)
    }
    func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard operation == Self.fenceOperation, let reference = arguments["callback"] else {
            throw AyuBridgeFailure.unsupported(operation)
        }
        let callback = try context.callback(reference)
        return AyuBridgeProviderResult(.value(.null), rollback: { callback.release() }, commit: { _ in
            callback.send([])
            callback.release()
        })
    }
    func detach(pluginID: String) { self.detached.update { $0.append(pluginID) } }
}

/// Executable state-machine tests over real host subscriptions and revocable native
/// deliveries. UIViewControllers are inert emitters: no window or UIKit transition is needed.
/// Native tests require macOS/Xcode; these have not been compiled or run on Windows.
@MainActor
final class AyuPluginScreenLifecycleTests: XCTestCase {
    private typealias Kind = AyuPluginScreenLifecycle.Kind
    private typealias Method = AyuPluginScreenLifecycle.Method
    private typealias Phase = AyuPluginScreenLifecycle.Phase
    private static let dialogID: Int64 = -9_007_199_254_740_993

    @MainActor private struct Screen {
        let kind: Kind
        let identity: UUID
        let controller: UIViewController
        let dialogID: Int64?

        init(_ kind: Kind, identity: UUID = UUID(), controller: UIViewController? = nil,
             dialogID: Int64? = -9_007_199_254_740_993) {
            self.kind = kind; self.identity = identity; self.controller = controller ?? UIViewController()
            self.dialogID = kind == .profile ? dialogID : nil
        }
    }

    private struct Resolution: Equatable {
        let key: Int64
        let controller: ObjectIdentifier?
        let appearing: Bool
    }

    @MainActor private final class Harness {
        let account = AyuPluginTelegramAccount(index: 3, identity: UUID(), userID: 9_007_199_254_740_993)
        let accountKey: Int64 = -9_007_199_254_740_995
        let accounts = AyuTestBox<[Int64: AyuPluginTelegramAccount]>([:])
        let base: ScreenLifecycleHostProvider
        let provider: AyuPluginScreenLifecycle
        let host: AyuPluginNativeHost
        let deliveries: AyuTestBox<[AyuPluginNativeHost.Delivery]>
        let defaults: UserDefaults
        let suite: String
        let previousEnvironment: AyuPluginTelegramBridge.Environment?
        let previousBackend: AyuPluginTelegramBackend?
        var generations: [String: String] = [:]
        var authorized: Set<String> = []
        var visible: UIViewController?
        var resolvedAccount: AyuPluginTelegramAccount?
        var locked = false
        var resolutions: [Resolution] = []

        init() throws {
            let suite = "AyuPluginBridgeTests.ScreenLifecycle." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let base = ScreenLifecycleHostProvider()
            let provider = AyuPluginScreenLifecycle(base)
            let deliveries = AyuTestBox<[AyuPluginNativeHost.Delivery]>([])
            self.suite = suite; self.defaults = defaults
            self.base = base; self.provider = provider; self.deliveries = deliveries
            self.previousEnvironment = AyuPluginTelegramBridge.shared.currentEnvironment()
            self.previousBackend = AyuPluginTelegramBridge.shared.currentBackend()
            let fences = base.fences
            self.host = AyuPluginNativeHost(defaults: defaults, provider: provider, trustedOwner: { nil },
                callback: { _, _, _ in XCTFail("Expected the native Delivery path") }, delivery: { delivery in
                    var fence: XCTestExpectation?
                    fences.update { fence = $0.removeValue(forKey: delivery.callbackID) }
                    if let fence {
                        delivery.started()
                        delivery.completion()
                        fence.fulfill()
                    } else {
                        deliveries.update { $0.append(delivery) }
                    }
                })
            self.accounts.value = [self.account.index: self.account]
            self.resolvedAccount = self.account
            let accounts = self.accounts
            AyuPluginTelegramBridge.shared.setEnvironment(.init(account: { accounts.value[$0] }, screen: { nil }, legacySendHooks: { [] }))
            AyuPluginTelegramBridge.shared.bind(backend: ScreenLifecycleBackend())
        }

        /// Dispatch from a detached task so authorization and cleanup can marshal UI to main.
        static func call(_ host: AyuPluginNativeHost, _ operation: String, owner: String = "alpha",
                         _ arguments: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
            let request: AyuBridgeValue = .object(["version": .integer(1), "id": .string("1"),
                "plugin_id": .string(owner), "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(decoding: try AyuBridgeJSON.encode(request), as: UTF8.self)
            let answer = await Task.detached { host.dispatch(text, owner: owner) }.value
            let response = try AyuBridgeJSON.decode(Data(answer.utf8))
            if let code = response["error"]["code"].string {
                throw AyuBridgeFailure(code, response["error"]["message"].string ?? "")
            }
            return response["result"]
        }

        func activate(_ owner: String = "alpha", generation: String = "first") async throws {
            _ = try await Self.call(self.host, "plugin.authorize", owner: owner, [
                "metadata": .object(["id": .string(owner)]), "classes": .array([]), "requirements": .array([]), "imports": .array([])
            ])
            self.authorized.insert(owner)
            _ = try await Self.call(self.host, "plugin.activate", owner: owner, ["generation": .string(generation)])
            self.generations[owner] = generation
        }

        func deactivate(_ owner: String = "alpha") async throws {
            let generation = try XCTUnwrap(self.generations[owner])
            _ = try await Self.call(self.host, "plugin.deactivate", owner: owner, ["generation": .string(generation)])
            self.generations.removeValue(forKey: owner)
            self.authorized.remove(owner)
        }

        func callbackID(_ kind: Kind, _ method: Method, owner: String = "alpha", generation: String? = nil) -> String {
            (generation ?? self.generations[owner] ?? "missing") + ":" + kind.rawValue + ":" + method.rawValue
        }

        func subscribe(_ kind: Kind, _ methods: [Method]? = nil, owner: String = "alpha",
                        generation: String? = nil) async throws {
            for method in methods ?? kind.methods {
                _ = try await Self.call(self.host, AyuPluginScreenLifecycle.operation, owner: owner, [
                    "kind": .string(kind.rawValue), "method": .string(method.rawValue),
                    "callback": .object(["$callback": .string(self.callbackID(kind, method, owner: owner, generation: generation))])
                ])
            }
        }

        func unsubscribe(_ kind: Kind, _ method: Method, owner: String = "alpha") async throws {
            _ = try await Self.call(self.host, AyuPluginScreenLifecycle.operation, owner: owner, [
                "kind": .string(kind.rawValue), "method": .string(method.rawValue), "callback": .null
            ])
        }

        func notification(_ phase: Phase, _ screen: Screen) -> Notification {
            var info: [AnyHashable: Any] = ["kind": screen.kind.rawValue, "phase": phase.rawValue,
                "identity": screen.identity, "account_key": self.accountKey]
            if let dialogID = screen.dialogID { info["dialog_id"] = dialogID }
            return Notification(name: Notification.Name("AyuPluginScreenVisibility"),
                                object: phase == .destroyed ? nil : screen.controller, userInfo: info)
        }

        func emit(_ phase: Phase, _ screen: Screen, generations: [String: String]? = nil) {
            self.receive(self.notification(phase, screen), generations: generations)
        }

        func receive(_ notification: Notification, generations: [String: String]? = nil) {
            self.provider.receive(notification, generations: generations ?? self.generations) { key, controller, appearing in
                self.resolutions.append(Resolution(key: key, controller: controller.map { ObjectIdentifier($0) }, appearing: appearing))
                guard !self.locked, key == self.accountKey, !appearing || self.visible === controller else { return nil }
                return self.resolvedAccount
            }
        }

        func appear(_ screen: Screen) {
            self.visible = screen.controller
            self.emit(.appeared, screen)
        }

        /// All earlier calls to send have reached the host's delivery sink when this returns.
        func flush(owner: String = "alpha", file: StaticString = #filePath, line: UInt = #line) async throws {
            let fence = XCTestExpectation(description: "native screen delivery fence")
            let id = "fence:" + UUID().uuidString
            self.base.fences.update { $0[id] = fence }
            _ = try await Self.call(self.host, ScreenLifecycleHostProvider.fenceOperation, owner: owner,
                                    ["callback": .object(["$callback": .string(id)])])
            let result = await XCTWaiter.fulfillment(of: [fence], timeout: 5)
            XCTAssertEqual(result, .completed, file: file, line: line)
        }

        func methods(owner: String = "alpha") -> [String] {
            self.deliveries.value.filter { $0.owner == owner }.map { $0.callbackID.components(separatedBy: ":").last ?? "" }
        }

        func payload(_ screen: Screen, account: AyuPluginTelegramAccount? = nil) -> [AyuBridgeValue] {
            let account = account ?? self.account
            var info: [String: AyuBridgeValue] = ["account": .integer(account.index), "account_identity": .string(account.identity.uuidString)]
            if let dialogID = screen.dialogID { info["dialog_id"] = .integer(dialogID) }
            return [.string(screen.identity.uuidString), .object(info)]
        }

        func close() async {
            for owner in self.authorized {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    self.host.detach(pluginID: owner) { continuation.resume() }
                }
            }
            for delivery in self.deliveries.value { delivery.completion() }
            self.deliveries.value = []
            self.provider.reset()
            self.base.fences.value = [:]
            AyuPluginTelegramBridge.shared.setEnvironment(self.previousEnvironment)
            AyuPluginTelegramBridge.shared.bind(backend: self.previousBackend)
            self.defaults.removePersistentDomain(forName: self.suite)
        }
    }

    private func harness() throws -> Harness {
        let harness = try Harness()
        // Other native tests also use the shared Telegram environment. Restore both
        // bindings and finish each held Delivery exactly once, including on failure.
        self.addTeardownBlock { @MainActor in await harness.close() }
        return harness
    }

    func testExitOnlySubscriptionRequiresAnObservedAppearance() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])

        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause", "onBecomeFullyHidden"])
        XCTAssertTrue(h.deliveries.value.allSatisfy { $0.arguments == h.payload(screen) && !$0.dropped && $0.isCurrent() })
    }

    func testProfilePhasesAreOrderedAndCarryTheExactEmittingSnapshot() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile)
        h.appear(screen)
        // The next presenter is already on top by the time the old screen exits.
        h.visible = UIViewController()
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden"])
        XCTAssertEqual(h.deliveries.value.map(\.arguments), Array(repeating: h.payload(screen), count: 4))
        XCTAssertTrue(h.deliveries.value.allSatisfy { $0.isCurrent() }, "ordinary disappearance preserves the queued appearance/exit chain")
        XCTAssertEqual(h.resolutions, [true, false, false].map {
            Resolution(key: h.accountKey, controller: ObjectIdentifier(screen.controller), appearing: $0)
        })
    }

    func testRepeatedAppearanceAndExitPhasesAreDeduplicated() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile)
        h.appear(screen)
        h.emit(.appeared, screen)
        h.emit(.leaving, screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden"])
    }

    func testRepeatedAppearanceOnlyResumesNewlyEligibleGenerations() async throws {
        let h = try self.harness(), screen = Screen(.sessions)
        try await h.activate()
        try await h.subscribe(.sessions)
        h.appear(screen)
        try await h.activate("beta", generation: "beta-first")
        try await h.subscribe(.sessions, owner: "beta")
        h.appear(screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onBecomeFullyVisible"])
        XCTAssertEqual(h.methods(owner: "beta"), h.methods())

        try await h.deactivate("beta")
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), Kind.sessions.methods.map(\.rawValue))
    }

    func testCancelledInteractiveExitResumesWithoutReportingFullyHidden() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs)
        h.appear(screen)
        h.emit(.leaving, screen)
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onBecomeFullyVisible", "onPause", "onResume", "onBecomeFullyVisible", "onPause", "onBecomeFullyHidden"])
        XCTAssertTrue(h.deliveries.value.allSatisfy { $0.arguments == h.payload(screen) })
    }

    func testControllerUUIDKindAndPeerMustMatchTheCapturedAppearance() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile, [.onPause, .onBecomeFullyHidden])
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        let mismatches = [
            Screen(.profile, identity: screen.identity), // Same UUID, different controller.
            Screen(.profile, controller: screen.controller), // Same controller, different UUID.
            Screen(.dialogs, identity: screen.identity, controller: screen.controller),
            Screen(.profile, identity: screen.identity, controller: screen.controller, dialogID: Self.dialogID + 1)
        ]
        for other in mismatches {
            h.provider.reset()
            h.appear(screen)
            h.emit(.leaving, other)
            h.emit(.disappeared, other)
        }
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "an exit must belong to the exact captured native screen")
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"], "a newly verified appearance can be observed again")
    }

    func testAnAccountSlotReboundToAnotherIdentityCannotInheritAnAppearance() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile, [.onPause, .onBecomeFullyHidden])
        let rebound = AyuPluginTelegramAccount(index: h.account.index, identity: UUID(), userID: h.account.userID)
        for resolverAgrees in [false, true] {
            h.provider.reset()
            h.accounts.value = [h.account.index: h.account]
            h.resolvedAccount = h.account
            h.appear(screen)
            h.accounts.value = [rebound.index: rebound]
            h.resolvedAccount = resolverAgrees ? rebound : h.account
            // Check both a resolver/backend disagreement and a new account that
            // both now resolve, but that never appeared under the old capture.
            h.emit(.leaving, screen)
            h.emit(.disappeared, screen)
        }
        h.resolvedAccount = rebound
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause", "onBecomeFullyHidden"])
        XCTAssertTrue(h.deliveries.value.allSatisfy { $0.arguments == h.payload(screen, account: rebound) })
    }

    func testReboundAccountRevokesPendingDestructionEvenWithoutAnotherTransition() async throws {
        let h = try self.harness(), screen = Screen(.sessions)
        try await h.activate()
        try await h.subscribe(.sessions)
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        let held = h.deliveries.value
        XCTAssertEqual(h.methods(), Kind.sessions.methods.map(\.rawValue))
        XCTAssertTrue(held.allSatisfy { $0.isCurrent() })
        let rebound = AyuPluginTelegramAccount(index: h.account.index, identity: UUID(), userID: h.account.userID)
        h.accounts.value = [rebound.index: rebound]
        let validity = await Task.detached { held.map { $0.isCurrent() } }.value
        XCTAssertEqual(validity, Array(repeating: false, count: held.count))
        h.accounts.value = [h.account.index: h.account]
        XCTAssertTrue(held.allSatisfy { !$0.isCurrent() })
        h.appear(Screen(.sessions))
        try await h.flush()
        XCTAssertEqual(h.deliveries.value.count, held.count + 2)
        XCTAssertTrue(h.deliveries.value.suffix(2).allSatisfy { $0.isCurrent() })
    }

    func testResetDuringAppearanceResolutionCannotLeaveAnExitCapture() async throws {
        let h = try self.harness(), screen = Screen(.contacts)
        try await h.activate()
        try await h.subscribe(.contacts)
        h.provider.receive(h.notification(.appeared, screen), generations: h.generations) { _, _, _ in
            h.provider.reset()
            return h.account
        }
        h.emit(.leaving, screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])

        h.provider.receive(h.notification(.appeared, screen), generations: h.generations) { _, _, _ in
            h.provider.reset()
            h.appear(screen)
            return h.account
        }
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), Kind.contacts.methods.map(\.rawValue))
    }

    func testAccountRemovalInvalidatesTheCapturedAppearance() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.appear(screen)
        h.accounts.value = [:]
        h.emit(.leaving, screen)
        h.accounts.value = [h.account.index: h.account]
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"])
    }

    func testAppearanceMustPassThePresenterResolverBeforeAnyExitCanBeCaptured() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.visible = UIViewController()
        h.emit(.appeared, screen)
        h.visible = screen.controller
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"])
    }

    func testInvalidProfileIDsNeverEstablishAnExitState() async throws {
        let h = try self.harness()
        try await h.activate()
        try await h.subscribe(.profile)
        for dialogID in [nil, Int64(0), Int64.min] as [Int64?] {
            let screen = Screen(.profile, dialogID: dialogID)
            h.appear(screen)
            h.emit(.leaving, screen)
            h.emit(.disappeared, screen)
        }
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        let valid = Screen(.profile)
        h.appear(valid)
        h.emit(.leaving, valid)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onBecomeFullyVisible", "onPause"])
    }

    func testResolverDenialOnLockDiscardsTheAppearanceUntilAnotherIsVerified() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile, [.onPause, .onBecomeFullyHidden])
        h.appear(screen)
        h.locked = true
        h.emit(.leaving, screen)
        h.locked = false
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"])
    }

    func testAPluginSubscribingAfterAppearanceDoesNotReceiveAnOrphanExit() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile, [.onPause])
        h.appear(screen)
        try await h.activate("beta", generation: "beta-first")
        try await h.subscribe(.profile, [.onPause], owner: "beta")
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"])
        XCTAssertEqual(h.methods(owner: "beta"), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause", "onPause"])
        XCTAssertEqual(h.methods(owner: "beta"), ["onPause"])
    }

    func testAppearanceBeforeSubscriptionOrGenerationPublicationCannotAuthorizeAnExit() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        h.appear(screen)
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "registering callbacks does not fabricate an appearance")

        h.visible = screen.controller
        h.emit(.appeared, screen, generations: [:])
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "host activation can precede the service publishing the loaded SDK generation")

        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause", "onBecomeFullyHidden"])
    }

    func testBothTheCapturedGenerationAndCallbackPrefixMustStillMatch() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.appear(screen)
        h.emit(.leaving, screen, generations: ["alpha": "next"])
        h.emit(.disappeared, screen, generations: ["alpha": "next"])
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        try await h.unsubscribe(.dialogs, .onBecomeFullyHidden)
        try await h.subscribe(.dialogs, [.onPause], generation: "stale")
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "a callback must name the currently published SDK generation")
        h.provider.reset()
        h.appear(screen)
        try await h.subscribe(.dialogs, [.onPause])
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "a stale callback prefix cannot capture an appearance for a later valid subscription")
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"], "the matching callback still needs a verified appearance")
    }

    func testReplacementAndUnsubscriptionReleaseTheirNativeCallbackRegistrations() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile, [.onResume])
        var metrics = try await Harness.call(h.host, "host.metrics")
        XCTAssertEqual(metrics["callbacks"], .integer(1))
        try await h.subscribe(.profile, [.onResume], generation: "first:replacement")
        metrics = try await Harness.call(h.host, "host.metrics")
        XCTAssertEqual(metrics["callbacks"], .integer(1), "replacing an observer releases the old sender")
        h.appear(screen)
        try await h.flush()
        XCTAssertEqual(h.deliveries.value.map(\.callbackID), [h.callbackID(.profile, .onResume, generation: "first:replacement")])
        try await h.unsubscribe(.profile, .onResume)
        try await h.unsubscribe(.profile, .onResume)
        metrics = try await Harness.call(h.host, "host.metrics")
        XCTAssertEqual(metrics["callbacks"], .integer(0), "unsubscription releases the final native sender")
        h.provider.reset()
        h.appear(screen)
        try await h.flush()
        XCTAssertEqual(h.deliveries.value.count, 1, "a removed subscription cannot send again")
    }

    func testUnsubscribeRevokesOnlyThatSubscriptionsHeldDeliveries() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile)
        h.appear(screen)
        try await h.flush()
        let resume = try XCTUnwrap(h.deliveries.value.first { $0.callbackID == h.callbackID(.profile, .onResume) })
        let visible = try XCTUnwrap(h.deliveries.value.first { $0.callbackID == h.callbackID(.profile, .onBecomeFullyVisible) })
        XCTAssertTrue(resume.isCurrent())
        try await h.unsubscribe(.profile, .onResume)
        XCTAssertFalse(resume.isCurrent())
        XCTAssertTrue(visible.isCurrent(), "a different subscription keeps its delivery")
        try await h.subscribe(.profile, [.onResume])
        XCTAssertFalse(resume.isCurrent(), "reusing the callback ID cannot revive an older subscription epoch")
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.appear(screen)
        try await h.flush()
        let fresh = try XCTUnwrap(h.deliveries.value.last { $0.callbackID == h.callbackID(.profile, .onResume) })
        XCTAssertTrue(fresh.isCurrent())
        XCTAssertFalse(resume.isCurrent())
    }

    func testReplacementRevokesHeldCallbacksButIdenticalSubscriptionIsIdempotent() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onResume])
        h.appear(screen)
        try await h.flush()
        let old = try XCTUnwrap(h.deliveries.value.first)
        try await h.subscribe(.dialogs, [.onResume])
        XCTAssertTrue(old.isCurrent(), "repeating the same subscription keeps its pending delivery")
        try await h.subscribe(.dialogs, [.onResume], generation: "first:replacement")
        XCTAssertFalse(old.isCurrent())
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.appear(screen)
        try await h.flush()
        let fresh = try XCTUnwrap(h.deliveries.value.last)
        XCTAssertEqual(fresh.callbackID, h.callbackID(.dialogs, .onResume, generation: "first:replacement"))
        XCTAssertTrue(fresh.isCurrent())
    }

    func testProviderDetachRevokesHeldCallbacksWithoutRelyingOnHostUnload() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.activate("beta", generation: "beta-first")
        try await h.subscribe(.profile, [.onResume])
        try await h.subscribe(.profile, [.onResume], owner: "beta")
        h.appear(screen)
        try await h.flush()
        let old = try XCTUnwrap(h.deliveries.value.first { $0.owner == "alpha" })
        let other = try XCTUnwrap(h.deliveries.value.first { $0.owner == "beta" })
        h.provider.detach(pluginID: "alpha")
        // The alpha host session is still active: revocation comes from the
        // provider's subscription epoch rather than the native generation gate.
        try await h.flush()
        XCTAssertFalse(old.isCurrent())
        XCTAssertTrue(other.isCurrent())
        XCTAssertEqual(h.base.detached.value, ["alpha"])
    }

    func testUnloadRevokesAlreadyQueuedDeliveriesWithoutAffectingAnotherPlugin() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.activate("beta", generation: "beta-first")
        try await h.subscribe(.profile, [.onResume, .onPause])
        try await h.subscribe(.profile, [.onResume, .onPause], owner: "beta")
        h.appear(screen)
        try await h.flush()
        let old = try XCTUnwrap(h.deliveries.value.first { $0.owner == "alpha" })
        let other = try XCTUnwrap(h.deliveries.value.first { $0.owner == "beta" })
        XCTAssertTrue(old.isCurrent())
        XCTAssertTrue(other.isCurrent())
        try await h.deactivate()
        XCTAssertFalse(old.isCurrent(), "the real host gate revokes work already handed to the embedding")
        XCTAssertTrue(other.isCurrent())
        XCTAssertEqual(h.base.detached.value, ["alpha"])
        h.emit(.leaving, screen)
        try await h.flush(owner: "beta")
        XCTAssertEqual(h.methods(), ["onResume"])
        XCTAssertEqual(h.methods(owner: "beta"), ["onResume", "onPause"])
        try await h.activate(generation: "second")
        XCTAssertFalse(old.isCurrent(), "reauthorization cannot revive a delivery from an older host generation")
    }

    func testReloadCannotUseAnOldAppearanceForExitCallbacks() async throws {
        let h = try self.harness(), screen = Screen(.dialogs)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.appear(screen)
        try await h.deactivate()
        try await h.activate(generation: "second")
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        h.appear(screen)
        h.emit(.leaving, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"])
    }

    func testFreshAppearanceAfterReloadIsNotDeduplicatedAgainstTheOldGeneration() async throws {
        // Same native controller and UUID; only the observing SDK generation changes.
        let h = try self.harness(), screen = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.profile)
        h.appear(screen)
        try await h.flush()
        try await h.deactivate()
        try await h.activate(generation: "second")
        try await h.subscribe(.profile)
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertEqual(h.deliveries.value.filter { $0.callbackID.hasPrefix("second:") }.map(\.callbackID),
            [Method.onResume, .onBecomeFullyVisible, .onPause, .onBecomeFullyHidden].map { h.callbackID(.profile, $0) })
    }

    func testResetDiscardsCapturedAppearancesButKeepsSubscriptions() async throws {
        let h = try self.harness(), dialogs = Screen(.dialogs), profile = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause, .onBecomeFullyHidden])
        try await h.subscribe(.profile, [.onPause, .onBecomeFullyHidden])
        h.appear(dialogs)
        h.appear(profile)
        h.provider.reset()
        for screen in [dialogs, profile] {
            h.emit(.leaving, screen)
            h.emit(.disappeared, screen)
        }
        try await h.flush()
        XCTAssertEqual(h.methods(), [])
        for screen in [dialogs, profile] {
            h.appear(screen)
            h.emit(.leaving, screen)
            h.emit(.disappeared, screen)
        }
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause", "onBecomeFullyHidden", "onPause", "onBecomeFullyHidden"])
        XCTAssertEqual(h.deliveries.value.map(\.arguments), [h.payload(dialogs), h.payload(dialogs), h.payload(profile), h.payload(profile)])
    }

    func testResetRevokesHeldDeliveriesAndRecaptureUsesAFreshEpoch() async throws {
        let h = try self.harness(), dialogs = Screen(.dialogs), profile = Screen(.profile)
        try await h.activate()
        try await h.subscribe(.dialogs)
        try await h.subscribe(.profile)
        h.appear(dialogs)
        h.emit(.leaving, dialogs)
        h.emit(.disappeared, dialogs)
        h.appear(profile)
        try await h.flush()
        let old = h.deliveries.value
        XCTAssertEqual(old.count, 6)
        XCTAssertTrue(old.allSatisfy { $0.isCurrent() }, "finishing one screen does not revoke its legitimate queued chain")
        h.provider.reset()
        h.provider.reset()
        let validity = await Task.detached { old.map { $0.isCurrent() } }.value
        XCTAssertEqual(validity, Array(repeating: false, count: old.count), "the interpreter's queue can read revocation off main")
        h.emit(.leaving, profile)
        h.emit(.disappeared, profile)
        try await h.flush()
        XCTAssertEqual(h.deliveries.value.count, old.count)

        // The same verified native UUID can be recaptured after reset. Subscriptions
        // survive, and none of the old snapshots are revived by the fresh epoch.
        h.appear(profile)
        h.emit(.leaving, profile)
        h.emit(.disappeared, profile)
        try await h.flush()
        let fresh = Array(h.deliveries.value.dropFirst(old.count))
        XCTAssertEqual(fresh.map(\.callbackID), Kind.profile.methods.map { h.callbackID(.profile, $0) })
        XCTAssertTrue(fresh.allSatisfy { $0.isCurrent() })
        XCTAssertTrue(old.allSatisfy { !$0.isCurrent() })
    }

    func testTrackingDoesNotRetainControllersAndReclaimsItsBoundAfterDeallocation() async throws {
        let h = try self.harness()
        try await h.activate()
        try await h.subscribe(.dialogs, [.onPause])
        var screens = (0..<64).map { _ in Screen(.dialogs) }
        weak var first = screens.first?.controller
        for screen in screens { h.appear(screen) }
        let overflow = Screen(.dialogs)
        h.appear(overflow)
        h.emit(.leaving, overflow)
        try await h.flush()
        XCTAssertEqual(h.methods(), [], "the 65th live controller cannot acquire an exit state")
        screens.removeFirst()
        XCTAssertNil(first, "capturing an appearance must not keep a UIViewController alive")
        h.appear(overflow)
        h.emit(.leaving, overflow)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onPause"], "pruning a deallocated controller returns capacity")
        withExtendedLifetime(screens) {}
    }

    func testAllDestructionAwareScreensDeliverFiveNativeLifecycleMethods() async throws {
        let h = try self.harness()
        try await h.activate()
        let kinds = Kind.allCases.filter(\.supportsDestruction)
        XCTAssertEqual(kinds.count, 38)
        for kind in kinds {
            try await h.subscribe(kind)
            let screen = Screen(kind)
            h.appear(screen)
            h.emit(.leaving, screen)
            h.emit(.disappeared, screen)
            h.emit(.destroyed, screen)
            try await h.flush()
            let deliveries = h.deliveries.value.filter { $0.callbackID.contains(":" + kind.rawValue + ":") }
            XCTAssertEqual(deliveries.map(\.callbackID), kind.methods.map { h.callbackID(kind, $0) })
            XCTAssertTrue(deliveries.allSatisfy { $0.arguments == h.payload(screen) && $0.isCurrent() && !$0.dropped })
            XCTAssertNil(h.resolutions.last?.controller)
        }
        XCTAssertEqual(h.deliveries.value.count, 190)
    }

    func testDestroyOnlyObserverRequiresAppearanceAndRejectsDuplicateDestruction() async throws {
        let h = try self.harness(), screen = Screen(.contacts)
        try await h.activate()
        try await h.subscribe(.contacts, [.onFragmentDestroy])
        h.emit(.destroyed, screen)
        h.emit(.disappeared, screen)
        try await h.flush()
        XCTAssertTrue(h.methods().isEmpty)
        h.appear(screen)
        h.emit(.leaving, screen)
        h.emit(.disappeared, screen)
        h.emit(.destroyed, screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onFragmentDestroy"])
    }

    func testMismatchedNotificationsCannotReplaceOrConsumePinnedDestruction() async throws {
        let h = try self.harness(), screen = Screen(.sessions)
        try await h.activate()
        try await h.subscribe(.sessions, [.onResume, .onFragmentDestroy])
        try await h.subscribe(.contacts, [.onFragmentDestroy])
        h.appear(screen)
        h.emit(.disappeared, screen)
        h.appear(Screen(.sessions, identity: screen.identity))
        h.emit(.destroyed, Screen(.contacts, identity: screen.identity))
        let destroy = h.notification(.destroyed, screen)
        var info = try XCTUnwrap(destroy.userInfo)
        info["account_key"] = h.accountKey + 1
        h.receive(Notification(name: destroy.name, object: nil, userInfo: info))
        h.receive(destroy)
        h.receive(destroy)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onResume", "onFragmentDestroy"])
        XCTAssertEqual(h.deliveries.value.last?.callbackID, h.callbackID(.sessions, .onFragmentDestroy))
    }

    func testHiddenControllerCanDeallocateBeforeItsValueOnlyDestroyIsDelivered() async throws {
        let h = try self.harness()
        try await h.activate()
        try await h.subscribe(.sessions, [.onFragmentDestroy])
        weak var controller: UIViewController?
        let (destroyed, payload): (Notification, [AyuBridgeValue]) = {
            let screen = Screen(.sessions)
            controller = screen.controller
            h.appear(screen)
            h.emit(.disappeared, screen)
            h.visible = nil
            return (h.notification(.destroyed, screen), h.payload(screen))
        }()
        XCTAssertNil(controller, "lifetime tracking must not retain the hidden controller")
        XCTAssertNil(destroyed.object)
        h.receive(destroyed)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onFragmentDestroy"])
        XCTAssertEqual(h.deliveries.value.last?.arguments, payload)
        XCTAssertNil(h.resolutions.last?.controller)
    }

    func testDestroyIsRevokedByResetGenerationChangeAndAccountRemoval() async throws {
        let h = try self.harness(), screen = Screen(.data_settings)
        try await h.activate()
        try await h.subscribe(.data_settings, [.onFragmentDestroy])
        h.appear(screen)
        h.provider.reset()
        h.emit(.destroyed, screen)
        h.appear(screen)
        h.emit(.destroyed, screen, generations: ["alpha": "replacement"])
        h.appear(screen)
        h.accounts.value = [:]
        h.emit(.destroyed, screen)
        h.accounts.value = [h.account.index: h.account]
        h.emit(.destroyed, screen)
        try await h.flush()
        XCTAssertTrue(h.methods().isEmpty)
        h.appear(screen)
        h.emit(.destroyed, screen)
        try await h.flush()
        let delivery = try XCTUnwrap(h.deliveries.value.last)
        XCTAssertTrue(delivery.isCurrent())
        h.provider.reset()
        XCTAssertFalse(delivery.isCurrent())
    }

    func testHiddenLifetimesStayBoundedAndDestructionReleasesCapacity() async throws {
        let h = try self.harness()
        try await h.activate()
        try await h.subscribe(.language, [.onFragmentDestroy])
        var firstDestroy: Notification?
        for index in 0 ..< 64 {
            let screen = Screen(.language)
            h.appear(screen)
            h.emit(.disappeared, screen)
            if index == 0 { firstDestroy = h.notification(.destroyed, screen) }
        }
        let overflow = Screen(.language)
        h.appear(overflow)
        h.emit(.destroyed, overflow)
        try await h.flush()
        XCTAssertTrue(h.methods().isEmpty)
        h.receive(try XCTUnwrap(firstDestroy))
        h.appear(overflow)
        h.emit(.destroyed, overflow)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onFragmentDestroy", "onFragmentDestroy"])
    }

    func testDestroyRequiresValueOnlyNotificationAndKeepsLegacyTargetsUnsupported() async throws {
        let h = try self.harness(), screen = Screen(.notification_settings)
        try await h.activate()
        try await h.subscribe(.notification_settings, [.onFragmentDestroy])
        h.appear(screen)
        let valid = h.notification(.destroyed, screen)
        h.receive(Notification(name: valid.name, object: screen.controller, userInfo: valid.userInfo))
        try await h.flush()
        XCTAssertTrue(h.methods().isEmpty)
        h.receive(valid)
        try await h.flush()
        XCTAssertEqual(h.methods(), ["onFragmentDestroy"])
        for kind in [Kind.dialogs, .profile] {
            do {
                try await h.subscribe(kind, [.onFragmentDestroy])
                XCTFail("Legacy screen has no native destruction emitter")
            } catch let failure as AyuBridgeFailure {
                XCTAssertEqual(failure.code, "invalid_arguments")
            }
        }
    }

    func testServiceResolvesNotificationsOnlyWhileForegroundAndActive() async throws {
        let h = try self.harness(), screen = Screen(.profile)
        let application = AyuPluginApplicationBridge(clipboardWriter: { _ in })
        let telegram = AyuPluginTelegramBridge()
        telegram.bind(backend: ScreenLifecycleBackend())
        let previousInvoker = AyuPluginTelegramBridge.shared.currentInvoker()
        let previousMenuInvoker = AyuPluginMenuBridge.shared.invokeCallback
        let service = AyuPluginService(defaults: h.defaults, provider: AyuPluginMenuHostProvider(
            application: application, menus: AyuPluginMenuBridge(), telegram: telegram))
        self.addTeardownBlock { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                service.host.detach(pluginID: "screen_service") { continuation.resume() }
            }
            service.invalidateScreenVisibility()
            AyuPluginTelegramBridge.shared.setAnswerInvoker(previousInvoker)
            AyuPluginMenuBridge.shared.invokeCallback = previousMenuInvoker
        }
        _ = try await Harness.call(service.host, "plugin.authorize", owner: "screen_service", [
            "metadata": .object(["id": .string("screen_service")]), "classes": .array([]), "requirements": .array([]), "imports": .array([])
        ])
        _ = try await Harness.call(service.host, "plugin.activate", owner: "screen_service", ["generation": .string("synthetic")])
        _ = try await Harness.call(service.host, AyuPluginScreenLifecycle.operation, owner: "screen_service", [
            "kind": .string("profile"), "method": .string("onPause"), "callback": .object(["$callback": .string("synthetic:pause")])
        ])

        // No Python generation is installed in the service. This tests the real
        // service's lazy resolver gate and provider composition, not its delivery
        // or reset of an established Python screen session. Lock denial and reset
        // are exercised above at the provider seam; TelegramUI binding needs app fixtures.
        var resolutions = 0
        let notify: @MainActor () -> Void = {
            service.screenVisibility(h.notification(.appeared, screen)) { key, controller, appearing in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertEqual(key, h.accountKey)
                XCTAssertTrue(controller === screen.controller)
                XCTAssertTrue(appearing)
                resolutions += 1
                return h.account
            }
        }
        notify()
        XCTAssertEqual(resolutions, 0, "the initial inactive service must not resolve a controller")
        service.applicationDidChange(inForeground: true, isActive: true)
        notify()
        XCTAssertEqual(resolutions, 1, "an installed exit-only observer routes a real appearance through the wrapper")
        service.applicationDidChange(inForeground: true, isActive: false)
        notify()
        service.applicationDidChange(inForeground: false, isActive: true)
        notify()
        service.applicationDidChange(inForeground: false, isActive: false)
        notify()
        XCTAssertEqual(resolutions, 1, "both foreground and active state are required")
        service.applicationDidChange(inForeground: true, isActive: true)
        notify()
        XCTAssertEqual(resolutions, 2)
    }
}
