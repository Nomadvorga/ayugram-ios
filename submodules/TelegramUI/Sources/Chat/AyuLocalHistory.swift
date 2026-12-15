import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import ChatInterfaceState
import ChatPresentationInterfaceState

final class AyuLocalSummary {
    struct Author {
        let id: Int64
        let name: String
        let deleted: Bool
        var count: Int
        var label: String { "\(name) · \(id) · \(count)" + (deleted ? " · возможно удалён" : "") }
    }

    private let keywords: Set<String>
    private(set) var total = 0
    var matches: Int { hits.count }
    private(set) var hits: [(EngineMessage.Id, String)] = []
    private(set) var authors: [Int64: Author] = [:]
    private var unknown = 0
    private var files = 0
    private var available = 0
    private var bytes: Int64 = 0
    private var seen = Set<EngineMedia.Id>()

    init(query: String?) {
        let parts = (query ?? "").lowercased().split(whereSeparator: { $0.isWhitespace })
        let words = parts.filter { $0.count >= 2 }
        keywords = Set((words.isEmpty ? parts : words).map(String.init))
    }

    func add(_ item: EngineRawMessage, cached: (TelegramMediaFile) -> Bool) {
        total += 1
        if !keywords.isEmpty {
            guard item.text.lowercased().split(whereSeparator: { $0.isWhitespace }).contains(where: { keywords.contains(String($0)) }) else { return }
            hits.append((item.id, "#\(item.id.id) · " + String(item.text.prefix(120))))
        }
        if let user = item.author as? TelegramUser {
            let id = user.id.id._internalGetInt64Value()
            if authors[id] != nil { authors[id]?.count += 1 }
            else { authors[id] = Author(id: id, name: user.debugDisplayTitle, deleted: user.isDeleted, count: 1) }
        } else { unknown += 1 }
        guard keywords.isEmpty else { return }
        for case let file as TelegramMediaFile in item.media where seen.insert(file.fileId).inserted {
            files += 1
            if cached(file) {
                available += 1
                bytes += min(Int64.max - bytes, max(0, file.size ?? 0))
            }
        }
    }

    func rows(mode: Int) -> [Author] {
        authors.values.filter { mode == 2 || $0.deleted == (mode == 0) }.sorted {
            $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count
        }
    }

    func report(_ selected: [Author]) -> String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "Локальная история · \(total) сообщений\nАвторов по фильтру: \(selected.count) из \(authors.count)\nСообщений без автора-пользователя: \(unknown)\nУникальных файлов в кеше: \(available)/\(files) · \(size)\nСтатус аккаунта оценён по имени в кеше."
    }

    static func ids(_ input: String, limit: Int) -> [Int64]? {
        let tokens = input.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        guard !tokens.isEmpty, tokens.count <= limit else { return nil }
        var seen = Set<Int64>()
        var result: [Int64] = []
        for token in tokens {
            guard let id = Int64(token), id > 0 else { return nil }
            if seen.insert(id).inserted { result.append(id) }
        }
        return result
    }

    #if targetEnvironment(simulator)
    static func probe() -> Bool {
        return ids("9007199254740993, 9 9", limit: 3) == [9007199254740993, 9]
            && ids("-8", limit: 1) == nil && ids("1 2", limit: 1) == nil && ids("9223372036854775808", limit: 1) == nil
    }
    #endif
}

// One worker owns the filter, including incomplete runs crossing page boundaries.
// Never capture a controller or an account context in background operations.
private final class AyuLocalScan {
    static let queue = Queue(name: "org.ayugram.local-history", qos: .utility)
    let settings: ContentSettings
    private let filter: AyuHistoryFilter
    private let summary: AyuLocalSummary
    private let cached: (TelegramMediaFile) -> Bool

    init(account: Int64, query: String?, settings: ContentSettings, cached: @escaping (TelegramMediaFile) -> Bool) {
        self.settings = settings
        self.filter = AyuHistoryFilter(account: account)
        self.summary = AyuLocalSummary(query: query)
        self.cached = cached
    }

    private func collect(_ item: EngineRawMessage, _ hidden: Bool) {
        guard !hidden, !(item.media.first is TelegramMediaAction), !item.isSelfExpiring, item.autoremoveAttribute == nil,
              ayuMayCopyContent(item, settings: settings) else { return }
        summary.add(item, cached: cached)
    }

    func consume(_ items: [EngineRawMessage]) {
        autoreleasepool {
            for item in items { filter.append(item, emit: collect) }
        }
    }

    struct Output {
        let title: String
        let rows: [String]
        var targets: [EngineMessage.Id] = []
        var export: Data?
    }

    func finish(command: String, ids: [Int64]?, mode: Int, export: Bool) -> Output {
        filter.finish(emit: collect)
        if command == "search" {
            let hits = summary.hits.reversed()
            return Output(title: "Совпадения · \(summary.matches) из \(summary.total)", rows: hits.map { $0.1 }, targets: hits.map { $0.0 })
        }
        if let ids, command == "lookup" || command == "whois" {
            return Output(title: "Авторы · локальная история", rows: ids.map { summary.authors[$0]?.label ?? "\($0) · нет в выборке" })
        }
        let authors = summary.rows(mode: mode)
        let rows = [summary.report(authors)] + authors.map { $0.label }
        return Output(title: "Локальная история", rows: rows, export: export ? Data(rows.joined(separator: "\n").utf8) : nil)
    }
}

