import Foundation
import UIKit
import AccountContext
import ComponentFlow
import Display
import EntityKeyboard
import TelegramCore
import SwiftSignalKit

/// One keyboard lifetime: snapshots and filtered components are reused until either input identity or
/// model revision changes. Scroll callbacks never read preferences, decode JSON, or filter media.
final class AyuMediaFoldersKeyboardSupport {
    private static let pluginId = "media_folders"
    private let account: String
    private let context: AccountContext
    private var store: AyuMediaFolders?
    private var generation = ""
    private var states: [AyuMediaFolders.Kind: AyuMediaFolders.State] = [:]
    private var stateRevision: UInt64 = 0
    private var snapshotRefreshPending = false
    private var selected: [AyuMediaFolders.Kind: String] = [:]
    private var enabledKinds = Set<AyuMediaFolders.Kind>()
    private var observer: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var loadingGeneration: String?
    private var presentation: AyuMediaFoldersKeyboardConfiguration?
    private var nativeEmoji: [AyuMediaFolders.Kind: EmojiPagerContentComponent] = [:]
    private var nativeGif: GifPagerContentComponent?
    private var sourceVersions: [AyuMediaFolders.Kind: UInt64] = [:]
    private var emptyEmoji: [AyuMediaFolders.Kind: EmojiPagerContentComponent] = [:]
    private var emptyGif: GifPagerContentComponent?
    private var catalogs: [AyuMediaFolders.Kind: AyuMediaFoldersKeyboardCatalog] = [:]
    private var requests: [AyuMediaFolders.Kind: MetaDisposable] = [:]
    private var requestKeys: [AyuMediaFolders.Kind: AyuMediaFoldersKeyboardCatalog.Key] = [:]
    private var cache: [AyuMediaFoldersKeyboardCatalog.Key: AyuMediaFoldersKeyboardResolver.Page] = [:]
    private var cacheOrder: [AyuMediaFoldersKeyboardCatalog.Key] = []
    private var subtabs: [AyuMediaFolders.Kind: [String: String]] = [:]
    private var pages: [AyuMediaFolders.Kind: Int] = [:]
    private var active = false
    private var inHierarchy = false
    private var visible = false
    private var availableKinds = Set<AyuMediaFolders.Kind>()
    private var searchingKinds = Set<AyuMediaFolders.Kind>()
    private var currentContentId: AnyHashable?
    private var presentationUpdatePending = false
    private let mutationQueue = Queue(name: "AyuMediaFolders.keyboard.mutations", qos: .utility)
    private var mutationLifetime = AyuMediaFoldersKeyboardGate()
    private var actionLifetime = AyuMediaFoldersKeyboardGate()
    private var managementLifetime = AyuMediaFoldersKeyboardGate()
    private var inactivityObservers: [NSObjectProtocol] = []
    private let sendRequest = MetaDisposable()
    private var sendToken = UUID()
    var updated: (() -> Void)?
    var selectedFolderUpdated: ((AyuMediaFolders.Kind) -> Void)?
    var canSend: ((AyuMediaFolders.Kind) -> Bool)?
    var unavailable: (() -> Void)?
    var captureDestination: (() -> (() -> Bool)?)?
    private(set) var hideTrendingGifs = false

