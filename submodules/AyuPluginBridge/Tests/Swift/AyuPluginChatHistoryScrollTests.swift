import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

@MainActor final class AyuPluginChatHistoryScrollTests: XCTestCase {
    @MainActor private final class History: AyuPluginChatHistory {
        var pluginHistoryIdentity = UUID()
        var steps: [Int32] = []
        var current: (@MainActor () -> Bool)?
        var screen = AyuPluginScreenSnapshot(identity: UUID(), accountIndex: 1, dialogID: -42,
            telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: -42, topicID: 7, chatMode: 0))

        func pluginCanScroll(_ direction: Int32) -> Bool { direction < 0 }
        func pluginScroll(_ dy: Int32, generation: UUID, isCurrent: @escaping @MainActor () -> Bool) {
            self.steps.append(dy)
            self.current = isCurrent
        }
    }

    private func prepare(_ provider: AyuPluginApplicationBridge, dy: Int64 = -90) async throws -> AyuBridgeProviderResult {
        let registry = try provider.classRegistry()
        return try await Task.detached {
            let empty = AyuBridgeAdapterContext(pluginID: "test", resolveCallback: { _ in throw AyuBridgeFailure.unsupported("callback") },
                                                resolve: { _ in throw AyuBridgeFailure.unsupported("reference") })
            let fragment = try provider.prepareCall(pluginID: "test", operation: "client.call", arguments: [
                "name": .string("get_last_fragment"), "args": .array([]), "kwargs": .object([:])], context: empty)
            guard case let .instance(name, fields) = fragment.result else { throw AyuBridgeFailure.unsupported("fragment") }
            let context = AyuBridgeAdapterContext(pluginID: "test", resolveCallback: { _ in throw AyuBridgeFailure.unsupported("callback") },
                resolve: { ref in
                    guard ref == .string("fragment") else { throw AyuBridgeFailure.unsupported("reference") }
                    return AyuBridgeAdapterSnapshot(className: name, state: fields)
                })
            let list = try provider.prepareCall(pluginID: "test", operation: "client.call", arguments: [
                "name": .string("get_chat_list_view"), "args": .array([.string("fragment")]),
                "kwargs": .object(["account": .integer(1), "dialog_id": .integer(-42), "topic_id": .integer(7), "chat_mode": .integer(0)])
            ], context: context)
            guard case let .instance(type, state) = list.result, type == "org.telegram.ui.Components.RecyclerListView",
                  let adapter = registry.adapters[type], let scroll = adapter.methods["smoothScrollBy"],
                  let canScroll = adapter.methods["canScrollVertically"] else { throw AyuBridgeFailure.unsupported("history") }
            try adapter.validateState(state)
            var receiver = state
            guard case .value(.bool(true)) = try canScroll(&receiver, [.integer(-1)], context),
                  case .value(.bool(false)) = try canScroll(&receiver, [.integer(1)], context),
                  case let .prepared(effect) = try scroll(&receiver, [.integer(0), .integer(dy), .null], context) else {
                throw AyuBridgeFailure.unsupported("history result")
            }
            return effect
        }.value
    }

    private func flush() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }

    private func bind(_ history: History) -> AyuPluginApplicationBridge {
        let provider = AyuPluginApplicationBridge()
        provider.updateAccounts([AyuPluginAccountSnapshot(index: 1, identity: UUID(), userID: 12)], selected: 1)
        provider.bindScreen(screen: { history.screen }, presenter: { nil }, chatHistory: { history })
        return provider
    }

    func testCommitRollbackAndGenerationRevocation() async throws {
        let history = History()
        let provider = self.bind(history)
        let cancelled = try await self.prepare(provider, dy: 2000)
        cancelled.rollback()
        let first = try await self.prepare(provider)
        first.commit(.null)
        XCTAssertTrue(history.steps.isEmpty)
        await self.flush()
        XCTAssertEqual(history.steps, [-90])
        let firstFrame = try XCTUnwrap(history.current)
        XCTAssertTrue(firstFrame())
        let pending = try await self.prepare(provider)
        pending.commit(.null)
        provider.detach(pluginID: "test")
        let next = try await self.prepare(provider, dy: 12)
        next.commit(.null)
        await self.flush()
        XCTAssertEqual(history.steps, [-90, 12])
        XCTAssertFalse(firstFrame())
        XCTAssertEqual(history.current?(), true)
        provider.invalidatePresentations()
        XCTAssertEqual(history.current?(), false)
    }

    func testQueuedScrollCannotFollowScreenHistoryTopicOrAccount() async throws {
        let history = History()
        let provider = self.bind(history)
        let original = history.screen
        for change in 0..<4 {
            history.screen = original
            let pending = try await self.prepare(provider)
            pending.commit(.null)
            switch change {
            case 0: history.screen = AyuPluginScreenSnapshot(identity: UUID(), accountIndex: 1, dialogID: -42, telegram: original.telegram)
            case 1: history.pluginHistoryIdentity = UUID()
            case 2: history.screen = AyuPluginScreenSnapshot(identity: original.identity, accountIndex: 1, dialogID: -42,
                telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: -42, topicID: 8, chatMode: 0))
            default: provider.updateAccounts([AyuPluginAccountSnapshot(index: 1, identity: UUID(), userID: 13)], selected: 1)
            }
            await self.flush()
            XCTAssertTrue(history.steps.isEmpty)
        }
    }
}
