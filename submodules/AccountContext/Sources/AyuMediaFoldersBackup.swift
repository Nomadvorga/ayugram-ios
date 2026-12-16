import Foundation
import TelegramCore

extension AyuMediaFolders {
    public enum BackupError: Error, LocalizedError {
        case invalidFormat
        case unsupportedVersion
        case unsupportedFormat
        case missingKind
        case inactive
        case changedDuringExport

        public var errorDescription: String? {
            switch self {
            case .invalidFormat: return "Invalid media folders backup."
            case .unsupportedVersion: return "Unsupported media folders backup version."
            case .unsupportedFormat: return "Unsupported media folders backup format."
            case .missingKind: return "The backup does not contain this media kind."
            case .inactive: return "The media folders session is no longer active."
            case .changedDuringExport: return "Media folders changed during export. Please try again."
            }
        }
    }

    /// A validated, immutable import. Decode on a utility worker, show a confirmation, then pass
    /// this value to `restoreBackup(_:kind:whileActive:)` on a worker. Decoding never mutates a store.
    public struct Backup: @unchecked Sendable {
        fileprivate let states: [Kind: State]
        public let isOriginal: Bool
        public let originalUserId: Int64?
        public let folderCounts: [Kind: Int]

        public var kinds: [Kind] { Kind.allCases.filter { self.folderCounts[$0] != nil } }

        public func state(_ kind: Kind) -> State? { self.states[kind] }

        fileprivate init(states: [Kind: State], isOriginal: Bool = false, originalUserId: Int64? = nil) {
            self.states = states
            self.isOriginal = isOriginal
            self.originalUserId = originalUserId
            self.folderCounts = states.mapValues { $0.folders.count }
        }
    }

    /// Synchronous codec: call on a utility worker. Exports all three kinds by default, or one
    /// selected kind. Version 1 embeds the native State/Folder Codable representation, including
    /// source associations and pack aliases. Int64 values are encoded/decoded directly, without
    /// JSONSerialization, NSNumber or Double; consumers must also preserve JSON integer tokens.
    /// Account identities, filesystem paths, plugin settings and media bytes are not exported.
    public func backupData(kind: Kind? = nil, whileActive: () -> Bool = { true }) throws -> Data {
        try self.checkBackupActivity(whileActive)
        let snapshot = self.snapshot()
        var states: [String: State] = [:]
        for kind in kind.map({ [$0] }) ?? Kind.allCases {
            try self.checkBackupActivity(whileActive)
            guard let state = snapshot[kind] else { throw BackupError.missingKind }
            states[kind.rawValue] = state
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(AyuNativeMediaFoldersBackup(states: states))
        try self.checkBackupActivity(whileActive)
        guard snapshot == self.snapshot() else { throw BackupError.changedDuringExport }
        return data
    }

    /// Accepts native version 1, original `media_folders_backup` version 1 and the separate,
    /// unversioned `gif_folders_backup` consumed by original Media Folders 3.0. Native and full
    /// original backups require version 1; the original GIF restore path never reads version.
    /// All included kinds must validate before an import can be applied. Original backups contain
    /// document IDs and tab order (full backups also contain pack IDs/aliases), but no native
    /// source associations or All name/visibility. Those unavailable fields use native defaults.
    /// Original runtime preferences are deliberately outside the account-folder replacement.
    /// A UI importing an original backup must compare `originalUserId` with its Telegram user ID.
    public static func decodeBackup(_ data: Data) throws -> Backup {
        try Task.checkCancellation()
        do {
            let decoder = JSONDecoder()
            let header = try decoder.decode(AyuMediaFoldersBackupHeader.self, from: data)
            guard header.type == AyuNativeMediaFoldersBackup.type || header.type == "media_folders_backup" || header.type == "gif_folders_backup" else {
                throw BackupError.unsupportedFormat
            }
            if header.type != "gif_folders_backup" {
                guard try decoder.decode(AyuMediaFoldersBackupVersion.self, from: data).version == 1 else { throw BackupError.unsupportedVersion }
            }
            let backup: Backup
            if header.type == AyuNativeMediaFoldersBackup.type {
                let native = try decoder.decode(AyuNativeMediaFoldersBackup.self, from: data)
                var states: [Kind: State] = [:]
                for (name, state) in native.states {
                    guard let kind = Kind(rawValue: name) else { throw BackupError.invalidFormat }
                    states[kind] = state
                }
                guard !states.isEmpty else { throw BackupError.invalidFormat }
                backup = Backup(states: states)
            } else if header.type == "media_folders_backup" {
                let original = try decoder.decode(AyuOriginalMediaFoldersBackup.self, from: data)
                backup = Backup(states: original.states, isOriginal: true, originalUserId: original.userId)
            } else {
                let original = try decoder.decode(AyuOriginalGifFoldersBackup.self, from: data)
                backup = Backup(states: [.gif: original.state], isOriginal: true, originalUserId: original.userId)
            }
            try Task.checkCancellation()
            return backup
        } catch let error as BackupError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Never surface decoder contexts, imported strings or document URLs in diagnostics.
            throw BackupError.invalidFormat
        }
    }

