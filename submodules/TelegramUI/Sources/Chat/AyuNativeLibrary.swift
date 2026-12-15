import Foundation
import AVFoundation
import Accelerate
import UIKit
import Postbox
import TelegramCore
import SwiftSignalKit
import Display
import AccountContext
import ChatControllerInteraction
import ChatPresentationInterfaceState

private final class AyuSpectrumScreen: UIViewController {
    @objc func close() { self.dismiss(animated: true) }
}

private enum AyuSpectrum {
    static func read(_ url: URL) throws -> (image: UIImage, caption: String)? {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        let size = 512
        let width = 480
        let height = size / 2
        guard (8000...192000).contains(rate), (1...8).contains(format.channelCount), file.length >= Int64(size),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)),
              let transform = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else { return nil }
        defer { vDSP_DFT_DestroySetup(transform) }
        let end = min(file.length, Int64(rate * 30))
        let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1))) }
        var input = [Float](repeating: 0, count: size)
        let zero = input
        var real = input
        var imaginary = input
        var pixels = [UInt8](repeating: 0, count: width * height)
        for x in 0..<width {
            file.framePosition = (end - Int64(size)) * Int64(x) / Int64(width - 1)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(size))
            guard buffer.frameLength == AVAudioFrameCount(size), let channel = buffer.floatChannelData?[0] else { return nil }
            for i in 0..<size { input[i] = channel[i] * window[i] }
            vDSP_DFT_Execute(transform, input, zero, &real, &imaginary)
            for y in 0..<height {
                let amplitude = hypotf(real[y], imaginary[y]) / Float(size / 4)
                let db = 20 * log10f(max(0.0001, amplitude))
                if db.isFinite { pixels[(height - 1 - y) * width + x] = UInt8(min(255, max(0, (db + 80) * 255 / 80))) }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let caption = String(format: "Канал 1 из %d · %.1f кГц\nСлева направо 0–%.2f с · снизу вверх 0–%.1f кГц\nСветлее — громче (−80…0 дБ)", format.channelCount, rate / 1000, Double(end) / rate, rate / 2000)
        return (UIImage(cgImage: image), caption)
    }
}

extension AyuNativeChatState: UIDocumentInteractionControllerDelegate {
    func documentInteractionControllerDidEndPreview(_ controller: UIDocumentInteractionController) {
        guard preview === controller else { return }
        controller.delegate = nil
        preview = nil
        previewHost = nil
    }

    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        return previewHost ?? UIViewController()
    }
}

struct AyuLibraryContent {
    let sticker: Bool
    let gif: Bool
    let attachment: Bool
    let text: String

    func accepts(_ plugin: String) -> Bool {
        switch plugin {
        case "favstickers": return self.sticker
        case "Unlimited_GIFs": return self.gif && !self.sticker
        case "meme_library": return self.attachment || !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return false
        }
    }

    static func update(_ ids: [String], value: String, adding: Bool) -> [String] {
        var result = ids.filter { $0 != value }
        if adding { result.insert(value, at: 0) }
        return result
    }
}

struct AyuMemeLabels {
    let title: String
    let add: String
    let remove: String
    let search: String
    let empty: String
    let next: String
    let jump: String
    let forward: String

    static func labels(_ choice: Int, language: String) -> Self {
        let automatic = ["ru": 1, "en": 2, "kk": 3, "be": 4, "uk": 5]
        let code = String(language.lowercased().prefix(2))
        switch choice == 0 ? automatic[code] ?? 2 : choice {
        case 1: return Self(title: "Библиотека мемов", add: "Добавить в мемы", remove: "Убрать из мемов", search: "Поиск по подписям · пусто для всех", empty: "Добавляйте мемы долгим нажатием", next: "Далее", jump: "В истории", forward: "Переслать…")
        case 3: return Self(title: "Мемдер жинағы", add: "Мемдерге қосу", remove: "Мемдерден алып тастау", search: "Мәтін бойынша іздеу · барлығы үшін бос қалдырыңыз", empty: "Мем қосу үшін хабарды басып тұрыңыз", next: "Келесі", jump: "Чатта көрсету", forward: "Жіберу…")
        case 4: return Self(title: "Бібліятэка мемаў", add: "Дадаць у мемы", remove: "Выдаліць з мемаў", search: "Пошук па подпісах · пакіньце пустым для ўсіх", empty: "Утрымлівайце паведамленне, каб дадаць мем", next: "Далей", jump: "У гісторыі", forward: "Пераслаць…")
        case 5: return Self(title: "Бібліотека мемів", add: "Додати до мемів", remove: "Вилучити з мемів", search: "Пошук за підписами · порожньо для всіх", empty: "Утримуйте повідомлення, щоб додати мем", next: "Далі", jump: "В історії", forward: "Переслати…")
        default: return Self(title: "Meme library", add: "Save to memes", remove: "Remove from memes", search: "Search captions · leave blank for all", empty: "Touch and hold a message to add a meme", next: "Next", jump: "Show in chat", forward: "Forward…")
        }
    }

