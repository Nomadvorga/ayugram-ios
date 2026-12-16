import Foundation
import AccountContext
import EntityKeyboard
import TelegramCore

/// Constructed only on the utility queue. The UI keeps one published page per kind; inactive
/// projections are evicted by both entry count and item cost and are rebuilt on demand.
final class AyuMediaFoldersKeyboardCatalog {
    struct Key: Hashable {
        let scope: AyuMediaFoldersKeyboardScope
        let sourceVersion: UInt64
    }

    let key: Key
    let page: AyuMediaFoldersKeyboardResolver.Page
    let emoji: EmojiPagerContentComponent?
    let gif: GifPagerContentComponent?

    init?(key: Key, folder: AyuMediaFolders.Folder?, page: AyuMediaFoldersKeyboardResolver.Page, emoji: EmojiPagerContentComponent?, gif: GifPagerContentComponent?, gate: AyuMediaFoldersKeyboardGate, makeAction: (AyuMediaFoldersKeyboardResolver.Item) -> EntityKeyboardMediaAction) {
        guard gate.isActive else { return nil }
        self.key = key
        self.page = page
        let pack = key.scope.subtab.hasPrefix("pack:") ? Int64(key.scope.subtab.dropFirst(5)) : nil
        if let emoji {
            var seen = Set<EmojiPagerContentComponent.ItemContent.Id>()
            var content: [EmojiPagerContentComponent.ItemGroup] = []
            for group in emoji.contentItemGroups {
                guard gate.isActive else { return nil }
                // Featured groups contain previews. Whole-pack tabs use the complete resolver page.
                if pack != nil && group.isFeatured { continue }
                let groupPack = group.groupId.base as? EngineItemCollectionId
                var items: [EmojiPagerContentComponent.Item] = []
                for item in group.items {
                    guard gate.isActive else { return nil }
                    guard let folder else { continue }
                    let matches: Bool
                    if let pack {
                        matches = groupPack.map { AyuMediaFoldersKeyboardResolver.matchesPack($0, kind: key.scope.kind, id: pack) } == true || item.itemFile.map { AyuMediaFoldersKeyboardResolver.packId(AyuMediaFoldersKeyboardResolver.packReference($0._parse())) == pack } == true
                    } else if let file = item.itemFile {
                        matches = AyuMediaFolders.contains(folder, file: file.fileId)
                    } else if case let .staticEmoji(value) = item.content {
                        matches = AyuMediaFolders.contains(folder, emoji: value)
                    } else {
                        matches = false
                    }
                    if matches && seen.insert(item.content.id).inserted { items.append(item) }
                }
                guard !items.isEmpty else { continue }
                let title = pack.flatMap { folder?.packNames[$0] } ?? group.title
                content.append(Self.copy(group, title: title, items: items))
            }
            var additional: [EmojiPagerContentComponent.Item] = []
            for resolved in page.items {
                guard gate.isActive else { return nil }
                let file = resolved.reference.media
                guard AyuMediaFolders.kind(file) == key.scope.kind, seen.insert(.animation(.file(file.fileId))).inserted else { continue }
                let accessor = TelegramMediaFile.Accessor(file)
                let animation = EntityKeyboardAnimationData(file: accessor, partialReference: resolved.reference.partial)
                additional.append(.init(animationData: animation, content: .animation(animation), itemFile: accessor, mediaAction: makeAction(resolved), subgroupId: nil, icon: file.isPremiumSticker ? .premium : .none, tintMode: file.isCustomTemplateEmoji ? .accent : .none))
            }
            if pack == nil {
                for value in folder?.emojis ?? [] where seen.insert(.staticEmoji(value)).inserted {
                    guard gate.isActive else { return nil }
                    additional.append(.init(animationData: nil, content: .staticEmoji(value), itemFile: nil, subgroupId: nil, icon: .none, tintMode: .none))
                }
            }
            if !additional.isEmpty {
                let id: AnyHashable
                if let pack {
                    id = AnyHashable(page.packCollectionId ?? EngineItemCollectionId(namespace: key.scope.kind == .emoji ? Namespaces.ItemCollection.CloudEmojiPacks : Namespaces.ItemCollection.CloudStickerPacks, id: pack))
                } else {
                    id = AnyHashable("ayu.media.folder.items")
                }
                let title = pack.flatMap { folder?.packNames[$0] } ?? page.packTitle ?? "Individual items"
                if let index = content.firstIndex(where: { $0.groupId == id }) {
                    content[index] = Self.copy(content[index], title: title, items: content[index].items + additional)
                } else {
                    content.append(.init(supergroupId: id, groupId: id, title: title, subtitle: nil, badge: nil, actionButtonTitle: nil, isFeatured: false, isPremiumLocked: false, isEmbedded: false, hasClear: false, hasEdit: false, collapsedLineCount: nil, displayPremiumBadges: true, headerItem: additional.first?.animationData, fillWithLoadingPlaceholders: false, items: additional))
                }
            }
            let panel = content.map { group -> EmojiPagerContentComponent.ItemGroup in
                if let original = emoji.panelItemGroups.first(where: { $0.groupId == group.groupId }) {
                    return Self.copy(original, title: group.title, items: group.items)
                }
                return group
            }
            let text: String
            if page.unavailable > 0 {
                text = "Some source messages are unavailable or protected. No media from those messages can be sent."
            } else {
                text = "This folder page is empty. Use the folder button to add media or packs."
            }
            self.emoji = emoji.withUpdatedItemGroups(panelItemGroups: panel, contentItemGroups: content, itemContentUniqueId: .init(id: "ayu.media.folder.\(key.scope.folder).\(key.scope.subtab).\(key.scope.page).\(key.sourceVersion)", version: Int(truncatingIfNeeded: key.scope.revision)), emptySearchResults: content.isEmpty ? .init(text: text, iconFile: nil) : nil, searchState: emoji.searchState, canLoadMore: false)
        } else {
            self.emoji = nil
        }
        if let gif {
            var seen = Set<EngineMedia.Id>()
            var items: [GifPagerContentComponent.Item] = []
            for item in gif.items {
                guard gate.isActive else { return nil }
                guard let folder else { continue }
                if AyuMediaFolders.contains(folder, file: item.file.media.fileId) && seen.insert(item.file.media.fileId).inserted { items.append(item) }
            }
            for resolved in page.items where seen.insert(resolved.reference.media.fileId).inserted {
                guard gate.isActive else { return nil }
                items.append(.init(file: resolved.reference, contextResult: nil, mediaAction: makeAction(resolved)))
            }
            self.gif = GifPagerContentComponent(context: gif.context, inputInteraction: gif.inputInteraction, subject: .recent, items: items, isLoading: false, loadMoreToken: nil, displaySearchWithPlaceholder: gif.displaySearchWithPlaceholder, searchCategories: gif.searchCategories, searchInitiallyHidden: gif.searchInitiallyHidden, searchState: gif.searchState, hideBackground: gif.hideBackground)
        } else {
            self.gif = nil
        }
    }

    private static func copy(_ group: EmojiPagerContentComponent.ItemGroup, title: String?, items: [EmojiPagerContentComponent.Item]) -> EmojiPagerContentComponent.ItemGroup {
        return .init(supergroupId: group.supergroupId, groupId: group.groupId, title: title, subtitle: group.subtitle, badge: group.badge, actionButtonTitle: group.actionButtonTitle, isFeatured: group.isFeatured, isPremiumLocked: group.isPremiumLocked, isEmbedded: group.isEmbedded, hasClear: group.hasClear, hasEdit: group.hasEdit, collapsedLineCount: group.collapsedLineCount, displayPremiumBadges: group.displayPremiumBadges, headerItem: group.headerItem, fillWithLoadingPlaceholders: group.fillWithLoadingPlaceholders, customTintColor: group.customTintColor, items: items)
    }
}
