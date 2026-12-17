import UniformTypeIdentifiers
import UIKit
import AVFoundation
import AVKit
import ImageIO
import MediaResources
import Speech
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import PeerMessagesMediaPlaylist
import ContextUI
import ChatInterfaceState
import ChatPresentationInterfaceState
import ChatControllerInteraction
import MediaPickerUI
import ConvertOpusToAAC
import LocalMediaResources
import OpusBinding
import Display
import MediaEditorScreen
import VideoMessageCameraScreen
import Vision

struct AyuMusicSource: Equatable {
    let generation: String
    let profile: Bool
    let customId: String?
    let oldest: Bool

    static func current(_ defaults: UserDefaults = .standard) -> Self {
        let prefix = "ayu.plugin.runtime.music_tab."
        let profile = defaults.integer(forKey: prefix + "music_source") == 1
        let custom = defaults.integer(forKey: prefix + "chat_source") == 1
        return Self(generation: defaults.string(forKey: prefix + "native_generation") ?? "", profile: profile,
                    customId: custom ? (defaults.string(forKey: prefix + "chat_id") ?? "") : nil,
                    oldest: !profile && defaults.integer(forKey: prefix + "music_order") == 1)
    }

    var actionTitle: String {
        if self.profile { return self.customId == nil ? "Включить музыку моего профиля" : "Включить музыку профиля" }
        let order = self.oldest ? "Первый трек" : "Последний трек"
        return order + (self.customId == nil ? " из Избранного" : " из выбранного чата")
    }

    func candidates(account: PeerId) -> [PeerId] {
        guard let customId else { return [account] }
        let raw = customId.trimmingCharacters(in: .whitespacesAndNewlines)
        let channel = raw.hasPrefix("-100") && raw.count > 4
        let negative = raw.hasPrefix("-")
        let digits = raw.dropFirst(channel ? 4 : (negative ? 1 : 0))
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int64(digits), value > 0, value <= 0x00ff_ffff_ffff_ffff else { return [] }
        let id = PeerId.Id._internalFromInt64Value(value)
        let user = PeerId(namespace: Namespaces.Peer.CloudUser, id: id)
        if self.profile { return negative ? [] : [user] }
        let broadcast = PeerId(namespace: Namespaces.Peer.CloudChannel, id: id)
        if channel { return [broadcast] }
        let group = PeerId(namespace: Namespaces.Peer.CloudGroup, id: id)
        return negative ? [group, broadcast] : [user, group, broadcast]
    }

    #if targetEnvironment(simulator)
    static func probe(_ defaults: UserDefaults) -> Bool {
        let prefix = "ayu.plugin.runtime.music_tab."
        let account = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(12))
        let initial = Self.current(defaults)
        guard initial.candidates(account: account) == [account], !initial.oldest, !initial.profile else { return false }
        defaults.set(1, forKey: prefix + "music_order")
        defaults.set(1, forKey: prefix + "chat_source")
        defaults.set(" -1004294967312 ", forKey: prefix + "chat_id")
        let chat = Self.current(defaults)
        guard chat.oldest, chat.candidates(account: account) == [PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(4294967312))] else { return false }
        defaults.set(1, forKey: prefix + "music_source")
        guard Self.current(defaults).candidates(account: account).isEmpty else { return false }
        defaults.set("9007199254740993", forKey: prefix + "chat_id")
        let profile = Self.current(defaults)
        guard profile.profile, !profile.oldest, profile.candidates(account: account) == [PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(9007199254740993))] else { return false }
        defaults.set("reloaded", forKey: prefix + "native_generation")
        guard profile != Self.current(defaults) else { return false }
        for invalid in ["", "0", "1.5", "9223372036854775807", "-9223372036854775808"] {
            defaults.set(invalid, forKey: prefix + "chat_id")
            if !Self.current(defaults).candidates(account: account).isEmpty { return false }
        }
        return true
    }
    #endif
}

struct AyuMusicEntry {
    let artist: String
    let label: String
    private let searchText: String

    init(title: String?, artist: String?, filename: String?) {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        self.artist = clean(artist) ?? "Без исполнителя"
        let trackTitle = clean(title)
        let displayName = trackTitle ?? clean(filename) ?? "Аудио"
        self.label = self.artist + " — " + displayName
        self.searchText = self.artist + " " + (trackTitle ?? (displayName as NSString).deletingPathExtension)
    }