    #if targetEnvironment(simulator)
    static func behaviorProbe() -> Bool {
        Set((1...5).map { labels($0, language: "en").title }).count == 5 && labels(0, language: "uk-UA").next == "Далі" && labels(2, language: "ru").jump == "Show in chat"
    }
    #endif
}

struct AyuStickerIndex {
    struct Entry {
        let id: Int64
        let message: Int32
        let alt: String
        let pack: Int?
        var count: Int

        func title(numbered: Bool) -> String {
            let suffix = numbered ? pack.map { " · №\($0)" } ?? "" : ""
            return (alt.isEmpty ? "#\(id)" : alt) + suffix + " · ×\(count)"
        }
    }

    private var entries: [Entry] = []
    private var positions: [Int64: Int] = [:]
    private var lastMessage: [Int64: Int32] = [:]

    mutating func record(id: Int64, message: Int32, alt: String, pack: Int?) {
        guard lastMessage[id] != message else { return }
        lastMessage[id] = message
        if let index = positions[id] { entries[index].count += 1 }
        else {
            positions[id] = entries.count
            entries.append(Entry(id: id, message: message, alt: String(alt.prefix(32)), pack: pack, count: 1))
        }
    }

    func sorted(_ order: Int) -> [Entry] {
        switch order {
        case 1: return entries.sorted { $0.count > $1.count }
        case 2: return entries.sorted { ($0.pack ?? .max) < ($1.pack ?? .max) }
        default: return entries
        }
    }

    #if targetEnvironment(simulator)
    static func behaviorProbe() -> Bool {
        var index = Self()
        index.record(id: 9007199254740993, message: 5, alt: "🌕", pack: nil)
        index.record(id: 2, message: 4, alt: "⭐️", pack: 1)
        index.record(id: 2, message: 4, alt: "⭐️", pack: 1)
        index.record(id: 3, message: 3, alt: "", pack: 2)
        index.record(id: 2, message: 2, alt: "⭐️", pack: 1)
        return index.sorted(0).map(\.id) == [9007199254740993, 2, 3] && index.sorted(1).first?.message == 4 && index.sorted(2).map(\.id) == [2, 3, 9007199254740993] && index.sorted(1).first?.title(numbered: true) == "⭐️ · №1 · ×2" && index.sorted(1).first?.title(numbered: false) == "⭐️ · ×2"
    }
    #endif
}

extension ChatControllerImpl {
    private var ayuMemeLabels: AyuMemeLabels {
        .labels(AyuChatOption.int("meme_library.lang", 0, 0...5), language: self.presentationData.strings.baseLanguageCode)
    }

    private func ayuFindMemes() {
        let scope = self.ayuScope
        let generation = AyuChatOption.text("meme_library.native_generation")
        self.ayuAsk(self.ayuMemeLabels.search) { [weak self] query in
            guard let self, self.ayuScope == scope, generation == AyuChatOption.text("meme_library.native_generation") else { return }
            self.ayuLoadLibrary("meme_library", search: query, page: 0)
        }
    }

    private func ayuLibraryKey(_ plugin: String) -> String {
        "ayu.chat.library.\(plugin)." + self.ayuScope
    }

    func ayuReusable(_ m: Message) -> Bool {
        m.id.peerId == self.chatLocation.peerId && m.id.namespace == Namespaces.Message.Cloud && self.ayuMayCopy(m) && !m.isSelfExpiring && m.autoremoveAttribute == nil && !self.presentationInterfaceState.isNotAccessible
    }

