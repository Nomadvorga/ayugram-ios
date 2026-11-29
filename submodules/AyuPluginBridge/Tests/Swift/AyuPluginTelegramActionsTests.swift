import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `telegram.action.*` on the bridge side against a fake backend: what is declared, how the
/// arguments are validated, and what reaches the backend.
private final class ActionBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    let listed = AyuTestBox<Set<String>>(AyuPluginTelegramAction.operations)
    let performed = AyuTestBox<[(Int64, AyuPluginTelegramAction)]>([])
    let failure = AyuTestBox<AyuPluginTelegramBackendError?>(nil)
    let answers = AyuTestBox(true)
    let result = AyuTestBox<Int32?>(nil)

    var operations: Set<String> { self.listed.value }
    var sendMessageParameters: Set<String> { [] }
    var sendHookMutableFields: Set<String> { [] }

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("telegram.request")
    }
    func connectionState(account: AyuPluginTelegramAccount,
                         completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("telegram.connection")))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("send"))) }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("edit"))) }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
              completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("peer"))) }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32],
                  completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("messages"))) }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("navigate"))) }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool,
                  completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("path"))) }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("load"))) }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data,
                        completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) { completion(.failure(.unsupported("cancel"))) }
    func player(action: AyuPluginTelegramPlayerAction,
                completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("player")))
    }
    func perform(account: AyuPluginTelegramAccount, action: AyuPluginTelegramAction,
                 completion: @escaping @Sendable (Result<Int32?, AyuPluginTelegramBackendError>) -> Void) {
        self.performed.update { $0.append((account.index, action)) }
        guard self.answers.value else { return }
        completion(self.failure.value.map { .failure($0) } ?? .success(self.result.value))
    }
}

/// A backend that predates the actions: it lists them by mistake and inherits the default `perform`.
private final class LegacyBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    var operations: Set<String> { AyuPluginTelegramAction.operations }
    var sendMessageParameters: Set<String> { [] }
    var sendHookMutableFields: Set<String> { [] }
    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        throw AyuPluginTelegramBackendError.unsupported("telegram.request")
    }
    func connectionState(account: AyuPluginTelegramAccount,
                         completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {}
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {}
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit,
                     completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {}
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64,
              completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {}
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32],
                  completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {}
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {}
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool,
                  completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {}
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32,
                  completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {}
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data,
                        completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {}
    func player(action: AyuPluginTelegramPlayerAction,
                completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {}
}

private func boxed(_ constructor: UInt32, words: Int = 1) -> Data {
    var data = Data()
    for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(truncatingIfNeeded: constructor >> UInt32(shift))) }
    data.append(Data(count: words * 4))
    return data
}
private func wire(_ data: Data) -> AyuBridgeValue { .object(["tl": .string(data.base64EncodedString())]) }

final class AyuPluginTelegramActionsTests: XCTestCase {
    private func makeBridge(_ backend: AyuPluginTelegramBackend) -> AyuPluginTelegramBridge {
        var limits = AyuPluginTelegramBridge.Limits()
        limits.stateReadTimeout = 0.3
        let bridge = AyuPluginTelegramBridge(limits: limits, containerRoots: [NSTemporaryDirectory()])
        bridge.setEnvironment(.init(account: { index in
            index == 0 || index == 3 ? AyuPluginTelegramAccount(index: index, identity: UUID(), userID: 100 + index) : nil
        }, screen: { nil }, legacySendHooks: { [] }))
        bridge.bind(backend: backend)
        return bridge
    }

