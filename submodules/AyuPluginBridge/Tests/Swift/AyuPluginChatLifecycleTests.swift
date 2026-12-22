import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Holds the producer's conditional sends as a busy interpreter queue would.
/// The native host's handling of those predicates is tested separately in
/// AyuPluginConditionalCallbackTests; these tests exercise chat invalidation.
@MainActor
final class AyuPluginChatLifecycleTests: XCTestCase {
    private typealias Method = AyuPluginChatLifecycle.Method
    private struct Held: Sendable {
        let owner: String
        let id: String
        let arguments: [AyuBridgeValue]
        let isCurrent: @Sendable () -> Bool
    }

    @MainActor private final class Harness {
        let provider: AyuPluginChatLifecycle
        let held = AyuTestBox<[Held]>([])
        let released = AyuTestBox<[String]>([])
        let arguments: [AyuBridgeValue] = [.string("synthetic-chat"), .object([
            "account": .integer(3), "dialog_id": .integer(-9_007_199_254_740_993),
            "topic_id": .integer(17), "chat_mode": .integer(2)
        ])]
        let generations = ["alpha": "first", "beta": "second"]

        init() {
            self.provider = AyuPluginChatLifecycle(AyuPluginMenuHostProvider(
                application: AyuPluginApplicationBridge(clipboardWriter: { _ in }),
                menus: AyuPluginMenuBridge(), telegram: AyuPluginTelegramBridge()))
        }

        func subscribe(_ method: Method, id: String?, owner: String = "alpha", commit: Bool = true) async throws {
            let held = self.held, released = self.released, provider = self.provider
            let context = AyuBridgeAdapterContext(pluginID: owner, resolveCallback: { reference in
                let id = try XCTUnwrap(reference["$callback"].string)
                return AyuBridgeNativeCallback(id: id, sink: { _ in XCTFail("Chat delivery must be revocable") },
                    conditional: { arguments, isCurrent in
                        held.update { $0.append(Held(owner: owner, id: id, arguments: arguments, isCurrent: isCurrent)) }
                    }, release: { released.update { $0.append(owner + "/" + id) } })
            }, resolve: { _ in throw AyuBridgeFailure.unsupported("synthetic snapshot") })
            let arguments: [String: AyuBridgeValue] = ["method": .string(method.rawValue),
                "callback": id.map { .object(["$callback": .string($0)]) } ?? .null]
            try await Task.detached {
                let result = try provider.prepareCall(pluginID: owner, operation: "telegram.hooks.chat_lifecycle",
                                                      arguments: arguments, context: context)
                if commit { result.commit(.null) } else { result.rollback() }
            }.value
        }

        func send(_ methods: [Method] = Method.allCases, snapshot: AyuPluginChatLifecycle.Snapshot? = nil,
                  generations: [String: String]? = nil) {
            (snapshot ?? self.provider.snapshot()).send(methods: methods, generations: generations ?? self.generations,
                                                       arguments: self.arguments)
        }
    }

    func testSnapshotsPreservePhaseOrderPayloadAndOwnerGeneration() async throws {
        let h = Harness()
        for method in Method.allCases { try await h.subscribe(method, id: "first:" + method.rawValue) }
        try await h.subscribe(.onResume, id: "stale:resume", owner: "beta")
        h.send([.onResume, .onBecomeFullyVisible])
        h.send([.onPause])
        h.send([.onBecomeFullyHidden])
        XCTAssertEqual(h.held.value.map(\.id), Method.allCases.map { "first:" + $0.rawValue })
        XCTAssertTrue(h.held.value.allSatisfy { $0.owner == "alpha" && $0.arguments == h.arguments && $0.isCurrent() })
        XCTAssertEqual(h.provider.snapshot().methods, Set(Method.allCases))
    }

    func testResetRevokesQueuedAndCapturedSnapshotsWithoutRemovingObservers() async throws {
        let h = Harness()
        try await h.subscribe(.onPause, id: "first:pause")
        let snapshot = h.provider.snapshot()
        h.send([.onPause], snapshot: snapshot)
        let old = h.held.value
        XCTAssertEqual(old.count, 1)
        XCTAssertTrue(try XCTUnwrap(old.first).isCurrent())
        h.provider.reset()
        h.provider.reset()
        let validity = await Task.detached { old.map { $0.isCurrent() } }.value
        XCTAssertEqual(validity, [false], "the delivery queue reads revocation without main")
        h.send([.onPause], snapshot: snapshot)
        XCTAssertFalse(try XCTUnwrap(h.held.value.last).isCurrent(), "a captured snapshot stays revoked")
        h.send([.onPause])
        XCTAssertTrue(try XCTUnwrap(h.held.value.last).isCurrent(), "the registration survives in a fresh context")
        XCTAssertTrue(h.released.value.isEmpty)
    }