    func matches(_ query: String, performer: String?) -> Bool {
        if let performer, self.artist.caseInsensitiveCompare(performer) != .orderedSame { return false }
        return query.split(whereSeparator: { $0.isWhitespace }).allSatisfy {
            self.searchText.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    static func artists(_ entries: [AyuMusicEntry]) -> [String] {
        var seen = Set<String>()
        return entries.map(\.artist).filter { seen.insert($0.lowercased()).inserted }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

final class AyuChatMedia: NSObject, UIDocumentPickerDelegate {
    private weak var chat: ChatControllerImpl?
    private var scope = ""
    private var token = UUID()
    private(set) var plugin = ""
    private let speech = AVSpeechSynthesizer()
    private let conversion = MetaDisposable()
    private var recognition: SFSpeechRecognitionTask?
    private var recognitionTimeout: DispatchWorkItem?
    private var authorizationObserver: NSObjectProtocol?
    private weak var transcriptionAlert: UIAlertController?
    private weak var subtitlePlayer: AVPlayerViewController?
    private var subtitleAsset: AVURLAsset?
    private var export: AVAssetExportSession?
    private var recording = AyuRecordingOptions()
    private var recordingProgress: AyuRecordingProgress?
    private var generation = ""
    private var importStillCurrent: (() -> Bool)?
    private var reader: AVAssetReader?
    private var files: [URL] = []
    private var picker: UIDocumentPickerViewController?
    private var network: URLSessionTask?
    private var selected: ((URL) -> Void)?
    private var draftStillCurrent: (() -> Bool)?
    private var observer: NSObjectProtocol?
    private var folderInactivityObserver: NSObjectProtocol?
    private var folderRuntimeObserver: NSObjectProtocol?
    private var folderModel: (account: String, generation: String, value: AyuMediaFolders)?
    private var folderTask: Task<Void, Never>?
    private var folderTaskGeneration: String?
    private var folderLoadToken = UUID()
    let folderRequest = MetaDisposable()

    func cancelMediaFolderRequests() {
        self.folderLoadToken = UUID()
        self.folderTask?.cancel()
        self.folderTask = nil
        self.folderTaskGeneration = nil
        self.folderRequest.set(nil)
    }

    func loadMediaFolders(context: AccountContext, isCurrent: @escaping () -> Bool, completion: @escaping (AyuMediaFolders) -> Void) {
        let account = String(context.account.id.int64)
        let generation = AyuChatOption.text("media_folders.native_generation")
        self.folderTask?.cancel()
        self.folderTask = nil
        self.folderTaskGeneration = nil
        let token = UUID()
        self.folderLoadToken = token
        if self.folderModel.map({ $0.account != account || $0.generation != generation }) == true
            || generation.isEmpty || !AyuChatOption.enabled("media_folders") {
            self.folderModel = nil
        }
        guard isCurrent(), !generation.isEmpty, AyuChatOption.enabled("media_folders") else { return }
        if let folderModel, folderModel.account == account, folderModel.generation == generation {
            completion(folderModel.value)
            return
        }
        self.folderModel = nil
        self.folderTaskGeneration = generation
        self.folderTask = Task { @MainActor [weak self] in
            let value = await AyuMediaFolders.load(account: account)
            guard let self, self.folderLoadToken == token else { return }
            self.folderTask = nil
            self.folderTaskGeneration = nil
            guard !Task.isCancelled, isCurrent(), AyuChatOption.enabled("media_folders"),
                  AyuChatOption.text("media_folders.native_generation") == generation else { return }
            self.folderModel = (account, generation, value)
            completion(value)
        }
    }

    override init() {
        super.init()
        self.observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.stop() }
        self.folderInactivityObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.cancelMediaFolderRequests() }
        self.folderRuntimeObserver = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
            guard let self, event.object == nil || event.object as? String == "media_folders" else { return }
            let generation = AyuChatOption.text("media_folders.native_generation")
            if !AyuChatOption.enabled("media_folders") || generation.isEmpty
                || self.folderModel.map({ $0.generation != generation }) == true
                || self.folderTaskGeneration.map({ $0 != generation }) == true {
                self.cancelMediaFolderRequests()
                self.folderModel = nil
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let folderInactivityObserver { NotificationCenter.default.removeObserver(folderInactivityObserver) }
        if let folderRuntimeObserver { NotificationCenter.default.removeObserver(folderRuntimeObserver) }
        self.stop()
        self.folderRequest.dispose()
    }

    func stop() {
        self.token = UUID()
        self.cancelMediaFolderRequests()
        self.folderModel = nil
        self.plugin = ""
        self.selected = nil
        self.draftStillCurrent = nil
        self.preview?.dismiss(animated: false)
        self.subtitleAsset?.cancelLoading()
        self.subtitleAsset = nil
        self.subtitlePlayer?.player?.pause()
        self.subtitlePlayer?.dismiss(animated: false)
        self.subtitlePlayer = nil
        self.afterPreview = nil
        self.picker?.delegate = nil
        self.picker?.dismiss(animated: false)
        self.picker = nil
        self.network?.cancel()
        self.network = nil
        self.export?.cancelExport()
        self.export = nil
        self.recordingProgress?.finish()
        self.recordingProgress = nil
        self.recording = AyuRecordingOptions()
        self.importStillCurrent = nil
        self.reader?.cancelReading()
        self.reader = nil
        self.clearMediaWork()
        self.transcriptionAlert?.dismiss(animated: false)
        self.transcriptionAlert = nil
        self.speech.stopSpeaking(at: .immediate)
    }

    private func clearMediaWork() {
        if let authorizationObserver {
            NotificationCenter.default.removeObserver(authorizationObserver)
            self.authorizationObserver = nil
        }
        self.recognition?.cancel()
        self.recognition = nil
        self.recognitionTimeout?.cancel()
        self.recognitionTimeout = nil
        self.conversion.set(nil)
        for url in self.files { try? FileManager.default.removeItem(at: url) }
        self.files.removeAll()
    }

    func begin(_ chat: ChatControllerImpl, _ id: String) -> AyuChatMedia {
        self.stop()
        self.chat = chat
        self.scope = chat.ayuScope
        self.plugin = id
        self.generation = AyuChatOption.text(id + ".native_generation")
        return self
    }

    private func current(_ token: UUID) -> ChatControllerImpl? {
        guard token == self.token, let chat, chat.ayuScope == self.scope, chat.viewIfLoaded?.window != nil, AyuChatOption.enabled(self.plugin), UIApplication.shared.applicationState == .active else { return nil }
        guard self.generation == AyuChatOption.text(self.plugin + ".native_generation"), self.draftStillCurrent?() != false, self.importStillCurrent?() != false else { return nil }
        return chat
    }

    func playMusic(_ source: AyuMusicSource) {
        let token = self.token
        guard let chat = self.current(token), source == AyuMusicSource.current() else { return }
        let context = chat.context
        let ids = source.candidates(account: context.account.peerId)
        guard !ids.isEmpty else { chat.ayuChoices(source.profile ? "Укажите ID пользователя" : "Проверьте ID чата"); return }
        let request = context.engine.data.get(EngineDataList(ids.map(TelegramEngine.EngineData.Item.Peer.Peer.init(id:))))
        |> deliverOnMainQueue
        |> mapToSignal { [weak self] peers -> Signal<PeerMessagesPlaylistLocation?, NoError> in
            guard self?.current(token) != nil, source == AyuMusicSource.current(), let peer = peers.compactMap({ $0 }).first else { return .single(nil) }
            if source.profile {
                let music = ProfileSavedMusicContext(account: context.account, peerId: peer.id)
                return music.state
                |> filter { state in if case .ready = state.dataState { return true }; return false }
                |> take(1)
                |> map { state -> PeerMessagesPlaylistLocation? in
                    guard let file = state.files.first else { return nil }
                    let index = Int32(clamping: file.fileId.id % Int64(Int32.max))
                    return .savedMusic(context: music, at: index, canReorder: peer.id == context.account.peerId)
                }
            }
            return context.engine.messages.ayuMusicTrack(peerId: peer.id, oldest: source.oldest)
            |> map { message -> PeerMessagesPlaylistLocation? in
                guard let message else { return nil }
                return .custom(messages: .single(([message], 1, false)), canReorder: false, at: message.id, loadMore: nil, hidePanel: false)
            }
        }
        |> timeout(15.0, queue: .mainQueue(), alternate: .single(nil))
        |> take(1)
        |> deliverOnMainQueue
        self.conversion.set(request.start(next: { [weak self] location in
            guard let chat = self?.current(token), source == AyuMusicSource.current() else { return }
            guard let location else { chat.ayuChoices(source.profile ? "Музыка профиля недоступна" : "Не удалось найти трек в чате"); return }
            let playlist = PeerMessagesMediaPlaylist(context: context, location: location, chatLocationContextHolder: nil)
            context.sharedContext.mediaManager.setPlaylist((context, playlist), type: .music, control: .playback(.play))
        }))
    }

    private func temp(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        self.files.append(url)
        return url
    }

    static func utterance(_ text: String, speed: Int) -> AVSpeechUtterance? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let utterance = AVSpeechUtterance(string: String(clean.prefix(4000)))
        utterance.rate = Float(max(20, min(70, speed))) / 100
        return utterance
    }

    func speak(_ text: String) {
        if let utterance = Self.utterance(text, speed: AyuChatOption.int("edge_tts_voiceover.speed", 50, 20...70)) {
            self.speech.speak(utterance)
        }
    }

    func pick(_ types: [String], action: @escaping (URL) -> Void) {
        guard let root = self.current(self.token)?.view.window?.rootViewController else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types.compactMap { UTType($0) }, asCopy: true)
        self.selected = action
        self.picker = picker
        picker.delegate = self
        root.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard self.picker === controller, let url = urls.first, let chat = self.current(self.token) else { return }
        self.picker = nil
        self.files.append(url)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 256 * 1024 * 1024 else { chat.ayuChoices("Нужен файл до 256 МБ"); return }
        let selection = self.selected
        self.selected = nil
        let finish: () -> Void = { [weak self, token] in
            guard self?.current(token) != nil else { return }
            selection?(url)
        }
        if controller.isBeingDismissed, let transition = controller.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { context in
               if !context.isCancelled { finish() }
           }) { return }
        if controller.presentingViewController != nil {
            controller.dismiss(animated: true, completion: finish)
        } else {
            finish()
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard self.picker === controller else { return }
        self.picker = nil
        self.stop()
    }

    func photo() {
        self.pick(["public.image"]) { [weak self, token] url in
            guard let self, let chat = self.current(token) else { return }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { chat.ayuChoices("Не удалось прочитать фото"); return }
            if self.plugin == "pictostories" {
                self.story(UIImage(cgImage: image))
            } else if self.plugin == "iphone_like_Portret", #available(iOS 15.0, *) {
                self.portrait(image)
            } else if chat.ayuMediaAllowed(video: nil) { chat.displayPasteMenu([.image(UIImage(cgImage: image))]) }
        }
    }

