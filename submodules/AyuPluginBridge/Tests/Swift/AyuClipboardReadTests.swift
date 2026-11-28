import Foundation
import XCTest
@testable import AyuPluginBridge

/// `read_clipboard`: the pasteboard's text for `ClipboardManager.getPrimaryClip`, and the question whether it has text.
@MainActor
final class AyuClipboardReadTests: XCTestCase {
    private func call(_ host: AyuPluginNativeHost, _ operation: String, _ arguments: [String: AyuBridgeValue] = [:]) async throws -> AyuBridgeValue {
        let body: AyuBridgeValue = .object(["version": .integer(1), "id": .string("5"), "plugin_id": .string("alpha"), "operation": .string(operation), "arguments": .object(arguments)])
        let text = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        let result = await Task.detached { host.dispatch(text, owner: "alpha") }.value
        return try JSONDecoder().decode(AyuBridgeValue.self, from: Data(result.utf8))
    }

    private func read(_ host: AyuPluginNativeHost, peek: AyuBridgeValue?, args: [AyuBridgeValue] = []) async throws -> AyuBridgeValue {
        try await self.call(host, "client.call", ["name": .string("read_clipboard"), "args": .array(args), "kwargs": .object(peek.map { ["peek": $0] } ?? [:])])
    }

    func testTextIsReadOnlyWhenAskedForAndOnlyOnAVisibleScreen() async throws {
        let content = AyuTestBox<String?>("copied text")
        let reads = AyuTestBox<[Bool]>([])
        let provider = AyuPluginApplicationBridge(clipboardWriter: { _ in }, clipboardReader: { peek in
            reads.update { $0.append(peek) }
            return content.value
        })
        let host = AyuPluginNativeHost(defaults: UserDefaults(suiteName: "AyuClipboardReadTests." + UUID().uuidString)!, provider: provider,
                                       classRegistry: try provider.classRegistry(), trustedOwner: { "alpha" }, callback: { _, _, _ in })
        let authorized = try await self.call(host, "plugin.authorize")
        XCTAssertEqual(authorized["result"], .bool(true))

        // No screen, no clipboard: the pasteboard is not touched.
        var answer = try await self.read(host, peek: .bool(false))
        XCTAssertEqual(answer["error"]["code"], .string("SCREEN_UNAVAILABLE"))
        XCTAssertEqual(reads.value, [])

        provider.updateAccounts([AyuPluginAccountSnapshot(index: 0, identity: UUID(), userID: 42)], selected: 0)
        let screen = AyuPluginScreenSnapshot(identity: UUID(), accountIndex: 0, dialogID: 42)
        provider.bindScreen(screen: { screen }, presenter: { nil })

        answer = try await self.read(host, peek: .bool(true))
        XCTAssertEqual(answer["result"], .object(["text": .bool(true)]))
        answer = try await self.read(host, peek: .bool(false))
        XCTAssertEqual(answer["result"], .object(["text": .string("copied text")]))
        // The question whether there is text never reads it.
        XCTAssertEqual(reads.value, [true, false])

        content.value = nil
        answer = try await self.read(host, peek: .bool(true))
        XCTAssertEqual(answer["result"], .object(["text": .bool(false)]))
        answer = try await self.read(host, peek: .bool(false))
        XCTAssertEqual(answer["result"], .object(["text": .null]))

        content.value = String(repeating: "x", count: AyuPluginApplicationBridge.clipboardReadBytes + 1)
        answer = try await self.read(host, peek: .bool(false))
        XCTAssertEqual(answer["error"]["code"], .string("RESOURCE_LIMIT"))

        for (peek, args) in [(nil, []), (AyuBridgeValue.integer(1), []), (.bool(false), [.string("x")])] as [(AyuBridgeValue?, [AyuBridgeValue])] {
            answer = try await self.read(host, peek: peek, args: args)
            XCTAssertEqual(answer["error"]["code"], .string("INVALID_ARGUMENTS"))
        }
    }
}
