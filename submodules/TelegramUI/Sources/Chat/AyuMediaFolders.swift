import Foundation
import UIKit
import AccountContext
import ChatPresentationInterfaceState
import Display
import SwiftSignalKit
import TelegramCore

private func ayuMediaFolderEmojiIds(_ message: EngineRawMessage) -> Set<Int64> {
    var ids = Set<Int64>()
    for entity in message.textEntitiesAttribute?.entities ?? [] {
        if case let .CustomEmoji(_, id) = entity.type { ids.insert(id) }
    }
    if let richText = message.richText {
        ids.formUnion((richText.fullInstantPage ?? richText.instantPage).customEmojiFileIds)
    }
    return ids
}

func ayuHasMediaFolderContent(_ message: EngineRawMessage) -> Bool {
    message.media.contains { ($0 as? TelegramMediaFile).flatMap(AyuMediaFolders.kind) != nil } || !ayuMediaFolderEmojiIds(message).isEmpty
}

private func ayuMediaFolderFiles(_ message: EngineRawMessage, resolved: [Int64: TelegramMediaFile] = [:]) -> [TelegramMediaFile] {
    let emojiIds = ayuMediaFolderEmojiIds(message)
    var files = message.media.compactMap { $0 as? TelegramMediaFile }
    files.append(contentsOf: message.associatedMedia.values.compactMap { $0 as? TelegramMediaFile }.filter { $0.isCustomEmoji && emojiIds.contains($0.fileId.id) })
    files.append(contentsOf: resolved.values.filter { $0.isCustomEmoji && emojiIds.contains($0.fileId.id) })
    var seen = Set<EngineMedia.Id>()
    return files.filter { AyuMediaFolders.kind($0) != nil && seen.insert($0.fileId).inserted }.sorted { $0.fileId.id < $1.fileId.id }
}

private func ayuMediaFolderPack(_ file: TelegramMediaFile) -> StickerPackReference? {
    for attribute in file.attributes {
        switch attribute {
        case let .CustomEmoji(_, _, _, reference) where file.isCustomEmoji: return reference
        case let .Sticker(_, reference, _) where !file.isCustomEmoji: return reference
        default: break
        }
    }
    return nil
}

fileprivate struct AyuMediaFolderItem {
    let kind: AyuMediaFolders.Kind
    let file: EngineMedia.Id
    let pack: StickerPackReference?
    let message: EngineMessage.Id
    let name: String

    init?(file: TelegramMediaFile, message: EngineMessage.Id) {
        guard let kind = AyuMediaFolders.kind(file) else { return nil }
        self.kind = kind
        self.file = file.fileId
        self.pack = ayuMediaFolderPack(file)
        self.message = message
        var alt = ""
        for attribute in file.attributes {
            switch attribute {
            case let .Sticker(text, _, _): alt = text
            case let .CustomEmoji(_, _, text, _): alt = text
            default: break
            }
        }
        self.name = String((alt.isEmpty ? file.fileName ?? kind.ayuFolderTitle : alt).prefix(100)) + " · #\(file.fileId.id)"
    }
}

private extension AyuMediaFolders.Kind {
    var ayuFolderTitle: String {
        switch self {
        case .gif: return "GIF"
        case .sticker: return "Стикеры"
        case .emoji: return "Эмодзи"
        }
    }
}

private struct AyuMediaFolderSource {
    let message: EngineMessage
    let peer: EnginePeer
    let files: [TelegramMediaFile]
}

// Refresh only the selected message. The cloud loader can fall back to an old local record,
// so independently confirm its presence before the final message and peer-permission read.
private func ayuResolveMediaFolderSource(context: AccountContext, id: EngineMessage.Id) -> Signal<AyuMediaFolderSource?, NoError> {
    guard id.namespace == Namespaces.Message.Cloud, id.id > 0, id.peerId.namespace != Namespaces.Peer.SecretChat else { return .single(nil) }
    return context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
    |> `catch` { _ -> Signal<GetMessagesResult, NoError> in .single(.result([])) }
    |> filter { if case .result = $0 { return true }; return false }
    |> mapToSignal { result -> Signal<AyuMediaFolderSource?, NoError> in
        guard case let .result(messages) = result, let message = messages.first(where: { $0.id == id }) else { return .single(nil) }
        let missing = ayuMediaFolderEmojiIds(message).subtracting(ayuMediaFolderFiles(message).map { $0.fileId.id })
        let resolved = missing.isEmpty ? Signal<[Int64: TelegramMediaFile], NoError>.single([:]) : context.engine.stickers.resolveInlineStickers(fileIds: Array(missing))
        return combineLatest(resolved, context.engine.messages.ayuUnavailableMessages([id]))
        |> mapToSignal { files, unavailable -> Signal<AyuMediaFolderSource?, NoError> in
            guard let unavailable, unavailable.isEmpty else { return .single(nil) }
            return context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: id), TelegramEngine.EngineData.Item.Peer.Peer(id: id.peerId), TelegramEngine.EngineData.Item.Peer.CopyProtectionEnabled(id: id.peerId), TelegramEngine.EngineData.Item.Peer.MyCopyProtectionEnabled(id: id.peerId))
            |> map { value, peer, protected, myProtected -> AyuMediaFolderSource? in
                guard let value, let peer, !protected, !myProtected else { return nil }
                let live = value._asMessage()
                let contentSettings = context.currentContentSettings.with { $0 }
                guard live.id == id, !live.isSelfExpiring, live.minAutoremoveOrClearTimeout == nil, live.paidContent == nil,
                      peer.restrictionText(platform: "ios", contentSettings: contentSettings) == nil,
                      ayuMayCopyContent(live, settings: contentSettings) else { return nil }
                switch peer {
                case let .channel(channel):
                    if channel.participationStatus == .kicked || (channel.participationStatus == .left && channel.username == nil && channel.usernames.isEmpty) { return nil }
                case let .legacyGroup(group):
                    if group.membership != .Member { return nil }
                case let .user(user):
                    if user.isDeleted { return nil }
                default: return nil
                }
                return AyuMediaFolderSource(message: value, peer: peer, files: ayuMediaFolderFiles(live, resolved: files))
            }
        }
    }
    |> timeout(15, queue: .mainQueue(), alternate: .single(nil))
    |> take(1)
    |> deliverOnMainQueue
}