    init(context: AccountContext) {
        self.context = context
        self.account = String(context.account.id.int64)
        self.refresh()
        self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] notification in
            guard let self, notification.object as? String == Self.pluginId else { return }
            self.refresh()
            self.scheduleCatalogs()
            self.updated?()
        }
        self.inactivityObservers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelRequests(clearCache: true)
            self?.revokeMutations()
        })
        self.inactivityObservers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCatalogs()
        })
        self.inactivityObservers.append(NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cache.removeAll()
            self?.cacheOrder.removeAll()
        })
    }

    deinit {
        self.mutationLifetime.cancel()
        self.managementLifetime.cancel()
        self.actionLifetime.cancel()
        self.loadTask?.cancel()
        self.sendRequest.dispose()
        for request in self.requests.values { request.dispose() }
        for observer in self.inactivityObservers { NotificationCenter.default.removeObserver(observer) }
        if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func isCurrent(_ generation: String) -> Bool {
        return self.account == String(self.context.account.id.int64) && !generation.isEmpty && self.generation == generation && AyuProfileTools.enabled(Self.pluginId) && AyuProfileTools.text(Self.pluginId, "native_generation") == generation
    }

    private static func contentId(_ kind: AyuMediaFolders.Kind) -> String {
        switch kind {
        case .gif: return "gifs"
        case .sticker: return "stickers"
        case .emoji: return "emoji"
        }
    }

    private static func kind(_ contentId: String) -> AyuMediaFolders.Kind? {
        switch contentId {
        case "gifs": return .gif
        case "stickers": return .sticker
        case "emoji": return .emoji
        default: return nil
        }
    }

    private func refresh() {
        let generation = AyuProfileTools.enabled(Self.pluginId) ? AyuProfileTools.text(Self.pluginId, "native_generation") : ""
        guard !generation.isEmpty else {
            self.generation = ""
            self.presentation = nil
            self.store = nil
            self.loadTask?.cancel()
            self.loadTask = nil
            self.loadingGeneration = nil
            self.states.removeAll()
            self.enabledKinds.removeAll()
            self.cancelRequests(clearCache: true)
            self.hideTrendingGifs = false
            self.revokeMutations()
            self.managementLifetime.cancel()
            return
        }
        if self.generation != generation {
            self.revokeMutations()
            self.managementLifetime.cancel()
            self.managementLifetime = AyuMediaFoldersKeyboardGate()
            self.loadTask?.cancel()
            self.loadTask = nil
            self.loadingGeneration = nil
            self.store = nil
            self.presentation = nil
            self.enabledKinds.removeAll()
            self.cancelRequests(clearCache: true)
            self.states.removeAll()
            self.subtabs.removeAll()
            self.pages.removeAll()
            self.generation = generation
        }
        self.hideTrendingGifs = AyuProfileTools.flag(Self.pluginId, "hide_trending_gifs", false)
        guard let store = self.store else {
            if self.loadingGeneration != generation {
                self.loadingGeneration = generation
                let account = self.account
                self.loadTask = Task { @MainActor [weak self] in
                    let store = await AyuMediaFolders.load(account: account)
                    guard !Task.isCancelled, let self, self.account == account, self.isCurrent(generation) else { return }
                    self.store = store
                    self.loadTask = nil
                    self.loadingGeneration = nil
                    self.refresh()
                    self.scheduleCatalogs()
                    self.updated?()
                }
            }
            return
        }
        let enabledKinds = Set(AyuMediaFolders.Kind.allCases.filter { AyuProfileTools.flag(Self.pluginId, "folders_enabled_" + $0.rawValue) })
        if self.enabledKinds != enabledKinds {
            self.enabledKinds = enabledKinds
            self.revokeMutations()
            self.cancelRequests(clearCache: false)
        }
        let revision = store.revision
        let snapshot = store.snapshot()
        guard revision == store.revision else {
            // A utility mutation can publish between these short reads. Do not tag an older
            // snapshot with a newer revision; retry in a later turn without spinning on main.
            if !self.snapshotRefreshPending {
                self.snapshotRefreshPending = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.snapshotRefreshPending = false
                    self.refresh()
                    self.scheduleCatalogs()
                    self.updated?()
                }
            }
            return
        }
        self.stateRevision = revision
        var bars: [String: AyuMediaFoldersKeyboardConfiguration.Bar] = [:]
        for kind in AyuMediaFolders.Kind.allCases {
            let state = snapshot[kind] ?? .init()
            self.states[kind] = state
            let names = Dictionary(state.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let tabs: [AyuMediaFoldersKeyboardConfiguration.Tab] = state.order.compactMap { id in
                if id == "all" {
                    return state.allHidden ? nil : .init(id: id, name: state.allName)
                }
                return names[id].map { .init(id: id, name: $0) }
            }
            let current = self.selected[kind] ?? "all"
            // A hidden All tab never silently stays selected. With no folders, show an empty folder
            // result while keeping management and native searches available.
            let selectedId = tabs.contains(where: { $0.id == current }) ? current : (tabs.first?.id ?? "")
            self.selected[kind] = selectedId
            if self.enabledKinds.contains(kind) {
                let folder = state.folders.first(where: { $0.id == selectedId })
                var subtabs: [AyuMediaFoldersKeyboardConfiguration.Tab] = []
                var subtab = self.subtabs[kind]?[selectedId] ?? "items"
                if kind != .gif, let folder {
                    subtabs = [.init(id: "items", name: "Individual items")]
                    for pack in folder.packs {
                        let nativeName = self.nativeEmoji[kind]?.panelItemGroups.first(where: { ($0.groupId.base as? EngineItemCollectionId)?.id == pack })?.title
                        let resolvedName = self.catalogs[kind].flatMap { $0.key.scope.subtab == "pack:\(pack)" ? $0.page.packTitle : nil }
                        subtabs.append(.init(id: "pack:\(pack)", name: folder.packNames[pack] ?? nativeName ?? resolvedName ?? "Pack #\(pack)"))
                    }
                    if !subtabs.contains(where: { $0.id == subtab }) { subtab = "items" }
                    self.subtabs[kind, default: [:]][selectedId] = subtab
                }
                let catalog = self.catalogs[kind].flatMap { $0.key.scope == self.scope(kind) ? $0 : nil }
                let pageCount = catalog?.page.count ?? max(1, ((folder?.messages.count ?? 0) + AyuMediaFoldersKeyboardResolver.sourcePageSize - 1) / AyuMediaFoldersKeyboardResolver.sourcePageSize)
                bars[Self.contentId(kind)] = .init(tabs: tabs, selectedId: selectedId, subtabs: subtabs, selectedSubtabId: subtab, pageIndex: catalog?.page.index ?? min(max(0, self.pages[kind] ?? 0), pageCount - 1), pageCount: selectedId == "all" ? 1 : pageCount, isLoading: selectedId != "all" && self.requests[kind] != nil, status: (catalog?.page.unavailable ?? 0) > 0 ? "Some source messages are unavailable" : nil)
            }
        }
        let alpha = CGFloat(min(1.0, max(0.1, Double(AyuProfileTools.text(Self.pluginId, "glass_alpha", "0.75")) ?? 0.75)))
        self.presentation = AyuMediaFoldersKeyboardConfiguration(
            revision: revision,
            generation: generation,
            bars: bars,
            collapseOnScroll: AyuProfileTools.flag(Self.pluginId, "collapse_on_scroll"),
            backgroundColor: Self.color(AyuProfileTools.text(Self.pluginId, "tab_bg_color")),
            textColor: Self.color(AyuProfileTools.text(Self.pluginId, "tab_text_color")),
            selectedBackgroundColor: Self.color(AyuProfileTools.text(Self.pluginId, "subtab_bg_color")),
            selectedTextColor: Self.color(AyuProfileTools.text(Self.pluginId, "subtab_text_color")),
            glass: AyuProfileTools.flag(Self.pluginId, "glass_enabled"),
            glassTabs: AyuProfileTools.flag(Self.pluginId, "glass_tabs"),
            glassAlpha: alpha,
            select: { [weak self] contentId, id in
                guard let self, self.isCurrent(generation), let kind = Self.kind(contentId) else { return }
                if id.hasPrefix("sub:") {
                    let subtab = String(id.dropFirst(4))
                    self.subtabs[kind, default: [:]][self.selected[kind] ?? "all"] = subtab
                    self.pages[kind] = 0
                } else if id == "page:next" || id == "page:previous" {
                    let count = self.presentation?.bars[contentId]?.pageCount ?? 1
                    self.pages[kind] = max(0, min(count - 1, (self.pages[kind] ?? 0) + (id == "page:next" ? 1 : -1)))
                } else {
                    guard self.selected[kind] != id else { return }
                    self.selected[kind] = id
                    self.pages[kind] = 0
                }
                self.cancelRequests(clearCache: false)
                self.refresh()
                self.scheduleCatalogs()
                self.selectedFolderUpdated?(kind)
                self.updated?()
            },
            manage: { [weak self] contentId, id, source, rect in
                guard let self, self.isCurrent(generation), let kind = Self.kind(contentId) else { return }
                if let id {
                    if id.hasPrefix("sub:pack:"), let pack = Int64(id.dropFirst(9)) {
                        self.editPack(kind, pack: pack, source: source, rect: rect)
                    } else {
                        self.edit(kind, id: id, source: source, rect: rect)
                    }
                } else {
                    self.manage(kind, source: source)
                }
            }
        )
    }

    func configuration(emoji: Bool, sticker: Bool, gif: Bool) -> AyuMediaFoldersKeyboardConfiguration? {
        guard let value = self.presentation else { return nil }
        var bars = value.bars
        if !emoji { bars.removeValue(forKey: "emoji") }
        if !sticker { bars.removeValue(forKey: "stickers") }
        if !gif { bars.removeValue(forKey: "gifs") }
        guard !bars.isEmpty else { return nil }
        return .init(revision: value.revision, generation: value.generation, bars: bars, collapseOnScroll: value.collapseOnScroll, backgroundColor: value.backgroundColor, textColor: value.textColor, selectedBackgroundColor: value.selectedBackgroundColor, selectedTextColor: value.selectedTextColor, glass: value.glass, glassTabs: value.glassTabs, glassAlpha: value.glassAlpha, select: value.select, manage: value.manage)
    }

    var hasSelectedGifFolder: Bool {
        return self.enabledKinds.contains(.gif) && self.selected[.gif] != "all"
    }

    func canManage(_ kind: AyuMediaFolders.Kind) -> Bool {
        return self.isCurrent(self.generation) && self.enabledKinds.contains(kind)
    }

    func presentMembership(file: TelegramMediaFile, mediaAction: EntityKeyboardMediaAction?, source: UIView) {
        guard mediaAction?.isCurrent != false, let kind = AyuMediaFolders.kind(file), self.enabledKinds.contains(kind), let presenter = self.presenter(source) else { return }
        self.membership(kind, file: file.fileId, message: mediaAction?.sourceMessageId ?? Self.sourceMessage(file.partialReference), presenter: presenter)
    }

    func filter(_ source: EmojiPagerContentComponent?, kind: AyuMediaFolders.Kind, searching: Bool) -> EmojiPagerContentComponent? {
        guard let source else { return nil }
        guard self.enabledKinds.contains(kind), !searching, self.selected[kind] != "all" else { return source }
        return self.currentCatalog(kind)?.emoji ?? self.emptyEmoji[kind]
    }

    func filter(_ source: GifPagerContentComponent?) -> GifPagerContentComponent? {
        guard let source else { return nil }
        if case .trending = source.subject, self.hideTrendingGifs || self.hasSelectedGifFolder {
            return self.currentCatalog(.gif)?.gif ?? self.emptyGif
        }
        guard self.enabledKinds.contains(.gif), case .recent = source.subject, self.selected[.gif] != "all" else { return source }
        return self.currentCatalog(.gif)?.gif ?? self.emptyGif
    }

    private func currentCatalog(_ kind: AyuMediaFolders.Kind) -> AyuMediaFoldersKeyboardCatalog? {
        guard let catalog = self.catalogs[kind], catalog.key.scope == self.scope(kind), self.store?.revision == catalog.key.scope.revision,
              catalog.key.sourceVersion == self.sourceVersions[kind] else { return nil }
        return catalog
    }

    /// Called by the input signal, never by layout or scrolling. Search results stay on the native
    /// route; this method receives the unfiltered native catalog before search overlays are applied.
    func updateSources(emoji: EmojiPagerContentComponent?, sticker: EmojiPagerContentComponent?, gif: GifPagerContentComponent?) {
        for (kind, source) in [(AyuMediaFolders.Kind.emoji, emoji), (.sticker, sticker)] {
            if self.nativeEmoji[kind] !== source {
                self.nativeEmoji[kind] = source
                self.sourceVersions[kind, default: 0] &+= 1
                self.emptyEmoji[kind] = source?.withUpdatedItemGroups(panelItemGroups: [], contentItemGroups: [], itemContentUniqueId: .init(id: "ayu.folder.loading", version: 0), emptySearchResults: .init(text: "Loading folder…", iconFile: nil), searchState: source?.searchState ?? .empty(hasResults: false), canLoadMore: false)
            }
        }
        let isGifSearch: Bool
        if case .emojiSearch? = gif?.subject { isGifSearch = true } else { isGifSearch = false }
        if !isGifSearch, self.nativeGif !== gif, let gif {
            self.nativeGif = gif
            self.sourceVersions[.gif, default: 0] &+= 1
            self.emptyGif = GifPagerContentComponent(context: gif.context, inputInteraction: gif.inputInteraction, subject: .recent, items: [], isLoading: true, loadMoreToken: nil, displaySearchWithPlaceholder: gif.displaySearchWithPlaceholder, searchCategories: gif.searchCategories, searchInitiallyHidden: gif.searchInitiallyHidden, searchState: gif.searchState, hideBackground: gif.hideBackground)
        } else if gif == nil {
            self.nativeGif = nil
            self.sourceVersions[.gif, default: 0] &+= 1
            self.emptyGif = nil
        }
        self.scheduleCatalogs()
    }

    func setInHierarchy(_ inHierarchy: Bool) {
        if self.inHierarchy && !inHierarchy { self.revokeMutations() }
        self.inHierarchy = inHierarchy
        self.updateActivity()
    }

    /// Layout only publishes availability. Network/catalog work starts in a later main-queue turn,
    /// after the native keyboard has applied its permissions and visibility state.
    func presentationUpdated(visible: Bool, emoji: Bool, sticker: Bool, gif: Bool, searching: Set<AyuMediaFolders.Kind>, destinationChanged: Bool) {
        var kinds = Set<AyuMediaFolders.Kind>()
        if emoji { kinds.insert(.emoji) }
        if sticker { kinds.insert(.sticker) }
        if gif { kinds.insert(.gif) }
        guard self.visible != visible || self.availableKinds != kinds || self.searchingKinds != searching || destinationChanged else { return }
        self.visible = visible
        self.availableKinds = kinds
        self.searchingKinds = searching
        self.revokeMutations()
        self.cancelRequests(clearCache: destinationChanged)
        if destinationChanged {
            self.managementLifetime.cancel()
            self.managementLifetime = AyuMediaFoldersKeyboardGate()
        }
        self.updateActivity()
    }

    func contentIdUpdated(_ id: AnyHashable) {
        guard self.currentContentId != id else { return }
        self.currentContentId = id
        self.revokeMutations()
        self.cancelRequests(clearCache: false)
        self.updateActivity()
    }

    private func updateActivity() {
        self.active = self.inHierarchy && self.visible
        self.cancelSend()
        if !self.active { self.cancelRequests(clearCache: true) }
        guard self.active, !self.presentationUpdatePending else { return }
        self.presentationUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentationUpdatePending = false
            guard self.active else { return }
            self.refresh()
            self.scheduleCatalogs()
            self.updated?()
        }
    }

    private func scope(_ kind: AyuMediaFolders.Kind) -> AyuMediaFoldersKeyboardScope {
        let folder = self.selected[kind] ?? "all"
        return .init(account: self.account, generation: self.generation, revision: self.stateRevision, kind: kind, folder: folder, subtab: kind == .gif ? "items" : self.subtabs[kind]?[folder] ?? "items", page: self.pages[kind] ?? 0)
    }

    private func cancelSend() {
        self.sendToken = UUID()
        self.sendRequest.set(nil)
    }

    private func cancelRequests(clearCache: Bool) {
        self.actionLifetime.cancel()
        self.actionLifetime = AyuMediaFoldersKeyboardGate()
        self.cancelSend()
        for request in self.requests.values { request.dispose() }
        self.requests.removeAll()
        self.requestKeys.removeAll()
        self.catalogs.removeAll()
        if clearCache {
            self.cache.removeAll()
            self.cacheOrder.removeAll()
        }
    }

    private func scheduleCatalogs() {
        guard self.active, UIApplication.shared.applicationState == .active, self.isCurrent(self.generation) else { return }
        for kind in AyuMediaFolders.Kind.allCases {
            let scope = self.scope(kind)
            guard self.enabledKinds.contains(kind), self.availableKinds.contains(kind), !self.searchingKinds.contains(kind), scope.folder != "all" else {
                self.requests.removeValue(forKey: kind)?.dispose()
                self.requestKeys.removeValue(forKey: kind)
                self.catalogs.removeValue(forKey: kind)
                continue
            }
            let emoji = self.nativeEmoji[kind]
            let gif = kind == .gif ? self.nativeGif : nil
            let key = AyuMediaFoldersKeyboardCatalog.Key(scope: scope, sourceVersion: self.sourceVersions[kind] ?? 0)
            if self.catalogs[kind]?.key == key || self.requestKeys[kind] == key { continue }
            self.requests.removeValue(forKey: kind)?.dispose()
            self.catalogs.removeValue(forKey: kind)
            self.requestKeys[kind] = key
            // Cached pages contain media and references, never a previous visit's authorization.
            // Rebuild item actions on utility so a dismissed menu cannot revive on revisiting a tab.
            let cachedPage = self.cache[key]
            let folder = self.states[kind]?.folders.first(where: { $0.id == scope.folder })
            let context = self.context
            let destination = self.captureDestination?()
            let authorization = self.actionLifetime
            let makeAction: (AyuMediaFoldersKeyboardResolver.Item) -> EntityKeyboardMediaAction = { [weak self] item in
                return EntityKeyboardMediaAction(reference: item.reference, sourceMessageId: item.source, current: { [weak self] in
                    guard let self, let destination else { return false }
                    return self.canPerform(key: key, authorization: authorization, destination: destination)
                }, action: { [weak self] action in
                    guard let destination else { return }
                    self?.validate(item: item, key: key, authorization: authorization, destination: destination, action: action)
                })
            }
            let request = MetaDisposable()
            self.requests[kind] = request
            let gate = AyuMediaFoldersKeyboardGate()
            let signal: Signal<AyuMediaFoldersKeyboardCatalog, NoError> = deferred {
                let page: Signal<AyuMediaFoldersKeyboardResolver.Page, NoError>
                if let cachedPage {
                    page = .single(cachedPage)
                } else if let folder {
                    page = AyuMediaFoldersKeyboardResolver.resolve(context: context, folder: folder, kind: kind, subtab: scope.subtab, page: scope.page, native: emoji, gate: gate)
                } else {
                    page = .single(.init())
                }
                return page |> mapToSignal { page -> Signal<AyuMediaFoldersKeyboardCatalog, NoError> in
                    guard let catalog = AyuMediaFoldersKeyboardCatalog(key: key, folder: folder, page: page, emoji: emoji, gif: gif, gate: gate, makeAction: makeAction) else { return .complete() }
                    return .single(catalog)
                }
            }
            let disposables = DisposableSet()
            disposables.add(ActionDisposable { gate.cancel() })
            request.set(disposables)
            disposables.add((signal |> runOn(AyuMediaFoldersKeyboardResolver.worker) |> deliverOnMainQueue).start(next: { [weak self] catalog in
                guard let self, gate.isActive, self.active, self.availableKinds.contains(kind), self.isCurrent(scope.generation), self.store?.revision == scope.revision, self.scope(kind) == scope, self.requestKeys[kind] == key else { return }
                self.requests.removeValue(forKey: kind)
                self.requestKeys.removeValue(forKey: kind)
                self.catalogs[kind] = catalog
                self.cache[key] = catalog.page
                self.cacheOrder.removeAll { $0 == key }
                self.cacheOrder.append(key)
                while self.cacheOrder.count > 8 || self.cache.values.reduce(0, { $0 + $1.items.count }) > 4096 {
                    self.cache.removeValue(forKey: self.cacheOrder.removeFirst())
                }
                self.refresh()
                self.updated?()
            }))
        }
        self.refresh()
    }

    private func canPerform(key: AyuMediaFoldersKeyboardCatalog.Key, authorization: AyuMediaFoldersKeyboardGate, destination: () -> Bool) -> Bool {
        let kind = key.scope.kind
        return authorization.isActive && self.active && UIApplication.shared.applicationState == .active
            && self.enabledKinds.contains(kind) && self.availableKinds.contains(kind) && !self.searchingKinds.contains(kind)
            && (self.currentContentId == nil || self.currentContentId == AnyHashable(Self.contentId(kind)))
            && destination() && self.isCurrent(key.scope.generation) && self.store?.revision == key.scope.revision
            && self.currentCatalog(kind)?.key == key && self.canSend?(kind) == true
    }

    private func validate(item: AyuMediaFoldersKeyboardResolver.Item, key: AyuMediaFoldersKeyboardCatalog.Key, authorization: AyuMediaFoldersKeyboardGate, destination: @escaping () -> Bool, action: @escaping (FileMediaReference) -> Void) {
        let kind = key.scope.kind
        self.cancelSend()
        let token = self.sendToken
        guard self.canPerform(key: key, authorization: authorization, destination: destination) else { return }
        let context = self.context
        let gate = AyuMediaFoldersKeyboardGate()
        let disposables = DisposableSet()
        disposables.add(ActionDisposable { gate.cancel() })
        self.sendRequest.set(disposables)
        disposables.add((deferred { AyuMediaFoldersKeyboardResolver.validate(context: context, item: item, gate: gate) }
        |> runOn(AyuMediaFoldersKeyboardResolver.worker)
        |> deliverOnMainQueue).start(next: { [weak self] reference in
            guard let self, gate.isActive, self.sendToken == token,
                  self.canPerform(key: key, authorization: authorization, destination: destination) else { return }
            guard let reference, reference.media.fileId == item.reference.media.fileId, AyuMediaFolders.kind(reference.media) == kind else {
                self.unavailable?()
                return
            }
            action(reference)
        }))
    }

    /// A restore may hold the model's mutation lock. Never wait for that lock on the UI thread.
    /// Queued work loses its lifetime on disable/re-enable or owner release; the store also checks
    /// its captured generation immediately before publishing a mutation.
    private func mutate(presenter: AyuProfileList, _ mutation: @escaping (AyuMediaFolders, () -> Bool) -> Void) {
        guard let page = presenter.retainedContext as? AyuMediaFoldersListObservation,
              let store = self.store, self.isCurrent(self.generation), page.isCurrent(), UIApplication.shared.applicationState == .active else { return }
        let lifetime = self.mutationLifetime
        let management = self.managementLifetime
        let gate = page.lifecycle.gate
        let queue = self.mutationQueue
        queue.async { [weak self, weak presenter, weak page] in
            // A busy utility queue can outlive its page. Revalidate on main without making a
            // worker wait synchronously for UIKit, then enter the store with flags only.
            DispatchQueue.main.async { [weak self, weak presenter, weak page] in
                guard let self, let presenter, let page, self.isCurrent(self.generation),
                       presenter.viewIfLoaded?.window != nil, page.isCurrent(), UIApplication.shared.applicationState == .active,
                      lifetime.isActive, management.isActive, gate.isActive else { return }
                queue.async {
                    let active = { lifetime.isActive && management.isActive && gate.isActive }
                    guard active() else { return }
                    mutation(store, active)
                }
            }
        }
    }

    private func revokeMutations() {
        self.mutationLifetime.cancel()
        self.mutationLifetime = AyuMediaFoldersKeyboardGate()
    }

    private func input(_ presenter: AyuProfileList, title: String, hint: String, initial: String = "", submit: @escaping (String) -> Void) {
        guard let page = presenter.retainedContext as? AyuMediaFoldersListObservation, page.isCurrent() else { return }
        let gate = page.lifecycle.gate
        let lifetime = self.mutationLifetime
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = hint
            field.text = initial
            field.clearButtonMode = .always
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert, weak page] _ in
            // A dialog opened before a page, destination or application-lifetime change must not
            // acquire the replacement gate when its delayed submission finally reaches main.
            guard gate.isActive, lifetime.isActive, page?.isCurrent() == true, UIApplication.shared.applicationState == .active else { return }
            submit(alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        })
        presenter.presentOverSearch(alert)
    }

    func managementCurrent(_ kind: AyuMediaFolders.Kind? = nil) -> () -> Bool {
        let generation = self.generation
        let destination = self.captureDestination?()
        let lifetime = self.managementLifetime
        return { [weak self] in
            guard let self else { return false }
            return lifetime.isActive && self.isCurrent(generation) && (kind.map { self.enabledKinds.contains($0) } ?? true) && (destination?() ?? true)
        }
    }

    private static func color(_ input: String) -> UIColor? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.hasPrefix("0x") { text.removeFirst(2) }
        guard [6, 8].contains(text.count), let value = UInt32(text, radix: 16) else { return nil }
        let alpha = text.count == 8 ? CGFloat((value >> 24) & 255) / 255.0 : 1.0
        return UIColor(red: CGFloat((value >> 16) & 255) / 255.0, green: CGFloat((value >> 8) & 255) / 255.0, blue: CGFloat(value & 255) / 255.0, alpha: alpha)
    }

    private func presenter(_ source: UIView) -> UIViewController? {
        guard var controller = source.window?.rootViewController else { return nil }
        while let presented = controller.presentedViewController, !presented.isBeingDismissed { controller = presented }
        return controller
    }

    private func manage(_ kind: AyuMediaFolders.Kind, source: UIView) {
        guard let presenter = self.presenter(source), self.states[kind] != nil else { return }
        let current = self.managementCurrent(kind)
        let list = AyuProfileList("Media folders")
        let observation = AyuMediaFoldersListObservation(list: list, current: current) { [weak self, weak list] in
            guard let self, let list, current(), let state = self.store?.state(kind) else { return [] }
            var rows: [AyuProfileList.Row] = [
                .init("Create folder", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.create(kind, presenter: list)
                }),
                .init("Organize media and packs", "Add or remove items in folders", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.contents(kind, presenter: list)
                }),
                .init(state.allName, state.allHidden ? "All tab is hidden" : "All tab is visible", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.edit(kind, id: "all", source: list.view, rect: list.view.bounds)
                })
            ]
            rows += state.folders.map { folder in
                let folderId = folder.id
                return .init(folder.name, "\(folder.files.count) media · \(folder.packs.count) packs · \(folder.emojis.count) emoji", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.edit(kind, id: folderId, source: list.view, rect: list.view.bounds)
                })
            }
            return rows
        }
        list.retainedContext = observation
        self.show(list, presenter: presenter)
    }

    private func create(_ kind: AyuMediaFolders.Kind, presenter: AyuProfileList, member: (EngineMedia.Id?, Int64?, String?)? = nil, message: EngineMessage.Id? = nil) {
        let current = self.managementCurrent(kind)
        self.input(presenter, title: "Create folder", hint: "Folder name") { [weak self, weak presenter] name in
            guard let self, let presenter, current() else { return }
            self.mutate(presenter: presenter) { store, active in
                guard let id = store.create(kind, name: name, whileActive: active) else { return }
                if let member { store.toggle(kind, id: id, file: member.0, pack: member.1, emoji: member.2, message: message, whileActive: active) }
            }
        }
    }

    private func edit(_ kind: AyuMediaFolders.Kind, id: String, source: UIView, rect: CGRect) {
        guard let presenter = self.presenter(source), let state = self.states[kind] else { return }
        let current = self.managementCurrent(kind)
        let name = id == "all" ? state.allName : state.folders.first(where: { $0.id == id })?.name ?? "Folder"
        let list = AyuProfileList(name)
        let observation = AyuMediaFoldersListObservation(list: list, current: current) { [weak self, weak list] in
            guard let self, let list, current(), let state = self.store?.state(kind), id == "all" || state.folders.contains(where: { $0.id == id }) else { return [] }
            let name = id == "all" ? state.allName : state.folders.first(where: { $0.id == id })?.name ?? "Folder"
            list.title = name
            var rows: [AyuProfileList.Row] = [.init("Rename", name, action: { [weak self, weak list] in
                guard let self, let list, current() else { return }
                self.input(list, title: "Rename folder", hint: "Folder name", initial: name) { [weak self, weak list] value in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.rename(kind, id: id, name: value, whileActive: active) }
                }
            })]
            for (title, delta) in [("Move left", -1), ("Move right", 1)] {
                rows.append(.init(title, action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.move(kind, id: id, delta: delta, whileActive: active) }
                }))
            }
            if id == "all" {
                rows.append(.init(state.allHidden ? "Show All tab" : "Hide All tab", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.setAllHidden(kind, !state.allHidden, whileActive: active) }
                }))
            } else {
                rows.append(.init("Delete folder", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.remove(kind, id: id, whileActive: active) }
                }))
            }
            return rows
        }
        list.retainedContext = observation
        self.show(list, presenter: presenter)
    }

    private func editPack(_ kind: AyuMediaFolders.Kind, pack: Int64, source: UIView, rect: CGRect) {
        guard let id = self.selected[kind], let folder = self.states[kind]?.folders.first(where: { $0.id == id }), folder.packs.contains(pack), let presenter = self.presenter(source) else { return }
        let current = self.managementCurrent(kind)
        let list = AyuProfileList(folder.packNames[pack] ?? "Pack #\(pack)")
        let observation = AyuMediaFoldersListObservation(list: list, current: current) { [weak self, weak list] in
            guard let self, let list, current(), let folder = self.store?.state(kind).folders.first(where: { $0.id == id }), folder.packs.contains(pack) else { return [] }
            let alias = folder.packNames[pack] ?? ""
            list.title = alias.isEmpty ? "Pack #\(pack)" : alias
            var rows: [AyuProfileList.Row] = [.init("Rename pack", alias, action: { [weak self, weak list] in
                guard let self, let list, current() else { return }
                self.input(list, title: "Pack name", hint: "Leave empty to use its native name", initial: alias) { [weak self, weak list] name in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.renamePack(kind, id: id, pack: pack, name: name, whileActive: active) }
                }
            })]
            for (title, delta) in [("Move left", -1), ("Move right", 1)] {
                rows.append(.init(title, action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.movePack(kind, id: id, pack: pack, delta: delta, whileActive: active) }
                }))
            }
            rows.append(.init("Remove pack from folder", action: { [weak self, weak list] in
                guard let self, let list, current() else { return }
                self.mutate(presenter: list) { store, active in
                    guard let folder = store.state(kind).folders.first(where: { $0.id == id }), AyuMediaFolders.contains(folder, pack: pack) else { return }
                    store.toggle(kind, id: id, pack: pack, whileActive: active)
                }
            }))
            return rows
        }
        list.retainedContext = observation
        self.show(list, presenter: presenter)
    }

    private func contents(_ kind: AyuMediaFolders.Kind, presenter: UIViewController) {
        let list = AyuProfileList("Organize media and packs")
        let current = self.managementCurrent(kind)
        list.retainedContext = AyuMediaFoldersListObservation(list: list, current: current, rows: nil)
        var rows: [AyuProfileList.Row] = []
        func append(_ name: String, detail: String, file: EngineMedia.Id? = nil, pack: Int64? = nil, emoji: String? = nil, message: EngineMessage.Id? = nil) {
            rows.append(.init(name, detail, action: { [weak self, weak list] in
                guard let self, let list, current() else { return }
                self.membership(kind, file: file, pack: pack, emoji: emoji, message: message, presenter: list)
            }))
        }
        if kind == .gif {
            var seen = Set<EngineMedia.Id>()
            for item in (self.catalogs[.gif]?.gif?.items ?? []) + (self.nativeGif?.items ?? []) where seen.insert(item.file.media.fileId).inserted {
                append(item.file.media.fileName ?? "GIF \(item.file.media.fileId.id)", detail: "GIF", file: item.file.media.fileId, message: item.mediaAction?.sourceMessageId ?? Self.sourceMessage(item.file.partial))
            }
        } else if let content = self.nativeEmoji[kind] {
            var seen = Set<EmojiPagerContentComponent.ItemContent.Id>()
            var seenPacks = Set<Int64>()
            for group in (self.catalogs[kind]?.emoji?.contentItemGroups ?? []) + content.contentItemGroups {
                if let pack = group.groupId.base as? EngineItemCollectionId, seenPacks.insert(pack.id).inserted {
                    let message = group.items.compactMap { $0.mediaAction?.sourceMessageId }.first
                    append(group.title ?? "Pack \(pack.id)", detail: "Entire pack", pack: pack.id, message: message)
                }
                for item in group.items where seen.insert(item.content.id).inserted {
                    if let file = item.itemFile {
                        append(file.fileName ?? "Media \(file.fileId.id)", detail: group.title ?? "Media", file: file.fileId, message: item.mediaAction?.sourceMessageId ?? Self.sourceMessage(file._parse().partialReference))
                    } else if case let .staticEmoji(emoji) = item.content {
                        append(emoji, detail: "Emoji", emoji: emoji)
                    }
                }
            }
        }
        list.rows = rows
        self.show(list, presenter: presenter)
    }

    func membership(_ kind: AyuMediaFolders.Kind, file: EngineMedia.Id? = nil, pack: Int64? = nil, emoji: String? = nil, message: EngineMessage.Id? = nil, presenter: UIViewController) {
        guard self.enabledKinds.contains(kind) else { return }
        let current = self.managementCurrent(kind)
        let list = AyuProfileList("Choose media folders")
        let observation = AyuMediaFoldersListObservation(list: list, current: current) { [weak self, weak list] in
            guard let self, let list, current(), let state = self.store?.state(kind) else { return [] }
            if state.folders.isEmpty {
                return [.init("Create your first folder", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.create(kind, presenter: list, member: (file, pack, emoji), message: message)
                })]
            }
            return state.folders.map { folder in
                let folderId = folder.id
                let contains = AyuMediaFolders.contains(folder, file: file, pack: pack, emoji: emoji)
                return .init(folder.name, contains ? "✓ Added · tap to remove" : "Tap to add", action: { [weak self, weak list] in
                    guard let self, let list, current() else { return }
                    self.mutate(presenter: list) { store, active in store.toggle(kind, id: folderId, file: file, pack: pack, emoji: emoji, message: message, whileActive: active) }
                })
            }
        }
        list.retainedContext = observation
        list.button("New folder") { [weak self, weak list] in
            guard let self, let list, current() else { return }
            self.create(kind, presenter: list, member: (file, pack, emoji), message: message)
        }
        self.show(list, presenter: presenter)
    }

    private static func sourceMessage(_ reference: PartialMediaReference?) -> EngineMessage.Id? {
        if case let .message(message)? = reference { return message.id }
        return nil
    }

    private func show(_ list: AyuProfileList, presenter: UIViewController) {
        if let navigation = presenter.navigationController as? AyuMediaFoldersKeyboardNavigationController {
            list.navigationItem.leftBarButtonItem = nil
            navigation.pushViewController(list, animated: true)
        } else if let navigation = presenter as? AyuMediaFoldersKeyboardNavigationController {
            list.navigationItem.leftBarButtonItem = nil
            navigation.pushViewController(list, animated: true)
        } else {
            presenter.present(AyuMediaFoldersKeyboardNavigationController(rootViewController: list), animated: true)
        }
    }
}