    /// Synchronous convenience for an already confirmed import. Decode and replace on utility.
    /// A selected kind must exist; nil replaces exactly the kinds present in the file.
    public func restoreBackup(_ data: Data, kind: Kind? = nil, whileActive: () -> Bool = { true }) throws {
        try self.checkBackupActivity(whileActive)
        let backup = try Self.decodeBackup(data)
        try self.restoreBackup(backup, kind: kind, whileActive: whileActive)
    }

    /// Publishes all selected kinds in one generation-checked `replace`, preserving other kinds.
    /// Confirmation belongs to the caller. `whileActive` must be thread-safe and must not touch UI;
    /// it and task cancellation are checked again by the store immediately before publication.
    public func restoreBackup(_ backup: Backup, kind: Kind? = nil, whileActive: () -> Bool = { true }) throws {
        let states: [Kind: State]
        if let kind {
            guard let state = backup.states[kind] else { throw BackupError.missingKind }
            states = [kind: state]
        } else {
            states = backup.states
        }
        try self.checkBackupActivity(whileActive)
        guard self.replace(states, whileActive: { !Task.isCancelled && whileActive() }) else { throw BackupError.inactive }
    }

    /// Resets folder membership/order and restores the visible, default-named All tab. Nil resets
    /// all kinds atomically. Call on utility, after a destructive confirmation; failure throws.
    public func resetBackup(kind: Kind? = nil, whileActive: () -> Bool = { true }) throws {
        let states = Dictionary(uniqueKeysWithValues: (kind.map({ [$0] }) ?? Kind.allCases).map {
            ($0, State(allName: "", allHidden: false, order: ["all"]))
        })
        try self.checkBackupActivity(whileActive)
        guard self.replace(states, whileActive: { !Task.isCancelled && whileActive() }) else { throw BackupError.inactive }
    }

    private func checkBackupActivity(_ active: () -> Bool) throws {
        try Task.checkCancellation()
        // Empty replacement is the public, non-mutating check of this store's captured generation.
        guard self.replace([:], whileActive: { !Task.isCancelled && active() }) else { throw BackupError.inactive }
    }
}

private struct AyuMediaFoldersBackupHeader: Decodable {
    let type: String
}

private struct AyuMediaFoldersBackupVersion: Decodable {
    let version: Int
}

private struct AyuNativeMediaFoldersBackup: Codable {
    static let type = "ayu_media_folders_backup"
    let type: String
    let version: Int
    let states: [String: AyuMediaFolders.State]

    init(states: [String: AyuMediaFolders.State]) {
        self.type = Self.type
        self.version = 1
        self.states = states
    }

    private enum CodingKeys: String, CodingKey { case type, version, states }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try values.decode(String.self, forKey: .type)
        self.version = try values.decode(Int.self, forKey: .version)
        self.states = try values.decode([String: AyuStrictMediaFoldersState].self, forKey: .states).mapValues { $0.value }
    }
}