fileprivate final class AyuMediaFolderPackTitles {
    var values: [Int64: String] = [:]
    let request = MetaDisposable()

    deinit { self.request.dispose() }
}

private func ayuMediaFolderPackTitles(context: AccountContext) -> Signal<[Int64: String], NoError> {
    return context.engine.data.get(
        TelegramEngine.EngineData.Item.ItemCollections.InstalledPackInfos(namespace: Namespaces.ItemCollection.CloudStickerPacks),
        TelegramEngine.EngineData.Item.ItemCollections.InstalledPackInfos(namespace: Namespaces.ItemCollection.CloudEmojiPacks)
    ) |> map { stickers, emoji in
        var titles: [Int64: String] = [:]
        for entry in stickers + emoji {
            if let info = entry.info as? StickerPackCollectionInfo, !info.title.isEmpty { titles[info.id.id] = info.title }
        }
        return titles
    } |> deliverOnMainQueue
}

private func ayuResolveMediaFolderPack(context: AccountContext, item: AyuMediaFolderItem) -> Signal<Int64?, NoError> {
    guard let reference = item.pack else { return .single(nil) }
    if case let .id(id, _) = reference { return .single(id) }
    return context.engine.stickers.loadedStickerPack(reference: reference, forceActualized: false)
    |> filter { if case .fetching = $0 { return false }; return true }
    |> map { result -> Int64? in
        guard case let .result(info, items, _) = result, items.contains(where: { $0.file.fileId == item.file }) else { return nil }
        return info.id.id
    }
    |> timeout(15, queue: .mainQueue(), alternate: .single(nil))
    |> take(1)
    |> deliverOnMainQueue
}

private func ayuResolveMediaFolderMemberSource(context: AccountContext, id: EngineMessage.Id, kind: AyuMediaFolders.Kind, folder: AyuMediaFolders.Folder) -> Signal<AyuMediaFolderSource?, NoError> {
    return ayuResolveMediaFolderSource(context: context, id: id) |> mapToSignal { source -> Signal<AyuMediaFolderSource?, NoError> in
        guard let source else { return .single(nil) }
        let files = source.files.filter { AyuMediaFolders.kind($0) == kind }
        if files.contains(where: { file in
            if AyuMediaFolders.contains(folder, file: file.fileId) { return true }
            if case let .id(id, _)? = ayuMediaFolderPack(file) { return AyuMediaFolders.contains(folder, pack: id) }
            return false
        }) || (kind == .emoji && folder.emojis.contains(where: { source.message.text.contains($0) })) {
            return .single(source)
        }
        guard !folder.packs.isEmpty else { return .single(nil) }
        var seen = Set<StickerPackReference>()
        let unresolved = files.compactMap { file -> AyuMediaFolderItem? in
            guard let reference = ayuMediaFolderPack(file), seen.insert(reference).inserted else { return nil }
            if case .id = reference { return nil }
            return AyuMediaFolderItem(file: file, message: id)
        }
        // Some references use a short name or a built-in pack. Resolve one distinct pack at a time, and
        // re-read the source after that lookup so an edited message cannot open a stale item.
        func resolve(_ index: Int) -> Signal<AyuMediaFolderSource?, NoError> {
            guard unresolved.indices.contains(index) else { return .single(nil) }
            let item = unresolved[index]
            return ayuResolveMediaFolderPack(context: context, item: item) |> mapToSignal { pack -> Signal<AyuMediaFolderSource?, NoError> in
                guard let pack, AyuMediaFolders.contains(folder, pack: pack) else { return resolve(index + 1) }
                return ayuResolveMediaFolderSource(context: context, id: id) |> map { updated -> AyuMediaFolderSource? in
                    guard let updated, updated.files.contains(where: { $0.fileId == item.file && ayuMediaFolderPack($0) == item.pack }) else { return nil }
                    return updated
                }
            }
        }
        return resolve(0)
    }
    |> timeout(15, queue: .mainQueue(), alternate: .single(nil))
    |> take(1)
    |> deliverOnMainQueue
}

private final class AyuMediaFoldersMutationGate: @unchecked Sendable {
    private enum State { case waiting, running, cancelled }
    private let lock = NSLock()
    private var state: State = .waiting

    var isRunning: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.state == .running
    }

    // Main makes a request ready only after validating its current owner. Cancellation is
    // terminal: a delayed readiness callback cannot revive a dismissed or superseded request.
    func start() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.state == .waiting else { return false }
        self.state = .running
        return true
    }

    func cancel() {
        self.lock.lock()
        self.state = .cancelled
        self.lock.unlock()
    }
}

private enum AyuMediaFoldersMutationWorker {
    static let queue = Queue(name: "org.ayugram.media-folders.mutations", qos: .utility)

    // Only store values and the gate enter a store call. Owner/window checks and
    // completion stay on main; neither the queue nor a blocked store call retains a controller.
    static func signal(model: AyuMediaFolders, gate: AyuMediaFoldersMutationGate, canStart: @escaping () -> Bool,
                       update: @escaping (AyuMediaFolders, () -> Bool) -> Bool) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let active = { gate.isRunning }
            self.queue.async {
                // A busy utility queue may outlive the originating page. Revalidate its owner
                // asynchronously on main before dispatching the actual store operation.
                Queue.mainQueue().async {
                    guard canStart(), gate.start() else { gate.cancel(); subscriber.putCompletion(); return }
                    self.queue.async {
                        guard active() else { subscriber.putCompletion(); return }
                        let result = update(model, active)
                        if active() { subscriber.putNext(result) }
                        subscriber.putCompletion()
                    }
                }
            }
            return ActionDisposable { gate.cancel() }
        } |> deliverOnMainQueue
    }
}