#if targetEnvironment(simulator)
@MainActor func ayuScanLoadProbe() async -> [String: Int] {
    let clock = ProcessInfo.processInfo
    let start = clock.systemUptime
    var previous = start
    var gaps: [Double] = []
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8))
    timer.setEventHandler {
        let now = clock.systemUptime
        gaps.append(now - previous)
        previous = now
    }
    timer.resume()
    defer { timer.cancel() }
    let state = AyuNativeChatState()
    weak var cancelled: AyuLocalScan?
    do {
        let scan = AyuLocalScan(account: -901735, query: "test", settings: .default, cached: { _ in false })
        cancelled = scan
        let request = Signal<[EngineRawMessage], NoError> { _ in ActionDisposable { withExtendedLifetime(scan) {} } }
        state.historySearch.set(request.start())
    }
    let held = cancelled != nil
    state.cancelHistorySearch()
    let released = held && cancelled == nil
    let result: [String: Int] = await withCheckedContinuation { continuation in
        AyuLocalScan.queue.async {
            weak var completed: AyuLocalScan?
            weak var sample: EngineRawMessage?
            var count = 0
            var batches = 0
            var ordered = false
            autoreleasepool {
                let worker = AyuLocalScan(account: -901735, query: "ТЕСТ search", settings: .default, cached: { _ in false })
                completed = worker
                for start in stride(from: 1, through: 20000, by: 64) {
                    let batch = (start ... min(20000, start + 63)).map { ayuScanFixture(Int32($0)) }
                    sample = batch.first
                    worker.consume(batch)
                    batches += 1
                }
                let output = worker.finish(command: "search", ids: nil, mode: 2, export: false)
                count = output.rows.count
                ordered = output.targets.count == 20000 && output.targets.enumerated().allSatisfy { Int($0.element.id) == 20000 - $0.offset }
            }
            continuation.resume(returning: ["rows": count, "batches": batches, "ordered": ordered ? 1 : 0,
                "released": completed == nil && sample == nil ? 1 : 0, "background": Thread.isMainThread ? 0 : 1])
        }
    }
    let end = clock.systemUptime
    let longest = max(gaps.max() ?? 0, end - previous)
    return result.merging(["cancelled": released ? 1 : 0, "elapsedMs": Int((end - start) * 1000),
        "ticks": gaps.count, "maxGapUs": Int(longest * 1000000)]) { _, new in new }
}
#endif

