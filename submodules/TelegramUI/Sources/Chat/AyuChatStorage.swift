import Foundation
import UIKit
import TelegramCore
import AccountContext
import ChatPresentationInterfaceState
import SwiftSignalKit

struct AyuChatStorage {
    static let queue = DispatchQueue(label: "org.ayugram.chat-storage", qos: .utility)
    private let directory: URL
    private let base: URL

    init(base: URL, peer: Int64) {
        self.base = base
        directory = base.appendingPathComponent("AyuChatStorage", isDirectory: true).appendingPathComponent(String(peer), isDirectory: true)
    }

    struct Entry {
        let url: URL
        let name: String
        let size: Int64
        let date: Date
        let identity: UInt64
    }

    private func checkFolder(create: Bool) throws -> Bool {
        let manager = FileManager.default
        for folder in [directory.deletingLastPathComponent(), directory] {
            if !manager.fileExists(atPath: folder.path) {
                guard create else { return false }
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        return true
    }

    private func entry(_ url: URL) throws -> Entry? {
        let leaf = url.lastPathComponent
        guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              UUID(uuidString: String(leaf.prefix(36))) != nil, leaf.dropFirst(36).first == "_", leaf.count > 37 else { return nil }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return Entry(url: url, name: String(leaf.dropFirst(37)), size: Int64(info.fileSize ?? 0), date: info.creationDate ?? .distantPast, identity: inode.uint64Value)
    }

    func list() throws -> [Entry] {
        guard try checkFolder(create: false) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey], options: [.skipsHiddenFiles])
            .compactMap(entry).sorted { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
    }

    func accountSnapshot() throws -> [(Self, [Entry])] {
        let root = directory.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).compactMap { key in
            guard let peer = Int64(key), String(peer) == key else { return nil }
            let storage = Self(base: base, peer: peer)
            let entries = try storage.list()
            return entries.isEmpty ? nil : (storage, entries)
        }
    }

    static func autoKey(account: Int64, peer: Int64) -> String { "ayu.chatStorage.auto.\(account).\(peer)" }

    // Telegram cloud media ids are unique within their namespace. Manual saves use fresh UUIDs.
    static func mediaKey(namespace: Int32, id: Int64) -> UUID {
        let high = UInt64(bitPattern: id) >> 48
        let low = UInt64(bitPattern: id) & 0xffff_ffff_ffff
        return UUID(uuidString: String(format: "%08x-0000-0000-%04llx-%012llx", UInt32(bitPattern: namespace), high, low))!
    }

    func save(_ source: URL, name: String?) throws -> Entry {
        guard let saved = try copy(source, name: name, key: UUID(), active: { true }) else { throw CocoaError(.fileWriteUnknown) }
        return saved
    }

    func copy(_ source: URL, name: String?, key: UUID, active: () -> Bool) throws -> Entry? {
        let manager = FileManager.default
        guard active() else { return nil }
        let file = source.resolvingSymlinksInPath()
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              try checkFolder(create: true) else { throw CocoaError(.fileReadUnknown) }
        let proposed = AyuDropRoute.filename(name, fallback: "file", ext: source.pathExtension.isEmpty ? nil : source.pathExtension)
        let ext = (proposed as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 24 ? "." + ext : ""
        var stem = ""
        for char in (proposed as NSString).deletingPathExtension {
            if stem.utf8.count + char.utf8.count > 150 { break }
            stem.append(char)
        }
        let temp = directory.appendingPathComponent("." + UUID().uuidString)
        let final = directory.appendingPathComponent(key.uuidString + "_" + (stem.isEmpty ? "file" : stem) + suffix)
        guard !manager.fileExists(atPath: final.path) else { return nil }
        defer { try? manager.removeItem(at: temp) }
        try manager.copyItem(at: file, to: temp)
        guard active() else { return nil }
        try manager.moveItem(at: temp, to: final)
        guard let result = try entry(final) else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    func remove(_ snapshot: [Entry]) throws {
        guard try checkFolder(create: false) else { return }
        for item in snapshot {
            let url = URL(fileURLWithPath: item.url.path)
            guard FileManager.default.fileExists(atPath: url.path), let current = try entry(url),
                  current.identity == item.identity, current.size == item.size, current.date == item.date else { continue }
            try FileManager.default.removeItem(at: item.url)
        }
    }

    #if targetEnvironment(simulator)
    static func probe() -> Bool {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: base) }
        do {
            let other = base.appendingPathComponent("second", isDirectory: true)
            try manager.createDirectory(at: other, withIntermediateDirectories: true)
            let source = base.appendingPathComponent("sample.txt")
            try Data([1, 2]).write(to: source)
            let a = Self(base: base, peer: 9007199254740993)
            let b = Self(base: base, peer: 9007199254740992)
            let c = Self(base: other, peer: 9007199254740993)
            let first = try a.save(source, name: "../../папка/текст.txt")
            let snapshot = try a.list()
            try Data([3]).write(to: source)
            let latest = try a.save(source, name: "текст.txt")
            let separate = try b.save(source, name: nil)
            let another = try c.save(source, name: nil)
            guard first.name == latest.name, first.url != latest.url, try Data(contentsOf: first.url) == Data([1, 2]),
                  try a.list().count == 2 else { return false }
            try a.remove(snapshot + [separate, another])
            guard try a.list().map({ $0.url }) == [latest.url], try b.list().count == 1, try c.list().count == 1,
                  try Data(contentsOf: source) == Data([3]) else { return false }
            let key = mediaKey(namespace: -1, id: Int64.min)
            var checks = 0
            guard key != mediaKey(namespace: 0, id: Int64.min), key != mediaKey(namespace: -1, id: Int64.min + 1),
                  try a.copy(source, name: "auto.txt", key: key, active: { checks += 1; return checks == 1 }) == nil,
                  try a.list().count == 1,
                  try a.copy(source, name: "auto.txt", key: key, active: { true }) != nil,
                  try a.copy(source, name: "auto.txt", key: key, active: { true }) == nil else { return false }
            let account = try a.accountSnapshot()
            let late = try b.save(source, name: nil)
            for (storage, items) in account { try storage.remove(items) }
            return try a.list().isEmpty && b.list().map(\.url) == [late.url] && c.list().count == 1
        } catch { return false }
    }
    #endif
}