fileprivate final class AyuMediaFoldersSession {
    private let current: () -> Bool
    private let generation: String
    private let work = MetaDisposable()
    private var mutationGate: AyuMediaFoldersMutationGate?
    private var token = UUID()
    private var active = true
    private var inactivityObserver: NSObjectProtocol?
    private var runtimeObserver: NSObjectProtocol?

    init(current: @escaping () -> Bool) {
        self.current = current
        self.generation = AyuChatOption.text("media_folders.native_generation")
        self.inactivityObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.cancelWork() }
        self.runtimeObserver = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
            guard let self, event.object == nil || event.object as? String == "media_folders" else { return }
            if !self.isCurrent() { self.cancelWork() }
        }
    }
    deinit {
        if let inactivityObserver { NotificationCenter.default.removeObserver(inactivityObserver) }
        if let runtimeObserver { NotificationCenter.default.removeObserver(runtimeObserver) }
        self.mutationGate?.cancel()
        self.work.dispose()
    }

    func isCurrent() -> Bool {
        self.active && !self.generation.isEmpty && self.current() && AyuChatOption.enabled("media_folders")
            && AyuChatOption.text("media_folders.native_generation") == self.generation
    }

    func cancel() {
        self.active = false
        self.cancelWork()
    }

    func cancelWork() {
        self.mutationGate?.cancel()
        self.mutationGate = nil
        self.token = UUID()
        self.work.set(nil)
    }

    func request<T>(_ signal: Signal<T, NoError>, next: @escaping (T) -> Void) {
        self.request(signal, gate: nil, next: next)
    }

    private func request<T>(_ signal: Signal<T, NoError>, gate: AyuMediaFoldersMutationGate?, next: @escaping (T) -> Void) {
        self.cancelWork()
        guard self.isCurrent() else { gate?.cancel(); return }
        self.mutationGate = gate
        let token = self.token
        let work = MetaDisposable()
        self.work.set(work)
        work.set(signal.start(next: { [weak self] value in
            guard let self, self.token == token, self.isCurrent() else { return }
            next(value)
        }))
    }

    func mutate(model: AyuMediaFolders, canStart: @escaping () -> Bool = { true },
                update: @escaping (AyuMediaFolders, () -> Bool) -> Bool, completion: @escaping (Bool) -> Void) {
        guard self.isCurrent(), canStart() else { self.cancelWork(); return }
        let gate = AyuMediaFoldersMutationGate()
        self.request(AyuMediaFoldersMutationWorker.signal(model: model, gate: gate, canStart: { [weak self] in
            self?.isCurrent() == true && canStart()
        }, update: update), gate: gate, next: { [weak self] success in
            guard self?.isCurrent() == true, canStart() else { return }
            completion(success)
        })
    }
}

private final class AyuMediaFoldersNavigationController: UINavigationController {
    private let session: AyuMediaFoldersSession
    let sourceScope: String

    init(root: UIViewController, session: AyuMediaFoldersSession, sourceScope: String) {
        self.session = session
        self.sourceScope = sourceScope
        super.init(rootViewController: root)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if self.isBeingDismissed { self.session.cancelWork() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if self.presentingViewController == nil { self.session.cancel() }
    }
}

/// A folder manager can be hosted independently of a chat. The host supplies its lifetime and source-navigation guards.
final class AyuMediaFoldersController: UITableViewController {
    fileprivate enum Screen {
        case kinds
        case folders(AyuMediaFolders.Kind)
        case folder(AyuMediaFolders.Kind, String)
        case pack(AyuMediaFolders.Kind, String, Int64)
        case media([AyuMediaFolderItem])
        case select(AyuMediaFolderItem, Int64?)
    }

    private struct Row {
        let title: String
        var detail: String? = nil
        var accessory: UITableViewCell.AccessoryType = .none
        var destructive = false
        var action: (() -> Void)? = nil
    }

    private struct Section {
        let title: String?
        let count: Int
        private let rowProvider: (Int) -> Row

        init(title: String?, rows: [Row]) {
            self.init(title: title, count: rows.count, row: { rows[$0] })
        }

        init(title: String?, count: Int, row: @escaping (Int) -> Row) {
            self.title = title
            self.count = count
            self.rowProvider = row
        }

        func row(at index: Int) -> Row? {
            guard index >= 0, index < self.count else { return nil }
            return self.rowProvider(index)
        }
    }

    private let model: AyuMediaFolders
    private let screen: Screen
    private let isCurrent: () -> Bool
    private let save: (AyuMediaFolderItem, Int64?, String, Bool, @escaping (Bool) -> Void) -> Void
    private let openMessage: (AyuMediaFolders.Kind, String, EngineMessage.Id, UIViewController) -> Void
    private let resolvePack: (AyuMediaFolderItem, @escaping (Int64?) -> Void) -> Void
    private let cancelRequests: () -> Void
    private let mutations: AyuMediaFoldersSession
    private let backup: ((UIViewController) -> Void)?
    private let packTitles: AyuMediaFolderPackTitles
    private var sections: [Section] = []
    private var tabIds: [String] = []
    private var tabSection: (([String]) -> Section)?
    private var revision: UInt64?
    private var observer: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var pendingRefresh = false

    /// Hosts that already own an account store can reuse the management pages and supply their own source navigation.
    convenience init(model: AyuMediaFolders, isCurrent: @escaping () -> Bool, openMessage: @escaping (AyuMediaFolders.Kind, String, EngineMessage.Id, UIViewController) -> Void) {
        self.init(model: model, isCurrent: isCurrent, save: { _, _, _, _, completion in completion(false) }, openMessage: openMessage, resolvePack: { _, completion in completion(nil) })
    }