// Preferences intentionally use a lossy decoder to salvage intact siblings. An explicitly
// confirmed backup replacement must instead reject malformed supplied fields, never silently
// turn a damaged collection into an empty one. Missing older optional fields remain supported.
private struct AyuStrictMediaFoldersState: Decodable {
    let value: AyuMediaFolders.State
    private enum CodingKeys: String, CodingKey { case folders, allName, allHidden, order }

    init(from decoder: Decoder) throws {
        try Task.checkCancellation()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        _ = try values.decode([AyuStrictMediaFoldersFolder].self, forKey: .folders)
        if values.contains(.allName) { _ = try values.decode(String.self, forKey: .allName) }
        if values.contains(.allHidden) { _ = try values.decode(Bool.self, forKey: .allHidden) }
        if values.contains(.order) { _ = try values.decode([String].self, forKey: .order) }
        self.value = try AyuMediaFolders.State(from: decoder)
    }
}

private struct AyuStrictMediaFoldersFolder: Decodable {
    private enum CodingKeys: String, CodingKey { case id, name, files, packs, packNames, emojis, messages, sources }
    // Mirrors the native synthesized enum solely to strictly validate its private source records.
    private enum Member: Decodable {
        case file(EngineMedia.Id)
        case pack(Int64)
        case emoji(String)
        case message(AyuStrictMediaFoldersMessageId)
    }
    private struct Source: Decodable {
        let member: Member
        let message: AyuStrictMediaFoldersMessageId
    }

    init(from decoder: Decoder) throws {
        try Task.checkCancellation()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(String.self, forKey: .id)
        guard !id.isEmpty, id != "all" else { throw AyuMediaFolders.BackupError.invalidFormat }
        if values.contains(.name) { _ = try values.decode(String.self, forKey: .name) }
        if values.contains(.files) { _ = try values.decode([EngineMedia.Id].self, forKey: .files) }
        if values.contains(.packs) { _ = try values.decode([Int64].self, forKey: .packs) }
        if values.contains(.packNames) { _ = try values.decode([Int64: String].self, forKey: .packNames) }
        if values.contains(.emojis) { _ = try values.decode([String].self, forKey: .emojis) }
        if values.contains(.messages) { _ = try values.decode([AyuStrictMediaFoldersMessageId].self, forKey: .messages) }
        if values.contains(.sources) { _ = try values.decode([Source].self, forKey: .sources) }
    }
}

// PeerId's native Codable initializer asserts on noncanonical packed values instead of throwing.
// Validate its wire integers before State/Folder can invoke that initializer on an imported file.
private struct AyuStrictMediaFoldersMessageId: Decodable {
    private struct Peer: Decodable {
        private enum CodingKeys: String, CodingKey { case internalValue = "iv" }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let value = try values.decode(Int64.self, forKey: .internalValue)
            let bits = UInt64(bitPattern: value)
            // The canonical legacy sentinel represents namespace.max with a zero peer ID.
            if bits == 0x7fff_ffff_0000_0000 { return }
            let high = bits >> 35
            let namespace = (bits >> 32) & 7
            let low = bits & 0xffff_ffff
            guard high <= 0x00ff_ffff, !(high == 0 && namespace == 7 && low == 0) else {
                throw AyuMediaFolders.BackupError.invalidFormat
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case peerId, namespace, id }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        _ = try values.decode(Peer.self, forKey: .peerId)
        _ = try values.decode(Int32.self, forKey: .namespace)
        _ = try values.decode(Int32.self, forKey: .id)
    }
}

private struct AyuBackupExactInt64: Decodable {
    let value: Int64

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            guard let value = Int64(string), String(value) == string else { throw AyuMediaFolders.BackupError.invalidFormat }
            self.value = value
        } else {
            self.value = try container.decode(Int64.self)
        }
    }
}