private final class AyuMediaFoldersListObservation {
    private weak var list: AyuProfileList?
    private let rows: (() -> [AyuProfileList.Row])?
    private let current: () -> Bool
    private var observer: NSObjectProtocol?
    let lifecycle = AyuMediaFoldersKeyboardPageLifecycle()

    init(list: AyuProfileList, current: @escaping () -> Bool, rows: (() -> [AyuProfileList.Row])?) {
        self.list = list
        self.rows = rows
        self.current = current
        list.addChild(self.lifecycle)
        list.view.addSubview(self.lifecycle.view)
        self.lifecycle.didMove(toParent: list)
        self.lifecycle.cancelWork = { [weak list] in list?.request.set(nil) }
        self.lifecycle.activated = { [weak list] gate in
            list?.request.set(ActionDisposable { gate.cancel() })
        }
        self.lifecycle.activated?(self.lifecycle.gate)
        if let rows { list.rows = rows() }
        self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] notification in
            guard let self, notification.object as? String == "media_folders" else { return }
            guard self.current() else {
                self.lifecycle.cancel()
                self.list?.rows = []
                return
            }
            if let rows = self.rows { self.list?.rows = rows() }
        }
    }

    func isCurrent() -> Bool { self.lifecycle.gate.isActive && self.current() }

    deinit {
        self.lifecycle.gate.cancel()
        if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
    }
}