    fileprivate init(model: AyuMediaFolders, screen: Screen = .kinds, isCurrent: @escaping () -> Bool,
                     save: @escaping (AyuMediaFolderItem, Int64?, String, Bool, @escaping (Bool) -> Void) -> Void,
                     openMessage: @escaping (AyuMediaFolders.Kind, String, EngineMessage.Id, UIViewController) -> Void,
                     resolvePack: @escaping (AyuMediaFolderItem, @escaping (Int64?) -> Void) -> Void,
                     cancelWork: @escaping () -> Void = {},
                     backup: ((UIViewController) -> Void)? = nil,
                     packTitles: AyuMediaFolderPackTitles = AyuMediaFolderPackTitles()) {
        self.model = model
        self.screen = screen
        self.isCurrent = isCurrent
        self.save = save
        self.openMessage = openMessage
        self.resolvePack = resolvePack
        self.cancelRequests = cancelWork
        self.mutations = AyuMediaFoldersSession(current: isCurrent)
        self.backup = backup
        self.packTitles = packTitles
        super.init(style: .grouped)
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
            guard event.object == nil || event.object as? String == "media_folders" else { return }
            self?.scheduleRefresh()
        }
        self.activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshVisible() }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        self.mutations.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.tableView.estimatedRowHeight = 56
        self.tableView.rowHeight = UITableView.automaticDimension
        self.refresh(force: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.refresh(force: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if self.isMovingFromParent || self.navigationController?.isBeingDismissed == true { self.cancelWork() }
    }

    @objc private func close() {
        self.cancelWork()
        self.dismiss(animated: true)
    }

    private func cancelWork() {
        self.mutations.cancelWork()
        self.cancelRequests()
    }

    private func isCurrentPage() -> Bool {
        self.isCurrent() && self.navigationController?.topViewController === self
            && self.viewIfLoaded?.window != nil && !self.isBeingDismissed
            && self.navigationController?.isBeingDismissed != true
    }

    private func mutate(_ update: @escaping (AyuMediaFolders, () -> Bool) -> Bool,
                        completion: ((AyuMediaFoldersController, Bool) -> Void)? = nil) {
        guard self.isCurrentPage() else { self.cancelWork(); return }
        self.cancelWork()
        self.mutations.mutate(model: self.model, canStart: { [weak self] in self?.isCurrentPage() == true }, update: update) { [weak self] success in
            guard let self, self.isCurrentPage() else { return }
            self.refresh(force: true)
            completion?(self, success)
        }
    }

    private func scheduleRefresh() {
        guard !self.pendingRefresh else { return }
        self.pendingRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingRefresh = false
            self.refreshVisible()
        }
    }

    private func refreshVisible() {
        guard self.isViewLoaded, self.navigationController?.topViewController === self else {
            self.revision = nil
            return
        }
        self.refresh()
    }

    private func push(_ screen: Screen) {
        guard self.isCurrent() else { self.close(); return }
        self.cancelWork()
        let next = AyuMediaFoldersController(model: self.model, screen: screen, isCurrent: self.isCurrent, save: self.save, openMessage: self.openMessage, resolvePack: self.resolvePack, cancelWork: self.cancelRequests, backup: self.backup, packTitles: self.packTitles)
        next.navigationItem.leftBarButtonItem = nil
        self.navigationController?.pushViewController(next, animated: true)
    }

    fileprivate func refresh(force: Bool = false) {
        guard self.isCurrent() else {
            self.cancelWork()
            self.sections.removeAll()
            self.tableView.reloadData()
            self.navigationController?.dismiss(animated: true)
            return
        }
        let revision = self.model.revision
        guard force || self.revision != revision else { return }
        let states = self.model.snapshot()
        self.revision = revision
        self.sections = []
        self.tabIds = []
        self.tabSection = nil
        switch self.screen {
        case .kinds:
            self.title = "Папки медиа"
            self.sections = [Section(title: nil, rows: AyuMediaFolders.Kind.allCases.map { kind in
                Row(title: kind.ayuFolderTitle, detail: "Папок: \(states[kind]?.folders.count ?? 0)", accessory: .disclosureIndicator, action: { [weak self] in self?.push(.folders(kind)) })
            })]
            if self.backup != nil {
                self.sections.append(Section(title: nil, rows: [Row(title: "Резервная копия, импорт и сброс…", accessory: .disclosureIndicator, action: { [weak self] in
                    guard let self, self.isCurrent() else { return }
                    self.backup?(self)
                })]))
            }
        case let .folders(kind):
            self.title = kind.ayuFolderTitle
            self.navigationItem.rightBarButtonItem = self.editButtonItem
            let state = states[kind] ?? self.model.state(kind)
            self.tabIds = state.order
            let folders = Dictionary(uniqueKeysWithValues: state.folders.lazy.map { ($0.id, $0) })
            let tabSection: ([String]) -> Section = { [weak self] order in
                Section(title: "Порядок вкладок", count: order.count) { [weak self] index in
                    let id = order[index]
                    if id == "all" {
                        return Row(title: state.allName, detail: state.allHidden ? "Все медиа · вкладка скрыта" : "Все медиа", accessory: .disclosureIndicator, action: { [weak self] in self?.push(.folder(kind, id)) })
                    }
                    guard let folder = folders[id] else { return Row(title: "Папка удалена") }
                    return Row(title: folder.name, detail: self?.counts(folder), accessory: .disclosureIndicator, action: { [weak self] in self?.push(.folder(kind, id)) })
                }
            }
            self.tabSection = tabSection
            self.sections = [Section(title: nil, rows: [Row(title: "Создать папку…", action: { [weak self] in self?.askName(kind: kind) })]), tabSection(self.tabIds)]
        case let .folder(kind, id):
            self.buildFolder(kind, id: id, state: states[kind] ?? self.model.state(kind))
        case let .pack(kind, id, pack):
            self.buildPack(kind, id: id, pack: pack, state: states[kind] ?? self.model.state(kind))
        case let .media(items):
            self.title = "Добавить в папку"
            self.sections = [Section(title: "Выберите медиа", count: items.count) { [weak self] index in
                let item = items[index]
                return Row(title: item.name, detail: item.kind.ayuFolderTitle, accessory: .disclosureIndicator, action: { [weak self] in self?.chooseItem(item) })
            }]
        case let .select(item, pack):
            self.title = pack == nil ? "Выберите папку" : "Набор · выберите папку"
            let state = states[item.kind] ?? self.model.state(item.kind)
            self.sections = [Section(title: item.name, rows: [Row(title: "Создать папку…", action: { [weak self] in self?.askName(kind: item.kind) })]),
                Section(title: "Нажмите, чтобы добавить или убрать", count: state.folders.count) { [weak self] index in
                    let folder = state.folders[index]
                    let contains = AyuMediaFolders.contains(folder, file: pack == nil ? item.file : nil, pack: pack)
                    return Row(title: folder.name, accessory: contains ? .checkmark : .none, action: { [weak self] in
                        guard let self, self.isCurrent() else { return }
                        self.save(item, pack, folder.id, !contains) { [weak self] success in
                            guard let self, self.isCurrentPage() else { return }
                            self.refresh(force: true)
                            if !success { self.message("Медиа недоступно", text: "Сообщение, папка или доступ к медиа изменились. Откройте меню сообщения ещё раз.") }
                        }
                    })
                }]
        }
        self.tableView.reloadData()
    }