    func testUnsubscribeRevokesOnlyTheMatchingOwnerAndMethod() async throws {
        let h = Harness()
        try await h.subscribe(.onPause, id: "first:pause")
        try await h.subscribe(.onResume, id: "first:resume")
        try await h.subscribe(.onPause, id: "second:pause", owner: "beta")
        h.send()
        XCTAssertEqual(h.held.value.count, 3)
        try await h.subscribe(.onPause, id: nil)
        let held = h.held.value
        XCTAssertFalse(try XCTUnwrap(held.first { $0.id == "first:pause" }).isCurrent())
        XCTAssertTrue(try XCTUnwrap(held.first { $0.id == "first:resume" }).isCurrent())
        XCTAssertTrue(try XCTUnwrap(held.first { $0.id == "second:pause" }).isCurrent())
        XCTAssertEqual(h.released.value, ["alpha/first:pause"])
        h.send([.onPause])
        XCTAssertEqual(h.held.value.count, 4)
        XCTAssertEqual(h.held.value.last?.owner, "beta")
    }

    func testReplacingACallbackRevokesOldCapturesAndDuplicateRegistrationKeepsThem() async throws {
        let h = Harness()
        try await h.subscribe(.onPause, id: "first:old")
        let snapshot = h.provider.snapshot()
        h.send([.onPause], snapshot: snapshot)
        let old = try XCTUnwrap(h.held.value.first)
        try await h.subscribe(.onPause, id: "first:old")
        XCTAssertTrue(old.isCurrent())
        XCTAssertTrue(h.released.value.isEmpty)
        try await h.subscribe(.onPause, id: "first:new")
        XCTAssertFalse(old.isCurrent())
        h.send([.onPause], snapshot: snapshot)
        XCTAssertFalse(try XCTUnwrap(h.held.value.last).isCurrent())
        h.send([.onPause])
        XCTAssertEqual(h.held.value.last?.id, "first:new")
        XCTAssertTrue(try XCTUnwrap(h.held.value.last).isCurrent())
        XCTAssertEqual(h.released.value, ["alpha/first:old"])
    }

    func testCallbackCannotRouteAnotherMethodOrBeReleasedByDuplicateRollback() async throws {
        let h = Harness()
        try await h.subscribe(.onResume, id: "first:resume")
        h.send()
        try await h.subscribe(.onResume, id: "first:resume", commit: false)
        do {
            try await h.subscribe(.onPause, id: "first:resume")
            XCTFail("Pause would enter the resume hook")
        } catch let error as AyuBridgeFailure {
            XCTAssertEqual(error.code, "INVALID_ARGUMENTS")
        }
        XCTAssertTrue(h.released.value.isEmpty)
        XCTAssertEqual(h.provider.snapshot().methods, [.onResume])
        h.send()
        XCTAssertEqual(h.held.value.map(\.id), ["first:resume", "first:resume"])
        XCTAssertTrue(h.held.value.allSatisfy { $0.isCurrent() })
        try await h.subscribe(.onResume, id: nil)
        XCTAssertEqual(h.released.value, ["alpha/first:resume"])
    }

    func testRollbackLeavesTheExistingSubscriptionAndPendingDeliveryLive() async throws {
        let h = Harness()
        try await h.subscribe(.onPause, id: "first:old")
        h.send([.onPause])
        try await h.subscribe(.onPause, id: "first:rejected", commit: false)
        h.send([.onPause])
        XCTAssertEqual(h.held.value.map(\.id), ["first:old", "first:old"])
        XCTAssertTrue(h.held.value.allSatisfy { $0.isCurrent() })
        XCTAssertEqual(h.released.value, ["alpha/first:rejected"])
    }

    func testDetachRevokesEveryMethodOfOnlyTheDetachedOwner() async throws {
        let h = Harness()
        for method in Method.allCases { try await h.subscribe(method, id: "first:" + method.rawValue) }
        try await h.subscribe(.onPause, id: "second:pause", owner: "beta")
        h.send()
        XCTAssertEqual(h.held.value.count, 5)
        h.provider.detach(pluginID: "alpha")
        XCTAssertTrue(h.held.value.filter { $0.owner == "alpha" }.allSatisfy { !$0.isCurrent() })
        XCTAssertTrue(try XCTUnwrap(h.held.value.first { $0.owner == "beta" }).isCurrent())
        XCTAssertEqual(Set(h.released.value), Set(Method.allCases.map { "alpha/first:" + $0.rawValue }))
        h.send()
        XCTAssertEqual(h.held.value.count, 6)
        XCTAssertEqual(h.held.value.last?.owner, "beta")
    }
}
