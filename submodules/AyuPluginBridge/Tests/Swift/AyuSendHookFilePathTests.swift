import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// A backend that only says which send-hook fields it applies; nothing else is asked of it here.
private final class FilePathBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String>

    init(mutable: Set<String>) { self.sendHookMutableFields = mutable }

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

/// A send-message hook that puts another file in place of the one being sent (`params.path`, a copy the
/// plugin stripped of metadata): the message goes out with that file or not at all.
@MainActor
final class AyuSendHookFilePathTests: XCTestCase {
    private func message(path: String?) -> AyuPluginTelegramHookedMessage {
        var message = AyuPluginTelegramHookedMessage(peer: -77)
        message.caption = ""
        message.path = path
        return message
    }

    func testAnAnswerMayReplaceTheFileOfAMessageSentFromALocalFile() throws {
        let current = self.message(path: "/tmp/original.jpg")
        let (changed, fields) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["path": .string("/tmp/clean.jpg")], current: current, limit: 1024))
        XCTAssertEqual(fields, ["path"])
        XCTAssertEqual(changed.path, "/tmp/clean.jpg")
        let (same, untouched) = try XCTUnwrap(AyuPluginTelegramBridge.modifiedMessage(["path": .string("/tmp/original.jpg")], current: current, limit: 1024))
        XCTAssertEqual(untouched, [])
        XCTAssertEqual(same, current)
        // A message without a local file has none to replace; a path is absolute, a string, bounded.
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["path": .string("/tmp/clean.jpg")], current: self.message(path: nil), limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["path": .string("clean.jpg")], current: current, limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["path": .null], current: current, limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["path": .integer(1)], current: current, limit: 1024))
        XCTAssertNil(AyuPluginTelegramBridge.modifiedMessage(["path": .string("/" + String(repeating: "a", count: 5000))], current: current, limit: 1024))
        // An answer that names the file stops the message when it cannot be applied; any other answer leaves it unchanged.
        XCTAssertTrue(AyuPluginTelegramBridge.stopsWhenRefused(["path": .string("/tmp/clean.jpg"), "caption": .string("")]))
        XCTAssertFalse(AyuPluginTelegramBridge.stopsWhenRefused(["caption": .string("x"), "peer": .integer(5)]))
    }

    private static let plugin = """
    import os
    import shutil
    from base_plugin import BasePlugin, HookResult, HookStrategy


    class FilePlugin(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook()

        def on_send_message_hook(self, account, params):
            mode = params.caption
            if mode == "untouched":
                return HookResult()
            original = getattr(params, "path", None)
            cleaned = (original or "/nonexistent/none") + (".absent" if mode == "missing" else ".clean")
            if original is not None and mode != "missing":
                shutil.copyfile(original, cleaned)
            setattr(params, "path", cleaned)
            if mode == "raise":
                raise RuntimeError("synthetic failure after the file was replaced")
            if mode == "default":
                return HookResult()
            return HookResult(strategy=HookStrategy.MODIFY, params=params)
    """

    private func send(_ mode: String, path: String?) async -> String {
        var message = self.message(path: path)
        message.caption = mode
        let decision = await withCheckedContinuation { continuation in
            AyuPluginTelegramBridge.shared.interceptSendMessage(account: 0, message: message) { continuation.resume(returning: $0) }
        }
        guard case let .send(sent, _) = decision else { return "<cancelled>" }
        return sent.path ?? "<no file>"
    }

    func testTheHookReplacesTheFileOrTheMessageIsNotSent() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        AyuPluginTelegramBridge.shared.bind(backend: FilePathBackend(mutable: ["message", "caption", "entities", "notify", "path"]))
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-send-hook-path-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("photo.jpg").path
        try Data([0xff, 0xd8, 0xff, 0xe1, 1, 2, 3, 4]).write(to: URL(fileURLWithPath: original))

        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_send_hook_path", Self.plugin))
        XCTAssertTrue(AyuPluginTelegramBridge.shared.hasSendMessageHooks)

        let replaced = await self.send("replace", path: original)
        XCTAssertEqual(replaced, original + ".clean", "The message goes out with the plugin's file")
        XCTAssertEqual(FileManager.default.contents(atPath: original + ".clean"), FileManager.default.contents(atPath: original))
        let untouched = await self.send("untouched", path: original)
        XCTAssertEqual(untouched, original)
        // Android hands the hook the object it sends: a replaced file stays replaced whatever the hook returns.
        let inPlace = await self.send("default", path: original)
        XCTAssertEqual(inPlace, original + ".clean")
        let failed = await self.send("raise", path: original)
        XCTAssertEqual(failed, original + ".clean")
        // A replacement that cannot be sent stops the message; the original file never goes out in its place.
        let missing = await self.send("missing", path: original)
        XCTAssertEqual(missing, "<cancelled>")
        let attached = await self.send("attach", path: nil)
        XCTAssertEqual(attached, "<cancelled>")

        // A backend that cannot swap the file: the same hook stops the message.
        AyuPluginTelegramBridge.shared.bind(backend: FilePathBackend(mutable: ["message", "caption", "entities", "notify"]))
        let refused = await self.send("replace", path: original)
        XCTAssertEqual(refused, "<cancelled>")
        let passed = await self.send("untouched", path: original)
        XCTAssertEqual(passed, original)
        await stack.remove(id)
    }
}
