import Foundation
import UIKit
import SwiftSignalKit
import AVFoundation
import MobileCoreServices
import Display
import TelegramCore
import MediaPlayer
import TelegramAudio
import UniversalMediaPlayer
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import TelegramUniversalVideoContent
import DeviceProximity
import MediaResources
import PhotoResources
import PeerMessagesMediaPlaylist
import SGSimpleSettings

enum SharedMediaPlayerGroup: Int {
    case music = 0
    case voiceAndInstantVideo = 1
}

private let sharedAudioSession: ManagedAudioSession = {
    let audioSession = ManagedAudioSessionImpl()
    let _ = (audioSession.headsetConnected() |> deliverOnMainQueue).startStandalone(next: { value in
        DeviceProximityManager.shared().setGloballyEnabled(!value)
    })
    return audioSession
}()

private struct GlobalControlOptions: OptionSet {
    var rawValue: Int32
    
    init(rawValue: Int32 = 0) {
        self.rawValue = rawValue
    }
    
    static let play = GlobalControlOptions(rawValue: 1 << 0)
    static let pause = GlobalControlOptions(rawValue: 1 << 1)
    static let previous = GlobalControlOptions(rawValue: 1 << 2)
    static let next = GlobalControlOptions(rawValue: 1 << 3)
    static let playPause = GlobalControlOptions(rawValue: 1 << 4)
    static let seek = GlobalControlOptions(rawValue: 1 << 5)
}

public final class MediaManagerImpl: NSObject, MediaManager {
    public static var globalAudioSession: ManagedAudioSession {
        return sharedAudioSession
    }
    
    private let isCurrentPromise = ValuePromise<Bool>(false)
    var isCurrent: Bool = false {
        didSet {
            if self.isCurrent != oldValue {
                self.isCurrentPromise.set(self.isCurrent)
            }
        }
    }
    
    public weak var currentPictureInPictureNode: AnyObject?
    
    private let queue = Queue.mainQueue()
    
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let inForeground: Signal<Bool, NoError>
    private let presentationData: Signal<PresentationData, NoError>
    
    public let audioSession: ManagedAudioSession
    public let overlayMediaManager: OverlayMediaManager = OverlayMediaManager()
    let sharedVideoContextManager = SharedVideoContextManager()
    
    private var nextPlayerIndex: Int32 = 0
    