    private func story(_ image: UIImage) {
        guard let chat = self.current(self.token), !chat.context.isFrozen else { return }
        let context = chat.context
        self.conversion.set((context.engine.messages.checkStoriesUploadAvailability(target: .myStories) |> deliverOnMainQueue).start(next: { [weak self, token] availability in
            guard let self, let chat = self.current(token) else { return }
            guard case let .available(remaining) = availability else { chat.ayuChoices("Публикация историй сейчас недоступна"); return }
            let editor = context.sharedContext.makeStoryMediaEditorScreen(context: context, source: image, text: nil, link: nil, remainingCount: remaining) { results, state, commit in
                guard let target = results.first?.target, let root = context.sharedContext.mainWindow?.viewController as? TelegramRootControllerInterface else { return }
                state.storyTarget = target
                root.proceedWithStoryUpload(target: target, results: results, existingMedia: nil, forwardInfo: nil, externalState: state, commit: commit)
            }
            (chat.navigationController as? NavigationController)?.pushViewController(editor)
        }))
    }

    @available(iOS 15.0, *)
    private func portrait(_ image: CGImage) {
        let radius = AyuChatOption.int("iphone_like_Portret.radius", 18, 2...50)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, token] in
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            var output: CGImage?
            if let buffer = request.results?.first?.pixelBuffer {
                let frame = CIImage(cgImage: image)
                let mask = CIImage(cvPixelBuffer: buffer)
                let scaled = mask.transformed(by: CGAffineTransform(scaleX: frame.extent.width / mask.extent.width, y: frame.extent.height / mask.extent.height))
                let background = frame.clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: frame.extent)
                let result = frame.applyingFilter("CIBlendWithMask", parameters: [kCIInputMaskImageKey: scaled, kCIInputBackgroundImageKey: background])
                output = CIContext().createCGImage(result, from: frame.extent)
            }
            DispatchQueue.main.async { [output] in
                guard let chat = self?.current(token), chat.ayuMediaAllowed(video: nil) else { return }
                guard let output else { chat.ayuChoices("Не удалось отделить фон"); return }
                chat.displayPasteMenu([.image(UIImage(cgImage: output))])
            }
        }
    }

    static func downloadURL(_ address: String) -> URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    func download(_ address: String) {
        guard let url = Self.downloadURL(address) else { self.chat?.ayuChoices("Нужна прямая HTTPS-ссылка"); return }
        let destination = self.temp(url.pathExtension.isEmpty ? "media" : String(url.pathExtension.prefix(8)))
        let task = URLSession(configuration: .ephemeral).downloadTask(with: url) { [weak self, token] file, response, _ in
            let valid = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } == true && response?.url?.scheme == "https" && ["audio/", "video/", "image/"].contains(where: { response?.mimeType?.hasPrefix($0) == true })
            if valid, let file { try? FileManager.default.moveItem(at: file, to: destination) }
            DispatchQueue.main.async {
                guard let self, let chat = self.current(token) else { try? FileManager.default.removeItem(at: destination); return }
                guard FileManager.default.fileExists(atPath: destination.path) else { chat.ayuChoices("Не удалось получить медиафайл"); return }
                let save = UIDocumentPickerViewController(forExporting: [destination], asCopy: true)
                chat.view.window?.rootViewController?.present(save, animated: true)
            }
        }
        self.network = task
        task.resume()
    }

    static func jamInvite(_ text: String, sent: Int32) -> (id: Int32, start: Double)? {
        let parts = text.split(separator: " ")
        guard parts.count == 4, parts[0] == "♫", parts[1] == "Jam", let id = Int32(parts[2]), id > 0,
              let start = Int64(parts[3]), abs(Double(sent) - Double(start)) <= 60 else { return nil }
        return (id, Double(start))
    }

    func join(_ song: Message, start: Double, music: TelegramMediaFile) {
        let delay = start - Date().timeIntervalSince1970
        guard delay <= 60 else { self.chat?.ayuChoices("Проверьте время устройства"); return }
        if delay > 0 { self.chat?.ayuChoices("Старт через \(Int(ceil(delay))) с", message: "Оставайтесь в чате", rows: [("Отменить запуск", { [weak self, token] in if self?.token == token { self?.stop() } })]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) { [weak self, token] in
            guard let chat = self?.current(token), let live = chat.ayuHistory().first(where: { $0.id == song.id }), chat.ayuMediaReadable(live), live.media.contains(where: { ($0 as? TelegramMediaFile)?.fileId == music.fileId }) else { return }
            let offset = max(0, Date().timeIntervalSince1970 - start)
            for attribute in music.attributes {
                if case let .Audio(false, duration, _, _, _) = attribute, offset < Double(duration) {
                    _ = chat.controllerInteraction?.openMessage(live, OpenMessageParams(mode: .timecode(offset)))
                    return
                }
            }
            chat.ayuChoices("Совместное прослушивание завершено")
        }
    }

    static func currentSong(_ data: Data) -> String? {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = payload["item"] as? [String: Any], let track = item["track"] as? [String: Any],
              let title = (track["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let artists = (track["artists"] as? [[String: Any]])?.compactMap { ($0["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } ?? []
        return String(([title] + artists).joined(separator: " — ").prefix(300))
    }

    func stats() {
        let user = AyuChatOption.text("pill_stats_fm.username").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, user.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) else { self.chat?.ayuChoices("Укажите имя пользователя stats.fm в настройках"); return }
        let url = URL(string: "https://api.stats.fm/api/v1/users/")!.appendingPathComponent(user).appendingPathComponent("streams/current")
        let task = URLSession(configuration: .ephemeral).dataTask(with: url) { [weak self, token] data, response, _ in
            let song = data.flatMap(AyuChatMedia.currentSong)
            DispatchQueue.main.async {
                guard let self, let chat = self.current(token) else { return }
                guard (response as? HTTPURLResponse)?.statusCode == 200, let song else { chat.ayuChoices("Текущий трек stats.fm недоступен"); return }
                chat.ayuChoices("stats.fm", message: song, rows: [("Вставить в черновик", { [weak self] in self?.current(token)?.ayuInsert("♫ " + song) })])
            }
        }
        self.network = task
        task.resume()
    }

    func subtitles(_ file: TelegramMediaFile, message: Message) {
        guard let chat = self.current(self.token), let path = chat.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(file.resource.id), pathExtension: (file.fileName as NSString?)?.pathExtension ?? "mp4") else { self.chat?.ayuChoices("Сначала загрузите видео"); return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        self.importStillCurrent = { [weak chat] in
            guard let chat, let live = chat.ayuHistory().first(where: { $0.id == message.id }), chat.ayuMediaReadable(live) else { return false }
            return live.media.contains { ($0 as? TelegramMediaFile)?.fileId == file.fileId }
        }
        self.subtitleAsset = asset
        let keys = ["playable", "availableMediaCharacteristicsWithMediaSelectionOptions"]
        asset.loadValuesAsynchronously(forKeys: keys) { [weak self, token] in
            DispatchQueue.main.async {
                guard let self, let chat = self.current(token) else { return }
                guard asset.statusOfValue(forKey: "playable", error: nil) == .loaded, asset.isPlayable else {
                    chat.ayuChoices("Системный плеер iOS не поддерживает это видео")
                    return
                }
                self.chooseSubtitles(asset, chat: chat, token: token)
            }
        }
    }

    private func chooseSubtitles(_ asset: AVURLAsset, chat: ChatControllerImpl, token: UUID) {
        let settings = AyuSubtitles()
        let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
        let options = group?.options ?? []
        let preferred = settings.preferred(options.map { $0.extendedLanguageTag ?? $0.locale?.identifier ?? "" })
        let play: (AVMediaSelectionOption?, AyuSubtitles.Timeline?) -> Void = { [weak self] option, timeline in
            guard let self, let root = self.current(token)?.view.window?.rootViewController, root.presentedViewController == nil else { return }
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.appliesMediaSelectionCriteriaAutomatically = false
            if let group { item.select(option, in: group) }
            if option != nil, let rule = AVTextStyleRule(textMarkupAttributes: [kCMTextMarkupAttribute_RelativeFontSize as String: settings.scale * 100]) {
                item.textStyleRules = [rule]
            }
            let controller = AVPlayerViewController()
            controller.player = player
            controller.allowsPictureInPicturePlayback = false
            if let timeline {
                controller.loadViewIfNeeded()
                guard let host = controller.contentOverlayView else { self.current(token)?.ayuChoices("Не удалось показать субтитры"); return }
                let overlay = AyuSubtitleOverlay(host: host, scale: settings.scale)
                overlay.follow(player, timeline: timeline)
            }
            self.subtitlePlayer = controller
            root.present(controller, animated: true) { [weak owner = self] in
                guard owner?.token == token else { return }
                player.play()
            }
        }
        let external: () -> Void = { [weak self] in
            guard self?.current(token) != nil else { return }
            self?.pick(["public.data"]) { [weak self] url in
                guard let chat = self?.current(token) else { return }
                guard ["ass", "ssa"].contains(url.pathExtension.lowercased()), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2 * 1024 * 1024 else {
                    chat.ayuChoices("Выберите файл ASS или SSA до 2 МБ")
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let timeline = (try? Data(contentsOf: url)).flatMap(AyuSubtitles.Timeline.init)
                    DispatchQueue.main.async {
                        guard let chat = self?.current(token) else { return }
                        guard let timeline else { chat.ayuChoices("Не найдены реплики ASS или SSA в кодировке UTF-8"); return }
                        play(nil, timeline)
                    }
                }
            }
        }
        var rows: [(String, () -> Void)] = []
        for (index, option) in options.enumerated() {
            let row = (option.displayName, { play(option, nil) })
            if index == preferred { rows.insert(("✓ " + row.0, row.1), at: 0) } else { rows.append(row) }
        }
        let file = ("Из файла ASS или SSA…", external)
        let off = ("Без субтитров", { play(nil, nil) })
        if settings.preference == .file { rows.insert(file, at: 0) } else { rows.append(file) }
        if settings.preference == .off { rows.insert(off, at: 0) } else { rows.append(off) }
        let list = AyuToolList(title: "Субтитры", rows: rows.map { $0.0 }) { index in
            guard rows.indices.contains(index) else { return }
            rows[index].1()
        }
        chat.view.window?.rootViewController?.present(UINavigationController(rootViewController: list), animated: true)
    }

    func importRecording(video: Bool, split: Bool = false, mix: Bool = false) {
        guard let chat = self.current(self.token) else { return }
        let reply = chat.presentationInterfaceState.interfaceState.replyMessageSubject
        self.importStillCurrent = { [weak chat] in
            guard let chat else { return false }
            return chat.presentationInterfaceState.interfaceState.replyMessageSubject == reply
        }
        self.recording = .read(self.plugin)
        self.pick([video ? "public.movie" : "public.audio"]) { [weak self, token] url in
            guard let self, let chat = self.current(token) else { return }
            let asset = AVURLAsset(url: url)
            let duration = asset.duration.seconds
            guard duration.isFinite, duration >= 1, duration <= (video ? (split ? 600 : 60) : 1200), !asset.hasProtectedContent, !asset.tracks(withMediaType: video ? .video : .audio).isEmpty else {
                chat.ayuChoices(video ? (split ? "Выберите видео от 1 до 600 секунд" : "Выберите видео от 1 до 60 секунд") : "Выберите аудио от 1 до 1200 секунд")
                return
            }
            let process: (URL?) -> Void = { [weak self] sound in
                guard let self, self.current(token) != nil else { return }
                if video || sound != nil {
                    self.render(asset, start: 0, split: split, sound: sound)
                } else { self.encodeVoice(url) }
            }
            if mix {
                chat.ayuChoices("Выберите звук для наложения", rows: [("Из файлов", { [weak self] in
                    guard let self, self.current(token) != nil else { return }
                    self.pick(["public.audio"]) { process($0) }
                })])
            } else { process(nil) }
        }
    }

    func mixDraft(_ draft: ChatInterfaceMediaDraftState) {
        guard let chat = self.current(self.token) else { return }
        let recorder = chat.videoRecorderValue
        self.draftStillCurrent = { [weak chat, weak recorder] in
            guard let chat, chat.presentationInterfaceState.interfaceState.mediaDraftState == draft,
                  !chat.presentationInterfaceState.interfaceState.silentPosting, chat.presentationInterfaceState.interfaceState.sendMessageEffect == nil else { return false }
            if case .video = draft { return chat.videoRecorderValue === recorder && recorder?.canMixDraft == true }
            return true
        }
        self.pick(["public.audio"]) { [weak self, token] sound in
            guard let self, let chat = self.current(token) else { return }
            switch draft {
            case .video:
                guard let asset = chat.videoRecorderValue?.recordingDraft(), asset.duration.seconds >= 1, asset.duration.seconds <= 60,
                      !asset.tracks(withMediaType: .video).isEmpty else { chat.ayuChoices("Не удалось подготовить кружок"); return }
                self.render(asset, start: 0, split: false, sound: sound)
            case let .audio(audio):
                guard audio.duration.isFinite, audio.duration <= 1200,
                      let path = chat.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(audio.resource.id)) else { chat.ayuChoices("Запись недоступна или слишком длинная"); return }
                let url = self.temp("m4a")
                self.conversion.set((convertOpusToAAC(sourcePath: path, allocateTempFile: { url.path }) |> deliverOnMainQueue).start(next: { [weak self] path in
                    guard let self, let chat = self.current(token) else { return }
                    guard let path else { chat.ayuChoices("Не удалось подготовить аудио"); return }
                    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
                    let start = audio.trimRange?.lowerBound ?? 0
                    let end = min(audio.trimRange?.upperBound ?? audio.duration, asset.duration.seconds)
                    guard start >= 0, end.isFinite, end > start, !asset.tracks(withMediaType: .audio).isEmpty else { chat.ayuChoices("Нет аудиодорожки"); return }
                    self.render(asset, start: start, split: false, sound: sound, end: end)
                }))
            }
        }
    }

    func splitDraft(_ draft: AVComposition) {
        guard let chat = self.current(self.token), let recorder = chat.videoRecorderValue,
              case let .video(state) = chat.presentationInterfaceState.interfaceState.mediaDraftState,
              draft.duration.seconds.isFinite, draft.duration.seconds >= 1, !draft.tracks(withMediaType: .video).isEmpty else { return }
        let trim = state.trimRange
        self.draftStillCurrent = { [weak chat, weak recorder] in
            guard let chat, let recorder, chat.videoRecorderValue === recorder, recorder.requiresSplit,
                  case let .video(current) = chat.presentationInterfaceState.interfaceState.mediaDraftState,
                  current.trimRange == trim,
                  !chat.presentationInterfaceState.interfaceState.silentPosting, chat.presentationInterfaceState.interfaceState.sendMessageEffect == nil else { return false }
            return true
        }
        self.render(draft, start: 0, split: true, sound: nil)
    }

    static func segmentLength(remaining: Double) -> Double {
        guard remaining.isFinite, remaining > 0 else { return 0 }
        // Leave at least one second for a final note, even just past a minute boundary.
        return remaining > 60 && remaining < 61 ? remaining - 1 : min(60, remaining)
    }

    static func overlayMix(track: AVCompositionTrack, duration: CMTime, percent: Int) -> AVMutableAudioMix {
        let volume = AVMutableAudioMixInputParameters(track: track)
        let gain = Float(max(1, min(100, percent))) / 100
        let fade = CMTimeMinimum(CMTime(value: 1, timescale: 100), CMTimeMultiplyByFloat64(duration, multiplier: 0.5))
        volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: gain, timeRange: CMTimeRange(start: .zero, duration: fade))
        volume.setVolumeRamp(fromStartVolume: gain, toEndVolume: 0, timeRange: CMTimeRange(start: CMTimeSubtract(duration, fade), duration: fade))
        let output = AVMutableAudioMix()
        output.inputParameters = [volume]
        return output
    }

    static func roundTransform(size: CGSize, preferred: CGAffineTransform, options: AyuRecordingOptions = AyuRecordingOptions()) -> CGAffineTransform? {
        let bounds = CGRect(origin: .zero, size: size).applying(preferred).standardized
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.midX.isFinite, bounds.midY.isFinite, min(bounds.width, bounds.height) > 0 else { return nil }
        let scale = options.size.width / min(bounds.width, bounds.height)
        let origin = options.cropOrigin(bounds)
        return preferred.concatenating(CGAffineTransform(translationX: -origin.x, y: -origin.y)).concatenating(CGAffineTransform(scaleX: scale, y: scale))
    }

    private func render(_ source: AVAsset, start: Double, split: Bool, sound: URL?, end: Double? = nil) {
        guard let chat = self.current(self.token) else { return }
        let video = source.tracks(withMediaType: .video).first
        let remaining = (end ?? source.duration.seconds) - start
        let length = split ? Self.segmentLength(remaining: remaining) : min(video == nil ? 1200 : 60, remaining)
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
        let composition = AVMutableComposition()
        var instruction: AVMutableVideoComposition?
        var mix: AVMutableAudioMix?
        do {
            if let video {
                guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileReadCorruptFile) }
                try track.insertTimeRange(range, of: video, at: .zero)
                guard let transform = Self.roundTransform(size: video.naturalSize, preferred: video.preferredTransform, options: self.recording) else { throw CocoaError(.fileReadCorruptFile) }
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                layer.setTransform(transform, at: .zero)
                let slice = AVMutableVideoCompositionInstruction()
                slice.timeRange = CMTimeRange(start: .zero, duration: range.duration)
                slice.layerInstructions = [layer]
                let output = AVMutableVideoComposition()
                output.instructions = [slice]
                output.renderSize = self.recording.size
                self.recording.applyVignette(to: output)
                output.frameDuration = CMTime(value: 1, timescale: 30)
                instruction = output
            }
            if let original = source.tracks(withMediaType: .audio).first, let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let overlap = range.intersection(original.timeRange)
                if overlap.duration.seconds > 0 { try track.insertTimeRange(overlap, of: original, at: CMTimeSubtract(overlap.start, range.start)) }
            }
            if let sound {
                let clip = AVURLAsset(url: sound)
                guard !clip.hasProtectedContent, let audio = clip.tracks(withMediaType: .audio).first, let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileReadCorruptFile) }
                let duration = CMTimeMinimum(audio.timeRange.duration, range.duration)
                guard duration.seconds.isFinite, duration.seconds >= 0.02 else { throw CocoaError(.fileReadCorruptFile) }
                try track.insertTimeRange(CMTimeRange(start: audio.timeRange.start, duration: duration), of: audio, at: .zero)
                mix = Self.overlayMix(track: track, duration: duration, percent: AyuChatOption.int(self.plugin + ".volume", 40, 1...100))
            }
        } catch { chat.ayuChoices("Не удалось подготовить дорожки"); return }
        guard let writer = AVAssetExportSession(asset: composition, presetName: video == nil ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality) else { chat.ayuChoices("Формат не поддерживается"); return }
        let output = self.temp(video == nil ? "m4a" : "mp4")
        writer.videoComposition = instruction
        writer.audioMix = mix
        writer.outputURL = output
        writer.outputFileType = video == nil ? .m4a : .mp4
        writer.shouldOptimizeForNetworkUse = true
        self.export = writer
        if video != nil, self.plugin == "media_transformer_ecubz", let window = chat.viewIfLoaded?.window {
            self.recordingProgress = AyuRecordingProgress(host: window, options: self.recording, progressValue: { writer.progress }, onCancel: { [weak self, token] in
                guard let self, self.token == token else { return }
                self.stop()
            })
        }
        writer.exportAsynchronously { [weak self, token] in
            DispatchQueue.main.async {
                guard let self, self.token == token else { return }
                self.recordingProgress?.finish()
                self.recordingProgress = nil
                guard let chat = self.current(token) else { self.stop(); return }
                self.export = nil
                guard writer.status == .completed else { chat.ayuChoices("Ошибка конвертации"); return }
                if video == nil { self.encodeVoice(output); return }
                let next = start + length
                self.confirm(output, duration: length, video: true, start: start) { [weak self] in
                    guard let self, let chat = self.current(token) else { return }
                    if next >= source.duration.seconds - 0.05 {
                        self.stop()
                        return
                    }
                    guard split else { return }
                    chat.ayuChoices("Следующая часть", rows: [("Подготовить", { [weak self] in
                        guard let self, self.current(token) != nil else { return }
                        self.render(source, start: next, split: true, sound: nil)
                    })])
                }
            }
        }
    }

    private func encodeVoice(_ url: URL) {
        guard let chat = self.current(self.token) else { return }
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { chat.ayuChoices("Нет аудиодорожки"); return }
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        guard reader.canAdd(pcm) else { chat.ayuChoices("Неподдерживаемый формат аудио"); return }
        reader.add(pcm)
        self.reader = reader
        let output = self.temp("ogg")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, token, recording] in
            let duration = Self.writeOpus(reader: reader, pcm: pcm, url: output, bitrate: recording.bitrate)
            let waveform = duration != nil && recording.waveform ? AyuTelegramPluginApplicationBinding.pluginWaveform(path: output.path) : nil
            DispatchQueue.main.async {
                guard let self, let chat = self.current(token) else { try? FileManager.default.removeItem(at: output); return }
                self.reader = nil
                guard let duration else { chat.ayuChoices("Не удалось создать голосовое"); return }
                self.confirm(output, duration: duration, video: false, start: 0, waveform: waveform) { [weak self] in
                    guard let self, self.current(token) != nil else { return }
                    self.stop()
                }
            }
        }
    }

    #if targetEnvironment(simulator)
    nonisolated static func probeRecordingCodec() -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("ogg")
        defer { try? FileManager.default.removeItem(at: url) }
        var previousSize = 0
        for rate: Int32 in [64000, 96000, 128000, 160000] {
            let writer = TGOggOpusWriter()
            let item = TGDataItem()
            guard writer.begin(with: item, bitrate: rate) else { return false }
            var seed: UInt32 = 42
            var packet = [UInt8](repeating: 0, count: 1920)
            for frame in 0..<50 {
                for i in packet.indices {
                    seed = seed &* 1664525 &+ 1013904223
                    packet[i] = frame < 10 ? 0 : UInt8(seed >> 24)
                }
                guard writer.writeFrame(&packet, frameByteCount: 1920) else { return false }
            }
            guard writer.writeFrame(nil, frameByteCount: 0), writer.encodedDuration() == 1,
                  let data = item.data(), data.count > previousSize else { return false }
            previousSize = data.count
            do { try data.write(to: url, options: .atomic) } catch { return false }
            guard let wave = AyuTelegramPluginApplicationBinding.pluginWaveform(path: url.path), wave.count == 63,
                  wave.contains(where: { $0 != 0 }) else { return false }
        }
        return true
    }
    #endif

    private static func writeOpus(reader: AVAssetReader, pcm: AVAssetReaderTrackOutput, url: URL, bitrate: Int32?) -> Double? {
        let writer = TGOggOpusWriter()
        let item = TGDataItem()
        let started = bitrate.map { writer.begin(with: item, bitrate: $0) } ?? writer.begin(with: item)
        guard started, reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }
        // Telegram's recorder feeds the Opus encoder 20 ms of 48 kHz mono PCM per packet.
        let packetSize = 960 * MemoryLayout<Int16>.size
        var packet = [UInt8](repeating: 0, count: packetSize)
        var filled = 0
        var frames = 0
        while reader.status == .reading, let sample = pcm.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
            let size = CMBlockBufferGetDataLength(block)
            var offset = 0
            while offset < size {
                let length = min(packetSize - filled, size - offset)
                let status = packet.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: length, destination: bytes.baseAddress!.advanced(by: filled))
                }
                guard status == kCMBlockBufferNoErr else { return nil }
                filled += length
                offset += length
                if filled == packetSize {
                    guard frames < 60000, writer.writeFrame(&packet, frameByteCount: UInt(packetSize)) else { return nil }
                    frames += 1
                    filled = 0
                }
            }
        }
        guard reader.status == .completed, frames > 0 else { return nil }
        if filled > 0 {
            for index in filled..<packetSize { packet[index] = 0 }
            guard writer.writeFrame(&packet, frameByteCount: UInt(packetSize)) else { return nil }
        }
        guard writer.writeFrame(nil, frameByteCount: 0), let data = item.data(), !data.isEmpty else { return nil }
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return max(1, writer.encodedDuration().rounded())
    }

    private func confirm(_ url: URL, duration: Double, video: Bool, start: Double, waveform: Data? = nil, completion: @escaping () -> Void) {
        guard let chat = self.current(self.token) else { return }
        let token = self.token
        var rows: [(String, () -> Void)] = []
        if video {
            rows.append(("Предпросмотр", { [weak self] in
                guard let self, let chat = self.current(token) else { return }
                let player = AVPlayerViewController()
                player.player = AVPlayer(url: url)
                let root = chat.view.window?.rootViewController
                let nav = UINavigationController(rootViewController: player)
                player.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(self.finishPreview))
                self.afterPreview = { [weak self] in
                    guard self?.current(token) != nil else { return }
                    self?.confirm(url, duration: duration, video: true, start: start, completion: completion)
                }
                self.preview = nav
                root?.present(nav, animated: true) { player.player?.play() }
            }))
        }
        let send: () -> Void = { [weak self] in
            guard let self, let chat = self.current(token) else { return }
            guard chat.ayuMediaAllowed(video: video), !chat.pluginBlocksRecording(isVideo: video) else { chat.ayuChoices("Отправка недоступна"); return }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty, data.count <= 64 * 1024 * 1024 else { chat.ayuChoices("Файл недоступен или больше 64 МБ"); return }
            let randomId = Int64.random(in: Int64.min...Int64.max)
            let resource = LocalFileMediaResource(fileId: randomId, size: Int64(data.count))
            chat.context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
            let side = Int32(self.recording.side)
            let attributes: [TelegramMediaFileAttribute] = video ? [.FileName(fileName: "video.mp4"), .Video(duration: duration, size: PixelDimensions(width: side, height: side), flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil)] : [.Audio(isVoice: true, duration: Int(duration), title: nil, performer: nil, waveform: waveform)]
            let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: randomId), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: video ? "video/mp4" : "audio/ogg", size: Int64(data.count), attributes: attributes, alternativeRepresentations: [])
            chat.sendMessages([.message(text: "", attributes: self.recording.outgoingInfo(video: video), inlineStickers: [:], mediaReference: .standalone(media: file), threadId: chat.chatLocation.threadId, replyToMessageId: chat.presentationInterfaceState.interfaceState.replyMessageSubject?.subjectModel, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])])
            completion()
        }
        rows.append(("Отправить", { [weak self] in
            guard let chat = self?.current(token) else { return }
            if !chat.ayuConfirmSending(video ? .round : .voice, send: send) { send() }
        }))
        // The asynchronous send hook can decline an enqueue. Keep the source draft available.
        var note = self.draftStillCurrent == nil ? "" : "\nИсходная запись останется в черновике."
        if self.recording.diagnostics {
            let format = video ? "MP4 · \(self.recording.side) × \(self.recording.side)" : "Opus · 48 кГц · волна \(waveform?.count ?? 0) Б"
            note += "\n" + format
            if let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                note += " · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            }
        }
        chat.ayuChoices(video ? "Кружок" : "Голосовое", message: "\(Int(start))–\(Int(start + duration)) с" + note, rows: rows)
    }

    private weak var preview: UINavigationController?
    private var afterPreview: (() -> Void)?
    @objc private func finishPreview() {
        self.preview?.dismiss(animated: true, completion: self.afterPreview)
        self.afterPreview = nil
    }

    private func transcriptionChat(_ token: UUID, message: Message, file: TelegramMediaFile) -> ChatControllerImpl? {
        guard self.token == token else { return nil }
        guard let chat = self.current(token), chat.ayuMediaReadable(message) else { self.stop(); return nil }
        guard self.plugin != "whisper_transcribe" || file.ayuTranscribableAudio,
              let live = chat.ayuHistory().first(where: { $0.id == message.id }),
              chat.ayuMediaReadable(live), live.media.contains(where: { ($0 as? TelegramMediaFile)?.resource.id == file.resource.id }) else {
            self.stop()
            return nil
        }
        return chat
    }

    private func finishTranscription(_ chat: ChatControllerImpl, _ title: String, text: String? = nil) {
        if let alert = self.transcriptionAlert {
            alert.title = title
            alert.message = text
            self.clearMediaWork()
        } else {
            self.stop()
            chat.ayuChoices(title, message: text)
        }
    }

    static func transcriptHits(_ segments: [(String, Double)], query: String) -> [String] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty, words.count <= segments.count else { return [] }
        var hits: [String] = []
        for i in 0...(segments.count - words.count) {
            let time = segments[i].1
            guard time.isFinite, time >= 0, time <= Double(Int32.max), words.indices.allSatisfy({ segments[i + $0].0.localizedCaseInsensitiveContains(words[$0]) }) else { continue }
            let phrase = segments[i..<(i + words.count)].map { $0.0 }.joined(separator: " ")
            hits.append(String(format: "%02d:%02d  %@", Int(time) / 60, Int(time) % 60, phrase))
            if hits.count == 30 { break }
        }
        return hits
    }

    func transcribe(_ message: Message, file: TelegramMediaFile) {
        let token = self.token
        guard let chat = self.transcriptionChat(token, message: message, file: file) else { return }
        guard let path = chat.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id(file.resource.id)) else {
            self.finishTranscription(chat, "Сначала загрузите запись")
            return
        }
        // SoftwareAudioSource stores the source length in Int32.
        guard let size = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= Int32.max else {
            self.finishTranscription(chat, "Файл недоступен, пуст или слишком велик")
            return
        }
        self.requestSpeechAccess(token) { [weak self] result in
            guard let self, let chat = self.transcriptionChat(token, message: message, file: file) else { return }
            guard result == .authorized else { self.finishTranscription(chat, result == .restricted ? "Распознавание речи ограничено на устройстве" : "Разрешите распознавание речи в настройках iOS"); return }
            let locale = AyuChatOption.text(self.plugin + ".locale", "ru-RU").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
            let language = self.plugin == "whisper_transcribe" ? SFSpeechRecognizer.supportedLocales().first(where: {
                $0.identifier.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(locale) == .orderedSame
            }) : Locale(identifier: locale)
            guard let language, let recognizer = SFSpeechRecognizer(locale: language), recognizer.supportsOnDeviceRecognition else {
                self.finishTranscription(chat, "Язык недоступен для локального распознавания", text: "Укажите поддерживаемый язык в настройках плагина, например ru-RU или en-US.")
                return
            }
            guard recognizer.isAvailable else { self.finishTranscription(chat, "Распознавание речи временно недоступно"); return }
            if self.plugin == "whisper_transcribe", let root = chat.viewIfLoaded?.window?.rootViewController {
                let alert = UIAlertController(title: "Распознавание на устройстве…", message: locale, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Закрыть", style: .cancel) { [weak self] _ in
                    guard let self, self.token == token else { return }
                    self.transcriptionAlert = nil
                    self.stop()
                })
                self.transcriptionAlert = alert
                root.present(alert, animated: true)
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, let chat = self.transcriptionChat(token, message: message, file: file) else { return }
                self.finishTranscription(chat, "Время распознавания истекло", text: "Попробуйте более короткую запись.")
            }
            self.recognitionTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
            let url = self.temp("m4a")
            self.conversion.set((convertOpusToAAC(sourcePath: path, allocateTempFile: { url.path }) |> deliverOnMainQueue).start(next: { [weak self] path in
                guard let self, let chat = self.transcriptionChat(token, message: message, file: file), self.recognitionTimeout != nil else { return }
                guard let path, FileManager.default.isReadableFile(atPath: path) else { self.finishTranscription(chat, "Не удалось подготовить аудио"); return }
                let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                self.recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    DispatchQueue.main.async {
                        guard let self, let chat = self.transcriptionChat(token, message: message, file: file), self.recognition != nil else { return }
                        if let result, result.isFinal {
                            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { self.finishTranscription(chat, "Речь не распознана"); return }
                            if self.plugin == "voicer" {
                                self.clearMediaWork()
                                chat.ayuChoices("Расшифровка", message: text, rows: [("Найти слово", { [weak self] in
                                    self?.current(token)?.ayuAsk("Поиск") { [weak self] word in
                                        let hits = AyuChatMedia.transcriptHits(result.bestTranscription.segments.map { ($0.substring, $0.timestamp) }, query: word)
                                        self?.current(token)?.ayuChoices("Совпадения", message: hits.isEmpty ? "Нет совпадений" : hits.joined(separator: "\n"))
                                    }
                                })])
                            } else { self.finishTranscription(chat, "Расшифровка", text: text) }
                        } else if error != nil { self.finishTranscription(chat, "Речь не распознана", text: "Проверьте язык и формат записи.") }
                    }
                }
            }))
        }
    }

    private func requestSpeechAccess(_ token: UUID, completion: @escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) {
        SFSpeechRecognizer.requestAuthorization { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.token == token else { return }
                // The permission sheet can deliver its answer before the app is active again.
                if UIApplication.shared.applicationState == .inactive {
                    self.authorizationObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                        guard let self, self.token == token, let observer = self.authorizationObserver else { return }
                        NotificationCenter.default.removeObserver(observer)
                        self.authorizationObserver = nil
                        completion(result)
                    }
                } else {
                    completion(result)
                }
            }
        }
    }
}

