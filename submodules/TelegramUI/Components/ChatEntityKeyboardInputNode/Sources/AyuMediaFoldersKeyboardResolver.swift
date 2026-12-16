import Foundation
import AccountContext
import EntityKeyboard
import PlatformRestrictionMatching
import SwiftSignalKit
import TelegramCore

struct AyuMediaFoldersKeyboardScope: Hashable {
    let account: String
    let generation: String
    let revision: UInt64
    let kind: AyuMediaFolders.Kind
    let folder: String
    let subtab: String
    let page: Int
}

/// A page is a presentation window, never a limit on persisted membership. Leaving a page releases
/// its decoded messages; revisiting an evicted page runs the same cancellable engine request.
enum AyuMediaFoldersKeyboardResolver {
    static let sourcePageSize = 16
    static let packPageSize = 128
    static let worker = Queue(name: "AyuMediaFolders.keyboard", qos: .utility)

    struct Item {
        let reference: FileMediaReference
        let source: EngineMessage.Id?
        let anchor: EngineMedia.Id?
        let pack: StickerPackReference?
    }

    struct Page {
        var items: [Item] = []
        var index = 0
        var count = 1
        var unavailable = 0
        var packTitle: String?
        var packCollectionId: EngineItemCollectionId?
    }

    private struct Source {
        let message: EngineMessage
        let files: [TelegramMediaFile]
    }

    static func packReference(_ file: TelegramMediaFile) -> StickerPackReference? {
        for attribute in file.attributes {
            switch attribute {
            case let .Sticker(_, reference, _) where !file.isCustomEmoji: return reference
            case let .CustomEmoji(_, _, _, reference) where file.isCustomEmoji: return reference
            default: break
            }
        }
        return nil
    }

    static func packId(_ reference: StickerPackReference?) -> Int64? {
        if case let .id(id, _)? = reference { return id }
        return nil
    }

    static func matchesPack(_ collection: EngineItemCollectionId, kind: AyuMediaFolders.Kind, id: Int64) -> Bool {
        guard collection.id == id else { return false }
        switch kind {
        case .emoji: return collection.namespace == Namespaces.ItemCollection.CloudEmojiPacks
        case .sticker: return collection.namespace == Namespaces.ItemCollection.CloudStickerPacks || collection.namespace == Namespaces.ItemCollection.CloudMaskPacks
        case .gif: return false
        }
    }

    private static func emojiIds(_ message: EngineRawMessage) -> Set<Int64> {
        var ids = Set<Int64>()
        for entity in message.textEntitiesAttribute?.entities ?? [] {
            if case let .CustomEmoji(_, id) = entity.type { ids.insert(id) }
        }
        if let richText = message.richText {
            ids.formUnion((richText.fullInstantPage ?? richText.instantPage).customEmojiFileIds)
        }
        return ids
    }

    private static func files(_ message: EngineRawMessage, resolved: [Int64: TelegramMediaFile] = [:]) -> [TelegramMediaFile] {
        let ids = self.emojiIds(message)
        var result = message.media.compactMap { $0 as? TelegramMediaFile }
        result += message.associatedMedia.values.compactMap { $0 as? TelegramMediaFile }.filter { $0.isCustomEmoji && ids.contains($0.fileId.id) }
        result += resolved.values.filter { $0.isCustomEmoji && ids.contains($0.fileId.id) }
        var seen = Set<EngineMedia.Id>()
        return result.filter { AyuMediaFolders.kind($0) != nil && seen.insert($0.fileId).inserted }.sorted { $0.fileId.id < $1.fileId.id }
    }