final class AyuStorageTransfer {
    private let running = Atomic(value: true)
    private let request = MetaDisposable()
    private weak var progress: UIAlertController?
    private var scanned = 0
    private var copied = 0
    private var failed = 0
    private var updated: TimeInterval = 0

    func cancel() {
        _ = running.swap(false)
        request.dispose()
        progress?.dismiss(animated: false)
        progress = nil
    }

    deinit { _ = running.swap(false); request.dispose() }

    func start(peer: EnginePeer.Id, current: @escaping () -> ChatControllerImpl?) {
        guard let chat = current(), let host = chat.viewIfLoaded?.window?.rootViewController else { return }
        let native = chat.ayuChatTools.extras.native
        native.storageTransfer?.cancel()
        native.storageTransfer = self
        let alert = UIAlertController(title: "Копирование из кеша", message: "Проверяю сообщения…", preferredStyle: .alert)
        progress = alert
        alert.addAction(UIAlertAction(title: "Остановить", style: .cancel) { [weak self, weak native] _ in
            self?.progress = nil
            self?.cancel()
            if native?.storageTransfer === self { native?.storageTransfer = nil }
        })
        host.present(alert, animated: true) { [weak self] in self?.read(peer: peer, current: current, before: nil) }
    }

    private func read(peer: EnginePeer.Id, current: @escaping () -> ChatControllerImpl?, before: EngineMessage.Index?) {
        guard let chat = current(), chat.ayuChatTools.extras.native.storageTransfer === self,
              let manager = chat.context.downloadedMediaStoreManager as? DownloadedMediaStoreManagerImpl,
              !chat.presentationInterfaceState.copyProtectionEnabled, !chat.presentationInterfaceState.myCopyProtectionEnabled else { cancel(); return }
        let settings = chat.context.currentContentSettings
        let snapshot = settings.with { $0 }
        let generation = AyuChatOption.text("chat_storage.native_generation")
        let active = { [running] in
            running.with { $0 } && settings.with { $0 } == snapshot && AyuChatOption.enabled("chat_storage")
                && AyuChatOption.text("chat_storage.native_generation") == generation
        }
        let page = manager.copyCachedChatPage(peer: peer, before: before, settings: snapshot, active: active)
        request.set((page |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self else { return }
            guard let owner = current(), active(), let alert = self.progress else { self.cancel(); return }
            self.scanned += result.scanned
            self.copied += result.copied
            self.failed += result.failed
            let summary = "Проверено сообщений: \(self.scanned)\nНовых копий: \(self.copied) · Ошибок: \(self.failed)"
            if let next = result.next, !result.stopped {
                let now = ProcessInfo.processInfo.systemUptime
                if now - self.updated > 0.25 { alert.message = summary; self.updated = now }
                self.read(peer: peer, current: current, before: next)
            } else {
                self.progress = nil
                owner.ayuChatTools.extras.native.storageTransfer = nil
                alert.dismiss(animated: true) { current()?.ayuChoices(result.stopped ? "Копирование остановлено" : "Копирование завершено", message: summary) }
            }
        }))
    }
}