private extension TelegramMediaFile {
    var ayuTranscribableAudio: Bool {
        self.isVoice || self.isInstantVideo || (AyuChatOption.flag("whisper_transcribe.audioFiles", true) && (self.isMusic || self.mimeType.lowercased().hasPrefix("audio/")))
    }
}

extension ChatControllerImpl {
    func ayuMediaReadable(_ message: Message) -> Bool {
        self.ayuMayCopy(message) && message.paidContent == nil && message.minAutoremoveOrClearTimeout == nil && message.id.peerId == self.chatLocation.peerId
    }

    func ayuMediaAllowed(video: Bool?, music: Bool = false) -> Bool {
        let state = self.presentationInterfaceState
        guard !state.isNotAccessible, !state.isPremiumRequiredForMessaging, state.threadData?.isClosed != true, state.isGeneralThreadClosed != true, !state.peerIsBlocked else { return false }
        guard let peer = state.renderedPeer?.peer, peer.id == self.chatLocation.peerId, peer.id.namespace != Namespaces.Peer.SecretChat, !self.context.isFrozen, canSendMessagesToChat(state), state.sendPaidMessageStars == nil, state.slowmodeState == nil, state.interfaceState.editMessage == nil, state.interfaceState.postSuggestionState == nil, music || video == nil || state.voiceMessagesAvailable else { return false }
        if music {
            if let channel = peer as? TelegramChannel { return channel.hasBannedPermission(.banSendMusic) == nil }
            if let group = peer as? TelegramGroup { return !group.hasBannedPermission(.banSendMusic) }
            return peer is TelegramUser
        }
        if let channel = peer as? TelegramChannel { return channel.hasBannedPermission(video == nil ? .banSendPhotos : (video == true ? .banSendInstantVideos : .banSendVoice)) == nil }
        if let group = peer as? TelegramGroup { return !group.hasBannedPermission(video == nil ? .banSendPhotos : (video == true ? .banSendInstantVideos : .banSendVoice)) }
        return peer is TelegramUser
    }