    func ayuNativeFileItems(_ m: Message) -> [AyuChatAction] {
        guard self.ayuReusable(m) else { return [] }
        var actions: [AyuChatAction] = []
        let file = m.media.compactMap { $0 as? TelegramMediaFile }.first
        let sticker = file?.isSticker == true || file?.isAnimatedSticker == true || file?.isVideoSticker == true
        let content = AyuLibraryContent(sticker: sticker, gif: file?.isAnimated == true, attachment: file != nil || m.media.contains(where: { $0 is TelegramMediaImage }), text: m.text)
        let gif = content.accepts("Unlimited_GIFs")
        let defaults = UserDefaults.standard
        for (plugin, label) in [("favstickers", "стикеры"), ("Unlimited_GIFs", "GIF"), ("meme_library", "мемы")] where content.accepts(plugin) && AyuChatOption.enabled(plugin) {
            let key = self.ayuLibraryKey(plugin)
            let value = String(m.id.id)
            let exists = defaults.stringArray(forKey: key)?.contains(value) == true
            let generation = AyuChatOption.text(plugin + ".native_generation")
            let title = plugin == "meme_library" ? (exists ? self.ayuMemeLabels.remove : self.ayuMemeLabels.add) : (exists ? "Убрать из коллекции · " : "В коллекцию · ") + label
            actions.append((plugin, title, exists ? "star.slash" : "star", { chat in
                guard chat.ayuLibraryKey(plugin) == key, AyuChatOption.enabled(plugin), generation == AyuChatOption.text(plugin + ".native_generation"),
                      let current = chat.chatDisplayNode.historyNode.messageInCurrentHistoryView(m.id)?._asMessage(),
                      current.stableVersion == m.stableVersion, chat.ayuReusable(current) else { return }
                let ids = defaults.stringArray(forKey: key) ?? []
                defaults.set(AyuLibraryContent.update(ids, value: value, adding: !exists), forKey: key)
            }))
            if plugin == "meme_library" && !AyuChatOption.flag("meme_library.show_in_drawer", true) {
                actions.append((plugin, self.ayuMemeLabels.title, "books.vertical", { chat in
                    guard chat.ayuLibraryKey(plugin) == key, generation == AyuChatOption.text(plugin + ".native_generation") else { return }
                    chat.ayuFindMemes()
                }))
            }
        }
        guard let file else { return actions }
        if file.isMusic {
            actions.append(("spekgram", "Спектрограмма аудио", "waveform", { chat in
                guard let url = chat.ayuCachedURL(file, message: m) else { return }
                let scope = chat.ayuScope
                DispatchQueue.global(qos: .userInitiated).async { [weak chat] in
                    let report = try? AyuSpectrum.read(url)
                    DispatchQueue.main.async { [weak chat] in
                        guard let chat, chat.ayuScope == scope, chat.viewIfLoaded?.window != nil, !chat.context.isFrozen,
                              AyuChatOption.enabled("spekgram"), chat.ayuReusable(m), chat.ayuCloudWindow.contains(where: { $0.id == m.id && $0.stableVersion == m.stableVersion }) else { return }
                        guard let report else { chat.ayuChoices("Не удалось прочитать аудио в этом формате"); return }
                        let screen = AyuSpectrumScreen()
                        screen.title = "Спектрограмма"
                        screen.view.backgroundColor = .black
                        let image = UIImageView(image: report.image)
                        image.contentMode = .scaleAspectFit
                        let caption = UILabel()
                        caption.textColor = .white
                        caption.textAlignment = .center
                        caption.numberOfLines = 0
                        caption.text = report.caption
                        let stack = UIStackView(arrangedSubviews: [image, caption])
                        stack.axis = .vertical
                        stack.spacing = 12
                        stack.translatesAutoresizingMaskIntoConstraints = false
                        screen.view.addSubview(stack)
                        let area = screen.view.safeAreaLayoutGuide
                        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 12), stack.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -12), stack.topAnchor.constraint(equalTo: area.topAnchor), stack.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -16)])
                        let navigation = UINavigationController(rootViewController: screen)
                        screen.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: screen, action: #selector(AyuSpectrumScreen.close))
                        chat.present(navigation, animated: true)
                    }
                }
            }))
            for attribute in file.attributes {
                if case let .Audio(_, duration, title, performer, _) = attribute {
                    let card = "♫ \(title ?? file.fileName ?? "Трек")\n\(performer ?? "") · \(Int(duration) / 60):" + String(format: "%02d", Int(duration) % 60)
                    actions.append(("meeow_reswaga", "Карточка трека в черновик", "music.note", { $0.ayuInsert(card) }))
                }
            }
        }
        actions.append(("doc_viewer", "Предпросмотр документа", "doc.text.magnifyingglass", { chat in
            guard let root = chat.view.window?.rootViewController, let url = chat.ayuCachedURL(file, message: m) else { return }
            let native = chat.ayuChatTools.extras.native
            let preview = UIDocumentInteractionController(url: url)
            native.previewHost = root
            native.preview = preview
            preview.delegate = native
            if !preview.presentPreview(animated: true) {
                native.documentInteractionControllerDidEndPreview(preview)
                chat.ayuChoices("Формат не поддерживается Quick Look")
            }
        }))
        let inApp = AyuChatOption.int("chat_storage.storage_kind", 0, 0...1) == 0
        actions.append(("chat_storage", inApp ? "Сохранить в папке чата" : "Сохранить в «Файлы»", "folder", { chat in
            let valid: (ChatControllerImpl) -> Bool = { owner in
                guard let current = owner.chatDisplayNode.historyNode.messageInCurrentHistoryView(m.id)?._asMessage() else { return false }
                return current.stableVersion == m.stableVersion && owner.ayuReusable(current)
            }
            guard valid(chat), let url = chat.ayuCachedURL(file, message: m) else { return }
            if inApp { chat.ayuStorageAction(source: url, name: file.fileName, stillValid: valid) }
            else { chat.view.window?.rootViewController?.present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true) }
        }))
        if !file.isPremiumSticker && !file.isCustomEmoji && (sticker || gif || m.attributes.contains(where: { $0 is InlineBotMessageAttribute })) {
            let plugin = sticker ? "unlinked_stickers" : (gif ? "gifs_unlocker" : "anti_via_bot")
            guard AyuChatOption.enabled(plugin), self.ayuCanRepostFile(plugin) else { return actions }
            let title = sticker ? "Стикер как документ" : (gif ? "GIF как видеофайл" : "Файл без via bot")
            actions.append((plugin, title, "doc.badge.plus", { chat in
                guard let url = chat.ayuCachedURL(file, message: m) else { return }
                let scope = chat.ayuScope
                DispatchQueue.global(qos: .userInitiated).async { [weak chat] in
                    let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    let data = (size ?? Int.max) <= 32 * 1024 * 1024 ? try? Data(contentsOf: url) : nil
                    DispatchQueue.main.async { [weak chat] in
                        guard let chat, chat.ayuScope == scope, chat.viewIfLoaded?.window != nil, chat.ayuReusable(m), AyuChatOption.enabled(plugin) else { return }
                        guard let data else { chat.ayuChoices("Доступны файлы до 32 МБ"); return }
                        let name = (file.fileName as NSString?)?.lastPathComponent ?? "media.\(url.pathExtension)"
                        chat.ayuSendFile(data, name: name, mime: file.mimeType, plugin: plugin, confirm: true)
                    }
                }
            }))
        }
        return actions
    }

    private func ayuCachedURL(_ file: TelegramMediaFile, message: Message) -> URL? {
        let suffix = (file.fileName as NSString?)?.pathExtension ?? ""
        let ext = !suffix.isEmpty && suffix.count < 12 && suffix.allSatisfy({ $0.isLetter || $0.isNumber }) ? suffix : (file.isAnimatedSticker ? "tgs" : file.isVideoSticker ? "webm" : file.isSticker ? "webp" : file.isVideo ? "mp4" : "bin")
        guard self.ayuReusable(message), let path = self.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(file.resource.id), pathExtension: ext) else {
            self.ayuChoices("Сначала загрузите файл в чате")
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    func ayuLibraryActions() -> [AyuChatAction] {
        var actions: [AyuChatAction] = []
        for (plugin, title) in [("favstickers", "Мои стикеры чата"), ("Unlimited_GIFs", "Мои GIF чата"), ("meme_library", self.ayuMemeLabels.title)] where AyuChatOption.enabled(plugin) {
            if plugin == "meme_library" && !AyuChatOption.flag("meme_library.show_in_drawer", true) { continue }
            actions.append((plugin, title, "star", { chat in
                if plugin == "meme_library" {
                    chat.ayuFindMemes()
                } else { chat.ayuLoadLibrary(plugin, search: "", page: 0) }
            }))
        }
        actions.append(("chatemojistickers", "Эмодзи и стикеры в истории", "face.smiling", { chat in
            let scope = chat.ayuScope
            let generation = AyuChatOption.text("chatemojistickers.native_generation")
            let depth = AyuChatOption.int("chatemojistickers.scan_depth", 3000, 100...5000)
            chat.ayuChoices("Поиск по истории · до \(depth) сообщений", rows: [("Эмодзи", true), ("Стикеры", false)].map { title, emoji in
                (title, { [weak chat] in
                    guard let chat, chat.ayuScope == scope, generation == AyuChatOption.text("chatemojistickers.native_generation") else { return }
                    chat.ayuReadHistory(plugin: "chatemojistickers", limit: depth) { owner, messages in
                        owner.ayuIndexStickers(messages, emoji: emoji, title: title, generation: generation)
                    }
                })
            })
        }))
        if let peer = self.chatLocation.peerId, peer.namespace != Namespaces.Peer.SecretChat {
            actions.append(("chat_storage", "Файлы чата", "folder", { $0.ayuStorageAction() }))
        }
        actions.append(("local_chat_archive", "Архив текста чата", "archivebox", { $0.ayuTextArchive() }))
        return actions
    }

    private func ayuIndexStickers(_ messages: [Message], emoji: Bool, title: String, generation: String) {
        let scope = self.ayuScope
        let request = self.ayuChatTools.extras.historyRequest
        let order = AyuChatOption.int("chatemojistickers.default_sort", 0, 0...2)
        let available = messages.filter(self.ayuReusable)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var index = AyuStickerIndex()
            var packs: [StickerPackReference: Int] = [:]
            for m in available.sorted(by: { $0.index > $1.index }) {
                let files = (m.media + Array(m.associatedMedia.values)).compactMap { $0 as? TelegramMediaFile }.sorted { $0.fileId.id < $1.fileId.id }
                for file in files where file.isCustomEmoji == emoji {
                    for attribute in file.attributes {
                        let text: String
                        let reference: StickerPackReference?
                        switch attribute {
                        case let .Sticker(alt, pack, _) where !emoji: text = alt; reference = pack
                        case let .CustomEmoji(_, _, alt, pack) where emoji: text = alt; reference = pack
                        default: continue
                        }
                        if let reference, packs[reference] == nil { packs[reference] = packs.count + 1 }
                        index.record(id: file.fileId.id, message: m.id.id, alt: text, pack: reference.flatMap { packs[$0] })
                        break
                    }
                }
            }
            let rows = index.sorted(order)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ayuScope == scope, request == self.ayuChatTools.extras.historyRequest else { return }
                self.ayuStickerPage(rows, title: title, generation: generation, page: 0)
            }
        }
    }

    private func ayuStickerPage(_ rows: [AyuStickerIndex.Entry], title: String, generation: String, page: Int) {
        let scope = self.ayuScope
        let current: () -> ChatControllerImpl? = { [weak self] in
            guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil, !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible,
                  !self.presentationInterfaceState.copyProtectionEnabled, !self.presentationInterfaceState.myCopyProtectionEnabled,
                  AyuChatOption.enabled("chatemojistickers"), AyuChatOption.text("chatemojistickers.native_generation") == generation else { return nil }
            return self
        }
        guard current() != nil, let peer = self.chatLocation.peerId else { return }
        guard !rows.isEmpty else { self.ayuChoices(title, message: "Ничего не найдено"); return }
        let animated = AyuChatOption.flag("chatemojistickers.animations", true) && !UIAccessibility.isReduceMotionEnabled
        let numbered = AyuChatOption.flag("chatemojistickers.pack_numbering", true)
        let slice = Array(rows.dropFirst(page * 60).prefix(60))
        var labels = slice.map { $0.title(numbered: numbered) }
        if page > 0 { labels.append("Назад") }
        if rows.count > (page + 1) * 60 { labels.append("Далее") }
        let screen = AyuResultGrid(title: "\(title) · \(rows.count)", rows: labels, grid: AyuChatOption.flag("chatemojistickers.default_grid", false), animated: animated) { index in
            guard let chat = current() else { return }
            if slice.indices.contains(index) {
                chat.ayuJump(MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: slice[index].message))
            } else {
                let next = page > 0 && index == slice.count ? page - 1 : page + 1
                chat.ayuStickerPage(rows, title: title, generation: generation, page: next)
            }
        }
        self.viewIfLoaded?.window?.rootViewController?.present(UINavigationController(rootViewController: screen), animated: animated)
    }

    private func ayuLoadLibrary(_ plugin: String, search: String, page: Int) {
        guard let peer = self.chatLocation.peerId, AyuChatOption.enabled(plugin) else { return }
        let values = UserDefaults.standard.stringArray(forKey: self.ayuLibraryKey(plugin)) ?? []
        let ids = values.dropFirst(page * 30).prefix(30).compactMap { Int32($0) }.map { MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: $0) }
        let labels = plugin == "meme_library" ? self.ayuMemeLabels : nil
        guard !ids.isEmpty else { self.ayuChoices(labels?.empty ?? "Добавляйте сообщения через долгое нажатие"); return }
        let scope = self.ayuScope
        let generation = AyuChatOption.text(plugin + ".native_generation")
        func active(_ chat: ChatControllerImpl) -> Bool {
            chat.ayuScope == scope && !chat.context.isFrozen && chat.viewIfLoaded?.window != nil && AyuChatOption.enabled(plugin) && generation == AyuChatOption.text(plugin + ".native_generation")
        }
        self.ayuChatTools.extras.native.request.set((self.context.account.postbox.messagesAtIds(ids) |> take(1) |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self, active(self) else { return }
            var rows: [(String, () -> Void)] = []
            for m in messages where self.ayuReusable(m) && (search.isEmpty || m.text.localizedCaseInsensitiveContains(search)) {
                let file = m.media.first as? TelegramMediaFile
                let title = "#\(m.id.id) " + (m.text.isEmpty ? file?.fileName ?? m.author?.debugDisplayTitle ?? "" : String(m.text.prefix(45)))
                rows.append((title, { [weak self] in
                    guard let self, active(self), self.ayuReusable(m) else { return }
                    self.ayuChoices(title, rows: [(labels?.jump ?? "В истории", { [weak self] in
                        guard let self, active(self), self.ayuReusable(m) else { return }
                        self.ayuJump(m.id)
                    }), (labels?.forward ?? "Переслать…", { [weak self] in
                        guard let self, active(self), self.ayuReusable(m) else { return }
                        self.forwardMessages(messageIds: [m.id])
                    })])
                }))
            }
            if values.count > (page + 1) * 30 { rows.append((labels?.next ?? "Далее", { [weak self] in
                guard let self, active(self) else { return }
                self.ayuLoadLibrary(plugin, search: search, page: page + 1)
            })) }
            self.ayuChoices((labels?.title ?? "Коллекция") + " · \(page + 1)", rows: rows)
        }))
    }

    private func ayuTextArchive() {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("ayu-text-\(self.ayuScope).txt")
        let scope = self.ayuScope
        var rows: [(String, () -> Void)] = [("Записать текущую историю", { [weak self] in
            guard let self, self.ayuScope == scope, AyuChatOption.enabled("local_chat_archive") else { return }
            let lines = self.ayuCloudWindow.reversed().filter { self.ayuReusable($0) && !$0.text.isEmpty }.map { "#\($0.id.id) \($0.author?.debugDisplayTitle ?? "")\n\($0.text)" }
            guard !lines.isEmpty else { self.ayuChoices("Нет доступных сообщений"); return }
            do {
                var target = url
                try Data(lines.joined(separator: "\n\n").utf8).write(to: target, options: [.atomic, .completeFileProtection])
                var flags = URLResourceValues(); flags.isExcludedFromBackup = true
                try target.setResourceValues(flags)
                self.ayuChoices("Записано сообщений · \(lines.count)")
            } catch { self.ayuChoices(error.localizedDescription) }
        })]
        if FileManager.default.fileExists(atPath: url.path) {
            rows.append(("Читать офлайн", { [weak self] in
                guard let self, self.ayuScope == scope, AyuChatOption.enabled("local_chat_archive"), let content = try? String(contentsOf: url, encoding: .utf8) else { return }
                self.ayuShowText("Архив", content)
            }))
            rows.append(("Удалить архив", { [weak self] in
                do { try FileManager.default.removeItem(at: url) } catch { self?.ayuChoices(error.localizedDescription) }
            }))
        }
        self.ayuChoices("Локальная копия · запись заменит предыдущую", rows: rows)
    }
}
