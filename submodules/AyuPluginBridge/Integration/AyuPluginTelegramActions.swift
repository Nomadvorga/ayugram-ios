import Foundation

/// The state changes of `Python/protocol-telegram.md` ("State changes"): a closed set, one
/// operation each, so a backend lists exactly the ones it carries out. There is no generic
/// "call a controller method".
public enum AyuPluginTelegramAction: Sendable, Equatable {
    public enum FullPeerKind: String, Sendable, CaseIterable { case user, chat }

    /// `revoke` is Android's `forAll`. `dialogID` 0 is Android's `dialogId == 0`: `ids` are the account-wide
    /// ids of messages outside channels (private chats, basic groups, Saved Messages), whatever chat each is in.
    case deleteMessages(dialogID: Int64, ids: [Int32], revoke: Bool)
    /// Android's `cacheOnly`: the stored messages leave this device only; nothing is sent.
    case deleteMessagesLocally(dialogID: Int64, ids: [Int32])
    /// Marks the dialog's incoming messages up to the stored message `maxID` as read.
    case readDialog(dialogID: Int64, maxID: Int32)
    /// A boxed `Updates` to process as if the server had sent it.
    case processUpdates(Data)
    /// Marks every dialog that has unread messages as read: the main list (`folderID` 0), the
    /// archive (1) or, with a negative `folderID`, both. Any other folder holds no dialog.
    case readAllDialogs(folderID: Int32)
    /// Boxed `User` and `Chat` objects to merge into the peer cache.
    case storePeers(users: [Data], chats: [Data])
    /// Refresh the cached full info of a user, or of a group or channel, from the server.
    case loadFullPeer(kind: FullPeerKind, id: Int64)
    /// Moves dialogs of the chat list into the main list (`folderID` 0) or the archive (1) and
    /// unpins them. The one action with a result: Android's 0 (no dialog moved), 1, or 2 when
    /// the move made the archive appear.
    case addDialogsToFolder(dialogIDs: [Int64], folderID: Int32)
    /// Brings the installed sticker sets of one kind up to date with the server.
    case loadStickers(kind: StickerKind)
    /// Boxed music `Message` objects in the player's order (the next track follows) and the
    /// position of the one to start.
    case setPlaylist(messages: [Data], index: Int)
    /// Marks reactions as seen. `messageID` 0: every reaction of the dialog, told to the server
    /// (Android's `MessagesController.markReactionsAsRead(dialogId, 0)`). Otherwise the reactions of that
    /// one stored message, on this device only (`MessagesStorage.markMessageReactionsAsRead`).
    case readReactions(dialogID: Int64, messageID: Int32)
    /// Records on this device that the stories of a peer were read up to `maxID`, as when the server
    /// reports a read made elsewhere (Android's `StoriesController.markStoriesAsReadFromServer`).
    case readStories(dialogID: Int64, maxID: Int32)

    /// Android's `MediaDataController.TYPE_*` of the installed sets.
    public enum StickerKind: Int32, Sendable, CaseIterable { case stickers = 0, masks = 1, emoji = 5 }

    public static let deleteMessagesOperation = "telegram.action.delete_messages"
    public static let deleteMessagesLocallyOperation = "telegram.action.delete_messages_local"
    public static let readDialogOperation = "telegram.action.read_dialog"
    public static let readAllDialogsOperation = "telegram.action.read_all_dialogs"
    public static let processUpdatesOperation = "telegram.action.process_updates"
    public static let storePeersOperation = "telegram.action.store_peers"
    public static let loadFullPeerOperation = "telegram.action.load_full_peer"
    public static let addDialogsToFolderOperation = "telegram.action.add_dialogs_to_folder"
    public static let loadStickersOperation = "telegram.action.load_stickers"
    public static let setPlaylistOperation = "telegram.action.set_playlist"
    public static let readReactionsOperation = "telegram.action.read_reactions"
    public static let readStoriesOperation = "telegram.action.read_stories"

    public static let operations: Set<String> = [readReactionsOperation, readStoriesOperation, deleteMessagesLocallyOperation,
                                                 deleteMessagesOperation, readDialogOperation, readAllDialogsOperation,
                                                 processUpdatesOperation, storePeersOperation, loadFullPeerOperation,
                                                 addDialogsToFolderOperation, loadStickersOperation, setPlaylistOperation]

