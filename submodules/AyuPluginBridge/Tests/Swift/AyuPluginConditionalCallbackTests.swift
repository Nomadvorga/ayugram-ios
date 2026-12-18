import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// A bounded wait on a host queue, never on main. The timeout only prevents a
/// broken test from stranding the queue; test ordering comes from the handshake.
private final class ConditionalCallbackPause: @unchecked Sendable {
    let entered = XCTestExpectation(description: "native callback queue paused")
    private let resume = DispatchSemaphore(value: 0)

    func block() {
        XCTAssertFalse(Thread.isMainThread)
        self.entered.fulfill()
        XCTAssertEqual(self.resume.wait(timeout: .now() + 10), .success, "Queue pause was not released")
    }

    func open() { self.resume.signal() }

    func waitUntilEntered() async throws {
        let result = await XCTWaiter.fulfillment(of: [self.entered], timeout: 5)
        XCTAssertEqual(result, .completed)
        guard result == .completed else { throw AyuBridgeFailure("test_timeout", "Queue did not reach its pause") }
    }
}

/// Resolves real registered callbacks through the native adapter context. The
/// second operation lets a test place a send behind a known busy host worker.
private final class ConditionalCallbackProvider: AyuPluginHostProvider, @unchecked Sendable {
    static let capture = "telegram.tests.conditional_callback.capture"
    static let pauseWorker = "telegram.tests.conditional_callback.pause"
    let capabilities = [ConditionalCallbackProvider.capture, ConditionalCallbackProvider.pauseWorker]
    let captured = AyuTestBox<AyuBridgeNativeCallback?>(nil)
    let workerPause = AyuTestBox<ConditionalCallbackPause?>(nil)

    func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        throw AyuBridgeFailure.unsupported(operation)
    }

    func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        if operation == Self.pauseWorker {
            try XCTUnwrap(self.workerPause.value).block()
            return AyuBridgeProviderResult(.value(.null))
        }
        guard operation == Self.capture, let reference = arguments["callback"] else {
            throw AyuBridgeFailure.unsupported(operation)
        }
        let callback = try context.callback(reference), captured = self.captured
        return AyuBridgeProviderResult(.value(.null), rollback: { callback.release() }, commit: { _ in
            captured.value = callback
        })
    }

    func detach(pluginID: String) { self.captured.value = nil }
}

/// Native host tests only: no Python interpreter or Telegram environment. These
/// require macOS/Xcode and have not been compiled or run on Windows.
@MainActor
final class AyuPluginConditionalCallbackTests: XCTestCase {
    @MainActor private final class Harness {
        let provider: ConditionalCallbackProvider
        let host: AyuPluginNativeHost
        let held: AyuTestBox<[AyuPluginNativeHost.Delivery]>
        private let nextDeliveryPause: AyuTestBox<ConditionalCallbackPause?>
        private let defaults: UserDefaults
        private let suite: String
        private var pauses: [ConditionalCallbackPause] = []

        init(limits: AyuPluginBridgeLimits) throws {
            let suite = "AyuPluginBridgeTests.ConditionalCallback." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let provider = ConditionalCallbackProvider()
            let held = AyuTestBox<[AyuPluginNativeHost.Delivery]>([])
            let nextPause = AyuTestBox<ConditionalCallbackPause?>(nil)
            self.suite = suite; self.defaults = defaults; self.provider = provider
            self.held = held; self.nextDeliveryPause = nextPause
            self.host = AyuPluginNativeHost(defaults: defaults, provider: provider, limits: limits,
                trustedOwner: { nil }, callback: { _, _, _ in XCTFail("Expected the native Delivery path") }, delivery: { delivery in
                    var pause: ConditionalCallbackPause?
                    if !delivery.dropped { nextPause.update { pause = $0; $0 = nil } }
                    if let pause {
                        pause.block()
                        delivery.completion()
                    } else {
                        held.update { $0.append(delivery) }
                    }
                })
        }