    func ayuMediaMessageActions(_ message: Message) -> [ContextMenuItem] {
        guard self.ayuMediaReadable(message) else { return [] }
        var result: [ContextMenuItem] = []
        if !message.text.isEmpty, AyuChatOption.enabled("edge_tts_voiceover") {
            result.append(self.ayuMenuItem("edge_tts_voiceover", "Прочитать вслух", "speaker.wave.2") { chat in
                guard chat.ayuMediaReadable(message) else { return }
                chat.ayuChatTools.extras.media.begin(chat, "edge_tts_voiceover").speak(message.text)
            })
        }
        if AyuChatOption.enabled("telegram_jam"), message.text.hasPrefix("♫ Jam ") {
            if let (id, start) = AyuChatMedia.jamInvite(message.text, sent: message.timestamp),
               let song = self.ayuHistory().first(where: { $0.id.peerId == message.id.peerId && $0.id.namespace == Namespaces.Message.Cloud && $0.id.id == id }), self.ayuMediaReadable(song),
               let music = song.media.compactMap({ $0 as? TelegramMediaFile }).first(where: { $0.isMusic }) {
                result.append(self.ayuMenuItem("telegram_jam", "Присоединиться · " + (music.fileName ?? "Jam"), "play.circle") { chat in
                    let media = chat.ayuChatTools.extras.media.begin(chat, "telegram_jam")
                    media.join(song, start: Double(start), music: music)
                })
            }
        }
        if AyuChatOption.enabled("media_folders"), ayuHasMediaFolderContent(message) {
            result.append(self.ayuMenuItem("media_folders", "В папку медиа…", "folder.badge.plus") { chat in
                chat.ayuChooseMediaFolder(message.id)
            })
        }
        guard let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first else { return result }
        if AyuChatOption.enabled("voice_collector"), AyuVoiceLibrary.audio(message, context: self.context)?.fileId == file.fileId {
            let saved = AyuVoiceLibrary(context: self.context).entries.contains { $0.id == message.id }
            result.append(self.ayuMenuItem("voice_collector", saved ? "Убрать из библиотеки аудио…" : "В библиотеку аудио…", "waveform") { chat in
                chat.ayuSaveAudio(message.id, expected: file.fileId)
            })
        }
        if file.isMusic, AyuChatOption.enabled("telegram_jam") {
            result.append(self.ayuMenuItem("telegram_jam", "Слушать вместе", "person.2.wave.2") { chat in
                let start = Int(Date().timeIntervalSince1970) + 30
                let invite = "♫ Jam \(message.id.id) \(start)"
                chat.ayuChoices("Старт через 30 секунд", message: "Отправьте приглашение в этот чат. Для запуска откройте меню приглашения и выберите «Присоединиться». Это действие нужно и организатору.", rows: [("Создать приглашение", { [weak chat] in
                    guard let chat, chat.ayuMediaReadable(message), AyuChatOption.enabled("telegram_jam"), chat.presentationInterfaceState.interfaceState.composeInputState.isEmpty else { chat?.ayuChoices("Сначала сохраните черновик"); return }
                    chat.ayuInsert(invite)
                })])
            })
        }
        if file.isVideo, AyuChatOption.enabled("subtitles_plus") {
            result.append(self.ayuMenuItem("subtitles_plus", "Воспроизвести с субтитрами", "captions.bubble") { chat in
                guard chat.ayuMediaReadable(message) else { return }
                chat.ayuChatTools.extras.media.begin(chat, "subtitles_plus").subtitles(file, message: message)
            })
        }
        if file.isMusic, AyuChatOption.enabled("playlist_to_profile"), message.id.namespace == Namespaces.Message.Cloud {
            result.append(self.ayuMenuItem("playlist_to_profile", "Добавить трек в музыку профиля", "music.note") { chat in
                chat.ayuChoices("Трек будет виден в профиле", message: file.fileName, rows: [("Добавить", { [weak chat] in
                    guard let chat, !chat.context.isFrozen, AyuChatOption.enabled("playlist_to_profile"), let live = chat.ayuHistory().first(where: { $0.id == message.id }), chat.ayuMediaReadable(live), live.media.contains(where: { ($0 as? TelegramMediaFile)?.fileId == file.fileId }) else { return }
                    let _ = chat.context.engine.peers.addSavedMusic(file: .message(message: MessageReference(live), media: file)).start()
                })])
            })
        }
        if AyuChatOption.enabled("whisper_transcribe"), file.ayuTranscribableAudio {
            result.append(self.ayuMenuItem("whisper_transcribe", "Распознать на устройстве · Transcriber", "waveform") { chat in
                chat.ayuChatTools.extras.media.begin(chat, "whisper_transcribe").transcribe(message, file: file)
            })
        }
        if file.isVoice || file.isMusic || file.isVideo {
            for (id, label) in [("voicer", "Расшифровать и найти слова"), ("groq_transcriber_dop", "Расшифровать медиа локально"), ("n0transcriber", "Распознать голосовое")] where AyuChatOption.enabled(id) && (id == "groq_transcriber_dop" || file.isVoice) {
                result.append(self.ayuMenuItem(id, label, "waveform") { chat in chat.ayuChatTools.extras.media.begin(chat, id).transcribe(message, file: file) })
            }
        }
        return result
    }