    private func counts(_ folder: AyuMediaFolders.Folder) -> String {
        "Файлов: \(folder.files.count) · наборов: \(folder.packs.count) · эмодзи: \(folder.emojis.count)"
    }

    private func buildFolder(_ kind: AyuMediaFolders.Kind, id: String, state: AyuMediaFolders.State) {
        if id == "all" {
            self.title = state.allName
            self.sections = [Section(title: "Все медиа · " + kind.ayuFolderTitle, rows: [
                Row(title: "Переименовать…", action: { [weak self] in self?.askName(kind: kind, id: id, initial: state.allName) }),
                Row(title: state.allHidden ? "Показать вкладку" : "Скрыть вкладку", action: { [weak self] in
                    guard let self, self.isCurrent() else { return }
                    let hidden = state.allHidden
                    self.mutate { model, active in
                        guard model.state(kind).allHidden == hidden, active() else { return false }
                        model.setAllHidden(kind, !hidden, whileActive: active)
                        return model.state(kind).allHidden == !hidden
                    }
                })
            ])]
            return
        }
        guard let folder = state.folders.first(where: { $0.id == id }) else {
            self.title = "Папка удалена"
            return
        }
        self.title = folder.name
        self.sections = [Section(title: self.counts(folder), rows: [
            Row(title: "Переименовать…", action: { [weak self] in self?.askName(kind: kind, id: id, initial: folder.name) }),
            Row(title: "Удалить папку…", destructive: true, action: { [weak self] in self?.confirmDelete(kind, folder: folder) })
        ])]
        if !folder.files.isEmpty {
            self.sections.append(Section(title: "Отдельные файлы · нажмите, чтобы убрать", count: folder.files.count) { [weak self] index in
                let file = folder.files[index]
                return Row(title: kind.ayuFolderTitle + " #\(file.id)", action: { [weak self] in self?.removeMember(kind, id: id, file: file) })
            })
        }
        if !folder.packs.isEmpty {
            self.sections.append(Section(title: "Целые наборы · название и порядок", count: folder.packs.count) { [weak self] index in
                let pack = folder.packs[index]
                return Row(title: self?.packName(folder, pack: pack) ?? "Набор #\(pack)", detail: self?.packDetail(folder, pack: pack), accessory: .disclosureIndicator, action: { [weak self] in self?.push(.pack(kind, id, pack)) })
            })
        }
        if !folder.emojis.isEmpty {
            self.sections.append(Section(title: "Эмодзи · нажмите, чтобы убрать", count: folder.emojis.count) { [weak self] index in
                let emoji = folder.emojis[index]
                return Row(title: emoji, action: { [weak self] in self?.removeMember(kind, id: id, emoji: emoji) })
            })
        }
        if !folder.messages.isEmpty {
            self.sections.append(Section(title: "Исходные сообщения · открыть в чате", count: folder.messages.count) { [weak self] index in
                let message = folder.messages[index]
                return Row(title: "Сообщение #\(message.id)", detail: "Чат \(message.peerId.toInt64())", accessory: .disclosureIndicator, action: { [weak self] in
                    guard let self, self.isCurrent() else { return }
                    self.openMessage(kind, id, message, self)
                })
            })
        } else if folder.files.isEmpty && folder.packs.isEmpty && folder.emojis.isEmpty {
            self.sections.append(Section(title: "Добавляйте GIF, стикеры и эмодзи через меню сообщения или медиаклавиатуру.", rows: []))
        }
    }

    private func packName(_ folder: AyuMediaFolders.Folder, pack: Int64) -> String {
        folder.packNames[pack] ?? self.packTitles.values[pack] ?? "Набор #\(pack)"
    }

    private func packDetail(_ folder: AyuMediaFolders.Folder, pack: Int64) -> String {
        if folder.packNames[pack] != nil, let title = self.packTitles.values[pack] { return title + " · #\(pack)" }
        return "Набор #\(pack)"
    }

    private func buildPack(_ kind: AyuMediaFolders.Kind, id: String, pack: Int64, state: AyuMediaFolders.State) {
        guard let folder = state.folders.first(where: { $0.id == id }), let index = folder.packs.firstIndex(of: pack) else {
            self.title = "Набор удалён из папки"
            return
        }
        self.title = self.packName(folder, pack: pack)
        var rows = [Row(title: "Переименовать в этой папке…", action: { [weak self] in self?.askPackName(kind, folder: folder, pack: pack) })]
        if folder.packNames[pack] != nil {
            rows.append(Row(title: "Вернуть исходное название", action: { [weak self] in
                self?.renamePack(kind, folder: folder, pack: pack, name: "")
            }))
        }
        if index > 0 { rows.append(Row(title: "Переместить выше", action: { [weak self] in self?.movePack(kind, folder: folder, pack: pack, delta: -1) })) }
        if index + 1 < folder.packs.count { rows.append(Row(title: "Переместить ниже", action: { [weak self] in self?.movePack(kind, folder: folder, pack: pack, delta: 1) })) }
        rows.append(Row(title: "Убрать набор из папки…", destructive: true, action: { [weak self] in self?.removeMember(kind, id: id, pack: pack) }))
        self.sections = [Section(title: self.packDetail(folder, pack: pack) + " · «\(folder.name)» · \(index + 1) из \(folder.packs.count)", rows: rows)]
    }