/// A child of the final shared list class supplies page lifetime without changing shared UI code.
private final class AyuMediaFoldersKeyboardPageLifecycle: UIViewController {
    private(set) var gate = AyuMediaFoldersKeyboardGate()
    var cancelWork: (() -> Void)?
    var activated: ((AyuMediaFoldersKeyboardGate) -> Void)?

    override func loadView() {
        self.view = UIView(frame: .zero)
        self.view.isHidden = true
    }

    func cancel() {
        self.gate.cancel()
        self.cancelWork?()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        self.cancel()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Returning from a child page or a cancelled dismissal gets a fresh flag. Queued mutations
        // retain the revoked flag and cannot be revived by this page becoming visible again.
        if !self.gate.isActive {
            self.gate = AyuMediaFoldersKeyboardGate()
            self.activated?(self.gate)
        }
    }

    deinit { self.gate.cancel() }
}

private final class AyuMediaFoldersKeyboardNavigationController: UINavigationController {
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if self.isBeingDismissed { self.cancelPages() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if self.presentingViewController == nil { self.cancelPages() }
    }

    private func cancelPages() {
        for case let list as AyuProfileList in self.viewControllers {
            (list.retainedContext as? AyuMediaFoldersListObservation)?.lifecycle.cancel()
        }
    }
}

#if targetEnvironment(simulator)
/// Runs the standalone row preview, then the production pager/top-container layout harness.
/// The latter has synthetic content/input/search surfaces; neither helper opens a chat.
@MainActor public func ayuMediaFoldersKeyboardPreview(_ window: UIWindow) async throws -> Bool {
    guard try await ayuMediaFoldersBarPreview(window) else { return false }
    return try await ayuMediaFoldersIntegratedLayoutPreview(window)
}
#endif