/// Established by bounded, non-executing DEX inspection: doBackup writes type/version(1),
/// user_id, {gif,sticker,emoji}_folders and *_tab_order. Folders contain id/name/item_ids/packs;
/// promptPackName writes each nested pack's decimal id and alias name, in relative array order.
/// The separate GIF schema is decoded below; it does not share these collection keys.
private struct AyuOriginalMediaFoldersBackup: Decodable {
    let states: [AyuMediaFolders.Kind: AyuMediaFolders.State]
    let userId: Int64

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { self.stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private struct Pack: Decodable {
        let id: AyuBackupExactInt64
        let name: String
    }

    private struct Folder: Decodable {
        let id: String
        let name: String
        let item_ids: [AyuBackupExactInt64]
        let packs: [Pack]
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self.userId = try values.decode(AyuBackupExactInt64.self, forKey: Key("user_id")).value
        var states: [AyuMediaFolders.Kind: AyuMediaFolders.State] = [:]
        for kind in AyuMediaFolders.Kind.allCases {
            try Task.checkCancellation()
            let folders = try values.decode([Folder].self, forKey: Key(kind.rawValue + "_folders"))
            let order = try values.decode([String].self, forKey: Key(kind.rawValue + "_tab_order"))
            var native: [AyuMediaFolders.Folder] = []
            for folder in folders {
                guard !folder.id.isEmpty, folder.id != "all" else { throw AyuMediaFolders.BackupError.invalidFormat }
                let aliases = Dictionary(folder.packs.map { ($0.id.value, $0.name) }, uniquingKeysWith: { first, _ in first })
                native.append(AyuMediaFolders.Folder(id: folder.id, name: folder.name,
                    files: folder.item_ids.map { EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: $0.value) },
                    packs: folder.packs.map { $0.id.value }, packNames: aliases))
            }
            states[kind] = AyuMediaFolders.State(folders: native, allName: "", order: order)
        }
        self.states = states
    }
}

/// Static evidence: tracked blob 5a3fefec7ac4dbb006c5d31d6c72196eab8f2634,
/// SHA-256 bb3e68f483a50ceed1968bf6eaa2d92a3a89e641beed6afe5d929a844c2a714f;
/// bounded base64/zlib decoding yielded 100344 DEX bytes, with no plugin execution/import.
/// DEX offsets below are code units relative to the named method's instructions:
/// - handleBackupFile 105..125: type dispatch, user_id optLong(default 0), equality with
///   getSelfUserId, then showRestoreGifFoldersDialog. No version read on this path.
/// - getSelfUserId 0..10: UserConfig.selectedAccount -> getInstance -> getClientUserId.
/// - doRestoreGifFolders 8..21: missing folders defaults to []; 47..109: gif_ids takes
///   precedence even when empty, otherwise gifs accepts scalar IDs or objects with id.
/// - 131..150: empty strings and null references are omitted; 161..192: missing folder id/name
///   get defaults (native UUID/Folder defaults here); 195..217: items saved with no packs.
/// - 220..242: optional tab_order, optional hide_trending preference, active GIF tab -> all.
///   saveTabOrder 12..21 accepts an absent order. Other media kinds are untouched.
/// Metadata/preferences are excluded from native folder replacement as with the full schema.
/// Consumed collections and IDs validate strictly to avoid clearing a store on corrupt input.
private struct AyuOriginalGifFoldersBackup: Decodable {
    let state: AyuMediaFolders.State
    let userId: Int64

    private enum CodingKeys: String, CodingKey { case user_id, folders, tab_order }

    private struct DocumentId: Decodable {
        let value: Int64?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() || (try? value.decode(String.self)) == "" {
                self.value = nil
            } else {
                self.value = try AyuBackupExactInt64(from: decoder).value
            }
        }
    }

    private struct Gif: Decodable {
        let id: Int64?
        private enum CodingKeys: String, CodingKey { case id }

        init(from decoder: Decoder) throws {
            if let values = try? decoder.container(keyedBy: CodingKeys.self) {
                self.id = try values.decodeIfPresent(DocumentId.self, forKey: .id)?.value
            } else {
                self.id = try DocumentId(from: decoder).value
            }
        }
    }

    private struct Folder: Decodable {
        let value: AyuMediaFolders.Folder
        private enum CodingKeys: String, CodingKey { case id, name, gif_ids, gifs }

        init(from decoder: Decoder) throws {
            try Task.checkCancellation()
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let id = try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            guard !id.isEmpty, id != "all" else { throw AyuMediaFolders.BackupError.invalidFormat }
            let name = try values.decodeIfPresent(String.self, forKey: .name) ?? "Folder"
            let files: [Int64]
            if let ids = try values.decodeIfPresent([DocumentId].self, forKey: .gif_ids) {
                files = ids.compactMap { $0.value }
            } else {
                files = try values.decodeIfPresent([Gif].self, forKey: .gifs)?.compactMap { $0.id } ?? []
            }
            self.value = AyuMediaFolders.Folder(id: id, name: name,
                files: files.map { EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: $0) })
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.userId = try values.decode(AyuBackupExactInt64.self, forKey: .user_id).value
        let folders = try values.decodeIfPresent([Folder].self, forKey: .folders)?.map { $0.value } ?? []
        let order = try values.decodeIfPresent([String].self, forKey: .tab_order) ?? []
        self.state = AyuMediaFolders.State(folders: folders, allName: "", order: order)
    }
}