    func ayuMediaActions() -> [AyuChatAction] {
        var rows: [AyuChatAction] = [
            ("voice_collector", "Библиотека аудио", "music.note.list", { $0.ayuShowAudioLibrary() }),
            ("pill_stats_fm", "Сейчас на stats.fm", "music.note", { $0.ayuChatTools.extras.media.begin($0, "pill_stats_fm").stats() }),
            ("pictostories", "Фото из файлов в историю", "photo.on.rectangle", { $0.ayuChatTools.extras.media.begin($0, "pictostories").photo() }),
            ("downloader", "Загрузить медиа по ссылке", "arrow.down.circle", { chat in
                chat.ayuAsk("Прямая HTTPS-ссылка") { [weak chat] address in
                    guard let chat, AyuChatOption.enabled("downloader") else { return }
                    chat.ayuChatTools.extras.media.begin(chat, "downloader").download(address)
                }
            }),
            ("pinterest_pic", "Поиск картинок Pinterest", "photo.on.rectangle", { chat in
                chat.ayuAsk("Поиск на Pinterest") { query in
                    guard !query.isEmpty, AyuChatOption.enabled("pinterest_pic") else { return }
                    var page = URLComponents(string: "https://www.pinterest.com/search/pins/")
                    page?.queryItems = [URLQueryItem(name: "q", value: query)]
                    if let url = page?.url { UIApplication.shared.open(url) }
                }
            }),
            ("music_tab", "Музыка", "music.note.list", { chat in
                let source = AyuMusicSource.current()
                let scope = chat.ayuScope
                chat.ayuChoices("Music Tab", rows: [(source.actionTitle, { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("music_tab"), source == AyuMusicSource.current() else { return }
                    chat.ayuChatTools.extras.media.begin(chat, "music_tab").playMusic(source)
                }), ("Список треков этого чата", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, source == AyuMusicSource.current() else { return }
                    chat.ayuMusicList("music_tab")
                })])
            }),
            ("aj_music_plus", "Очередь музыки", "list.bullet", { $0.ayuMusicList("aj_music_plus") }),
            ("soundgram", "Музыка по исполнителям", "music.mic", { $0.ayuMusicList("soundgram") }),
            ("music_dl", "Поиск музыки в чате", "magnifyingglass", { chat in chat.ayuAsk("Название или исполнитель") { [weak chat] query in chat?.ayuMusicList("music_dl", query: query) } }),
            ("media_folders", "Папки медиа", "folder", { $0.ayuManageMediaFolders() })
        ]
        if self.ayuMediaAllowed(video: nil) {
            if #available(iOS 15.0, *) {
                rows.append(("iphone_like_Portret", "Портрет с размытием фона", "person.crop.rectangle", { $0.ayuChatTools.extras.media.begin($0, "iphone_like_Portret").photo() }))
            }
            rows.append(("google_photo_picker", "Фото из файлов и облака", "photo", { $0.ayuChatTools.extras.media.begin($0, "google_photo_picker").photo() }))
        }
        for (id, title) in [("circlet", "Отправить запись"), ("media_transformer_ecubz", "Преобразовать файл")] {
            let scope = self.ayuScope
            let generation = AyuChatOption.text(id + ".native_generation")
            rows.append((id, title, "mic.circle", { chat in
                guard chat.ayuScope == scope, AyuChatOption.text(id + ".native_generation") == generation else { return }
                var choices: [(String, () -> Void)] = []
                for video in [false, true] where chat.ayuMediaAllowed(video: video) {
                    choices.append((video ? "Кружок" : "Голосовое", { [weak chat] in
                        guard let chat, chat.viewIfLoaded?.window != nil, chat.ayuScope == scope, AyuChatOption.enabled(id),
                              AyuChatOption.text(id + ".native_generation") == generation, chat.ayuMediaAllowed(video: video) else { return }
                        chat.ayuChatTools.extras.media.begin(chat, id).importRecording(video: video)
                    }))
                }
                chat.ayuChoices(choices.isEmpty ? "Запись недоступна" : title, rows: choices)
            }))
        }
        for (id, title, video) in [("ayu_soundpad", "Наложить звук на кружок", true), ("voice_soundpad", "Наложить звук на голосовое", false), ("unlimited_rounds", "Разделить видео на кружки", true)] where self.ayuMediaAllowed(video: video) {
            rows.append((id, title, "waveform", { chat in chat.ayuChatTools.extras.media.begin(chat, id).importRecording(video: video, split: id == "unlimited_rounds", mix: id != "unlimited_rounds") }))
        }
        return rows
    }

    private func ayuMusicList(_ id: String, query: String = "", performer: String? = nil) {
        guard AyuChatOption.enabled(id) else { return }
        var tracks: [(Message, AyuMusicEntry)] = []
        for message in self.ayuHistory() {
            guard let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first(where: { $0.isMusic }) else { continue }
            for attribute in file.attributes {
                if case let .Audio(false, _, title, artist, _) = attribute {
                    let entry = AyuMusicEntry(title: title, artist: artist, filename: file.fileName)
                    if entry.matches(query, performer: performer) { tracks.append((message, entry)) }
                    break
                }
            }
        }
        guard !tracks.isEmpty else { self.ayuChoices("Нет треков в загруженной истории"); return }
        if id == "soundgram", performer == nil {
            self.ayuChoices("Исполнители", rows: AyuMusicEntry.artists(tracks.map { $0.1 }).prefix(40).map { name in (name, { [weak self] in self?.ayuMusicList(id, performer: name) }) })
            return
        }
        if id == "aj_music_plus" { tracks.reverse() }
        self.ayuChoices("Музыка", rows: tracks.prefix(40).map { message, entry in
            (entry.label, { [weak self] in
                guard let self, AyuChatOption.enabled(id), let live = self.ayuHistory().first(where: { $0.id == message.id }) else { return }
                _ = self.controllerInteraction?.openMessage(live, OpenMessageParams(mode: .default))
            })
        })
    }
}