extension ChatControllerImpl {
    func ayuLocalDB(_ input: String, insert: ((String) -> Void)?) {
        let plugin = "local_db_analysis"
        let native = self.ayuChatTools.extras.native
        native.cancelHistorySearch()
        let token = native.searchGeneration
        let scope = self.ayuScope
        let generation = AyuChatOption.text(plugin + ".native_generation")
        let current: () -> ChatControllerImpl? = { [weak self] in
            guard let self, self.ayuScope == scope, self.ayuChatTools.extras.native.searchGeneration == token,
                  self.viewIfLoaded?.window != nil, !self.context.isFrozen, self.presentationInterfaceState.subject == nil,
                  !self.presentationInterfaceState.isNotAccessible, !self.presentationInterfaceState.copyProtectionEnabled,
                  !self.presentationInterfaceState.myCopyProtectionEnabled, AyuChatOption.enabled(plugin),
                  AyuChatOption.text(plugin + ".native_generation") == generation else { return nil }
            return self
        }
        let parts = input.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        let command = parts.first?.lowercased() ?? "help"
        let args = parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard let peer = self.chatLocation.peerId, peer.namespace != Namespaces.Peer.SecretChat, current() != nil else {
            self.ayuChoices("Анализ недоступен в этом чате")
            return
        }
        let original = self.presentationInterfaceState.interfaceState
        let draftCurrent = {
            guard let state = current()?.presentationInterfaceState.interfaceState else { return false }
            return state.composeInputState == original.composeInputState && state.replyMessageSubject == original.replyMessageSubject
                && state.forwardMessageIds == nil && state.editMessage == nil && state.mediaDraftState == nil
        }
        if command == "msg" {
            let pair = args.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard pair.count == 2, let id = AyuLocalSummary.ids(String(pair[0]), limit: 1)?.first,
                  id <= 0x00ff_ffff_ffff_ffff, pair[1].utf16.count <= 4096, let insert else {
                self.ayuChoices(".localdb msg ID текст")
                return
            }
            let target = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(id))
            let text = String(pair[1])
            let account = self.context.account.id
            native.historySearch.set((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: target))
            |> deliverOnMainQueue).start(next: { value in
                guard let chat = current(), draftCurrent() else { return }
                guard case let .user(user)? = value, !user.isDeleted, user.id == target else { chat.ayuChoices("Пользователь недоступен в локальной базе"); return }
                chat.ayuChoices("Черновик для \(user.debugDisplayTitle) · \(id)", message: text, rows: [("Открыть черновик", {
                    guard let source = current(), draftCurrent() else { return }
                    if peer == target && source.chatLocation.threadId == nil { insert(text); return }
                    guard let navigation = source.effectiveNavigationController else { return }
                    source.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigation, context: source.context, chatLocation: .peer(.user(user)), completion: { controller in
                        guard let destination = controller as? ChatControllerImpl, destination.context.account.id == account,
                              destination.chatLocation.peerId == target, destination.chatLocation.threadId == nil,
                              destination.presentationInterfaceState.subject == nil, destination.viewIfLoaded?.window != nil,
                              AyuChatOption.enabled(plugin), AyuChatOption.text(plugin + ".native_generation") == generation else { return }
                        let state = destination.presentationInterfaceState.interfaceState
                        guard state.composeInputState.isEmpty, state.replyMessageSubject == nil, state.forwardMessageIds == nil,
                              state.editMessage == nil, state.mediaDraftState == nil else { destination.ayuChoices("В чате уже есть черновик"); return }
                        destination.ayuInsert(text)
                    }))
                })])
            }))
            return
        }
        let ids = AyuLocalSummary.ids(args, limit: command == "whois" ? 1 : 100)
        switch command {
        case "scan", "export": break
        case "search" where !args.isEmpty: break
        case "whois" where ids != nil, "lookup" where ids != nil: break
        default:
            self.ayuChoices(".localdb · текущий чат или тема", message: "scan — отчёт\nexport — полный отчёт в файле\nsearch слова — любое из слов\nwhois ID и lookup ID… — авторы в истории\nmsg ID текст — открыть черновик")
            return
        }
        let export = command == "export" || (command == "scan" && insert != nil && AyuChatOption.enabled(plugin + ".auto_export"))
        if !export { insert?("") }
        let thread = self.chatLocation.threadId
        let limit = AyuChatOption.int(plugin + ".max_msgs", 5000, 1...20000)
        let mode = AyuChatOption.int(plugin + ".scan_mode", 2, 0...2)
        let resources = self.context.engine.resources
        let settings = self.context.currentContentSettings.with { $0 }
        let scan = AyuLocalScan(account: self.context.account.id.int64, query: command == "search" ? args : nil, settings: settings) { file in
            resources.completedResourcePath(id: EngineMediaResource.Id(file.resource.id)) != nil
        }
        var indices: [EngineMessage.Index] = []
        indices.reserveCapacity(limit)
        func present(_ output: AyuLocalScan.Output) {
            guard let chat = current(), chat.context.currentContentSettings.with({ $0 }) == settings,
                  let root = chat.viewIfLoaded?.window?.rootViewController else { return }
            if let data = output.export {
                guard draftCurrent() else { return }
                chat.ayuSendFile(data, name: "localdb.txt", mime: "text/plain", plugin: plugin, confirm: true) { owner in
                    current() === owner && draftCurrent() && owner.context.currentContentSettings.with({ $0 }) == settings
                }
                return
            }
            guard !output.rows.isEmpty else { chat.ayuChoices(output.title); return }
            let targets = output.targets
            let select: ((Int) -> Void)? = targets.isEmpty ? nil : { index in current()?.ayuJump(targets[index]) }
            let screen = AyuToolList(title: output.title, rows: output.rows, select: select)
            root.present(UINavigationController(rootViewController: screen), animated: true)
        }
        func replay() {
            guard let chat = current() else { return }
            let batch = Array(indices.suffix(64))
            indices.removeLast(batch.count)
            let last = indices.isEmpty
            let request: Signal<[EngineRawMessage], NoError> = batch.isEmpty ? .single([]) : chat.context.engine.messages.ayuLocalHistorySnapshot(peerId: peer, threadId: thread, indices: batch)
            chat.ayuChatTools.extras.native.historySearch.set((request |> deliverOn(AyuLocalScan.queue)
            |> map { page -> AyuLocalScan.Output? in
                scan.consume(page)
                return last ? scan.finish(command: command, ids: ids, mode: mode, export: export) : nil
            } |> deliverOnMainQueue).start(next: { output in
                if let output { present(output) } else { replay() }
            }))
        }
        func read(_ cursor: EngineMessage.Index?, remaining: Int) {
            guard let chat = current() else { return }
            let request = chat.context.engine.messages.ayuLocalHistoryPage(peerId: peer, threadId: thread, before: cursor, limit: remaining)
            chat.ayuChatTools.extras.native.historySearch.set((request |> deliverOnMainQueue).start(next: { page in
                guard current() != nil else { return }
                indices.append(contentsOf: page)
                if let last = page.last, page.count == 512, remaining > page.count { read(last, remaining: remaining - page.count) }
                else { replay() }
            }))
        }
        read(nil, remaining: limit)
    }
}