extension ChatControllerImpl {
    func ayuStorageAction(source: URL? = nil, name: String? = nil, stillValid: @escaping (ChatControllerImpl) -> Bool = { _ in true }) {
        guard let peer = self.chatLocation.peerId, peer.namespace != Namespaces.Peer.SecretChat else { return }
        let storage = AyuChatStorage(base: URL(fileURLWithPath: self.context.account.basePath, isDirectory: true), peer: peer.toInt64())
        let autoKey = AyuChatStorage.autoKey(account: self.context.account.id.int64, peer: peer.toInt64())
        let scope = self.ayuScope
        let generation = AyuChatOption.text("chat_storage.native_generation")
        let current: () -> ChatControllerImpl? = { [weak self] in
            guard let self, self.ayuScope == scope, !self.context.isFrozen, self.viewIfLoaded?.window != nil,
                  !self.presentationInterfaceState.isNotAccessible, AyuChatOption.enabled("chat_storage"),
                  generation == AyuChatOption.text("chat_storage.native_generation"), stillValid(self) else { return nil }
            return self
        }
        guard current() != nil else { return }
        AyuChatStorage.queue.async {
            do {
                if let source {
                    let copy = try storage.save(source, name: name)
                    DispatchQueue.main.async {
                        guard let chat = current() else {
                            AyuChatStorage.queue.async { try? storage.remove([copy]) }
                            return
                        }
                        chat.ayuChoices("Сохранено в папке чата", message: copy.name)
                    }
                    return
                }
                let files = try storage.list()
                let automatic = UserDefaults.standard.string(forKey: autoKey)
                var rows = [automatic == nil ? "Включить автосохранение входящих файлов в этом чате" : "Отключить автосохранение в этом чате",
                            "Скопировать загруженные файлы из кеша чата…", "Очистить папки всех чатов этого аккаунта…"]
                if !files.isEmpty { rows.append("Очистить папку чата…") }
                let offset = rows.count
                let formatter = ByteCountFormatter()
                rows.append(contentsOf: files.map { $0.name + "\n" + formatter.string(fromByteCount: $0.size) })
                let titles = rows
                DispatchQueue.main.async {
                    guard let chat = current(), let root = chat.viewIfLoaded?.window?.rootViewController else { return }
                    let screen = AyuToolList(title: "Файлы чата · \(files.count)", rows: titles) { index in
                        guard let owner = current(), let host = owner.viewIfLoaded?.window?.rootViewController else { return }
                        func remove(_ groups: [(AyuChatStorage, [AyuChatStorage.Entry])], account: Bool = false) {
                            guard current() != nil else { return }
                            let count = groups.reduce(0) { $0 + $1.1.count }
                            guard count > 0 else { current()?.ayuChoices("Папки пусты"); return }
                            let title = account ? "Удалить копии из всех папок этого аккаунта?" : "Удалить копии из папки чата?"
                            let alert = UIAlertController(title: title, message: "Выбрано файлов: \(count). Исходные сообщения сохранятся.", preferredStyle: .alert)
                            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                            alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { _ in
                                guard current() != nil else { return }
                                AyuChatStorage.queue.async {
                                    do {
                                        for (folder, items) in groups { try folder.remove(items) }
                                        DispatchQueue.main.async { current()?.ayuStorageAction() }
                                    } catch { DispatchQueue.main.async { current()?.ayuChoices("Не удалось удалить все выбранные копии") } }
                                }
                            })
                            host.present(alert, animated: true)
                        }
                        switch index {
                        case 0:
                            guard automatic == UserDefaults.standard.string(forKey: autoKey) else { owner.ayuStorageAction(); return }
                            if automatic != nil { UserDefaults.standard.removeObject(forKey: autoKey) }
                            else { UserDefaults.standard.set(UUID().uuidString, forKey: autoKey) }
                            owner.ayuStorageAction()
                            return
                        case 1:
                            owner.ayuChoices("Скопировать из кеша?", message: "В папку чата попадут уже загруженные файлы из всех тем. Это займёт место на устройстве.", rows: [("Скопировать", {
                                AyuStorageTransfer().start(peer: peer, current: current)
                            })])
                            return
                        case 2:
                            AyuChatStorage.queue.async {
                                do {
                                    let snapshot = try storage.accountSnapshot()
                                    DispatchQueue.main.async { remove(snapshot, account: true) }
                                } catch { DispatchQueue.main.async { current()?.ayuChoices("Не удалось прочитать папки") } }
                            }
                            return
                        case 3: remove([(storage, files)]); return
                        default: break
                        }
                        guard files.indices.contains(index - offset) else { return }
                        let selected = files[index - offset]
                        owner.ayuChoices(selected.name, rows: [("Открыть", {
                            guard let viewer = current() else { return }
                            let native = viewer.ayuChatTools.extras.native
                            let preview = UIDocumentInteractionController(url: selected.url)
                            native.previewHost = host
                            native.preview = preview
                            preview.delegate = native
                            if !preview.presentPreview(animated: true) {
                                native.documentInteractionControllerDidEndPreview(preview)
                                viewer.ayuChoices("Файл недоступен для просмотра")
                            }
                        }), ("Сохранить в «Файлы»", {
                            guard current() != nil else { return }
                            host.present(UIDocumentPickerViewController(forExporting: [selected.url], asCopy: true), animated: true)
                        }), ("Удалить копию…", { remove([(storage, [selected])]) })])
                    }
                    root.present(UINavigationController(rootViewController: screen), animated: true)
                }
            } catch { DispatchQueue.main.async { current()?.ayuChoices("Папка чата недоступна или не хватает места") } }
        }
    }
}