    private let voiceMediaPlayerStateDisposable = MetaDisposable()
    private var voiceMediaPlayer: SharedMediaPlayer? {
        didSet {
            if self.voiceMediaPlayer !== oldValue {
                if let voiceMediaPlayer = self.voiceMediaPlayer {
                    let account = voiceMediaPlayer.engine.account
                    self.voiceMediaPlayerStateDisposable.set((voiceMediaPlayer.playbackState
                    |> deliverOnMainQueue).startStrict(next: { [weak self, weak voiceMediaPlayer] state in
                        guard let strongSelf = self else {
                            return
                        }
                        guard let state = state, let voiceMediaPlayer = voiceMediaPlayer else {
                            strongSelf.voiceMediaPlayerStateValue.set(.single(nil))
                            return
                        }
                        if case let .item(item) = state {
                            strongSelf.voiceMediaPlayerStateValue.set(.single((account, .state(item))))
                            let audioLevelValue: (AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<Float, NoError>)? = (account.id, item.playlistId, item.item.id, voiceMediaPlayer.audioLevel)
                            strongSelf.voiceMediaPlayerAudioLevelEvents.set(.single(audioLevelValue))
                        } else {
                            strongSelf.voiceMediaPlayerStateValue.set(.single((account, .loading)))
                            strongSelf.voiceMediaPlayerAudioLevelEvents.set(.single(nil))
                        }
                    }))
                } else {
                    self.voiceMediaPlayerStateDisposable.set(nil)
                    self.voiceMediaPlayerStateValue.set(.single(nil))
                    self.voiceMediaPlayerAudioLevelEvents.set(.single(nil))
                }
            }
        }
    }
    private let voiceMediaPlayerStateValue = Promise<(Account, SharedMediaPlayerItemPlaybackStateOrLoading)?>(nil)
    var voiceMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading)?, NoError> {
        return self.voiceMediaPlayerStateValue.get()
    }
    
    private let voiceMediaPlayerAudioLevelEvents = Promise<(AccountRecordId, SharedMediaPlaylistId, SharedMediaPlaylistItemId, Signal<Float, NoError>)?>(nil)
    
    private var musicMediaPlayer: SharedMediaPlayer? {
        didSet {
            if self.musicMediaPlayer !== oldValue {
                if let musicMediaPlayer = self.musicMediaPlayer {
                    let type = musicMediaPlayer.type
                    let account = musicMediaPlayer.engine.account
                    self.musicMediaPlayerStateValue.set(musicMediaPlayer.playbackState
                    |> map { state -> (Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)? in
                        guard let state = state else {
                            return nil
                        }
                        if case let .item(item) = state {
                            return (account, .state(item), type)
                        } else {
                            return (account, .loading, type)
                        }
                    } |> deliverOnMainQueue)
                } else {
                    self.musicMediaPlayerStateValue.set(.single(nil))
                    self.musicListenTracker?.playerClosed()
                }
            }
        }
    }
    private let musicMediaPlayerStateValue = Promise<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?>(nil)
    public var musicMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> {
        return self.musicMediaPlayerStateValue.get()
    }
    
    private let globalMediaPlayerStateValue = Promise<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?>()
    public var globalMediaPlayerState: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> {
        return self.globalMediaPlayerStateValue.get()
    }
    public var activeGlobalMediaPlayerAccountId: Signal<(AccountRecordId, Bool)?, NoError> {
        return self.globalMediaPlayerStateValue.get()
        |> map { state -> (AccountRecordId, Bool)? in
            return state.flatMap { state -> (AccountRecordId, Bool) in
                var isPlaying = false
                if case let .state(value) = state.1 {
                    switch value.status.status {
                    case .playing:
                        isPlaying = true
                    case .buffering(_, true, _, _):
                        isPlaying = true
                    default:
                        break
                    }
                }
                return (state.0.id, isPlaying)
            }
        }
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            if lhs?.0 != rhs?.0 {
                return false
            }
            if lhs?.1 != rhs?.1 {
                return false
            }
            return true
        })
    }
    
    private let setPlaylistByTypeDisposables = DisposableDict<MediaManagerPlayerType>()
    private var mediaPlaybackStateDisposable = MetaDisposable()
    
    private let sharedPlayerByGroup: [SharedMediaPlayerGroup: SharedMediaPlayer] = [:]
    private var currentOverlayVideoNode: OverlayMediaItemNode?
    
    private let globalControlsStatus = Promise<MediaPlayerStatus?>(nil)
    
    private let globalControlsDisposable = MetaDisposable()
    private let globalControlsArtworkDisposable = MetaDisposable()
    private let globalControlsArtwork = Promise<(Account, SharedMediaPlaybackAlbumArt)?>(nil)
    private let globalControlsStatusDisposable = MetaDisposable()
    private let globalAudioSessionForegroundDisposable = MetaDisposable()

    private var musicListenTracker: MusicListenTracker?
    private let musicListenTrackingDisposable = MetaDisposable()

    public let universalVideoManager: UniversalVideoManager = UniversalVideoManagerImpl()
    
    public let galleryHiddenMediaManager: GalleryHiddenMediaManager = GalleryHiddenMediaManagerImpl()
    
    init(accountManager: AccountManager<TelegramAccountManagerTypes>, inForeground: Signal<Bool, NoError>, presentationData: Signal<PresentationData, NoError>) {
        self.accountManager = accountManager
        self.inForeground = inForeground
        self.presentationData = presentationData
        
        self.audioSession = sharedAudioSession
        
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(self.ayuPlayerMenu(_:)), name: Notification.Name("AyuPlayerMenu"), object: self)
       
        let combinedPlayersSignal: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> = combineLatest(queue: Queue.mainQueue(), self.voiceMediaPlayerState, self.musicMediaPlayerState)
        |> map { voice, music -> (Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)? in
            if let voice = voice {
                return (voice.0, voice.1, .voice)
            } else if let music = music {
                return (music.0, music.1, music.2)
            } else {
                return nil
            }
        }
        self.globalMediaPlayerStateValue.set(combinedPlayersSignal
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            return lhs?.0 === rhs?.0 && lhs?.1 == rhs?.1 && lhs?.2 == rhs?.2
        }))
        
        let localNowPlaying = AyuExteraNowPlaying()
        var baseNowPlayingInfo: [String: Any]?
        
        var previousState: SharedMediaPlayerItemPlaybackState?
        var previousDisplayData: SharedMediaPlaybackDisplayData?
        let globalControlsArtwork = self.globalControlsArtwork
        let globalControlsStatus = self.globalControlsStatus
        
        var currentGlobalControlsOptions = GlobalControlOptions()
        
        self.globalControlsDisposable.set((combineLatest(self.globalMediaPlayerState, self.presentationData)
        |> deliverOnMainQueue).startStrict(next: { stateAndType, presentationData in
            var updatedGlobalControlOptions = GlobalControlOptions()
            if let (_, stateOrLoading, type) = stateAndType, case let .state(state) = stateOrLoading {
                if type == .music {
                    updatedGlobalControlOptions.insert(.previous)
                    updatedGlobalControlOptions.insert(.next)
                    updatedGlobalControlOptions.insert(.seek)
                    switch state.status.status {
                        case .playing, .buffering(_, true, _, _):
                            updatedGlobalControlOptions.insert(.pause)
                        default:
                            updatedGlobalControlOptions.insert(.play)
                    }
                }
            }
            
            if let (account, stateOrLoading, type) = stateAndType, type == .music, case let .state(state) = stateOrLoading, let displayData = state.item.displayData {
                if previousDisplayData != displayData {
                    previousDisplayData = displayData
                    
                    var nowPlayingInfo: [String: Any] = [:]
                    
                    var artwork: SharedMediaPlaybackAlbumArt?
                    
                    switch displayData {
                        case let .music(title, performer, artworkValue, _, _):
                            artwork = artworkValue
                            
                            let titleText: String = title ?? presentationData.strings.MediaPlayer_UnknownTrack
                            let subtitleText: String = performer ?? presentationData.strings.MediaPlayer_UnknownArtist
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                            nowPlayingInfo[MPMediaItemPropertyArtist] = subtitleText
                        case let .voice(author, _):
                            let titleText: String = author?.debugDisplayTitle ?? ""
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                        case let .instantVideo(author, _, _):
                            let titleText: String = author?.debugDisplayTitle ?? ""
                            
                            nowPlayingInfo[MPMediaItemPropertyTitle] = titleText
                    }
                    
                    baseNowPlayingInfo = nowPlayingInfo
                    localNowPlaying.publish(nowPlayingInfo)
                    globalControlsArtwork.set(.single(artwork.flatMap({ (account, $0) })))
                }
                
                if previousState != state {
                    previousState = state
                    globalControlsStatus.set(.single(state.status))
                }
            } else {
                previousState = nil
                previousDisplayData = nil
                globalControlsStatus.set(.single(nil))
                globalControlsArtwork.set(.single(nil))
                
                if baseNowPlayingInfo != nil {
                    baseNowPlayingInfo = nil
                    localNowPlaying.publish(nil)
                }
            }
            
            if currentGlobalControlsOptions != updatedGlobalControlOptions {
                let commandCenter = MPRemoteCommandCenter.shared()
                
                var optionsAndCommands: [(GlobalControlOptions, MPRemoteCommand, Selector)] = [
                    (.play, commandCenter.playCommand, #selector(self.playCommandEvent(_:))),
                    (.pause, commandCenter.pauseCommand, #selector(self.pauseCommandEvent(_:))),
                    (.previous, commandCenter.previousTrackCommand, #selector(self.previousTrackCommandEvent(_:))),
                    (.next, commandCenter.nextTrackCommand, #selector(self.nextTrackCommandEvent(_:))),
                    ([.play, .pause], commandCenter.togglePlayPauseCommand, #selector(self.togglePlayPauseCommandEvent(_:)))
                ]
                if #available(iOSApplicationExtension 9.1, iOS 9.1, *) {
                    optionsAndCommands.append((.seek, commandCenter.changePlaybackPositionCommand, #selector(self.changePlaybackPositionCommandEvent(_:))))
                }
                
                for (option, command, selector) in optionsAndCommands {
                    let previousValue = !currentGlobalControlsOptions.intersection(option).isEmpty
                    let updatedValue = !updatedGlobalControlOptions.intersection(option).isEmpty
                    if previousValue != updatedValue {
                        if updatedValue {
                            command.isEnabled = true
                            command.addTarget(self, action: selector)
                        } else {
                            command.isEnabled = false
                            command.removeTarget(self, action: selector)
                        }
                    }
                }
                
                currentGlobalControlsOptions = updatedGlobalControlOptions
            }
        }))
        
        self.globalControlsArtworkDisposable.set((self.globalControlsArtwork.get()
        |> distinctUntilChanged(isEqual: { $0?.0 === $1?.0 && $0?.1 == $1?.1 })
        |> mapToSignal { value -> Signal<UIImage?, NoError> in
            if let (account, value) = value {
                return playerAlbumArt(engine: TelegramEngine(account: account), fileReference: value.fullSizeResource.file, albumArt: value, thumbnail: false)
                |> map { generator -> UIImage? in
                    let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: CGSize(width: 640, height: 640), boundingSize: CGSize(width: 640, height: 640), intrinsicInsets: .zero)
                    return generator(arguments)?.generateImage()
                }
            } else {
                return .single(nil)
            }
        } |> deliverOnMainQueue).startStrict(next: { image in
            AyuMiniPlayerGradient.colors = image.map { AyuPlayerAppearance.colors($0) } ?? []
            if var nowPlayingInfo = baseNowPlayingInfo {
                if let image = image {
                    if #available(iOSApplicationExtension 10.0, iOS 10.0, *) {
                        nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size, requestHandler: { size in
                            return image
                        })
                    } else {
                        nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(image: image)
                    }
                } else {
                    nowPlayingInfo.removeValue(forKey: MPMediaItemPropertyArtwork)
                }
                localNowPlaying.publish(nowPlayingInfo)
                baseNowPlayingInfo = nowPlayingInfo
            }
        }))
        
        self.globalControlsStatusDisposable.set((self.globalControlsStatus.get()
        |> deliverOnMainQueue).startStrict(next: { next in
            if let next = next {
                if var nowPlayingInfo = baseNowPlayingInfo {
                    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = next.duration as NSNumber
                    switch next.status {
                        case .playing:
                            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = next.baseRate as NSNumber
                        case .buffering, .paused:
                            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = 0.0 as NSNumber
                    }
                    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = next.timestamp as NSNumber
                    // Artwork and live RPC label changes must preserve the latest playback clock.
                    baseNowPlayingInfo = nowPlayingInfo
                    localNowPlaying.publish(nowPlayingInfo)
                }
            }
        }))
        
       
        let shouldKeepAudioSession: Signal<Bool, NoError> = combineLatest(queue: Queue.mainQueue(), self.globalMediaPlayerState, inForeground)
        |> map { stateAndType, inForeground -> Bool in
            var isPlaying = false
            if let (_, stateOrLoading, _) = stateAndType, case let .state(state) = stateOrLoading {
                switch state.status.status {
                    case .playing:
                        isPlaying = true
                    case let .buffering(_, whilePlaying, _, _):
                        isPlaying = whilePlaying
                    default:
                        break
                }
            }
            if !inForeground {
                if !isPlaying {
                    return true
                }
            }
            return false
        }
        |> distinctUntilChanged
        |> mapToSignal { value -> Signal<Bool, NoError> in
            if value {
                return .single(true) |> delay(0.8, queue: Queue.mainQueue())
            } else {
                return .single(false)
            }
        }
        
        let throttledSignal = self.globalMediaPlayerState
        |> mapToThrottled { next -> Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> in
            return .single(next) |> then(.complete() |> delay(2.0, queue: Queue.concurrentDefaultQueue()))
        }
        
        self.mediaPlaybackStateDisposable.set(throttledSignal.startStrict(next: { accountStateAndType in
            let minimumStoreDuration: Double?
            if let (account, stateOrLoading, type) = accountStateAndType {
                switch type {
                    case .music:
                        minimumStoreDuration = 10.0 * 60.0
                    case .voice:
                        minimumStoreDuration = 5.0 * 60.0
                    case .file:
                        minimumStoreDuration = nil
                }
            
                if let minimumStoreDuration = minimumStoreDuration, case let .state(state) = stateOrLoading, state.status.duration >= minimumStoreDuration, case .playing = state.status.status {
                    if let item = state.item as? MessageMediaPlaylistItem {
                        var storedState: MediaPlaybackStoredState?
                        if state.status.timestamp > 5.0 && state.status.timestamp < state.status.duration - 5.0 {
                            storedState = MediaPlaybackStoredState(timestamp: state.status.timestamp, playbackRate: state.status.baseRate > 1.0 ? .x2 : .x1)
                        }
                        let _ = updateMediaPlaybackStoredStateInteractively(engine: TelegramEngine(account: account), messageId: item.message.id, state: storedState).startStandalone()
                    }
                }
            }
        }))

        self.musicListenTrackingDisposable.set((self.musicMediaPlayerState
        |> deliverOnMainQueue).startStrict(next: { [weak self] stateAndType in
            self?.musicListenTracker?.update(with: stateAndType)
        }))

        self.globalAudioSessionForegroundDisposable.set((shouldKeepAudioSession |> deliverOnMainQueue).startStrict(next: { [weak self] value in
            guard let strongSelf = self else {
                return
            }
            if strongSelf.isCurrent && value {
                strongSelf.audioSession.dropAll()
            }
        }))
    }
    
    deinit {
        self.globalControlsDisposable.dispose()
        self.globalControlsArtworkDisposable.dispose()
        self.globalControlsStatusDisposable.dispose()
        self.setPlaylistByTypeDisposables.dispose()
        self.mediaPlaybackStateDisposable.dispose()
        self.musicListenTrackingDisposable.dispose()
        self.globalAudioSessionForegroundDisposable.dispose()
        self.voiceMediaPlayerStateDisposable.dispose()
    }
    
    public func audioRecorder(
        resumeData: AudioRecorderResumeData?,
        beginWithTone: Bool,
        pauseMusicOnRecording: Bool,
        applicationBindings: TelegramApplicationBindings,
        beganWithTone: @escaping (Bool) -> Void
    ) -> Signal<ManagedAudioRecorder?, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            
            self.queue.async { [applicationBindings] in
                let audioRecorder = ManagedAudioRecorderImpl(mediaManager: self, resumeData: resumeData, pushIdleTimerExtension: { [weak applicationBindings] in
                    return applicationBindings?.pushIdleTimerExtension() ?? EmptyDisposable
                }, beginWithTone: beginWithTone, pauseMusicOnRecording: pauseMusicOnRecording, beganWithTone: beganWithTone)
                subscriber.putNext(audioRecorder)
                
                disposable.set(ActionDisposable {
                })
            }
            return disposable
        }
    }
    
    private struct LibraryTrack: Codable {
        let id: EngineMessage.Id
        let voice: Bool
        var name: String
    }

    private func ayuName(from controller: UIViewController, title: String, value: String, russian: Bool, save: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = value }
        alert.addAction(UIAlertAction(title: russian ? "Сохранить" : "Save", style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            save(String(text.prefix(100)))
        })
        alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
        controller.present(alert, animated: true)
    }

    func ayuMusicQueue(for context: AccountContext) -> PeerMessagesMediaPlaylist? {
        guard let player = self.musicMediaPlayer, player.type == .music, player.engine.account.id == context.account.id else { return nil }
        return player.playlist as? PeerMessagesMediaPlaylist
    }

    @objc private func ayuPlayerMenu(_ event: Notification) {
        guard let context = event.userInfo?["context"] as? AccountContext,
              let item = event.userInfo?["item"] as? SharedMediaPlaylistItem,
              let controller = event.userInfo?["controller"] as? UIViewController,
              let data = item.playbackData else { return }
        guard data.type != .instantVideo, controller.presentedViewController == nil else { return }
        let voice = data.type == .voice
        let player = voice ? self.voiceMediaPlayer : self.musicMediaPlayer
        guard let player, player.engine.account.id == context.account.id, let timestamp = player.ayuPosition(for: item) else { return }
        let defaults = UserDefaults.standard
        let russian = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
        let menu = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak player] _ in
                guard let self, let player, player === (voice ? self.voiceMediaPlayer : self.musicMediaPlayer), player.ayuPosition(for: item) != nil else { return }
                action()
            })
        }
        if !voice, defaults.bool(forKey: "ayu.plugin.runtime.music_player_actions_cactus") {
            add(russian ? "Предыдущий трек" : "Previous track") { player.control(.previous) }
            add(russian ? "Пауза / продолжить" : "Play / pause") { player.control(.playback(.togglePlayPause)) }
            add(russian ? "Следующий трек" : "Next track") { player.control(.next) }
            let step = max(1, min(90, defaults.object(forKey: "ayu.plugin.runtime.music_player_actions_cactus.step") as? Int ?? 15))
            for seconds in [-step, step] {
                add("\(seconds > 0 ? "+" : "")\(seconds) s") { player.ayuSeek(by: Double(seconds), for: item) }
            }
        }
        if case let .telegramFile(reference, false, false) = data.source, let message = (item as? MessageMediaPlaylistItem)?.message,
           message.id.namespace == Namespaces.Message.Cloud, message.id.peerId.namespace != Namespaces.Peer.SecretChat, message.minAutoremoveOrClearTimeout == nil, message.paidContent == nil {
            let account = String(describing: context.account.id)
            if voice, defaults.bool(forKey: "ayu.plugin.runtime.voice_chapters") {
                let key = "ayu.plugin.runtime.voice_chapters.marks.\(account).\(message.id)"
                func currentMarks() -> [Int] { AyuPlaybackAdapter.chapters(defaults.array(forKey: key) as? [Int] ?? []) }
                let marks = currentMarks()
                let namesKey = key + ".names"
                func currentNames() -> [String: String] { defaults.dictionary(forKey: namesKey) as? [String: String] ?? [:] }
                let names = currentNames()
                let second = Int(min(timestamp, Double(Int32.max)))
                func label(_ mark: Int) -> String { String(format: "%d:%02d", mark / 60, mark % 60) + " " + (names[String(mark)] ?? "") }
                if !marks.contains(second), marks.count < 50 {
                    add((russian ? "Добавить метку " : "Add marker ") + label(second)) { [weak self, weak controller] in
                        guard let controller else { return }
                        self?.ayuName(from: controller, title: label(second), value: "", russian: russian) { name in
                            guard defaults.bool(forKey: "ayu.plugin.runtime.voice_chapters") else { return }
                            let updated = AyuPlaybackAdapter.chapters(currentMarks(), adding: second)
                            guard updated.contains(second) else { return }
                            var updatedNames = currentNames()
                            updatedNames[String(second)] = name
                            defaults.set(updatedNames, forKey: namesKey)
                            defaults.set(updated, forKey: key)
                        }
                    }
                }
                for mark in marks {
                    add("▶ " + label(mark)) {
                        guard defaults.bool(forKey: "ayu.plugin.runtime.voice_chapters"), currentMarks().contains(mark) else { return }
                        player.control(.seek(Double(mark)))
                        if defaults.object(forKey: "ayu.plugin.runtime.voice_chapters.auto_play_on_seek") as? Bool ?? true { player.control(.playback(.play)) }
                    }
                }
                if !marks.isEmpty {
                    add(russian ? "Удалить метку…" : "Remove marker…") { [weak controller] in
                        let list = UIAlertController(title: nil, message: nil, preferredStyle: .alert)
                        for mark in marks {
                            list.addAction(UIAlertAction(title: label(mark), style: .destructive) { _ in
                                guard defaults.bool(forKey: "ayu.plugin.runtime.voice_chapters") else { return }
                                var updatedNames = currentNames()
                                updatedNames.removeValue(forKey: String(mark))
                                defaults.set(updatedNames, forKey: namesKey)
                                defaults.set(AyuPlaybackAdapter.chapters(currentMarks(), removing: mark), forKey: key)
                            })
                        }
                        list.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
                        controller?.present(list, animated: true)
                    }
                }
            }
            if defaults.bool(forKey: "ayu.plugin.runtime.voice_collector") {
                let key = "ayu.plugin.runtime.voice_collector.library.\(account)"
                let entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LibraryTrack].self, from: $0) } ?? []
                func update(_ change: (inout [LibraryTrack]) -> Void) {
                    AyuPlaybackAdapter.updateLibrary(LibraryTrack.self, defaults: defaults, key: key, change: change)
                }
                if entries.contains(where: { $0.id == message.id }) {
                    add(russian ? "Убрать из библиотеки" : "Remove from library") {
                        update { $0.removeAll { $0.id == message.id } }
                    }
                } else {
                    add(russian ? "В библиотеку" : "Add to library") {
                        let name = reference.media.fileName ?? DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(message.timestamp)), dateStyle: .short, timeStyle: .short)
                        update { current in
                            guard !current.contains(where: { $0.id == message.id }) else { return }
                            current.insert(LibraryTrack(id: message.id, voice: voice, name: name), at: 0)
                        }
                    }
                }
                if !entries.isEmpty {
                    add(russian ? "Библиотека…" : "Library…") { [weak self, weak controller] in
                        guard let controller else { return }
                        let list = UIAlertController(title: russian ? "Библиотека" : "Library", message: nil, preferredStyle: .actionSheet)
                        for entry in entries {
                            list.addAction(UIAlertAction(title: entry.name, style: .default) { [weak self, weak controller] _ in
                                let actions = UIAlertController(title: entry.name, message: nil, preferredStyle: .alert)
                                actions.addAction(UIAlertAction(title: russian ? "Воспроизвести" : "Play", style: .default) { [weak self] _ in
                                    guard defaults.bool(forKey: "ayu.plugin.runtime.voice_collector") else { return }
                                    let playlist = PeerMessagesMediaPlaylist(context: context, location: .singleMessage(entry.id), chatLocationContextHolder: nil)
                                    self?.setPlaylist((context, playlist), type: entry.voice ? .voice : .music, control: .playback(.play))
                                })
                                actions.addAction(UIAlertAction(title: russian ? "Переименовать" : "Rename", style: .default) { [weak self, weak controller] _ in
                                    guard let controller else { return }
                                    self?.ayuName(from: controller, title: entry.name, value: entry.name, russian: russian) { name in
                                        update { current in
                                            guard !name.isEmpty, let index = current.firstIndex(where: { $0.id == entry.id }) else { return }
                                            current[index].name = name
                                        }
                                    }
                                })
                                actions.addAction(UIAlertAction(title: russian ? "Удалить" : "Remove", style: .destructive) { _ in
                                    update { $0.removeAll { $0.id == entry.id } }
                                })
                                actions.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
                                controller?.present(actions, animated: true)
                            })
                        }
                        list.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
                        list.popoverPresentationController?.sourceView = controller.view
                        list.popoverPresentationController?.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.safeAreaInsets.top + 44, width: 1, height: 1)
                        controller.present(list, animated: true)
                    }
                }
            }
        }
        guard !menu.actions.isEmpty else { return }
        menu.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
        menu.popoverPresentationController?.sourceView = controller.view
        menu.popoverPresentationController?.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.safeAreaInsets.top + 44, width: 1, height: 1)
        controller.present(menu, animated: true, completion: nil)
    }

    public func setPlaylist(_ playlist: (AccountContext, SharedMediaPlaylist)?, type: MediaManagerPlayerType, control: SharedMediaPlayerControlAction) {
        assert(Queue.mainQueue().isCurrent())
        let inputData: Signal<(AccountContext, SharedMediaPlaylist, MusicPlaybackSettings, MediaPlaybackStoredState?)?, NoError>
        if let (context, playlist) = playlist {
            inputData = self.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.musicPlaybackSettings])
            |> take(1)
            |> mapToSignal { sharedData -> Signal<(AccountContext, SharedMediaPlaylist, MusicPlaybackSettings, MediaPlaybackStoredState?)?, NoError> in
                let settings = sharedData.entries[ApplicationSpecificSharedDataKeys.musicPlaybackSettings]?.get(MusicPlaybackSettings.self) ?? MusicPlaybackSettings.defaultSettings
                
                if let location = playlist.location as? PeerMessagesPlaylistLocation, let messageId = location.messageId {
                    return mediaPlaybackStoredState(engine: context.engine, messageId: messageId)
                    |> map { storedState in
                        return (context, playlist, settings, storedState)
                    }
                } else {
                    return .single((context, playlist, settings, nil))
                }
            }
        } else {
            inputData = .single(nil)
        }
        
        self.setPlaylistByTypeDisposables.set((inputData
        |> deliverOnMainQueue).startStrict(next: { [weak self] inputData in
            if let strongSelf = self {
                let nextPlayerIndex = strongSelf.nextPlayerIndex
                strongSelf.nextPlayerIndex += 1
                switch type {
                    case .voice:
                        strongSelf.musicMediaPlayer?.control(.playback(.pause))
                        if let (context, playlist, settings, storedState) = inputData {
                            if areSharedMediaPlaylistsEqual(playlist, strongSelf.voiceMediaPlayer?.playlist), case .seek = control {
                                strongSelf.voiceMediaPlayer?.control(control)
                            } else {
                                strongSelf.voiceMediaPlayer?.stop()
                                var continueInstantVideoLoopAfterFinish: Bool = true
                                var controlPlaybackWithProximity: Bool = true
                                if let playlist = playlist as? PeerMessagesMediaPlaylist {
                                    continueInstantVideoLoopAfterFinish = playlist.context.sharedContext.energyUsageSettings.autoplayVideo
                                    controlPlaybackWithProximity = playlist.context.sharedContext.currentMediaInputSettings.with({ $0.enableRaiseToSpeak })
                                }
                                
                                let voiceMediaPlayer = SharedMediaPlayer(context: context, mediaManager: strongSelf, inForeground: strongSelf.inForeground, engine: context.engine, audioSession: strongSelf.audioSession, overlayMediaManager: strongSelf.overlayMediaManager, playlist: playlist, initialOrder: .reversed, initialLooping: .none, initialPlaybackRate: settings.voicePlaybackRate, playerIndex: nextPlayerIndex, controlPlaybackWithProximity: controlPlaybackWithProximity, type: type, continueInstantVideoLoopAfterFinish: continueInstantVideoLoopAfterFinish)
                                strongSelf.voiceMediaPlayer = voiceMediaPlayer
                                voiceMediaPlayer.playedToEnd = { [weak voiceMediaPlayer] in
                                    if let strongSelf = self, let voiceMediaPlayer = voiceMediaPlayer, voiceMediaPlayer === strongSelf.voiceMediaPlayer {
                                        voiceMediaPlayer.stop()
                                        strongSelf.voiceMediaPlayer = nil
                                    }
                                }
                                voiceMediaPlayer.cancelled = { [weak voiceMediaPlayer] in
                                    if let strongSelf = self, let voiceMediaPlayer = voiceMediaPlayer, voiceMediaPlayer === strongSelf.voiceMediaPlayer {
                                        voiceMediaPlayer.stop()
                                        strongSelf.voiceMediaPlayer = nil
                                    }
                                }
                                
                                var control = control
                                if case .seek = control {
                                } else if let timestamp = storedState?.timestamp {
                                    control = .seek(timestamp)
                                }
                                voiceMediaPlayer.control(control)
                                voiceMediaPlayer.control(.playback(.play))
                            }
                        } else {
                            strongSelf.voiceMediaPlayer?.stop()
                            strongSelf.voiceMediaPlayer = nil
                        }
                    case .music, .file:
                        strongSelf.voiceMediaPlayer?.control(.playback(.pause))
                        if let (context, playlist, settings, storedState) = inputData {
                            if areSharedMediaPlaylistsEqual(playlist, strongSelf.musicMediaPlayer?.playlist), case .seek = control {
                                strongSelf.musicMediaPlayer?.control(control)
                            } else {
                                strongSelf.musicMediaPlayer?.stop()
                                let musicMediaPlayer = SharedMediaPlayer(context: context, mediaManager: strongSelf, inForeground: strongSelf.inForeground, engine: context.engine, audioSession: strongSelf.audioSession, overlayMediaManager: strongSelf.overlayMediaManager, playlist: playlist, initialOrder: settings.order, initialLooping: settings.looping, initialPlaybackRate: storedState?.playbackRate ?? .x1, playerIndex: nextPlayerIndex, controlPlaybackWithProximity: false, type: type, continueInstantVideoLoopAfterFinish: true)
                                strongSelf.musicMediaPlayer = musicMediaPlayer
                                strongSelf.musicListenTracker = MusicListenTracker(engine: context.engine)
                                musicMediaPlayer.cancelled = { [weak musicMediaPlayer] in
                                    if let strongSelf = self, let musicMediaPlayer = musicMediaPlayer, musicMediaPlayer === strongSelf.musicMediaPlayer {
                                        musicMediaPlayer.stop()
                                        strongSelf.musicMediaPlayer = nil
                                    }
                                }
                                
                                let pauseProfile: Bool
                                if case .playback(.pause) = control, let location = playlist.location as? PeerMessagesPlaylistLocation, case .savedMusic = location, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.no_profile_autoplay") {
                                    pauseProfile = true
                                } else {
                                    pauseProfile = false
                                }
                                var control = control
                                if case .seek = control {
                                } else if let timestamp = storedState?.timestamp {
                                    control = .seek(timestamp)
                                }
                                strongSelf.musicMediaPlayer?.control(control)
                                strongSelf.musicMediaPlayer?.control(.playback(pauseProfile ? .pause : .play))
                            }
                        } else {
                            strongSelf.musicMediaPlayer?.stop()
                            strongSelf.musicMediaPlayer = nil
                        }
                }
            }
        }), forKey: type)
    }
    
    public func playlistControl(_ control: SharedMediaPlayerControlAction, type: MediaManagerPlayerType?) {
        assert(Queue.mainQueue().isCurrent())
        let selectedType: MediaManagerPlayerType
        if let type = type {
            selectedType = type
        } else if self.voiceMediaPlayer != nil {
            selectedType = .voice
        } else {
            selectedType = .music
        }
        switch selectedType {
            case .voice:
                self.voiceMediaPlayer?.control(control)
            case .music, .file:
                if self.voiceMediaPlayer != nil {
                    switch control {
                        case .playback(.play), .playback(.togglePlayPause):
                            self.setPlaylist(nil, type: .voice, control: .playback(.pause))
                        default:
                            break
                    }
                }
                self.musicMediaPlayer?.control(control)
        }
    }
    
    public func filteredPlaylistState(accountId: AccountRecordId, playlistId: SharedMediaPlaylistId, itemId: SharedMediaPlaylistItemId, type: MediaManagerPlayerType) -> Signal<SharedMediaPlayerItemPlaybackState?, NoError> {
        let signal: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading)?, NoError>
        switch type {
            case .voice:
                signal = self.voiceMediaPlayerState
            case .music, .file:
                signal = self.musicMediaPlayerState
                |> map { value in
                    return value.flatMap { ($0.0, $0.1) }
                }
        }
        return signal
        |> map { stateOrLoading -> SharedMediaPlayerItemPlaybackState? in
            if let (account, stateOrLoading) = stateOrLoading, account.id == accountId, case let .state(state) = stateOrLoading {
                if state.playlistId.isEqual(to: playlistId) && state.item.id.isEqual(to: itemId) {
                    return state
                }
            }
            return nil
        } |> distinctUntilChanged(isEqual: { lhs, rhs in
            return lhs == rhs
        })
    }
    
    public func filteredPlayerAudioLevelEvents(accountId: AccountRecordId, playlistId: SharedMediaPlaylistId, itemId: SharedMediaPlaylistItemId, type: MediaManagerPlayerType) -> Signal<Float, NoError> {
        switch type {
            case .voice:
                return self.voiceMediaPlayerAudioLevelEvents.get()
                |> mapToSignal { value -> Signal<Float, NoError> in
                    guard let value = value else {
                        return .never()
                    }
                    let (accountIdValue, playlistIdValue, itemIdValue, signal) = value
                    if accountIdValue == accountId && playlistId.isEqual(to: playlistIdValue) && itemId.isEqual(to: itemIdValue) {
                        return signal
                    } else {
                        return .never()
                    }
                }
            case .music, .file:
                return .never()
        }
    }
    
    @objc func playCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.playback(.play), type: nil)
        
        return .success
    }
    
    @objc func pauseCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.playback(.pause), type: nil)
        
        return .success
    }
    
    @objc func previousTrackCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.previous, type: nil)
        
        return .success
    }
    
    @objc func nextTrackCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.next, type: nil)
        
        return .success
    }
    
    @objc func togglePlayPauseCommandEvent(_ command: AnyObject) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.playback(.togglePlayPause), type: nil)
        
        return .success
    }
    
    @objc func changePlaybackPositionCommandEvent(_ event: MPChangePlaybackPositionCommandEvent) -> MPRemoteCommandHandlerStatus {
        self.playlistControl(.seek(event.positionTime), type: nil)
        
        return .success
    }
    
    public func setOverlayVideoNode(_ node: OverlayMediaItemNode?) {
        if let currentOverlayVideoNode = self.currentOverlayVideoNode {
            self.overlayMediaManager.controller?.removeNode(currentOverlayVideoNode, customTransition: true)
            self.currentOverlayVideoNode = nil
        }
        
        if let node = node {
            self.currentOverlayVideoNode = node
            self.overlayMediaManager.controller?.addNode(node, customTransition: true)
        }
    }
    
    public func hasOverlayVideoNode(_ node: OverlayMediaItemNode) -> Bool {
        return self.currentOverlayVideoNode === node
    }
}
