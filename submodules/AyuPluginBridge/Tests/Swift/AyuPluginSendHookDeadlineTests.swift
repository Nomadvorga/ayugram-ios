import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// A backend that only says which send-hook fields it applies; nothing else is asked of it here.
private final class SendHookBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = ["message", "caption", "entities", "notify"]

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
        completion(.success(nil))
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(ids.map { _ in nil }))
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

/// The time a plugin has to answer `on_send_message_hook`, and the order messages leave in, against a
/// clock the test moves by hand and plugins the test answers for. No interpreter, no real waiting.
final class AyuPluginSendHookDeadlineTests: XCTestCase {
    private typealias Answer = @Sendable (AyuBridgeValue?) -> Void

    /// A bridge whose deadlines fire only when the test says so and whose plugins answer only when
    /// the test does.
    private final class Harness: @unchecked Sendable {
        let bridge: AyuPluginTelegramBridge
        /// `(seconds asked for, fire)` of every deadline set, in order.
        let timers = AyuTestBox<[(TimeInterval, @Sendable () -> Void)]>([])
        /// `(callback id, text shown, answer)` of every hook call, in order.
        let calls = AyuTestBox<[(String, String, Answer)]>([])
        /// What the app was handed, in the order it was handed.
        let sent = AyuTestBox<[String]>([])

        init(plugins: [(String, Int)]) {
            let bridge = AyuPluginTelegramBridge(limits: AyuPluginTelegramBridge.Limits(), containerRoots: [NSTemporaryDirectory()])
            let hooks = plugins.map { AyuPluginSendHook(pluginID: $0.0, callbackID: $0.0 + ":send", priority: $0.1) }
            bridge.setEnvironment(.init(account: { AyuPluginTelegramAccount(index: $0, identity: UUID(), userID: 1) }, screen: { nil }, legacySendHooks: { hooks }))
            bridge.bind(backend: SendHookBackend())
            self.bridge = bridge
            let timers = self.timers, calls = self.calls
            bridge.setHookTimer { delay, fire in timers.update { $0.append((delay, fire)) } }
            bridge.setAnswerInvoker { _, callbackID, arguments, completion in
                let text = arguments.last?.object?["message"]?.string ?? ""
                calls.update { $0.append((callbackID, text, completion)) }
            }
        }

        func send(_ text: String, peer: Int64 = 77) {
            var message = AyuPluginTelegramHookedMessage(peer: peer)
            message.message = text
            let sent = self.sent
            self.bridge.interceptSendMessage(account: 0, message: message) { decision in
                switch decision {
                case let .send(message, _): sent.update { $0.append(message.message ?? "") }
                case .cancel: sent.update { $0.append("cancelled " + text) }
                }
            }
        }

        /// Until `count` hook calls were made (the chain runs on the bridge's queue).
        func calls(_ count: Int, file: StaticString = #filePath, line: UInt = #line) -> [(String, String, Answer)] {
            let deadline = Date().addingTimeInterval(5)
            while self.calls.value.count < count, Date() < deadline { usleep(1000) }
            XCTAssertEqual(self.calls.value.count, count, "hook calls", file: file, line: line)
            return self.calls.value
        }

        func sent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) -> [String] {
            let deadline = Date().addingTimeInterval(5)
            while self.sent.value.count < count, Date() < deadline { usleep(1000) }
            XCTAssertEqual(self.sent.value.count, count, "messages handed to the app", file: file, line: line)
            return self.sent.value
        }