    private func askPackName(_ kind: AyuMediaFolders.Kind, folder: AyuMediaFolders.Folder, pack: Int64) {
        guard self.isCurrent() else { return }
        let alert = UIAlertController(title: "Название набора в папке", message: self.packDetail(folder, pack: pack) + ". Пустое поле вернёт исходное название.", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = folder.packNames[pack] ?? ""
            field.placeholder = self.packTitles.values[pack] ?? "Набор #\(pack)"
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak self, weak alert] _ in
            guard let self, self.isCurrent() else { return }
            self.renamePack(kind, folder: folder, pack: pack, name: alert?.textFields?.first?.text ?? "")
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        self.present(alert, animated: true)
    }

    private func renamePack(_ kind: AyuMediaFolders.Kind, folder: AyuMediaFolders.Folder, pack: Int64, name: String) {
        self.mutate { model, active in
            guard model.state(kind).folders.first(where: { $0.id == folder.id }) == folder, active() else { return false }
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard active() else { return false }
            model.renamePack(kind, id: folder.id, pack: pack, name: name, whileActive: active)
            return model.state(kind).folders.first(where: { $0.id == folder.id })?.packNames[pack] == (name.isEmpty ? nil : name)
        }
    }

    private func movePack(_ kind: AyuMediaFolders.Kind, folder: AyuMediaFolders.Folder, pack: Int64, delta: Int) {
        self.mutate { model, active in
            guard model.state(kind).folders.first(where: { $0.id == folder.id }) == folder, active() else { return false }
            model.movePack(kind, id: folder.id, pack: pack, delta: delta, whileActive: active)
            return true
        }
    }