        @discardableResult
        func call(_ operation: String, _ arguments: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
            let request: AyuBridgeValue = .object(["version": .integer(1), "id": .string("1"),
                "plugin_id": .string("alpha"), "operation": .string(operation), "arguments": .object(arguments)])
            let text = String(decoding: try AyuBridgeJSON.encode(request), as: UTF8.self), host = self.host
            let answer = await Task.detached { host.dispatch(text, owner: "alpha") }.value
            let response = try AyuBridgeJSON.decode(Data(answer.utf8))
            if let code = response["error"]["code"].string {
                throw AyuBridgeFailure(code, response["error"]["message"].string ?? "")
            }
            return response["result"]
        }

        func activate(_ generation: String = "first") async throws {
            try await self.call("plugin.authorize", ["metadata": .object(["id": .string("alpha")]),
                "classes": .array([]), "requirements": .array([]), "imports": .array([])])
            try await self.call("plugin.activate", ["generation": .string(generation)])
        }

        func capture(_ id: String = "first:1") async throws -> AyuBridgeNativeCallback {
            try await self.call(ConditionalCallbackProvider.capture, ["callback": .object(["$callback": .string(id)])])
            let callback = try XCTUnwrap(self.provider.captured.value)
            XCTAssertEqual(callback.id, id)
            return callback
        }

        /// No view is mounted in these tests. This public completion is a
        /// worker -> main -> delivery fence without taking a callback slot.
        /// A final worker request also drains unpins queued by earlier deliveries.
        func flush() async throws {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.host.setMountContainer(nil, pluginID: "alpha") { continuation.resume() }
            }
            try await self.call("host.metrics")
        }

        func pauseWorker() async throws -> (ConditionalCallbackPause, Task<AyuBridgeValue, Error>) {
            let pause = ConditionalCallbackPause()
            self.pauses.append(pause)
            self.provider.workerPause.value = pause
            let request = Task { try await self.call(ConditionalCallbackProvider.pauseWorker) }
            try await pause.waitUntilEntered()
            return (pause, request)
        }

        func armDeliveryPause() -> ConditionalCallbackPause {
            let pause = ConditionalCallbackPause()
            self.pauses.append(pause)
            self.nextDeliveryPause.value = pause
            return pause
        }

        func pauseDelivery(using callback: AyuBridgeNativeCallback) async throws -> ConditionalCallbackPause {
            let pause = self.armDeliveryPause()
            callback.send([.string("delivery queue blocker")])
            try await pause.waitUntilEntered()
            return pause
        }

        func completeHeld() {
            var deliveries: [AyuPluginNativeHost.Delivery] = []
            self.held.update { deliveries = $0; $0 = [] }
            for delivery in deliveries { delivery.completion() }
        }

