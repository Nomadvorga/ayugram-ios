import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// The quote of an outgoing reply in the send-message hook: `replyQuote` is shown with the replied message and can be answered.
final class AyuSendHookReplyQuoteTests: XCTestCase {
    private let replied = Data([0x01, 0x02, 0x03, 0x04, 0, 0, 0, 0])
    private let bold = Data([0xbd, 0x61, 0x0b, 0xc9, 0, 0, 0, 0, 5, 0, 0, 0])

    private func message(reply: Bool = true, quote: AyuPluginTelegramReplyQuote? = nil) -> AyuPluginTelegramHookedMessage {
        var message = AyuPluginTelegramHookedMessage(peer: -77)
        message.message = "answer"
        if reply {
            message.replyTo = AyuPluginTelegramMessageReference(dialogID: -77, messageID: 41, message: self.replied)
            message.replyToMessageID = 41
        }
        message.replyQuote = quote
        return message
    }

    private func wire(_ text: String, _ offset: AyuBridgeValue, _ entities: [Data] = []) -> AyuBridgeValue {
        .object(["text": .string(text), "offset": offset, "entities": .array(entities.map(AyuPluginTelegramTL.encode))])
    }

    func testTheHookIsShownTheQuoteOfADescribedReply() {
        let quote = AyuPluginTelegramReplyQuote(text: "quick", offset: 6, entities: [self.bold])
        let shown = AyuPluginTelegramBridge.hookParameters(self.message(quote: quote))
        XCTAssertEqual(shown["replyQuote"], self.wire("quick", .integer(6), [self.bold]))
        XCTAssertEqual(AyuPluginTelegramBridge.hookParameters(self.message(quote: AyuPluginTelegramReplyQuote(text: "quick", offset: nil, entities: [])))["replyQuote"],
                       self.wire("quick", .null))
        XCTAssertNil(AyuPluginTelegramBridge.hookParameters(self.message())["replyQuote"])
        // A reply a hook of the chain moved is an id without its message: the quote is not shown without it.
        var moved = self.message(quote: quote)
        moved.replyToMessageID = 42
        XCTAssertNil(AyuPluginTelegramBridge.hookParameters(moved)["replyQuote"])
        XCTAssertNil(AyuPluginTelegramBridge.hookParameters(moved)["replyToMsg"])
    }

    func testAnAnswerMaySetReplaceOrClearTheQuoteOfAReply() throws {
        let plain = self.message()
        let (set, fields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyQuote": self.wire("The quick brown fox", .integer(2), [self.bold])], current: plain, limit: 1024))
        XCTAssertEqual(fields, ["replyQuote"])
        XCTAssertEqual(set.replyQuote, AyuPluginTelegramReplyQuote(text: "The quick brown fox", offset: 2, entities: [self.bold]))
        XCTAssertEqual(set.replyToMessageID, 41)

        let (same, untouched) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyQuote": self.wire("The quick brown fox", .integer(2), [self.bold]), "replyToMsg": .integer(41)], current: set, limit: 1024))
        XCTAssertEqual(untouched, [])
        XCTAssertEqual(same, set)

        let (unplaced, _) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyQuote": self.wire("fox", .null)], current: set, limit: 1024))
        XCTAssertEqual(unplaced.replyQuote, AyuPluginTelegramReplyQuote(text: "fox", offset: nil, entities: []))

        let (cleared, clearedFields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyQuote": .null], current: set, limit: 1024))
        XCTAssertEqual(clearedFields, ["replyQuote"])
        XCTAssertNil(cleared.replyQuote)
        XCTAssertEqual(cleared.replyToMessageID, 41)

        // A hook that moves the reply and leaves the quote alone loses the quote; one that answers both keeps its own.
        let (movedReply, movedFields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyToMsg": .integer(42)], current: set, limit: 1024))
        XCTAssertEqual(movedFields, ["replyToMsg"])
        XCTAssertNil(movedReply.replyQuote)
        let (both, _) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["replyToMsg": .integer(42), "replyQuote": self.wire("other", .integer(0))], current: set, limit: 1024))
        XCTAssertEqual(both.replyQuote?.text, "other")
        XCTAssertEqual(both.replyToMessageID, 42)
    }

    func testAQuoteThatCannotBeSentVoidsTheAnswer() {
        let plain = self.message()
        func answer(_ value: AyuBridgeValue, current: AyuPluginTelegramHookedMessage? = nil, more: [String: AyuBridgeValue] = [:]) -> Bool {
            AyuPluginTelegramBridge.modifiedMessage(more.merging(["replyQuote": value]) { $1 }, current: current ?? plain, limit: 1024) != nil
        }
        XCTAssertTrue(answer(self.wire("quick", .integer(6))))
        XCTAssertFalse(answer(.string("quick")))
        XCTAssertFalse(answer(self.wire("", .integer(0))))
        XCTAssertFalse(answer(self.wire("quick", .integer(-1))))
        XCTAssertFalse(answer(self.wire("quick", .string("6"))))
        XCTAssertFalse(answer(.object(["text": .string("quick"), "offset": .integer(6)])))
        XCTAssertFalse(answer(.object(["text": .string("quick"), "offset": .integer(6), "entities": .array([]), "message": .integer(41)])))
        XCTAssertFalse(answer(.object(["text": .string("quick"), "offset": .integer(6), "entities": .array([.string("bold")])])))
        XCTAssertFalse(answer(self.wire(String(repeating: "x", count: 4097), .integer(0))))
        XCTAssertTrue(answer(self.wire(String(repeating: "x", count: 4096), .integer(0))))
        // An entity past the request limit, a quote for a message that is not a reply, and one whose reply the same answer removes.
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["replyQuote": self.wire("quick", .integer(6), [self.bold])], current: plain, limit: 8))
        XCTAssertFalse(answer(self.wire("quick", .integer(6)), current: self.message(reply: false)))
        XCTAssertFalse(answer(self.wire("quick", .integer(6)), more: ["replyToMsg": .null]))
        XCTAssertTrue(answer(.null, current: self.message(reply: false)))
    }
}