    private func call(_ bridge: AyuPluginTelegramBridge, _ operation: String, _ arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        let context = AyuBridgeAdapterContext(pluginID: "alpha", resolveCallback: { _ in throw AyuBridgeFailure.unsupported("callback") },
                                              resolve: { _ in throw AyuBridgeFailure.unsupported("snapshot") })
        let outcome = AyuTestBox<Result<AyuBridgeValue, Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            outcome.value = Result {
                let prepared = try bridge.prepareCall(pluginID: "alpha", operation: operation, arguments: arguments, context: context)
                guard case let .value(value) = prepared.result else { throw AyuBridgeFailure("invalid_state", "Unexpected result kind") }
                prepared.commit(value)
                return value
            }
            done.signal()
        }
        done.wait()
        return try XCTUnwrap(outcome.value).get()
    }

    private func code(_ body: @autoclosure () throws -> AyuBridgeValue, file: StaticString = #filePath, line: UInt = #line) -> String? {
        do { _ = try body(); XCTFail("Expected a bridge failure", file: file, line: line); return nil }
        catch { return (error as? AyuBridgeFailure)?.code }
    }

    private func ids(_ values: [Int64]) -> AyuBridgeValue { .array(values.map { .integer($0) }) }

    func testOnlyListedActionsAreDeclaredAndServed() throws {
        let backend = ActionBackend()
        backend.listed.value = [AyuPluginTelegramAction.deleteMessagesOperation, "telegram.action.unknown"]
        let bridge = self.makeBridge(backend)
        XCTAssertEqual(bridge.capabilities, ["telegram.action.delete_messages"], "An action the bridge does not know is never declared")
        let read: [String: AyuBridgeValue] = ["account": .integer(0), "dialog_id": .integer(5), "max_id": .integer(9)]
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.read_dialog", read)), "UNSUPPORTED_API")
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.unknown", ["account": .integer(0)])), "UNSUPPORTED_API")
        XCTAssertTrue(backend.performed.value.isEmpty)
        backend.listed.value = AyuPluginTelegramAction.operations
        XCTAssertEqual(bridge.capabilities, AyuPluginTelegramAction.operations.sorted())
        XCTAssertEqual(try self.call(bridge, "telegram.action.read_dialog", read), .null)
        XCTAssertEqual(backend.performed.value.map(\.1), [.readDialog(dialogID: 5, maxID: 9)])
    }

    func testABackendWithoutPerformRefuses() throws {
        let bridge = self.makeBridge(LegacyBackend())
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.load_full_peer",
                                               ["account": .integer(0), "kind": .string("user"), "id": .integer(7)])), "UNSUPPORTED_API")
    }

    func testDeleteMessagesArguments() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let operation = "telegram.action.delete_messages"
        func arguments(_ change: (inout [String: AyuBridgeValue]) -> Void = { _ in }) -> [String: AyuBridgeValue] {
            var result: [String: AyuBridgeValue] = ["account": .integer(3), "dialog_id": .integer(-1_000_000_000_123), "ids": self.ids([7, 9]), "revoke": .bool(true)]
            change(&result)
            return result
        }
        XCTAssertEqual(try self.call(bridge, operation, arguments()), .null)
        XCTAssertEqual(backend.performed.value.map(\.0), [3])
        XCTAssertEqual(backend.performed.value.map(\.1), [.deleteMessages(dialogID: -1_000_000_000_123, ids: [7, 9], revoke: true)])
        backend.performed.value = []
        let invalid: [(inout [String: AyuBridgeValue]) -> Void] = [
            { $0["revoke"] = nil }, { $0["revoke"] = .integer(1) }, { $0["topic"] = .integer(1) }, { $0["dialog_id"] = .integer(Int64.min) },
            { $0["dialog_id"] = .string("0") }, { $0["dialog_id"] = nil },
            { $0["ids"] = self.ids([]) }, { $0["ids"] = self.ids(Array(1...101)) }, { $0["ids"] = self.ids([0]) }, { $0["ids"] = self.ids([-4]) },
            { $0["ids"] = self.ids([4, 4]) }, { $0["ids"] = .array([.string("4")]) }, { $0["ids"] = self.ids([Int64(Int32.max) + 1]) },
        ]
        for change in invalid { XCTAssertEqual(self.code(try self.call(bridge, operation, arguments(change))), "INVALID_ARGUMENTS") }
        XCTAssertEqual(self.code(try self.call(bridge, operation, arguments { $0["account"] = .integer(1) })), "ACCOUNT_UNAVAILABLE")
        XCTAssertTrue(backend.performed.value.isEmpty, "A refused call never reaches the backend")
        XCTAssertEqual(try self.call(bridge, operation, arguments { $0["ids"] = self.ids(Array(1...100)); $0["revoke"] = .bool(false) }), .null)
        XCTAssertEqual(backend.performed.value.map(\.1), [.deleteMessages(dialogID: -1_000_000_000_123, ids: Array(1...100), revoke: false)])
        // Android's `dialogId == 0`: the ids are account-wide ids of messages outside channels.
        backend.performed.value = []
        XCTAssertEqual(try self.call(bridge, operation, arguments { $0["dialog_id"] = .integer(0); $0["revoke"] = .bool(false) }), .null)
        XCTAssertEqual(backend.performed.value.map(\.1), [.deleteMessages(dialogID: 0, ids: [7, 9], revoke: false)])
    }

    /// Android's `cacheOnly`: its own operation, cloud ids of one known dialog, nothing about revoking.
    func testALocalDeletionIsItsOwnActionAndTakesOneDialogsCloudIds() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let operation = "telegram.action.delete_messages_local"
        func arguments(_ change: (inout [String: AyuBridgeValue]) -> Void = { _ in }) -> [String: AyuBridgeValue] {
            var result: [String: AyuBridgeValue] = ["account": .integer(3), "dialog_id": .integer(-55), "ids": self.ids([7, 9])]
            change(&result)
            return result
        }
        XCTAssertEqual(try self.call(bridge, operation, arguments()), .null)
        XCTAssertEqual(backend.performed.value.map(\.1), [.deleteMessagesLocally(dialogID: -55, ids: [7, 9])])
        XCTAssertEqual(AyuPluginTelegramAction.deleteMessagesLocally(dialogID: 1, ids: [1]).operation, operation)
        backend.performed.value = []
        let invalid: [(inout [String: AyuBridgeValue]) -> Void] = [
            { $0["revoke"] = .bool(false) }, { $0["dialog_id"] = .integer(0) }, { $0["dialog_id"] = nil }, { $0["ids"] = self.ids([]) },
            { $0["ids"] = self.ids(Array(1...101)) }, { $0["ids"] = self.ids([0]) }, { $0["ids"] = self.ids([-4]) }, { $0["ids"] = self.ids([4, 4]) },
        ]
        for change in invalid { XCTAssertEqual(self.code(try self.call(bridge, operation, arguments(change))), "INVALID_ARGUMENTS") }
        XCTAssertTrue(backend.performed.value.isEmpty, "A refused call never reaches the backend")
        backend.listed.value = [AyuPluginTelegramAction.deleteMessagesOperation]
        XCTAssertEqual(self.code(try self.call(bridge, operation, arguments())), "UNSUPPORTED_API")
    }

    func testReadProcessStoreAndLoadArguments() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let updates = boxed(0x74ae4240, words: 4), user = boxed(0x31774388, words: 3), chat = boxed(0x41cbf256, words: 5)
        XCTAssertEqual(try self.call(bridge, "telegram.action.process_updates", ["account": .integer(0), "updates": wire(updates)]), .null)
        XCTAssertEqual(try self.call(bridge, "telegram.action.store_peers", ["account": .integer(0), "users": .array([wire(user)]), "chats": .array([wire(chat)])]), .null)
        XCTAssertEqual(try self.call(bridge, "telegram.action.store_peers", ["account": .integer(0), "users": .array([]), "chats": .array([wire(chat)])]), .null)
        XCTAssertEqual(try self.call(bridge, "telegram.action.load_full_peer", ["account": .integer(0), "kind": .string("chat"), "id": .integer(44)]), .null)
        for folder in [Int64(-1), 0, 1] {
            XCTAssertEqual(try self.call(bridge, "telegram.action.read_all_dialogs", ["account": .integer(0), "folder_id": .integer(folder)]), .null)
        }
        XCTAssertEqual(backend.performed.value.map(\.1), [.processUpdates(updates), .storePeers(users: [user], chats: [chat]),
                                                          .storePeers(users: [], chats: [chat]), .loadFullPeer(kind: .chat, id: 44),
                                                          .readAllDialogs(folderID: -1), .readAllDialogs(folderID: 0), .readAllDialogs(folderID: 1)])
        backend.performed.value = []
        let refused: [(String, [String: AyuBridgeValue])] = [
            ("telegram.action.read_dialog", ["account": .integer(0), "dialog_id": .integer(5), "max_id": .integer(0)]),
            ("telegram.action.read_dialog", ["account": .integer(0), "dialog_id": .integer(5)]),
            ("telegram.action.read_all_dialogs", ["account": .integer(0)]),
            ("telegram.action.read_all_dialogs", ["account": .integer(0), "folder_id": .string("0")]),
            ("telegram.action.read_all_dialogs", ["account": .integer(0), "folder_id": .integer(Int64(Int32.max) + 1)]),
            ("telegram.action.read_all_dialogs", ["account": .integer(0), "folder_id": .integer(0), "dialog_id": .integer(5)]),
            ("telegram.action.process_updates", ["account": .integer(0), "updates": .string("AAAA")]),
            ("telegram.action.process_updates", ["account": .integer(0), "updates": .object(["tl": .string("AAA=")])]),
            ("telegram.action.process_updates", ["account": .integer(0), "updates": wire(updates), "from_queue": .bool(false)]),
            ("telegram.action.store_peers", ["account": .integer(0), "users": .array([]), "chats": .array([])]),
            ("telegram.action.store_peers", ["account": .integer(0), "users": .array([wire(user)])]),
            ("telegram.action.store_peers", ["account": .integer(0), "users": .array(Array(repeating: wire(user), count: 201)), "chats": .array([])]),
            ("telegram.action.store_peers", ["account": .integer(0), "users": .array([.integer(1)]), "chats": .array([])]),
            ("telegram.action.load_full_peer", ["account": .integer(0), "kind": .string("channel"), "id": .integer(44)]),
            ("telegram.action.load_full_peer", ["account": .integer(0), "kind": .string("user"), "id": .integer(-44)]),
        ]
        for (operation, arguments) in refused { XCTAssertEqual(self.code(try self.call(bridge, operation, arguments)), "INVALID_ARGUMENTS", operation) }
        XCTAssertTrue(backend.performed.value.isEmpty)
    }

    func testAddDialogsToFolderAnswersTheBackendsResult() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let operation = "telegram.action.add_dialogs_to_folder"
        func arguments(_ ids: [Int64], _ folder: Int64) -> [String: AyuBridgeValue] {
            ["account": .integer(0), "dialog_ids": self.ids(ids), "folder_id": .integer(folder)]
        }
        for (result, folder) in [(Int32(0), Int64(1)), (1, 0), (2, 1)] {
            backend.result.value = result
            XCTAssertEqual(try self.call(bridge, operation, arguments([42, -1_000_000_000_123], folder)), .integer(Int64(result)))
        }
        XCTAssertEqual(backend.performed.value.map(\.1), [.addDialogsToFolder(dialogIDs: [42, -1_000_000_000_123], folderID: 1),
                                                          .addDialogsToFolder(dialogIDs: [42, -1_000_000_000_123], folderID: 0),
                                                          .addDialogsToFolder(dialogIDs: [42, -1_000_000_000_123], folderID: 1)])
        // A backend that answers nothing, or a number Android never returns, is not passed on.
        for result in [nil, Int32(3), -1] {
            backend.result.value = result
            XCTAssertEqual(self.code(try self.call(bridge, operation, arguments([42], 1))), "INVALID_STATE")
        }
        // Every other action answers null whatever the backend said.
        backend.result.value = 2
        XCTAssertEqual(try self.call(bridge, "telegram.action.read_all_dialogs", ["account": .integer(0), "folder_id": .integer(0)]), .null)
        backend.performed.value = []
        var extra = arguments([42], 1)
        extra["pinned_num"] = .integer(0)
        let refused: [[String: AyuBridgeValue]] = [
            arguments([], 1), arguments(Array(1...101), 1), arguments([42, 42], 1), arguments([0], 1), arguments([42], 2), arguments([42], -1),
            ["account": .integer(0), "dialog_ids": .integer(42), "folder_id": .integer(1)],
            ["account": .integer(0), "dialog_ids": .array([.string("42")]), "folder_id": .integer(1)],
            ["account": .integer(0), "dialog_ids": self.ids([42])], extra,
        ]
        for arguments in refused { XCTAssertEqual(self.code(try self.call(bridge, operation, arguments)), "INVALID_ARGUMENTS") }
        XCTAssertEqual(self.code(try self.call(bridge, operation, ["account": .integer(1), "dialog_ids": self.ids([42]), "folder_id": .integer(1)])), "ACCOUNT_UNAVAILABLE")
        XCTAssertTrue(backend.performed.value.isEmpty, "A refused call never reaches the backend")
        XCTAssertEqual(try self.call(bridge, operation, arguments(Array(1...100), 0)), .integer(2))
    }

    func testLoadStickersAndSetPlaylistArguments() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let stickers = "telegram.action.load_stickers", playlist = "telegram.action.set_playlist"
        for kind in [Int64(0), 1, 5] {
            XCTAssertEqual(try self.call(bridge, stickers, ["account": .integer(3), "type": .integer(kind)]), .null)
        }
        // A music message is opaque here: the bridge bounds and counts the objects, the backend reads them.
        let first = boxed(0x3ae56482, words: 4), second = boxed(0x3ae56482, words: 5)
        backend.result.value = 1
        XCTAssertEqual(try self.call(bridge, playlist, ["account": .integer(0), "messages": .array([wire(first), wire(second)]), "index": .integer(1)]), .null,
                       "The playlist answers null whatever the backend said")
        backend.result.value = nil
        XCTAssertEqual(backend.performed.value.map(\.0), [3, 3, 3, 0])
        XCTAssertEqual(backend.performed.value.map(\.1), [.loadStickers(kind: .stickers), .loadStickers(kind: .masks), .loadStickers(kind: .emoji),
                                                          .setPlaylist(messages: [first, second], index: 1)])
        backend.performed.value = []
        let many = (0..<101).map { wire(boxed(0x3ae56482, words: 4 + $0)) }
        let refused: [(String, [String: AyuBridgeValue])] = [
            (stickers, ["account": .integer(0)]), (stickers, ["account": .integer(0), "type": .integer(2)]),
            (stickers, ["account": .integer(0), "type": .integer(4)]), (stickers, ["account": .integer(0), "type": .string("0")]),
            (stickers, ["account": .integer(0), "type": .integer(0), "cache": .bool(true)]),
            (playlist, ["account": .integer(0), "messages": .array([]), "index": .integer(0)]),
            (playlist, ["account": .integer(0), "messages": .array(many), "index": .integer(0)]),
            (playlist, ["account": .integer(0), "messages": .array([wire(first), wire(first)]), "index": .integer(0)]),
            (playlist, ["account": .integer(0), "messages": .array([wire(first)]), "index": .integer(1)]),
            (playlist, ["account": .integer(0), "messages": .array([wire(first)]), "index": .integer(-1)]),
            (playlist, ["account": .integer(0), "messages": .array([wire(first)])]),
            (playlist, ["account": .integer(0), "messages": .array([.string("AAAA")]), "index": .integer(0)]),
            (playlist, ["account": .integer(0), "messages": wire(first), "index": .integer(0)]),
            (playlist, ["account": .integer(0), "messages": .array([wire(first)]), "index": .integer(0), "merge_dialog_id": .integer(0)]),
        ]
        for (operation, arguments) in refused { XCTAssertEqual(self.code(try self.call(bridge, operation, arguments)), "INVALID_ARGUMENTS", operation) }
        XCTAssertEqual(self.code(try self.call(bridge, stickers, ["account": .integer(1), "type": .integer(0)])), "ACCOUNT_UNAVAILABLE")
        XCTAssertTrue(backend.performed.value.isEmpty, "A refused call never reaches the backend")
        XCTAssertEqual(try self.call(bridge, playlist, ["account": .integer(0), "messages": .array(Array(many.prefix(100))), "index": .integer(99)]), .null)
        // A backend without the app's player does not list the playlist, and then it is not served.
        backend.listed.value.remove(playlist)
        XCTAssertFalse(bridge.capabilities.contains(playlist))
        XCTAssertEqual(self.code(try self.call(bridge, playlist, ["account": .integer(0), "messages": .array([wire(first)]), "index": .integer(0)])), "UNSUPPORTED_API")
    }

    func testBackendFailuresAndSilenceAreReported() throws {
        let backend = ActionBackend()
        let bridge = self.makeBridge(backend)
        let arguments: [String: AyuBridgeValue] = ["account": .integer(0), "dialog_id": .integer(5), "max_id": .integer(9)]
        backend.failure.value = .invalidArguments("max_id is not a stored message of the dialog")
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.read_dialog", arguments)), "INVALID_ARGUMENTS")
        backend.failure.value = .unsupported("telegram.action.read_dialog")
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.read_dialog", arguments)), "UNSUPPORTED_API")
        backend.failure.value = nil
        backend.answers.value = false
        XCTAssertEqual(self.code(try self.call(bridge, "telegram.action.read_dialog", arguments)), "TIMEOUT")
    }
}