    private static func readable(_ message: EngineRawMessage, peer: EnginePeer, context: AccountContext) -> Bool {
        let contentSettings = context.currentContentSettings.with { $0 }
        guard message.id.namespace == Namespaces.Message.Cloud, message.id.id > 0,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message.isCopyProtected(), !message.containsSecretMedia, !message.isSelfExpiring,
              message.minAutoremoveOrClearTimeout == nil, message.paidContent == nil,
              !message.isRestricted(platform: "ios", contentSettings: contentSettings),
              peer.restrictionText(platform: "ios", contentSettings: contentSettings) == nil,
              !message.media.contains(where: { $0 is TelegramMediaExpiredContent || $0 is TelegramMediaPaidContent }) else { return false }
        switch peer {
        case let .channel(channel):
            return channel.participationStatus != .kicked && !(channel.participationStatus == .left && channel.username == nil && channel.usernames.isEmpty)
        case let .legacyGroup(group): return group.membership == .Member
        case let .user(user): return !user.isDeleted
        default: return false
        }
    }

    private static func inlineFiles(context: AccountContext, ids: [Int64], gate: AyuMediaFoldersKeyboardGate, offset: Int = 0, result: [Int64: TelegramMediaFile] = [:]) -> Signal<[Int64: TelegramMediaFile], NoError> {
        guard gate.isActive else { return .complete() }
        guard offset < ids.count else { return .single(result) }
        let end = min(ids.count, offset + 64)
        return context.engine.stickers.resolveInlineStickers(fileIds: Array(ids[offset ..< end]))
        |> deliverOn(self.worker)
        |> mapToSignal { files in
            var next = result
            next.merge(files, uniquingKeysWith: { _, new in new })
            return self.inlineFiles(context: context, ids: ids, gate: gate, offset: end, result: next)
        }
    }