    private func chooseItem(_ item: AyuMediaFolderItem) {
        guard self.isCurrent() else { return }
        guard item.pack != nil else { self.push(.select(item, nil)); return }
        let alert = UIAlertController(title: item.name, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Только этот файл", style: .default) { [weak self] _ in self?.push(.select(item, nil)) })
        alert.addAction(UIAlertAction(title: "Весь набор", style: .default) { [weak self] _ in
            guard let self, self.isCurrent() else { return }
            self.resolvePack(item) { [weak self] pack in
                guard let self, self.isCurrent(), self.viewIfLoaded?.window != nil else { return }
                if let pack { self.push(.select(item, pack)) } else { self.message("Набор недоступен") }
            }
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        self.present(alert, animated: true)
    }

    private func askName(kind: AyuMediaFolders.Kind, id: String? = nil, initial: String = "") {
        guard self.isCurrent() else { return }
        let alert = UIAlertController(title: id == nil ? "Создать папку" : "Название вкладки", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.placeholder = "Название"
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak self, weak alert] _ in
            guard let self, self.isCurrent() else { return }
            let input = alert?.textFields?.first?.text ?? ""
            guard !input.isEmpty else { return }
            self.mutate({ model, active in
                let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, active() else { return false }
                if let id {
                    let state = model.state(kind)
                    guard (id == "all" ? state.allName : state.folders.first(where: { $0.id == id })?.name) == initial, active() else { return false }
                    model.rename(kind, id: id, name: name, whileActive: active)
                    let updated = model.state(kind)
                    return (id == "all" ? updated.allName : updated.folders.first(where: { $0.id == id })?.name) == name
                } else {
                    return model.create(kind, name: name, whileActive: active) != nil
                }
            }, completion: { controller, success in
                if !success { controller.message("Не удалось сохранить название", text: "Папка изменилась или название пустое. Повторите попытку.") }
            })
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        self.present(alert, animated: true)
    }

    private func confirmDelete(_ kind: AyuMediaFolders.Kind, folder: AyuMediaFolders.Folder) {
        guard self.isCurrent() else { return }
        let alert = UIAlertController(title: "Удалить «\(folder.name)»?", message: self.counts(folder) + ". Удалится папка и её состав в разделе «\(kind.ayuFolderTitle)» этого аккаунта. Исходные сообщения и медиа сохранятся.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Удалить папку", style: .destructive) { [weak self] _ in
            guard let self, self.isCurrent() else { return }
            self.mutate({ model, active in
                guard model.state(kind).folders.first(where: { $0.id == folder.id }) == folder, active() else { return false }
                model.remove(kind, id: folder.id, whileActive: active)
                return !model.state(kind).folders.contains(where: { $0.id == folder.id })
            }, completion: { controller, success in
                if success { controller.navigationController?.popViewController(animated: true) }
            })
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        self.present(alert, animated: true)
    }

    private func removeMember(_ kind: AyuMediaFolders.Kind, id: String, file: EngineMedia.Id? = nil, pack: Int64? = nil, emoji: String? = nil) {
        guard self.isCurrent(), let folder = self.model.state(kind).folders.first(where: { $0.id == id }), AyuMediaFolders.contains(folder, file: file, pack: pack, emoji: emoji) else { return }
        let name = file.map { "Файл #\($0.id)" } ?? pack.map { self.packName(folder, pack: $0) + " · #\($0)" } ?? emoji ?? ""
        let alert = UIAlertController(title: "Убрать из «\(folder.name)»?", message: name, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Убрать", style: .destructive) { [weak self] _ in
            guard let self, self.isCurrent() else { return }
            self.mutate { model, active in
                guard model.state(kind).folders.first(where: { $0.id == id }) == folder, active() else { return false }
                model.toggle(kind, id: id, file: file, pack: pack, emoji: emoji, whileActive: active)
                guard let updated = model.state(kind).folders.first(where: { $0.id == id }) else { return false }
                return !AyuMediaFolders.contains(updated, file: file, pack: pack, emoji: emoji)
            }
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        self.present(alert, animated: true)
    }

    fileprivate func message(_ title: String, text: String? = nil) {
        guard self.isCurrent(), self.viewIfLoaded?.window != nil, self.presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        self.present(alert, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { self.sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { self.sections[section].count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { self.sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "folder") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "folder")
        guard let row = self.sections[indexPath.section].row(at: indexPath.row) else { return cell }
        cell.textLabel?.text = row.title
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.textColor = row.destructive ? .systemRed : .label
        cell.detailTextLabel?.text = row.detail
        cell.detailTextLabel?.numberOfLines = 0
        cell.accessoryType = row.accessory
        cell.selectionStyle = row.action == nil ? .none : .default
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard self.isCurrent(), self.sections.indices.contains(indexPath.section),
              let row = self.sections[indexPath.section].row(at: indexPath.row) else { self.refresh(); return }
        self.cancelWork()
        row.action?()
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        if case .folders = self.screen { return indexPath.section == 1 }
        return false
    }
    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { self.tableView(tableView, canEditRowAt: indexPath) }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        IndexPath(row: max(0, min(self.tabIds.count - 1, proposedDestinationIndexPath.row)), section: 1)
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard case let .folders(kind) = self.screen, self.isCurrent(), sourceIndexPath.section == 1, destinationIndexPath.section == 1,
              self.tabIds.indices.contains(sourceIndexPath.row), self.tabIds.indices.contains(destinationIndexPath.row),
              let tabSection = self.tabSection else { self.refresh(force: true); return }
        let order = self.tabIds
        let id = order[sourceIndexPath.row]
        let delta = destinationIndexPath.row - sourceIndexPath.row
        // UIKit has already moved the visible row. Keep its data-source identity aligned
        // while the store waits on utility. Invalidate the cached revision so a cancelled
        // write is reconciled on the next refresh even when the store did not change.
        self.revision = nil
        self.tabIds.remove(at: sourceIndexPath.row)
        self.tabIds.insert(id, at: destinationIndexPath.row)
        self.sections[1] = tabSection(self.tabIds)
        self.mutate { model, active in
            guard model.state(kind).order == order, active() else { return false }
            model.move(kind, id: id, delta: delta, whileActive: active)
            return true
        }
    }
}

extension ChatControllerImpl {
    private func ayuMediaFoldersCurrent() -> () -> Bool {
        let scope = self.ayuScope
        let account = String(self.context.account.id.int64)
        let generation = AyuChatOption.text("media_folders.native_generation")
        weak var window = self.viewIfLoaded?.window
        return { [weak self] in
            guard let self, let window else { return false }
            // UIKit may remove the presenting chat's view during a full-screen adaptation.
            // Only this manager in the originating window may stand in for its window check.
            let manager = window.rootViewController?.presentedViewController as? AyuMediaFoldersNavigationController
            if let manager, manager.sourceScope == scope, manager.isBeingDismissed { return false }
            let visible = self.viewIfLoaded?.window === window || (manager?.sourceScope == scope && manager?.viewIfLoaded?.window === window)
            return self.ayuScope == scope && String(self.context.account.id.int64) == account
                && self.effectiveNavigationController?.topViewController === self && visible && !window.isHidden && !self.context.isFrozen
                && !generation.isEmpty && UIApplication.shared.applicationState == .active && AyuChatOption.enabled("media_folders")
                && AyuChatOption.text("media_folders.native_generation") == generation
        }
    }

    func ayuManageMediaFolders() {
        let current = self.ayuMediaFoldersCurrent()
        guard current() else { return }
        self.ayuChatTools.extras.media.cancelMediaFolderRequests()
        self.ayuPresentMediaFolders(screen: .kinds, current: current)
    }

    func ayuChooseMediaFolder(_ id: EngineMessage.Id) {
        let current = self.ayuMediaFoldersCurrent()
        guard current() else { return }
        self.ayuChatTools.extras.media.cancelMediaFolderRequests()
        self.ayuChatTools.extras.media.folderRequest.set(ayuResolveMediaFolderSource(context: self.context, id: id).start(next: { [weak self] source in
            guard let self, current() else { return }
            guard let source, self.ayuMediaFolderReadable(source.message._asMessage()) else { self.ayuChoices("Медиа недоступно"); return }
            let items = source.files.compactMap { AyuMediaFolderItem(file: $0, message: id) }
            guard !items.isEmpty else { self.ayuChoices("Медиа недоступно"); return }
            self.ayuPresentMediaFolders(screen: .media(items), current: current)
        }))
    }

    private func ayuMediaFolderReadable(_ message: EngineRawMessage) -> Bool {
        message.id.namespace == Namespaces.Message.Cloud && message.id.id > 0 && !message.isSelfExpiring
            && !self.presentationInterfaceState.isNotAccessible && self.ayuMediaReadable(message)
    }

    private func ayuPresentMediaFolders(screen: AyuMediaFoldersController.Screen, current: @escaping () -> Bool) {
        guard current(), let root = self.viewIfLoaded?.window?.rootViewController, root.presentedViewController == nil else { return }
        let account = String(self.context.account.id.int64)
        self.ayuChatTools.extras.media.loadMediaFolders(context: self.context, isCurrent: current) { [weak self, weak root] model in
            guard !Task.isCancelled, let self, let root, current(), account == String(self.context.account.id.int64),
                  self.viewIfLoaded?.window?.rootViewController === root, root.presentedViewController == nil else { return }
            let session = AyuMediaFoldersSession(current: current)
            let titles = AyuMediaFolderPackTitles()
            let controller = AyuMediaFoldersController(model: model, screen: screen, isCurrent: { session.isCurrent() }, save: { [weak self] item, pack, folderId, adding, completion in
                self?.ayuSaveMediaFolderItem(item, pack: pack, folderId: folderId, adding: adding, model: model, session: session, completion: completion)
            }, openMessage: { [weak self] kind, folder, id, host in
                self?.ayuOpenMediaFolderSource(kind, folderId: folder, id: id, model: model, host: host, session: session, current: current)
            }, resolvePack: { [weak self] item, completion in
                guard let self, session.isCurrent() else { return }
                session.request(ayuResolveMediaFolderPack(context: self.context, item: item), next: completion)
            }, cancelWork: { session.cancelWork() }, backup: { [weak self, weak root] host in
                guard let self, let root, session.isCurrent(), let manager = host.navigationController,
                      root.presentedViewController === manager else { return }
                session.cancelWork()
                manager.dismiss(animated: true) { [weak self, weak root] in
                    guard let self, let root, current(), account == String(self.context.account.id.int64),
                          self.viewIfLoaded?.window?.rootViewController === root, root.presentedViewController == nil else { return }
                    self.ayuManageMediaFolderBackup(model)
                }
            }, packTitles: titles)
            titles.request.set(ayuMediaFolderPackTitles(context: self.context).start(next: { [weak titles, weak controller] values in
                guard let titles, let controller, session.isCurrent() else { return }
                titles.values = values
                (controller.navigationController?.topViewController as? AyuMediaFoldersController)?.refresh(force: true)
            }))
            root.present(AyuMediaFoldersNavigationController(root: controller, session: session, sourceScope: self.ayuScope), animated: true)
        }
    }

    private func ayuSaveMediaFolderItem(_ item: AyuMediaFolderItem, pack: Int64?, folderId: String, adding: Bool, model: AyuMediaFolders, session: AyuMediaFoldersSession, completion: @escaping (Bool) -> Void) {
        guard session.isCurrent() else { return }
        guard let folder = model.state(item.kind).folders.first(where: { $0.id == folderId }) else { completion(false); return }
        if AyuMediaFolders.contains(folder, file: pack == nil ? item.file : nil, pack: pack) == adding { completion(true); return }
        let context = self.context
        let request: Signal<AyuMediaFolderSource?, NoError>
        if let pack {
            request = ayuResolveMediaFolderPack(context: context, item: item) |> mapToSignal { value in
                value == pack ? ayuResolveMediaFolderSource(context: context, id: item.message) : .single(nil)
            }
        } else { request = ayuResolveMediaFolderSource(context: context, id: item.message) }
        session.request(request) { [weak self, weak session] source in
            guard let self, let session, session.isCurrent() else { return }
            guard let source, self.ayuMediaFolderReadable(source.message._asMessage()),
                  let file = source.files.first(where: { $0.fileId == item.file && AyuMediaFolders.kind($0) == item.kind }),
                  let live = model.state(item.kind).folders.first(where: { $0.id == folderId }) else { completion(false); return }
            if pack != nil, ayuMediaFolderPack(file) != item.pack { completion(false); return }
            if AyuMediaFolders.contains(live, file: pack == nil ? item.file : nil, pack: pack) == adding { completion(true); return }
            session.mutate(model: model, canStart: { [weak self] in
                self?.ayuMediaFolderReadable(source.message._asMessage()) == true
            }, update: { model, active in
                guard let folder = model.state(item.kind).folders.first(where: { $0.id == folderId }), active() else { return false }
                if AyuMediaFolders.contains(folder, file: pack == nil ? item.file : nil, pack: pack) == adding { return true }
                guard folder == live, active() else { return false }
                model.toggle(item.kind, id: folderId, file: pack == nil ? item.file : nil, pack: pack, message: adding ? item.message : nil, whileActive: active)
                guard let updated = model.state(item.kind).folders.first(where: { $0.id == folderId }) else { return false }
                return AyuMediaFolders.contains(updated, file: pack == nil ? item.file : nil, pack: pack) == adding
            }, completion: { [weak self, weak session] success in
                guard let self, let session, session.isCurrent() else { return }
                completion(success && self.ayuMediaFolderReadable(source.message._asMessage()))
            })
        }
    }

    private func ayuOpenMediaFolderSource(_ kind: AyuMediaFolders.Kind, folderId: String, id: EngineMessage.Id, model: AyuMediaFolders, host: UIViewController, session: AyuMediaFoldersSession, current: @escaping () -> Bool) {
        guard session.isCurrent(), let folder = model.state(kind).folders.first(where: { $0.id == folderId }), folder.messages.contains(id) else { return }
        session.request(ayuResolveMediaFolderMemberSource(context: self.context, id: id, kind: kind, folder: folder)) { [weak self, weak host] source in
            guard let self, let host, session.isCurrent(), host.viewIfLoaded?.window != nil,
                  !host.isBeingDismissed, host.navigationController?.isBeingDismissed != true else { return }
            guard let source, model.state(kind).folders.first(where: { $0.id == folderId }) == folder,
                  let navigation = self.effectiveNavigationController else {
                (host as? AyuMediaFoldersController)?.message("Исходное сообщение недоступно")
                return
            }
            let location: NavigateToChatControllerParams.Location
            if case let .channel(channel) = source.peer, channel.isForumOrMonoForum, let threadId = source.message.threadId {
                location = .replyThread(ChatReplyThreadMessage(peerId: source.peer.id, threadId: threadId, channelMessageId: nil, isChannelPost: false, isForumPost: true, isMonoforumPost: channel.flags.contains(.isMonoforum), maxMessage: nil, maxReadIncomingMessageId: nil, maxReadOutgoingMessageId: nil, unreadCount: 0, initialFilledHoles: IndexSet(), initialAnchor: .automatic, isNotAvailable: false))
            } else { location = .peer(source.peer) }
            host.navigationController?.dismiss(animated: true) { [weak self] in
                guard let self, current(), model.state(kind).folders.first(where: { $0.id == folderId }) == folder else { return }
                self.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigation, context: self.context, chatLocation: location, subject: .message(id: .id(id), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false), keepStack: .always))
            }
        }
    }
}