#if targetEnvironment(simulator)
extension AyuMediaFolders {
    /// Isolated utility-only integration probe; never changes global plugin preferences. Codec
    /// assertions always run. An active store also exercises actual restore/reset publication;
    /// an inactive store must reject both without mutation. The store's own behaviorProbe checks
    /// stale-generation publication with its private hook, unavailable to a separate source file.
    public static func backupBehaviorProbe() -> Bool {
        guard !Thread.isMainThread else { return false }
        let suite = "ayu.mediaFolders.backup.probe." + UUID().uuidString
        guard let defaults = AyuMediaFoldersBackupProbeDefaults(suiteName: suite) else { return false }
        let store = Self(account: "9007199254740993", defaults: defaults)
        let other = Self(account: "9007199254740994", defaults: defaults)
        let large: Int64 = 9_007_199_254_740_993
        let file = EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: large)
        let message = EngineMessage.Id(peerId: EnginePeer.Id(large), namespace: 0, id: Int32.max)
        var states: [Kind: State] = [:]
        for kind in Kind.allCases {
            let a = Folder(id: kind.rawValue + "-a", name: "Same", files: [file], packs: [Int64.max, large, Int64.min],
                packNames: [large: "Alias", Int64.max: "Last"], emojis: ["👩🏽‍💻"], messages: [message])
            let b = Folder(id: kind.rawValue + "-b", name: "Same")
            states[kind] = State(folders: [a, b], allName: "Everything", allHidden: true, order: [b.id, "all", a.id])
        }
        do {
            let active = store.replace(states)
            if active {
                // Exercise the private source association through the public membership API.
                for kind in Kind.allCases {
                    let id = kind.rawValue + "-a"
                    guard !store.toggle(kind, id: id, file: file),
                          store.toggle(kind, id: id, file: file, message: message) else { return false }
                }
            }
            let data = active ? try store.backupData() : try JSONEncoder().encode(AyuNativeMediaFoldersBackup(states: Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue, $0.value) })))
            let backup = try Self.decodeBackup(data)
            let expected = active ? store.snapshot() : states
            guard backup.kinds == Kind.allCases, !backup.isOriginal,
                  Kind.allCases.allSatisfy({ backup.state($0) == expected[$0] }),
                  other.snapshot().values.allSatisfy({ $0.folders.isEmpty }) else { return false }
            if active {
                try other.restoreBackup(backup)
                guard other.snapshot() == expected else { return false }
            }
            let before = store.snapshot()
            let revision = store.revision
            for version in ["0", "-1", "2", "true", "\"1\"", "1.5", "9223372036854775808"] {
                let invalid = Data("{\"type\":\"ayu_media_folders_backup\",\"version\":\(version),\"states\":{\"gif\":{\"folders\":[]}}}".utf8)
                do { _ = try Self.decodeBackup(invalid); return false } catch {}
                do { try store.restoreBackup(invalid); return false } catch {}
            }
            let malformed = Data("{\"type\":\"ayu_media_folders_backup\",\"version\":1,\"states\":{\"gif\":{\"folders\":[]},\"sticker\":{\"folders\":false}}}".utf8)
            do { _ = try Self.decodeBackup(malformed); return false } catch {}
            do { try store.restoreBackup(malformed); return false } catch {}
            let invalidPeer = Data("{\"type\":\"ayu_media_folders_backup\",\"version\":1,\"states\":{\"gif\":{\"folders\":[{\"id\":\"invalid\",\"messages\":[{\"peerId\":{\"iv\":9223372036854775807},\"namespace\":0,\"id\":1}]}]}}}".utf8)
            do { _ = try Self.decodeBackup(invalidPeer); return false } catch {}
            guard store.revision == revision, store.snapshot() == before else { return false }
            do { try store.resetBackup(whileActive: { false }); return false } catch {}
            do { try store.restoreBackup(data, whileActive: { false }); return false } catch {}
            guard store.revision == revision else { return false }
            let old = Data("{\"type\":\"ayu_media_folders_backup\",\"version\":1,\"states\":{\"gif\":{\"folders\":[{\"id\":\"old\",\"name\":\"Old\",\"packs\":[9007199254740993]}]}}}".utf8)
            guard try Self.decodeBackup(old).state(.gif)?.folders.first?.packNames == [:] else { return false }
            let original = Data("{\"type\":\"media_folders_backup\",\"version\":1,\"user_id\":9007199254740993,\"gif_folders\":[{\"id\":\"legacy\",\"name\":\"Same\",\"item_ids\":[\"9007199254740993\"],\"packs\":[{\"id\":\"9223372036854775807\",\"name\":\"Alias\"}]}],\"gif_tab_order\":[\"legacy\",\"all\"],\"sticker_folders\":[],\"sticker_tab_order\":[\"all\"],\"emoji_folders\":[],\"emoji_tab_order\":[\"all\"]}".utf8)
            let migrated = try Self.decodeBackup(original)
            guard migrated.isOriginal, migrated.originalUserId == large, migrated.state(.gif)?.folders.first?.files == [file],
                  migrated.state(.gif)?.folders.first?.packs == [Int64.max],
                  migrated.state(.gif)?.folders.first?.packNames == [Int64.max: "Alias"],
                  migrated.state(.gif)?.order == ["legacy", "all"] else { return false }
            guard try Self.originalGifBackupBehaviorProbe(defaults: defaults, active: active) else { return false }
            if !active {
                do { try store.restoreBackup(data); return false } catch {}
                do { try store.resetBackup(); return false } catch {}
                return store.snapshot() == before && store.revision == revision
            }
            try store.resetBackup(kind: .gif)
            guard store.state(.gif).folders.isEmpty, store.state(.gif).order == ["all"], !store.state(.gif).allHidden,
                  store.state(.gif).allName == "All GIFs",
                  store.state(.sticker) == backup.state(.sticker) else { return false }
            try store.restoreBackup(data, kind: .gif)
            guard store.state(.gif) == backup.state(.gif) else { return false }
            try store.resetBackup()
            return store.snapshot().values.allSatisfy { $0.folders.isEmpty && $0.order == ["all"] && !$0.allHidden && !$0.allName.isEmpty }
        } catch { return false }
    }

    private static func originalGifBackupBehaviorProbe(defaults: UserDefaults, active: Bool) throws -> Bool {
        // Entirely synthetic fixtures; no private persistence keys or plugin execution.
        let large: Int64 = 9_007_199_254_740_993
        let data = Data(#"{"type":"gif_folders_backup","user_id":"9007199254740993","folders":[{"id":"first","name":"Same","gif_ids":["9007199254740993",9223372036854775807,null,""],"gifs":[{"id":4}],"packs":[{"id":5}]},{"id":"second","name":"Same","gifs":[{"id":"-9223372036854775808"},"2",3,null,{}, {"id":""}]},{"id":"empty","gif_ids":[],"gifs":[4]},{"gifs":[]},{}],"tab_order":["second","all","first","empty"]}"#.utf8)
        let backup = try Self.decodeBackup(data)
        guard backup.isOriginal, backup.originalUserId == large,
              backup.kinds == [.gif], backup.state(.sticker) == nil, backup.state(.emoji) == nil,
              let state = backup.state(.gif), state.folders.count == 5,
              state.folders.prefix(3).map(\.id) == ["second", "first", "empty"],
              state.folders[0].files.map(\.id) == [Int64.min, 2, 3],
              state.folders[1].files.map(\.id) == [large, Int64.max],
              state.folders[0].name == state.folders[1].name,
              state.folders[2].files.isEmpty, state.folders.allSatisfy({ $0.packs.isEmpty }),
              Set(state.folders.map(\.id)).count == 5,
              state.order.prefix(4) == ["second", "all", "first", "empty"],
              state.allName.isEmpty, !state.allHidden else { return false }
        let empty = try Self.decodeBackup(Data(#"{"type":"gif_folders_backup","user_id":9007199254740993}"#.utf8))
        guard empty.state(.gif)?.folders.isEmpty == true, empty.state(.gif)?.order == ["all"] else { return false }
        // The original GIF path ignores version metadata; gif_ids:null uses the gifs fallback.
        let fallback = try Self.decodeBackup(Data(#"{"type":"gif_folders_backup","version":37,"user_id":9007199254740993,"folders":[{"id":"fallback","gif_ids":null,"gifs":[{"id":9007199254740993}]}],"tab_order":null}"#.utf8))
        guard fallback.state(.gif)?.folders.first?.files == [EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: large)] else { return false }

        let store = Self(account: "gif-backup-" + UUID().uuidString, defaults: defaults)
        let keep = State(folders: [Folder(id: "keep", name: "Keep")])
        guard store.replace(Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, keep) })) == active else { return false }
        let before = store.snapshot(), revision = store.revision
        let invalid = [
            #""folders":[]"#, #""user_id":false"#, #""user_id":"9223372036854775808""#,
            #""user_id":1,"folders":false"#, #""user_id":1,"folders":[null]"#,
            #""user_id":1,"folders":[{"id":"all"}]"#,
            #""user_id":1,"folders":[{"id":"good"},{"id":"bad","gif_ids":[false]}]"#,
            #""user_id":1,"folders":[{"id":"bad","gif_ids":["9223372036854775808"]}]"#,
            #""user_id":1,"folders":[{"id":"bad","gifs":[{"id":"not-an-id"}]}]"#,
            #""user_id":1,"tab_order":false"#
        ]
        for fields in invalid {
            let malformed = Data((#"{"type":"gif_folders_backup","# + fields + "}").utf8)
            do { _ = try Self.decodeBackup(malformed); return false } catch {}
            do { try store.restoreBackup(malformed); return false } catch {}
        }
        do { try store.restoreBackup(backup, kind: .sticker); return false } catch BackupError.missingKind {}
        do { try store.restoreBackup(backup, whileActive: { false }); return false } catch {}
        guard store.snapshot() == before, store.revision == revision else { return false }
        if !active {
            do { try store.restoreBackup(backup); return false } catch {}
            return store.snapshot() == before && store.revision == revision
        }
        try store.restoreBackup(backup)
        guard store.state(.gif).folders == state.folders, store.state(.gif).order == state.order,
              store.state(.sticker) == before[.sticker], store.state(.emoji) == before[.emoji] else { return false }
        try store.restoreBackup(empty)
        return store.state(.gif).folders.isEmpty && store.state(.gif).order == ["all"]
            && store.state(.sticker) == before[.sticker] && store.state(.emoji) == before[.emoji]
    }
}

// Async persistence is allowed to finish after the probe returns. Keep its writes in a locked
// in-memory suite, so no late writer can recreate a removed persistent test domain.
private final class AyuMediaFoldersBackupProbeDefaults: UserDefaults, @unchecked Sendable {
    private let probeLock = NSLock()
    private var values: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        self.probeLock.lock()
        defer { self.probeLock.unlock() }
        return self.values[defaultName]
    }
    override func string(forKey defaultName: String) -> String? { self.object(forKey: defaultName) as? String }
    override func data(forKey defaultName: String) -> Data? { self.object(forKey: defaultName) as? Data }
    override func set(_ value: Any?, forKey defaultName: String) {
        self.probeLock.lock()
        self.values[defaultName] = value
        self.probeLock.unlock()
    }
}
#endif