        func close() async {
            for pause in self.pauses { pause.open() }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.host.detach(pluginID: "alpha") { continuation.resume() }
            }
            self.completeHeld()
            self.defaults.removePersistentDomain(forName: self.suite)
        }
    }

    private func harness(callbackLimit: Int = 8, objectLimit: Int = 8) throws -> Harness {
        var limits = AyuPluginBridgeLimits()
        limits.callbacksPerPlugin = callbackLimit; limits.objectsPerPlugin = objectLimit
        let harness = try Harness(limits: limits)
        self.addTeardownBlock { @MainActor in await harness.close() }
        return harness
    }

    func testFalseBeforeEnqueueIsSilentEvenWhenTheHandoffQuotaIsFull() async throws {
        let h = try self.harness(callbackLimit: 1)
        try await h.activate()
        let callback = try await h.capture(), invalid = AyuTestBox(false)
        let (pause, request) = try await h.pauseWorker()
        defer { pause.open() }
        callback.send([.string("live")])
        callback.send([.string("stale")], ifCurrent: { invalid.value })
        pause.open()
        _ = try await request.value
        try await h.flush()
        XCTAssertEqual(h.held.value.map(\.arguments), [[.string("live")]])
        XCTAssertTrue(h.held.value.allSatisfy { !$0.dropped && $0.isCurrent() })
        let metrics = try await h.call("host.metrics")
        XCTAssertEqual(metrics["callbacks"], .integer(1), "Revocation must not unsubscribe the sender")
    }

    func testRevocationWhileWaitingForTheWorkerReturnsItsReservation() async throws {
        let h = try self.harness(callbackLimit: 1)
        try await h.activate()
        let callback = try await h.capture(), current = AyuTestBox(true)
        let (pause, request) = try await h.pauseWorker()
        defer { pause.open() }
        callback.send([.string("stale")], ifCurrent: { current.value })
        current.value = false
        pause.open()
        _ = try await request.value
        try await h.flush()
        XCTAssertTrue(h.held.value.isEmpty)

        callback.send([.string("next")], ifCurrent: { true })
        try await h.flush()
        XCTAssertEqual(h.held.value.map(\.arguments), [[.string("next")]])
        XCTAssertTrue(h.held.value.allSatisfy { !$0.dropped && $0.isCurrent() })
    }

    func testAHeldDeliveryObservesRevocationWithoutUnsubscribingLaterEvents() async throws {
        let h = try self.harness()
        try await h.activate()
        let callback = try await h.capture(), current = AyuTestBox(true)
        callback.send([.string("old screen")], ifCurrent: { current.value })
        try await h.flush()
        let delivery = try XCTUnwrap(h.held.value.first)
        XCTAssertTrue(delivery.isCurrent())
        current.value = false
        XCTAssertFalse(delivery.isCurrent(), "A Delivery retained by the embedding must recheck the native context")

        let replacement = AyuTestBox(true)
        callback.send([.string("new screen")], ifCurrent: { replacement.value })
        try await h.flush()
        XCTAssertEqual(h.held.value.map(\.arguments), [[.string("old screen")], [.string("new screen")]])
        XCTAssertFalse(delivery.isCurrent())
        XCTAssertTrue(try XCTUnwrap(h.held.value.last).isCurrent())
        let metrics = try await h.call("host.metrics")
        XCTAssertEqual(metrics["callbacks"], .integer(1))
    }

    func testConditionalAndPlainSendsKeepOrderAndCannotOutliveTheirGeneration() async throws {
        let h = try self.harness()
        try await h.activate()
        let callback = try await h.capture(), current = AyuTestBox(true)
        for index in Int64(0)..<6 {
            if index.isMultiple(of: 2) { callback.send([.integer(index)], ifCurrent: { current.value }) }
            else { callback.send([.integer(index)]) }
        }
        try await h.flush()
        let old = h.held.value
        XCTAssertEqual(old.map(\.arguments), (Int64(0)..<6).map { [.integer($0)] })
        XCTAssertTrue(old.allSatisfy { $0.owner == "alpha" && $0.callbackID == callback.id && !$0.dropped && !$0.guaranteed && $0.isCurrent() })

        try await h.call("plugin.deactivate", ["generation": .string("first")])
        XCTAssertTrue(current.value)
        XCTAssertTrue(old.allSatisfy { !$0.isCurrent() }, "The predicate must be combined with generation revocation")
        h.completeHeld()
        try await h.activate("second")
        // Deliberately reuse the callback identity: the native generation still separates senders.
        let fresh = try await h.capture(callback.id)
        callback.send([.string("obsolete sender")], ifCurrent: { current.value })
        fresh.send([.string("fresh sender")], ifCurrent: { current.value })
        try await h.flush()
        XCTAssertTrue(old.allSatisfy { !$0.isCurrent() })
        XCTAssertEqual(h.held.value.map(\.arguments), [[.string("fresh sender")]])
        XCTAssertTrue(h.held.value.allSatisfy { !$0.dropped && $0.isCurrent() })
    }

    func testOldDeliveryFinishCannotFreeTheReloadedGenerationsReservation() async throws {
        let h = try self.harness(callbackLimit: 1)
        try await h.activate()
        let old = try await h.capture()
        let oldPause = try await h.pauseDelivery(using: old)
        defer { oldPause.open() }

        try await h.call("plugin.deactivate", ["generation": .string("first")])
        try await h.activate("second")
        let fresh = try await h.capture("second:1")
        let newPause = h.armDeliveryPause()
        defer { newPause.open() }
        fresh.send([.string("new generation")], ifCurrent: { true })
        // The worker has queued the new delivery, reserving the entire new
        // generation's bound while the old sink still holds its deferred finish.
        try await h.call("host.metrics")
        XCTAssertTrue(h.held.value.isEmpty)

        oldPause.open()
        // The serial delivery queue can enter this sink only after the old
        // sink returned and its deferred gate.finish ran. Keep this sink paused
        // so the new generation cannot return its own reservation yet.
        try await newPause.waitUntilEntered()
        fresh.send([.string("must overflow")], ifCurrent: { true })
        try await h.call("host.metrics")
        let overflow = h.held.value
        XCTAssertEqual(overflow.map(\.callbackID), [fresh.id], "An old finish must not create room in a full new generation")
        XCTAssertTrue(overflow.allSatisfy { $0.dropped && !$0.guaranteed && !$0.isCurrent() && $0.arguments.isEmpty })
        h.completeHeld()

        newPause.open()
        try await h.flush()
        XCTAssertTrue(h.held.value.isEmpty, "The refused send must never appear later as a live delivery")
        fresh.send([.string("after ordinary completion")], ifCurrent: { true })
        try await h.flush()
        XCTAssertEqual(h.held.value.map(\.arguments), [[.string("after ordinary completion")]])
        XCTAssertTrue(h.held.value.allSatisfy { !$0.dropped && $0.isCurrent() })
    }

    func testRevocationBeforeHandoffReleasesPayloadPinsDeferredForgetAndCapacity() async throws {
        let h = try self.harness(callbackLimit: 2, objectLimit: 1)
        try await h.activate()
        let callback = try await h.capture(), current = AyuTestBox(true)
        let array = try await h.call("java.array", ["component": .string("int"), "values": .array([.integer(7)])])
        let deliveryPause = try await h.pauseDelivery(using: callback)
        defer { deliveryPause.open() }
        callback.send([array], ifCurrent: { current.value })
        callback.release()
        // This request follows send and release on the worker. The event alone
        // keeps the dropped array; waiting deliveries keep the released callback id.
        let before = try await h.call("objects.sync", ["mode": .string("collect"), "released": .array([array["$handle"]])])
        XCTAssertEqual(before["objects"], .integer(1), "The payload must be pinned while delivery is blocked")
        XCTAssertEqual(before["forgotten"], .array([]), "Forget waits for the pinned callback")

        current.value = false
        deliveryPause.open()
        try await h.flush()
        XCTAssertTrue(h.held.value.isEmpty, "An invalid event must never reach the embedding, including as an overflow")
        let after = try await h.call("objects.sync", ["mode": .string("collect")])
        XCTAssertEqual(after["objects"], .integer(0))
        XCTAssertEqual(after["callbacks"], .integer(0))
        XCTAssertEqual(after["forgotten"], .array([.string(callback.id)]))
        let again = try await h.call("objects.sync", ["mode": .string("collect")])
        XCTAssertEqual(again["forgotten"], .array([]))

        let fresh = try await h.capture("first:2")
        let (workerPause, request) = try await h.pauseWorker()
        defer { workerPause.open() }
        // Reserve the entire bound while the worker cannot drain it. A leaked
        // slot from the discarded event would turn one of these into a drop.
        fresh.send([.integer(1)], ifCurrent: { true })
        fresh.send([.integer(2)], ifCurrent: { true })
        workerPause.open()
        _ = try await request.value
        try await h.flush()
        XCTAssertEqual(h.held.value.map(\.arguments), [[.integer(1)], [.integer(2)]])
        XCTAssertTrue(h.held.value.allSatisfy { !$0.dropped && $0.isCurrent() })
    }
}