        /// Lets everything already queued on the bridge run, for "nothing happened" assertions.
        func settle() {
            for _ in 0..<3 { self.bridge.queue.sync {} }
            usleep(20_000)
            self.bridge.queue.sync {}
        }
    }

    private static func modify(_ text: String, final: Bool = false) -> AyuBridgeValue {
        .object(["strategy": .integer(final ? 3 : 2), "params": .object(["peer": .integer(77), "message": .string(text)])])
    }

    func testASendHookWaitsForABlockingPluginAndSendsWhatItDecided() {
        let harness = Harness(plugins: [("rates", 0)])
        harness.send(".usd 5")
        let call = harness.calls(1)[0]
        XCTAssertEqual(call.0, "rates:send")
        // The plugin is fetching: thirty seconds, not the two of the other hooks.
        XCTAssertEqual(harness.timers.value.map { $0.0 }, [30])
        XCTAssertEqual(AyuPluginTelegramBridge.Limits().hookAnswerTimeout, 2)
        harness.settle()
        XCTAssertEqual(harness.sent.value, [], "The message waits; the command text is not sent meanwhile")

        call.2(Self.modify("5 USD = 4.61 EUR"))
        XCTAssertEqual(harness.sent(1), ["5 USD = 4.61 EUR"])
        // The deadline of an answered call is void.
        harness.timers.value[0].1()
        harness.settle()
        XCTAssertEqual(harness.sent.value, ["5 USD = 4.61 EUR"])
    }

    func testWhenTheTimeIsUpTheMessageIsSentAsTheOtherPluginsLeftItAndNeverLost() {
        let harness = Harness(plugins: [("stuck", 9), ("suffix", 1)])
        harness.send("hello")
        let stuck = harness.calls(1)[0]
        harness.timers.value[0].1()
        // The chain goes on without the plugin that ran out of time.
        let suffix = harness.calls(2)[1]
        XCTAssertEqual([suffix.0, suffix.1], ["suffix:send", "hello"])
        XCTAssertEqual(harness.timers.value.map { $0.0 }, [30, 30])
        suffix.2(Self.modify("hello!"))
        XCTAssertEqual(harness.sent(1), ["hello!"])
        // What the stuck plugin says afterwards, even a cancel, comes too late to matter.
        stuck.2(.object(["strategy": .integer(1)]))
        harness.settle()
        XCTAssertEqual(harness.sent.value, ["hello!"])

        // Every plugin out of time: the user's text goes out unchanged.
        harness.send("plain")
        _ = harness.calls(3)
        harness.timers.value[2].1()
        _ = harness.calls(4)
        harness.timers.value[3].1()
        XCTAssertEqual(harness.sent(2), ["hello!", "plain"])
    }

    func testAPluginThatFailsEndsTheWaitAtOnce() {
        // What a hook that spins the CPU becomes: its callback fails the interpreter's budget and the
        // relay reports no answer. The message does not sit out the thirty seconds.
        let harness = Harness(plugins: [("spinning", 0)])
        harness.send("text")
        harness.calls(1)[0].2(nil)
        XCTAssertEqual(harness.sent(1), ["text"])
        XCTAssertEqual(harness.timers.value.count, 1, "The deadline was set and never needed")

        // The same when the plugin is disabled while it is asked.
        harness.send("again")
        _ = harness.calls(2)
        harness.bridge.detach(pluginID: "spinning")
        XCTAssertEqual(harness.sent(2), ["text", "again"])
    }

    func testMessagesOfOneChatLeaveInTheOrderTheyWereSent() {
        let harness = Harness(plugins: [("rates", 0)])
        harness.send(".usd 5")
        harness.send("thanks")
        harness.send("elsewhere", peer: 99)
        let calls = harness.calls(3)
        XCTAssertEqual(calls.map { $0.1 }, [".usd 5", "thanks", "elsewhere"])
        // The later messages are answered at once; only the other chat's is free to go.
        calls[1].2(.object(["strategy": .integer(0)]))
        calls[2].2(.object(["strategy": .integer(0)]))
        XCTAssertEqual(harness.sent(1), ["elsewhere"])
        harness.settle()
        XCTAssertEqual(harness.sent.value, ["elsewhere"], "\"thanks\" does not overtake the command still with the plugin")

        calls[0].2(Self.modify("5 USD = 4.61 EUR"))
        XCTAssertEqual(harness.sent(3), ["elsewhere", "5 USD = 4.61 EUR", "thanks"])

        // A cancelled message gives its place up too, and the order restarts empty.
        harness.send("secret")
        harness.send("after")
        let more = harness.calls(5)
        more[4].2(.object(["strategy": .integer(0)]))
        harness.settle()
        XCTAssertEqual(harness.sent.value.count, 3)
        more[3].2(.object(["strategy": .integer(1)]))
        XCTAssertEqual(harness.sent(5).suffix(2), ["cancelled secret", "after"])
        harness.bridge.lock.lock()
        let waiting = harness.bridge.sendLanes.count
        harness.bridge.lock.unlock()
        XCTAssertEqual(waiting, 0)
    }

    func testAMessageNoPluginIsAskedAboutStillWaitsItsTurn() {
        // The plugin is disabled between two sends: the second has nobody to ask, but the first is
        // still out, so the second is handed over after it rather than at once on the caller's thread.
        let hooks = AyuTestBox([AyuPluginSendHook(pluginID: "rates", callbackID: "rates:send", priority: 0)])
        let bridge = AyuPluginTelegramBridge(limits: AyuPluginTelegramBridge.Limits(), containerRoots: [NSTemporaryDirectory()])
        bridge.setEnvironment(.init(account: { AyuPluginTelegramAccount(index: $0, identity: UUID(), userID: 1) }, screen: { nil }, legacySendHooks: { hooks.value }))
        bridge.bind(backend: SendHookBackend())
        let timers = AyuTestBox<[@Sendable () -> Void]>([])
        bridge.setHookTimer { _, fire in timers.update { $0.append(fire) } }
        let answers = AyuTestBox<[Answer]>([])
        bridge.setAnswerInvoker { _, _, _, completion in answers.update { $0.append(completion) } }
        let sent = AyuTestBox<[String]>([])
        func send(_ text: String) {
            var message = AyuPluginTelegramHookedMessage(peer: 5)
            message.message = text
            bridge.interceptSendMessage(account: 0, message: message) { decision in
                if case let .send(message, _) = decision { sent.update { $0.append(message.message ?? "") } }
            }
        }
        send("first")
        while answers.value.isEmpty { usleep(1000) }
        hooks.value = []
        send("second")
        bridge.queue.sync {}
        XCTAssertEqual(sent.value, [])
        timers.value[0]()
        let deadline = Date().addingTimeInterval(5)
        while sent.value.count < 2, Date() < deadline { usleep(1000) }
        XCTAssertEqual(sent.value, ["first", "second"])

        // With nothing out and nobody to ask the completion is synchronous, as it always was.
        send("third")
        XCTAssertEqual(sent.value, ["first", "second", "third"])
    }
}