    public var operation: String {
        switch self {
        case .deleteMessages: return Self.deleteMessagesOperation
        case .deleteMessagesLocally: return Self.deleteMessagesLocallyOperation
        case .readDialog: return Self.readDialogOperation
        case .readAllDialogs: return Self.readAllDialogsOperation
        case .processUpdates: return Self.processUpdatesOperation
        case .storePeers: return Self.storePeersOperation
        case .loadFullPeer: return Self.loadFullPeerOperation
        case .addDialogsToFolder: return Self.addDialogsToFolderOperation
        case .loadStickers: return Self.loadStickersOperation
        case .setPlaylist: return Self.setPlaylistOperation
        case .readReactions: return Self.readReactionsOperation
        case .readStories: return Self.readStoriesOperation
        }
    }
}

public extension AyuPluginTelegramBackend {
    func perform(account: AyuPluginTelegramAccount, action: AyuPluginTelegramAction,
                 completion: @escaping @Sendable (Result<Int32?, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported(action.operation)))
    }
}

extension AyuPluginTelegramBridge {
    static let actionMessageLimit = 100
    static let actionPeerLimit = 200
    static let actionDialogLimit = 100
    static let actionPlaylistLimit = 100

    /// The arguments of one `telegram.action.*` call; closed and typed like every other operation.
    func action(_ operation: String, _ arguments: [String: AyuBridgeValue]) throws -> AyuPluginTelegramAction {
        switch operation {
        case AyuPluginTelegramAction.deleteMessagesOperation:
            try Self.closed(arguments, required: ["account", "dialog_id", "ids", "revoke"])
            // 0 names no dialog: Android then deletes by account-wide id (`messages.deleteMessages`).
            let dialogID = arguments["dialog_id"] == .integer(0) ? 0 : try Self.dialogID(arguments["dialog_id"], "dialog_id")
            guard let values = arguments["ids"]?.array, (1...Self.actionMessageLimit).contains(values.count) else {
                throw Self.invalid("ids must hold 1 to \(Self.actionMessageLimit) message ids")
            }
            let ids = try values.map { Int32(try Self.integer($0, 1...Int64(Int32.max), "ids")) }
            guard Set(ids).count == ids.count else { throw Self.invalid("ids must not repeat a message id") }
            return .deleteMessages(dialogID: dialogID, ids: ids, revoke: try Self.bool(arguments["revoke"], "revoke"))
        case AyuPluginTelegramAction.deleteMessagesLocallyOperation:
            try Self.closed(arguments, required: ["account", "dialog_id", "ids"])
            guard let values = arguments["ids"]?.array, (1...Self.actionMessageLimit).contains(values.count) else {
                throw Self.invalid("ids must hold 1 to \(Self.actionMessageLimit) message ids")
            }
            let ids = try values.map { Int32(try Self.integer($0, 1...Int64(Int32.max), "ids")) }
            guard Set(ids).count == ids.count else { throw Self.invalid("ids must not repeat a message id") }
            return .deleteMessagesLocally(dialogID: try Self.dialogID(arguments["dialog_id"], "dialog_id"), ids: ids)
        case AyuPluginTelegramAction.readDialogOperation:
            try Self.closed(arguments, required: ["account", "dialog_id", "max_id"])
            return .readDialog(dialogID: try Self.dialogID(arguments["dialog_id"], "dialog_id"),
                               maxID: Int32(try Self.integer(arguments["max_id"], 1...Int64(Int32.max), "max_id")))
        case AyuPluginTelegramAction.readAllDialogsOperation:
            try Self.closed(arguments, required: ["account", "folder_id"])
            return .readAllDialogs(folderID: Int32(try Self.integer(arguments["folder_id"], Self.int32Range, "folder_id")))
        case AyuPluginTelegramAction.processUpdatesOperation:
            try Self.closed(arguments, required: ["account", "updates"])
            return .processUpdates(try self.inbound(arguments["updates"], "updates"))
        case AyuPluginTelegramAction.storePeersOperation:
            try Self.closed(arguments, required: ["account", "users", "chats"])
            func objects(_ key: String) throws -> [Data] {
                guard let values = arguments[key]?.array, values.count <= Self.actionPeerLimit else {
                    throw Self.invalid(key + " must be a list of at most \(Self.actionPeerLimit) TL values")
                }
                return try values.map { try self.inbound($0, key) }
            }
            let users = try objects("users"), chats = try objects("chats")
            guard !(users.isEmpty && chats.isEmpty) else { throw Self.invalid("users and chats are both empty") }
            return .storePeers(users: users, chats: chats)
        case AyuPluginTelegramAction.loadFullPeerOperation:
            try Self.closed(arguments, required: ["account", "kind", "id"])
            guard let kind = arguments["kind"]?.string.flatMap(AyuPluginTelegramAction.FullPeerKind.init(rawValue:)) else {
                throw Self.invalid("kind must be user or chat")
            }
            return .loadFullPeer(kind: kind, id: try Self.integer(arguments["id"], 1...Int64.max, "id"))
        case AyuPluginTelegramAction.addDialogsToFolderOperation:
            try Self.closed(arguments, required: ["account", "dialog_ids", "folder_id"])
            guard let values = arguments["dialog_ids"]?.array, (1...Self.actionDialogLimit).contains(values.count) else {
                throw Self.invalid("dialog_ids must hold 1 to \(Self.actionDialogLimit) dialog ids")
            }
            let dialogIDs = try values.map { try Self.dialogID($0, "dialog_ids") }
            guard Set(dialogIDs).count == dialogIDs.count else { throw Self.invalid("dialog_ids must not repeat a dialog id") }
            return .addDialogsToFolder(dialogIDs: dialogIDs, folderID: Int32(try Self.integer(arguments["folder_id"], 0...1, "folder_id")))
        case AyuPluginTelegramAction.loadStickersOperation:
            try Self.closed(arguments, required: ["account", "type"])
            guard let kind = AyuPluginTelegramAction.StickerKind(rawValue: Int32(try Self.integer(arguments["type"], Self.int32Range, "type"))) else {
                throw Self.invalid("type must be 0 (stickers), 1 (masks) or 5 (emoji packs)")
            }
            return .loadStickers(kind: kind)
        case AyuPluginTelegramAction.setPlaylistOperation:
            try Self.closed(arguments, required: ["account", "messages", "index"])
            guard let values = arguments["messages"]?.array, (1...Self.actionPlaylistLimit).contains(values.count) else {
                throw Self.invalid("messages must hold 1 to \(Self.actionPlaylistLimit) TL values")
            }
            let messages = try values.map { try self.inbound($0, "messages") }
            guard Set(messages).count == messages.count else { throw Self.invalid("messages must not repeat a message") }
            return .setPlaylist(messages: messages, index: Int(try Self.integer(arguments["index"], 0...Int64(messages.count - 1), "index")))
        case AyuPluginTelegramAction.readReactionsOperation:
            try Self.closed(arguments, required: ["account", "dialog_id", "message_id"])
            return .readReactions(dialogID: try Self.dialogID(arguments["dialog_id"], "dialog_id"),
                                  messageID: Int32(try Self.integer(arguments["message_id"], 0...Int64(Int32.max), "message_id")))
        case AyuPluginTelegramAction.readStoriesOperation:
            try Self.closed(arguments, required: ["account", "dialog_id", "max_id"])
            return .readStories(dialogID: try Self.dialogID(arguments["dialog_id"], "dialog_id"),
                                maxID: Int32(try Self.integer(arguments["max_id"], 1...Int64(Int32.max), "max_id")))
        default:
            throw AyuBridgeFailure.unsupported(operation)
        }
    }

    /// The wire value of what the backend answered: `null`, or for the one action that has a
    /// result its integer, which must be one Android returns.
    static func actionResult(_ action: AyuPluginTelegramAction, _ result: Int32?) throws -> AyuBridgeValue {
        guard case .addDialogsToFolder = action else { return .null }
        guard let result, (0...2).contains(result) else {
            throw AyuBridgeFailure("invalid_state", "Telegram backend returned an invalid folder result")
        }
        return .integer(Int64(result))
    }
}
