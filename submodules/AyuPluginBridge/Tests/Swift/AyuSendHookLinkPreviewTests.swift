import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// The link preview of an outgoing text in the send-message hook: `webPage` is shown, `mediaWebPage` can be answered.
final class AyuSendHookLinkPreviewTests: XCTestCase {
    private let page = Data([0xb2, 0x45, 0x9c, 0xe8, 0, 0, 0, 0])
    private let media = Data([0x3b, 0x0c, 0xf1, 0xdd, 0, 0, 0, 0, 1, 2, 3, 4])
    private let resized = Data([0x3b, 0x0c, 0xf1, 0xdd, 2, 0, 0, 0, 1, 2, 3, 4])

    private func message(preview: Bool) -> AyuPluginTelegramHookedMessage {
        var message = AyuPluginTelegramHookedMessage(peer: -77)
        message.message = "listen https://music.example/track/1"
        if preview { message.webPage = self.page; message.mediaWebPage = self.media }
        return message
    }

    func testTheHookIsShownTheLoadedPreview() {
        let shown = AyuPluginTelegramBridge.hookParameters(self.message(preview: true))
        XCTAssertEqual(shown["webPage"], AyuPluginTelegramTL.encode(self.page))
        XCTAssertEqual(shown["mediaWebPage"], AyuPluginTelegramTL.encode(self.media))
        let plain = AyuPluginTelegramBridge.hookParameters(self.message(preview: false))
        XCTAssertNil(plain["webPage"])
        XCTAssertNil(plain["mediaWebPage"])
    }

    func testAnAnswerMayResizeOrClearThePreviewOfAMessageThatHasOne() throws {
        let current = self.message(preview: true)
        let (same, untouched) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": AyuPluginTelegramTL.encode(self.media)], current: current, limit: 1024))
        XCTAssertEqual(untouched, [])
        XCTAssertEqual(same, current)

        let (changed, fields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": AyuPluginTelegramTL.encode(self.resized)], current: current, limit: 1024))
        XCTAssertEqual(fields, ["mediaWebPage"])
        XCTAssertEqual(changed.mediaWebPage, self.resized)
        XCTAssertEqual(changed.webPage, self.page)

        let (cleared, clearedFields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": .null], current: current, limit: 1024))
        XCTAssertEqual(clearedFields, ["mediaWebPage"])
        XCTAssertNil(cleared.mediaWebPage)
        XCTAssertEqual(cleared.webPage, self.page)

        // Not a TL value, too large, the page itself, or a preview for a message without one: the answer is void.
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": .string("small")], current: current, limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": AyuPluginTelegramTL.encode(self.resized)], current: current, limit: 8))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["webPage": AyuPluginTelegramTL.encode(self.page)], current: current, limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": AyuPluginTelegramTL.encode(self.resized)], current: self.message(preview: false), limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["mediaWebPage": .null], current: self.message(preview: false), limit: 1024))
    }
}