/// The same with the real SDK in the real interpreter: a hook that blocks longer than the old two
/// seconds still decides the message, and one that spins is cut off by the interpreter's CPU budget.
@MainActor
final class AyuPluginEndToEndSendHookDeadlineTests: XCTestCase {
    func testABlockingHookDecidesTheMessageAndASpinningOneIsCutOff() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let bridge = AyuPluginTelegramBridge.shared
        bridge.bind(backend: SendHookBackend())
        defer {
            bridge.bind(backend: nil)
            stack.unbindApplication()
        }
        XCTAssertEqual(bridge.limits.sendHookAnswerTimeout, 30)
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_send_hook_deadline", """
        import time
        from base_plugin import BasePlugin, HookResult, HookStrategy
        \(AyuEndToEnd.recorder)


        class SlowHookPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("hook", lambda: type(self.add_on_send_message_hook()).__name__)

            def on_send_message_hook(self, account, params):
                if params.message == ".rate":
                    # Stands for a blocking HTTPS request: waiting, no CPU.
                    time.sleep(2.6)
                    params.message = "1 USD = 0.92 EUR"
                    return HookResult(strategy=HookStrategy.MODIFY, params=params)
                if params.message == ".spin":
                    while True:
                        pass
                return HookResult()
        """))
        XCTAssertEqual(stack.stored(id, "hook"), .string("Registration"))
        let order = AyuTestBox<[String]>([])
        @Sendable func send(_ text: String) async -> (String?, TimeInterval) {
            var message = AyuPluginTelegramHookedMessage(peer: 77)
            message.message = text
            let started = Date()
            let decision: AyuPluginTelegramSendDecision = await withCheckedContinuation { continuation in
                bridge.interceptSendMessage(account: 0, message: message) { decision in
                    order.update { $0.append(text) }
                    continuation.resume(returning: decision)
                }
            }
            guard case let .send(result, _) = decision else { return (nil, Date().timeIntervalSince(started)) }
            return (result.message, Date().timeIntervalSince(started))
        }

        // The command and the message typed right after it, as a user would send them.
        async let command = send(".rate")
        try await Task.sleep(nanoseconds: 100_000_000)
        async let next = send("thanks")
        let (converted, waited) = await command
        let (plain, _) = await next
        XCTAssertEqual(converted, "1 USD = 0.92 EUR", "The plugin's text is sent, not the command")
        XCTAssertGreaterThan(waited, 2.5, "Longer than the two seconds every hook used to have")
        XCTAssertEqual(plain, "thanks")
        XCTAssertEqual(order.value, [".rate", "thanks"])

        let (spun, cut) = await send(".spin")
        XCTAssertEqual(spun, ".spin", "A hook that never returns leaves the message as typed")
        XCTAssertLessThan(cut, 5, "Cut off by the CPU budget, long before the thirty seconds")
        let (after, _) = await send("still here")
        XCTAssertEqual(after, "still here")
        await stack.remove(id)
    }
}