    /// The final read happens after metadata/network work, so edits, deletions and protection changes
    /// cannot be accepted solely on the initial snapshot. Send validation forces the cloud read too.
    private static func source(context: AccountContext, id: EngineMessage.Id, refresh: Bool, gate: AyuMediaFoldersKeyboardGate) -> Signal<Source?, NoError> {
        guard gate.isActive else { return .complete() }
        guard id.namespace == Namespaces.Message.Cloud, id.id > 0, id.peerId.namespace != Namespaces.Peer.SecretChat else { return .single(nil) }
        return context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: refresh))
        |> `catch` { _ in .single(.result([])) }
        |> filter { if case .result = $0 { return true }; return false }
        |> take(1)
        |> deliverOn(self.worker)
        |> mapToSignal { result -> Signal<Source?, NoError> in
            guard gate.isActive else { return .complete() }
            guard case let .result(messages) = result, let message = messages.first(where: { $0.id == id }) else { return .single(nil) }
            let missing = self.emojiIds(message).subtracting(self.files(message).map { $0.fileId.id })
            let presence: Signal<Set<EngineMessage.Id>?, NoError> = refresh ? context.engine.messages.ayuUnavailableMessages([id]) : .single([])
            return combineLatest(self.inlineFiles(context: context, ids: Array(missing).sorted(), gate: gate), presence)
            |> mapToSignal { resolved, unavailable -> Signal<Source?, NoError> in
                // The cloud loader can return an old local message after a deleted/failed response.
                // Only a complete, positive server confirmation authorizes a refreshed source.
                guard gate.isActive else { return .complete() }
                guard let unavailable, unavailable.isEmpty else { return .single(nil) }
                return context.engine.data.get(
                    TelegramEngine.EngineData.Item.Messages.Message(id: id),
                    TelegramEngine.EngineData.Item.Peer.Peer(id: id.peerId),
                    TelegramEngine.EngineData.Item.Peer.CopyProtectionEnabled(id: id.peerId),
                    TelegramEngine.EngineData.Item.Peer.MyCopyProtectionEnabled(id: id.peerId)
                )
                |> deliverOn(self.worker)
                |> map { value, peer, protected, myProtected -> Source? in
                    guard gate.isActive, let value, let peer, !protected, !myProtected else { return nil }
                    let live = value._asMessage()
                    guard live.id == id, self.readable(live, peer: peer, context: context) else { return nil }
                    return Source(message: value, files: self.files(live, resolved: resolved))
                }
            }
        }
        |> timeout(20.0, queue: self.worker, alternate: .single(nil))
        |> take(1)
    }

    private static func reference(source: Source, file: TelegramMediaFile) -> FileMediaReference? {
        let raw = source.message._asMessage()
        if raw.media.contains(where: { ($0 as? TelegramMediaFile)?.fileId == file.fileId }) {
            let message = MessageReference(raw)
            guard message.id == raw.id else { return nil }
            return .message(message: message, media: file)
        } else if file.isCustomEmoji && self.emojiIds(raw).contains(file.fileId.id) {
            return .customEmoji(media: file)
        }
        return nil
    }

    static func resolve(context: AccountContext, folder: AyuMediaFolders.Folder, kind: AyuMediaFolders.Kind, subtab: String, page: Int, native: EmojiPagerContentComponent?, gate: AyuMediaFoldersKeyboardGate) -> Signal<Page, NoError> {
        guard gate.isActive else { return .complete() }
        if subtab.hasPrefix("pack:"), let pack = Int64(subtab.dropFirst(5)) {
            // An installed native group already supplies the complete pack and its normal references.
            if native?.contentItemGroups.contains(where: { group in
                guard !group.isFeatured, let collection = group.groupId.base as? EngineItemCollectionId else { return false }
                return self.matchesPack(collection, kind: kind, id: pack)
            }) == true {
                return .single(Page())
            }
            var known: StickerPackReference?
            for group in native?.contentItemGroups ?? [] {
                for item in group.items {
                    guard gate.isActive else { return .complete() }
                    if let file = item.itemFile, let reference = self.packReference(file._parse()), self.packId(reference) == pack {
                        known = reference
                        break
                    }
                }
                if known != nil { break }
            }
            return self.findPack(context: context, folder: folder, kind: kind, id: pack, known: known, gate: gate)
            |> mapToSignal { candidate -> Signal<Page, NoError> in
                guard gate.isActive else { return .complete() }
                guard let candidate else { return .single(Page(unavailable: 1)) }
                return self.packPage(context: context, reference: candidate.reference, kind: kind, id: pack, page: page, source: candidate.source, anchor: candidate.anchor, gate: gate)
            }
        }
        let count = max(1, (folder.messages.count + self.sourcePageSize - 1) / self.sourcePageSize)
        let index = max(0, min(count - 1, page))
        let start = min(folder.messages.count, index * self.sourcePageSize)
        let ids = Array(folder.messages[start ..< min(folder.messages.count, start + self.sourcePageSize)])
        func read(_ offset: Int, _ result: Page) -> Signal<Page, NoError> {
            guard gate.isActive else { return .complete() }
            guard offset < ids.count else { return .single(result) }
            return self.source(context: context, id: ids[offset], refresh: false, gate: gate)
            |> mapToSignal { source -> Signal<Page, NoError> in
                var next = result
                if let source {
                    for file in source.files where AyuMediaFolders.kind(file) == kind && AyuMediaFolders.contains(folder, file: file.fileId) {
                        guard gate.isActive else { return .complete() }
                        if let reference = self.reference(source: source, file: file) {
                            next.items.append(Item(reference: reference, source: source.message.id, anchor: file.fileId, pack: nil))
                        }
                    }
                } else {
                    next.unavailable += 1
                }
                return read(offset + 1, next)
            }
        }
        return read(0, Page(index: index, count: count))
    }

    private struct PackSource {
        let reference: StickerPackReference
        let source: EngineMessage.Id?
        let anchor: EngineMedia.Id?
    }

    private static func findPack(context: AccountContext, folder: AyuMediaFolders.Folder, kind: AyuMediaFolders.Kind, id: Int64, known: StickerPackReference?, gate: AyuMediaFoldersKeyboardGate) -> Signal<PackSource?, NoError> {
        guard gate.isActive else { return .complete() }
        if let known { return .single(PackSource(reference: known, source: nil, anchor: nil)) }
        let namespaces = kind == .emoji ? [Namespaces.ItemCollection.CloudEmojiPacks] : [Namespaces.ItemCollection.CloudStickerPacks, Namespaces.ItemCollection.CloudMaskPacks]
        func metadata(_ index: Int) -> Signal<PackSource?, NoError> {
            guard gate.isActive else { return .complete() }
            guard index < namespaces.count else { return self.findPackSource(context: context, folder: folder, kind: kind, id: id, gate: gate) }
            let collection = EngineItemCollectionId(namespace: namespaces[index], id: id)
            return context.engine.data.get(
                TelegramEngine.EngineData.Item.ItemCollections.InstalledPackInfos(namespace: collection.namespace),
                TelegramEngine.EngineData.Item.ItemCache.Item(collectionId: Namespaces.CachedItemCollection.cachedStickerPacks, id: CachedStickerPack.cacheKey(collection))
            )
            |> deliverOn(self.worker)
            |> mapToSignal { installed, entry -> Signal<PackSource?, NoError> in
                guard gate.isActive else { return .complete() }
                if let info = installed.first(where: { $0.id == collection })?.info as? StickerPackCollectionInfo {
                    return .single(PackSource(reference: .id(id: id, accessHash: info.accessHash), source: nil, anchor: nil))
                }
                if let info = entry?.get(CachedStickerPack.self)?.info, info.id == collection {
                    return .single(PackSource(reference: .id(id: id, accessHash: info.accessHash), source: nil, anchor: nil))
                }
                return metadata(index + 1)
            }
        }
        return metadata(0)
    }

    private static func findPackSource(context: AccountContext, folder: AyuMediaFolders.Folder, kind: AyuMediaFolders.Kind, id: Int64, gate: AyuMediaFoldersKeyboardGate, offset: Int = 0) -> Signal<PackSource?, NoError> {
        guard gate.isActive else { return .complete() }
        guard offset < folder.messages.count else { return .single(nil) }
        return self.source(context: context, id: folder.messages[offset], refresh: false, gate: gate)
        |> mapToSignal { source -> Signal<PackSource?, NoError> in
            guard gate.isActive else { return .complete() }
            let candidates = source?.files.filter { AyuMediaFolders.kind($0) == kind } ?? []
            if let file = candidates.first(where: { self.packId(self.packReference($0)) == id }), let reference = self.packReference(file) {
                return .single(PackSource(reference: reference, source: source?.message.id, anchor: file.fileId))
            }
            // A legacy short-name reference must be resolved to its actual ID before use.
            let named = candidates.filter { if case .name? = self.packReference($0) { return true }; return false }
            func namedPack(_ index: Int) -> Signal<PackSource?, NoError> {
                guard gate.isActive else { return .complete() }
                guard index < named.count else { return self.findPackSource(context: context, folder: folder, kind: kind, id: id, gate: gate, offset: offset + 1) }
                let file = named[index]
                guard let reference = self.packReference(file) else { return namedPack(index + 1) }
                return self.loadedPack(context: context, reference: reference, gate: gate)
                |> mapToSignal { value in
                    guard gate.isActive else { return .complete() }
                    if case let .result(info, items, _) = value, self.matchesPack(info.id, kind: kind, id: id), items.contains(where: { $0.file.fileId == file.fileId }) {
                        return .single(PackSource(reference: .id(id: id, accessHash: info.accessHash), source: source?.message.id, anchor: file.fileId))
                    }
                    return namedPack(index + 1)
                }
            }
            return namedPack(0)
        }
    }

    private static func loadedPack(context: AccountContext, reference: StickerPackReference, refresh: Bool = false, gate: AyuMediaFoldersKeyboardGate) -> Signal<LoadedStickerPack, NoError> {
        guard gate.isActive else { return .complete() }
        let signal = context.engine.stickers.loadedStickerPack(reference: reference, forceActualized: refresh, ignoreCache: refresh)
        |> filter { if case .fetching = $0 { return false }; return true }
        // A remote refresh can emit cached data first, then the actual result or deletion.
        // Wait for its final answer instead of cancelling at the first cached emission.
        // ignoreCache bypasses the installed-local early return during send-time validation;
        // ordinary display keeps that fast path. TelegramCore forwards this flag to its cache loader.
        let result = refresh ? (signal |> takeLast) : (signal |> take(1))
        return result
        |> timeout(20.0, queue: self.worker, alternate: .single(.none))
        |> take(1)
        |> deliverOn(self.worker)
    }

    private static func packPage(context: AccountContext, reference: StickerPackReference, kind: AyuMediaFolders.Kind, id: Int64, page: Int, source: EngineMessage.Id?, anchor: EngineMedia.Id?, gate: AyuMediaFoldersKeyboardGate) -> Signal<Page, NoError> {
        return self.loadedPack(context: context, reference: reference, gate: gate)
        |> map { result in
            guard gate.isActive, case let .result(info, items, _) = result, self.matchesPack(info.id, kind: kind, id: id) else { return Page(unavailable: 1) }
            let count = max(1, (items.count + self.packPageSize - 1) / self.packPageSize)
            let index = max(0, min(count - 1, page))
            let start = min(items.count, index * self.packPageSize)
            let reference = StickerPackReference.id(id: info.id.id, accessHash: info.accessHash)
            let files = items[start ..< min(items.count, start + self.packPageSize)].map {
                Item(reference: .stickerPack(stickerPack: reference, media: $0.file._parse()), source: source, anchor: anchor, pack: reference)
            }
            return Page(items: files, index: index, count: count, packTitle: info._parse().title, packCollectionId: info.id)
        }
    }

    static func validate(context: AccountContext, item: Item, gate: AyuMediaFoldersKeyboardGate) -> Signal<FileMediaReference?, NoError> {
        guard gate.isActive else { return .complete() }
        func validatePack() -> Signal<FileMediaReference?, NoError> {
            guard let pack = item.pack, let id = self.packId(pack), let kind = AyuMediaFolders.kind(item.reference.media) else { return .single(nil) }
            return self.loadedPack(context: context, reference: pack, refresh: true, gate: gate)
            |> map { value in
                guard gate.isActive, case let .result(info, files, _) = value, self.matchesPack(info.id, kind: kind, id: id),
                      let file = files.first(where: { $0.file.fileId == item.reference.media.fileId })?.file._parse(), AyuMediaFolders.kind(file) == kind else { return nil }
                return .stickerPack(stickerPack: .id(id: info.id.id, accessHash: info.accessHash), media: file)
            }
        }
        guard let id = item.source else { return validatePack() }
        return self.source(context: context, id: id, refresh: true, gate: gate)
        |> mapToSignal { source -> Signal<FileMediaReference?, NoError> in
            guard gate.isActive else { return .complete() }
            guard let source, let anchor = item.anchor, let file = source.files.first(where: { $0.fileId == anchor }) else { return .single(nil) }
            if let pack = item.pack {
                let sourcePack = self.packReference(file)
                if self.packId(sourcePack) == self.packId(pack) { return validatePack() }
                if case .name? = sourcePack, let sourcePack {
                    return self.loadedPack(context: context, reference: sourcePack, refresh: true, gate: gate)
                    |> mapToSignal { value in
                        guard gate.isActive else { return .complete() }
                        guard case let .result(info, items, _) = value, let id = self.packId(pack), let kind = AyuMediaFolders.kind(item.reference.media),
                              self.matchesPack(info.id, kind: kind, id: id), items.contains(where: { $0.file.fileId == anchor }) else { return .single(nil) }
                        return validatePack()
                    }
                }
                return .single(nil)
            }
            guard file.fileId == item.reference.media.fileId else { return .single(nil) }
            return .single(self.reference(source: source, file: file))
        }
    }
}
