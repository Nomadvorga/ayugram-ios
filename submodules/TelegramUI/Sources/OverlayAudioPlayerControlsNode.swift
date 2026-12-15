import Foundation
import AVFoundation

enum AyuAudioQuality {
    static func label(name: String?, mime: String, bytes: Int64?, duration: Double, streamRate: Double?) -> String {
        let ext = ((name ?? "") as NSString).pathExtension
        let type = mime.prefix(while: { $0 != ";" }).split(separator: "/").last.map { $0.lowercased() } ?? ""
        let format = String((ext.isEmpty ? (type.isEmpty || type == "octet-stream" ? "Audio" : type) : ext).uppercased().prefix(12))
        let measured = streamRate.flatMap { $0.isFinite && $0 >= 500 && $0 < Double(Int32.max) ? $0 : nil }
        let rate = measured ?? (duration > 0 ? Double(bytes ?? 0) * 8.0 / duration : 0)
        guard rate.isFinite, rate >= 500, rate < Double(Int32.max) else { return format }
        return "\(format) • \(Int((rate / 1000).rounded())) kbps"
    }
}
import UIKit
import AsyncDisplayKit
import Display
import ComponentFlow
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData
import UniversalMediaPlayer
import TelegramUIPreferences
import AccountContext
import PhotoResources
import PeerMessagesMediaPlaylist
import AppBundle
import ManagedAnimationNode
import RangeSet
import TelegramBaseController
import ContextUI
import SliderContextItem
import UndoUI
import MarqueeComponent
import MultilineTextComponent
import BundleIconComponent
import ButtonComponent
import Markdown
import SGSimpleSettings
import TextFormat

private func normalizeValue(_ value: CGFloat) -> CGFloat {
    return round(value * 10.0) / 10.0
}

private func generateBackground(theme: PresentationTheme) -> UIImage? {
    return generateImage(CGSize(width: 20.0, height: 18.0), rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setShadow(offset: CGSize(width: 0.0, height: -4.0), blur: 30.0, color: UIColor(white: 0.0, alpha: 0.2).cgColor)
        context.setFillColor(theme.list.modalPlainBackgroundColor.cgColor)
        context.fill(CGRect(origin: CGPoint(x: 0.0, y: 8.0), size: CGSize(width: 20.0, height: 20.0)))
    })?.stretchableImage(withLeftCapWidth: 10, topCapHeight: 18)
}

private func generatePlainBackground(theme: PresentationTheme) -> UIImage? {
    return generateImage(CGSize(width: 20.0, height: 18.0 + 25.0), rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setFillColor(theme.list.modalPlainBackgroundColor.cgColor)
        context.fill(CGRect(origin: CGPoint(x: 0.0, y: 8.0 + 25.0), size: CGSize(width: 20.0, height: 20.0)))
    })?.stretchableImage(withLeftCapWidth: 10, topCapHeight: 18 + 25)
}


private func optionsRateImage(rate: String, color: UIColor = .white) -> UIImage? {
    let isLarge = "".isEmpty
    return generateImage(isLarge ? CGSize(width: 30.0, height: 30.0) : CGSize(width: 24.0, height: 24.0), rotatedContext: { size, context in
        UIGraphicsPushContext(context)

        context.clear(CGRect(origin: CGPoint(), size: size))

        if let image = generateTintedImage(image: UIImage(bundleImageName: isLarge ? "Chat/Context Menu/Playspeed30" : "Chat/Context Menu/Playspeed24"), color: color) {
            image.draw(at: CGPoint(x: 0.0, y: 0.0))
        }

        let string = NSMutableAttributedString(string: rate, font: Font.with(size: isLarge ? 11.0 : 10.0, design: .round, weight: .semibold), textColor: color)

        var offset = CGPoint(x: 1.0, y: 0.0)
        if rate.count >= 3 {
            if rate == "0.5x" {
                string.addAttribute(.kern, value: -0.8 as NSNumber, range: NSRange(string.string.startIndex ..< string.string.endIndex, in: string.string))
                offset.x += -0.5
            } else {
                string.addAttribute(.kern, value: -0.5 as NSNumber, range: NSRange(string.string.startIndex ..< string.string.endIndex, in: string.string))
                offset.x += -0.3
            }
        } else {
            offset.x += -0.3
        }

        if !isLarge {
            offset.x *= 0.5
            offset.y *= 0.5
        }

        let boundingRect = string.boundingRect(with: size, options: [], context: nil)
        string.draw(at: CGPoint(x: offset.x + floor((size.width - boundingRect.width) / 2.0), y: offset.y + floor((size.height - boundingRect.height) / 2.0)))

        UIGraphicsPopContext()
    })
}

private let digitsSet = CharacterSet(charactersIn: "0123456789")
private func timestampLabelWidthForDuration(_ timestamp: Double) -> CGFloat {
    let text: String
    if timestamp > 0 {
        let timestamp = Int32(timestamp)
        let hours = timestamp / (60 * 60)
        let minutes = timestamp % (60 * 60) / 60
        let seconds = timestamp % 60
        if hours != 0 {
            text = String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            text = String(format: "%d:%02d", minutes, seconds)
        }
    } else {
        text = "-:--"
    }
    
    let convertedString = text.components(separatedBy: digitsSet).joined(separator: "8")
    let string = NSAttributedString(string: convertedString, font: Font.regular(13.0), textColor: .black)
    let size = string.boundingRect(with: CGSize(width: 200.0, height: 100.0), options: NSStringDrawingOptions.usesLineFragmentOrigin, context: nil).size
    return size.width
}

private let titleFont = Font.semibold(17.0)
private let descriptionFont = Font.regular(15.0)

private func stringsForDisplayData(_ data: SharedMediaPlaybackDisplayData?, presentationData: PresentationData) -> (NSAttributedString?, NSAttributedString?, Bool, NSAttributedString?) {
    var titleString: NSAttributedString?
    var descriptionString: NSAttributedString?
    var hasArtist = false
    var captionString: NSAttributedString?
    
    if let data = data {
        let titleText: String
        let subtitleText: String
        switch data {
            case let .music(title, performer, _, _, caption):
                titleText = title ?? presentationData.strings.MediaPlayer_UnknownTrack
                subtitleText = performer ?? presentationData.strings.MediaPlayer_UnknownArtist
                hasArtist = performer != nil
                captionString = caption
            case .voice, .instantVideo:
                titleText = ""
                subtitleText = ""
        }
        
        titleString = NSAttributedString(string: titleText, font: titleFont, textColor: presentationData.theme.list.itemPrimaryTextColor)
        descriptionString = NSAttributedString(string: subtitleText, font: descriptionFont, textColor: presentationData.theme.list.itemSecondaryTextColor)
    }
    
    return (titleString, descriptionString, hasArtist, captionString)
}

final class OverlayAudioPlayerControlsNode: ASDisplayNode {
    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let account: Account
    private let engine: TelegramEngine
    private var presentationData: PresentationData
    private let chatLocation: ChatLocation
    private let source: ChatHistoryListSource
    
    private let backgroundNode: ASImageNode
    
    let albumArtNode: TransformImageNode
    private let titleNode: TextNode
    private let title: ComponentView<Empty>
    private let descriptionNode: TextNode
    private let shareNode: HighlightableButtonNode
    private let artistButton: HighlightTrackingButtonNode
    
    private var profileAudio: ComponentView<Empty>?
    
    private let scrubberNode: MediaPlayerScrubbingNode
    private let leftDurationLabel: MediaPlayerTimeTextNode
    private let rightDurationLabel: MediaPlayerTimeTextNode
    private let infoNode: ASTextNode
    
    private let backwardButton: IconButtonNode
    private let forwardButton: IconButtonNode
    
    private var seekTimer: SwiftSignalKit.Timer?
    private var seekRate: AudioPlaybackRate = .x2
    private var previousRate: AudioPlaybackRate?
    
    private var currentIsPaused: Bool?
    private let playPauseButton: IconButtonNode
    private let playPauseIconNode: PlayPauseIconNode
    
    private var currentOrder: MusicPlaybackSettingsOrder?
    private let orderButton: IconButtonNode
    
    private var currentLooping: MusicPlaybackSettingsLooping?
    private let loopingButton: IconButtonNode
    
    private var currentRate: AudioPlaybackRate?
    private let rateButton: AudioRateButton

    private var lyricsVisible = false
    private var lyricsEnabled = SGSimpleSettings.shared.lyricsInPlayer
    private var currentTrackKey: String?
    private let qualityLabel = UILabel()
    private var qualityFile: TelegramMediaFile?
    private var qualityRate: Double?
    private var qualityPath: String?
    private var qualityAsset: AVURLAsset?
    private let ayuAppearance = AyuPlayerAppearance()
    private var ayuTools: AyuTrackTools?
    private var ayuTrackClock: (Double, Double)?
    private var ayuResourceId: String?
    private let ayuCoverNode = TransformImageNode()
    private var ayuLoadingCover = false
    var ayuArtworkChanged: ((UIImage?) -> Void)?
    var ayuClipChanged: ((URL?) -> Void)? {
        didSet { self.ayuClipChanged?(self.ayuHasMusic && !self.ayuVanilla ? self.ayuTools?.currentClip : nil) }
    }
    private var ayuClock: (Double, Double, Double) = (0, 0, 0)
    var ayuClockChanged: ((Double, Double, Double) -> Void)? {
        didSet { self.ayuClockChanged?(self.ayuClock.0, self.ayuClock.1, self.ayuClock.2) }
    }
    var ayuReopen: (() -> Bool)?
    var ayuFullCover: UIImage? { return self.ayuHasMusic ? self.ayuCoverNode.image ?? self.albumArtNode.image : nil }
    var ayuHasMusic: Bool { return self.currentTrackKey != nil }

    var ayuVanilla: Bool {
        if case .custom(_, _, _, true, _, _, _) = self.source { return UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.shareui_vanillamusicplayer") }
        return false
    }

    private func updateAyuPlayer() {
        guard self.isNodeLoaded else { return }
        self.ayuAppearance.update(image: self.albumArtNode.image, active: self.ayuHasMusic && !self.ayuVanilla, dark: self.presentationData.theme.overallDarkAppearance)
        let standard = self.presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.playPauseButton.circleColor = self.ayuAppearance.accent ?? standard
        self.backwardButton.circleColor = self.ayuAppearance.accent?.withAlphaComponent(0.24) ?? standard
        self.forwardButton.circleColor = self.ayuAppearance.accent?.withAlphaComponent(0.24) ?? standard
        self.scrubberNode.updateColors(backgroundColor: self.presentationData.theme.list.controlSecondaryColor.withMultipliedAlpha(0.5), foregroundColor: self.ayuAppearance.accent ?? self.presentationData.theme.list.itemPrimaryTextColor)
        if let order = self.currentOrder { self.updateOrderButton(order) }
        if let looping = self.currentLooping { self.updateLoopButton(looping) }
        let full = self.ayuHasMusic && !self.ayuVanilla && UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.fullscreen_music_player")
        if full && !self.ayuLoadingCover, let file = self.currentFileReference {
            self.ayuLoadingCover = true
            let size = CGSize(width: 360, height: 360)
            let apply = self.ayuCoverNode.asyncLayout()(TransformImageArguments(corners: ImageCorners(radius: 0), imageSize: size, boundingSize: size, intrinsicInsets: .zero))
            apply()
            self.ayuCoverNode.setSignal(playerAlbumArt(engine: self.engine, fileReference: file, albumArt: self.currentAlbumArt, thumbnail: false))
        } else if !full && self.ayuLoadingCover {
            self.ayuLoadingCover = false
            self.ayuCoverNode.reset()
        }
        self.ayuArtworkChanged?(self.ayuFullCover)
        let url = self.ayuHasMusic && !self.ayuVanilla ? self.ayuTools?.currentClip : nil
        self.ayuClipChanged?(url)
    }

    @objc private func ayuTrackActions(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        self.presentAyuTrackActions()
    }

    func appendAyuTrackActions(to items: inout [ContextMenuItem], message: EngineRawMessage) {
        guard let id = self.currentItemId as? PeerMessagesMediaPlaylistItemId, id.messageId == message.id, let tools = self.ayuTools else { return }
        let russian = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        func add(_ label: String, action: @escaping (OverlayAudioPlayerControlsNode) -> Void) {
            items.append(.action(ContextMenuActionItem(text: label, icon: { _ in nil }, action: { [weak self, weak tools] controller, _ in
                controller?.dismiss(completion: { [weak self, weak tools] in
                    guard let self, let tools, self.ayuTools === tools else { return }
                    action(self)
                })
            })))
        }
        if UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.fullscreen_music_player"), !self.ayuVanilla, self.ayuFullCover != nil {
            add(russian ? "Открыть обложку" : "Show full cover") { node in
                _ = node.ayuReopen?()
            }
        }
        if OverlayAudioPlayerLyricsNode.pluginEnabled && !self.lyricsButton.isHidden {
            add(russian ? "Текст песни" : "Lyrics") { node in
                guard OverlayAudioPlayerLyricsNode.pluginEnabled else { return }
                node.lyricsButtonPressed()
            }
        }
        let plugins = ["femboyaudioscope", "femboys_music_stats", "player_clip"] + (tools.canExport ? ["lyrics_genius", "nowMediaRn", "nowfy", "music_editor"] : [])
        if plugins.contains(where: { UserDefaults.standard.bool(forKey: "ayu.plugin.runtime." + $0) }) {
            add(russian ? "Действия с треком" : "Track actions") { $0.presentAyuTrackActions() }
        }
    }

    private func presentAyuTrackActions() {
        guard let parent = self.getParentController(), self.ayuHasMusic else { return }
        var position = self.currentPosition
        if let (time, rate) = self.ayuTrackClock { position += (CACurrentMediaTime() - time) * rate }
        guard case let .music(title, artist, _, _, _) = self.displayData else { return }
        self.ayuTools?.present(from: parent, source: self.albumArtNode.view, path: self.qualityPath, file: self.qualityFile, duration: self.currentDuration, position: min(self.currentDuration, position), title: title, artist: artist)
    }

    @objc private func qualityChanged(_ event: Notification) {
        if let id = event.object as? String, ["lyrics", "ayu_lyrics_sources", "whyfantiq_lyricsplus_plugin", "femboy_lyricsPP_plugin", "aj_music_plus"].contains(id) {
            self.lyricsNode.refreshConfiguration()
            self.requestLayout?(.immediate)
        }
        if let id = event.object as? String, ["player_skins", "fullscreen_music_player", "gradient_mini_player", "player_clip", "audiovizualizer_plugin", "shareui_vanillamusicplayer"].contains(id) {
            self.updateAyuPlayer()
            self.requestLayout?(.immediate)
        }
        guard event.object as? String == "audio_quality_chip" else { return }
        self.updateQuality()
    }

    private func updateQuality() {
        self.qualityLabel.isHidden = true
        guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.audio_quality_chip"), let file = self.qualityFile else {
            self.qualityAsset?.cancelLoading()
            self.qualityAsset = nil
            return
        }
        self.qualityLabel.text = AyuAudioQuality.label(name: file.fileName, mime: file.mimeType, bytes: file.size, duration: self.currentDuration, streamRate: self.qualityRate)
        self.qualityLabel.isHidden = false
        guard let path = self.qualityPath, self.qualityRate == nil, self.qualityAsset == nil else { return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        self.qualityAsset = asset
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak self, weak asset] in
            guard let asset, asset.statusOfValue(forKey: "tracks", error: nil) == .loaded, let audio = asset.tracks(withMediaType: .audio).first else { return }
            let rate = Double(audio.estimatedDataRate)
            DispatchQueue.main.async {
                guard let self, self.qualityAsset === asset, rate > 0 else { return }
                self.qualityRate = rate
                self.updateQuality()
            }
        }
    }
    private let lyricsButton: IconButtonNode
    private let lyricsNode: OverlayAudioPlayerLyricsNode
    private let lyricsResourceDisposable = MetaDisposable()
    
    let separatorNode: ASDisplayNode
    
    var hasPlainBackground = false {
        didSet {
            self.backgroundNode.image = self.hasPlainBackground ? generatePlainBackground(theme: self.presentationData.theme) : generateBackground(theme: self.presentationData.theme)
        }
    }
        
    var isExpanded = false
    var updateIsExpanded: (() -> Void)?
    var requestAlbumArtDisplay: (((FileMediaReference, SharedMediaPlaybackAlbumArt)?) -> Void)?
    
    var requestCollapse: (() -> Void)?
    var requestShare: ((ShareControllerSubject) -> Void)?
    var requestSearchByArtist: ((String) -> Void)?
    var requestSaveToProfile: ((FileMediaReference) -> Void)?
    var requestRemoveFromProfile: ((FileMediaReference) -> Void)?
    var requestLayout: ((ContainedViewLayoutTransition) -> Void)?
    
    var updateOrder: ((MusicPlaybackSettingsOrder) -> Void)?
    var control: ((SharedMediaPlayerControlAction) -> Void)?
    
    var getParentController: () -> ViewController? = { return nil }
    
    let forceCopyProtected = ValuePromise<Bool>(false)
    
    private(set) var currentItemId: SharedMediaPlaylistItemId?
    private var displayData: SharedMediaPlaybackDisplayData?
    private var currentAlbumArtInitialized = false
    private var currentAlbumArt: SharedMediaPlaybackAlbumArt?
    private(set) var currentFileReference: FileMediaReference?
    private var statusDisposable: Disposable?
    private var chapterDisposable: Disposable?
    
    private var previousCaption: NSAttributedString?
    private var chaptersPromise = ValuePromise<[MediaPlayerScrubbingChapter]>([])
    private var currentChapter: MediaPlayerScrubbingChapter?
    
    private let hapticFeedback = HapticFeedback()
    
    private var leftDurationLabelPushed = false
    private var rightDurationLabelPushed = false
    private var infoNodePushed = false
    
    private var currentDuration: Double = 0.0
    private var currentPosition: Double = 0.0
    
    private var validLayout: (width: CGFloat, leftInset: CGFloat, rightInset: CGFloat, bottomInset: CGFloat, maxHeight: CGFloat, savedMusic: Bool?)?
    private var hasCompletedLayout = false
    
    init(account: Account, engine: TelegramEngine, accountManager: AccountManager<TelegramAccountManagerTypes>, presentationData: PresentationData, status: Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError>, chatLocation: ChatLocation, source: ChatHistoryListSource) {
        self.accountManager = accountManager
        self.account = account
        self.engine = engine
        self.presentationData = presentationData
        self.chatLocation = chatLocation
        self.source = source
        
        self.backgroundNode = ASImageNode()
        self.backgroundNode.isLayerBacked = true
        self.backgroundNode.displayWithoutProcessing = true
        self.backgroundNode.displaysAsynchronously = false
        self.backgroundNode.image = generateBackground(theme: presentationData.theme)
                
        self.albumArtNode = TransformImageNode()
        
        self.titleNode = TextNode()
        self.titleNode.isUserInteractionEnabled = false
        self.titleNode.displaysAsynchronously = false
        
        self.title = ComponentView<Empty>()
                
        self.descriptionNode = TextNode()
        self.descriptionNode.isUserInteractionEnabled = false
        self.descriptionNode.displaysAsynchronously = false
        
        self.artistButton = HighlightTrackingButtonNode()
        
        self.shareNode = HighlightableButtonNode()
        self.shareNode.setImage(generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Share"), color: presentationData.theme.list.itemPrimaryTextColor), for: [])
        
        self.scrubberNode = MediaPlayerScrubbingNode(content: .standard(lineHeight: 7.0, lineCap: .round, scrubberHandle: .none, backgroundColor: presentationData.theme.list.controlSecondaryColor.withMultipliedAlpha(0.5), foregroundColor: presentationData.theme.list.itemPrimaryTextColor, bufferingColor: presentationData.theme.list.itemPrimaryTextColor.withAlphaComponent(0.4), chapters: []))
        self.leftDurationLabel = MediaPlayerTimeTextNode(textColor: presentationData.theme.list.itemSecondaryTextColor, textFont: Font.medium(12.0))
        self.leftDurationLabel.displaysAsynchronously = false
        self.leftDurationLabel.keepPreviousValueOnEmptyState = true
        self.rightDurationLabel = MediaPlayerTimeTextNode(textColor: presentationData.theme.list.itemSecondaryTextColor, textFont: Font.medium(12.0))
        self.rightDurationLabel.displaysAsynchronously = false
        self.rightDurationLabel.mode = .reversed
        self.rightDurationLabel.alignment = .right
        self.rightDurationLabel.keepPreviousValueOnEmptyState = true
        
        self.infoNode = ASTextNode()
        self.infoNode.maximumNumberOfLines = 1
        self.infoNode.isUserInteractionEnabled = false
        self.infoNode.displaysAsynchronously = false
        
        self.rateButton = AudioRateButton()
        self.rateButton.hitTestSlop = UIEdgeInsets(top: -8.0, left: -4.0, bottom: -8.0, right: -4.0)
        self.rateButton.displaysAsynchronously = false

        self.lyricsButton = IconButtonNode()
        self.lyricsButton.displaysAsynchronously = false
        self.lyricsButton.hitTestSlop = UIEdgeInsets(top: -8.0, left: -4.0, bottom: -8.0, right: -4.0)
        self.lyricsButton.icon = generateTintedImage(image: UIImage(bundleImageName: "Chat List/Search/Music"), color: presentationData.theme.list.itemPrimaryTextColor)

        self.lyricsNode = OverlayAudioPlayerLyricsNode(presentationData: presentationData)
        self.lyricsNode.isHidden = true
        
        self.backwardButton = IconButtonNode()
        self.backwardButton.displaysAsynchronously = false
        
        self.forwardButton = IconButtonNode()
        self.forwardButton.displaysAsynchronously = false
        
        self.orderButton = IconButtonNode()
        self.orderButton.displaysAsynchronously = false
        
        self.loopingButton = IconButtonNode()
        self.loopingButton.displaysAsynchronously = false
        
        self.playPauseButton = IconButtonNode()
        self.playPauseButton.displaysAsynchronously = false
        
        self.playPauseIconNode = PlayPauseIconNode()
        
        self.backwardButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Previous"), color: presentationData.theme.list.itemPrimaryTextColor)
        self.forwardButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Next"), color: presentationData.theme.list.itemPrimaryTextColor)
        
        self.separatorNode = ASDisplayNode()
        self.separatorNode.isLayerBacked = true
        self.separatorNode.backgroundColor = presentationData.theme.list.itemPlainSeparatorColor
        
        super.init()
        
        self.addSubnode(self.backgroundNode)
                
        self.addSubnode(self.albumArtNode)
        //self.addSubnode(self.titleNode)
        self.addSubnode(self.descriptionNode)
        self.addSubnode(self.artistButton)
        self.addSubnode(self.shareNode)
        
        self.addSubnode(self.leftDurationLabel)
        self.addSubnode(self.rightDurationLabel)
        self.addSubnode(self.infoNode)
        self.qualityLabel.font = Font.medium(11.0)
        self.qualityLabel.textColor = presentationData.theme.list.itemSecondaryTextColor
        self.qualityLabel.textAlignment = .center
        self.qualityLabel.adjustsFontSizeToFitWidth = true
        self.qualityLabel.minimumScaleFactor = 0.75
        self.qualityLabel.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(self.qualityChanged(_:)), name: Notification.Name("AyuPluginRuntimeChanged"), object: nil)
        self.addSubnode(self.scrubberNode)
        
        self.addSubnode(self.orderButton)
        self.addSubnode(self.loopingButton)
        self.addSubnode(self.backwardButton)
        self.addSubnode(self.forwardButton)
        self.addSubnode(self.playPauseButton)
        self.playPauseButton.addSubnode(self.playPauseIconNode)
        self.addSubnode(self.rateButton)
        self.addSubnode(self.lyricsButton)
        self.addSubnode(self.lyricsNode)
        self.lyricsNode.requestSeek = { [weak self] timestamp in
            self?.control?(.seek(timestamp))
        }
        
        //self.addSubnode(self.separatorNode)
        
        let accountId = account.id
        let delayedStatus = status
        |> mapToSignal { value -> Signal<(Account, SharedMediaPlayerItemPlaybackStateOrLoading, MediaManagerPlayerType)?, NoError> in
            guard let value = value, value.0.id == accountId else {
                return .single(nil)
            }
            switch value.1 {
                case .state:
                    return .single(value)
                case .loading:
                    return .single(value)
                    |> delay(0.1, queue: .mainQueue())
            }
        }
        
        let mappedStatus = combineLatest(delayedStatus, self.scrubberNode.scrubbingTimestamp) |> map { value, scrubbingTimestamp -> MediaPlayerStatus in
            if let (_, valueOrLoading, _) = value, case let .state(value) = valueOrLoading {
                return MediaPlayerStatus(generationTimestamp: scrubbingTimestamp != nil ? 0 : value.status.generationTimestamp, duration: value.status.duration, dimensions: value.status.dimensions, timestamp: scrubbingTimestamp ?? value.status.timestamp, baseRate: value.status.baseRate, seekId: value.status.seekId, status: value.status.status, soundEnabled: value.status.soundEnabled)
            } else {
                return MediaPlayerStatus(generationTimestamp: 0.0, duration: 0.0, dimensions: CGSize(), timestamp: 0.0, baseRate: 1.0, seekId: 0, status: .paused, soundEnabled: true)
            }
        }
        self.scrubberNode.status = mappedStatus
        self.leftDurationLabel.status = mappedStatus
        self.rightDurationLabel.status = mappedStatus
                
        self.statusDisposable = combineLatest(
            queue: Queue.mainQueue(),
            delayedStatus,
            self.forceCopyProtected.get()
        ).startStrict(next: { [weak self] value, forceCopyProtected in
            guard let strongSelf = self else {
                return
            }
            var itemUpdated = false
            var valueItemId: SharedMediaPlaylistItemId?
            if let (_, value, _) = value, case let .state(state) = value {
                valueItemId = state.item.id
            }
            if !areSharedMediaPlaylistItemIdsEqual(valueItemId, strongSelf.currentItemId) {
                strongSelf.currentItemId = valueItemId
                strongSelf.scrubberNode.ignoreSeekId = nil
                itemUpdated = true
            }
            
            var rateButtonIsHidden = true
            var displayData: SharedMediaPlaybackDisplayData?
            if let (_, valueOrLoading, _) = value, case let .state(value) = valueOrLoading {
                var isPaused: Bool
                switch value.status.status {
                    case .playing:
                        isPaused = false
                    case .paused:
                        isPaused = true
                    case let .buffering(_, whilePlaying, _, _):
                        isPaused = !whilePlaying
                }
                if strongSelf.wasPlaying {
                    isPaused = false
                }
                
                let isFirstTime = strongSelf.currentIsPaused == nil
                if strongSelf.currentIsPaused != isPaused {
                    strongSelf.currentIsPaused = isPaused
                    
                    strongSelf.updatePlayPauseButton(paused: isPaused, animated: !isFirstTime)
                }
                
                strongSelf.playPauseButton.isEnabled = true
                strongSelf.backwardButton.isEnabled = true
                strongSelf.forwardButton.isEnabled = true
                
                displayData = value.item.displayData
                
                if value.order != strongSelf.currentOrder {
                    strongSelf.updateOrder?(value.order)
                    strongSelf.currentOrder = value.order
                    strongSelf.updateOrderButton(value.order)
                }
                if value.looping != strongSelf.currentLooping {
                    strongSelf.currentLooping = value.looping
                    strongSelf.updateLoopButton(value.looping)
                }
                
                let baseRate = AudioPlaybackRate(value.status.baseRate )
                if baseRate != strongSelf.currentRate {
                    strongSelf.currentRate = baseRate
                    strongSelf.updateRateButton(baseRate)
                }
                
                if let displayData = displayData, case let .music(_, _, _, long, _) = displayData, long {
                    strongSelf.scrubberNode.enableFineScrubbing = true
                    rateButtonIsHidden = false
                } else {
                    strongSelf.scrubberNode.enableFineScrubbing = false
                    rateButtonIsHidden = true
                }
                
                let duration = value.status.duration.isFinite ? max(0, value.status.duration) : 0
                if duration != strongSelf.currentDuration && (itemUpdated || !duration.isZero) {
                    strongSelf.currentDuration = duration
                    strongSelf.requestLayout(transition: .immediate)
                }
                
                strongSelf.rateButton.isHidden = rateButtonIsHidden

                strongSelf.currentPosition = value.status.timestamp
                let rate: Double
                if case .playing = value.status.status { rate = value.status.baseRate } else { rate = 0 }
                strongSelf.ayuTrackClock = rate > 0 && value.status.generationTimestamp > 0 ? (value.status.generationTimestamp, rate) : nil
                strongSelf.ayuClock = (value.status.timestamp, value.status.generationTimestamp, rate)
                strongSelf.ayuClockChanged?(value.status.timestamp, value.status.generationTimestamp, rate)

                if let displayData = displayData, case let .music(title, performer, _, _, _) = displayData {
                    let durationKey = value.status.duration.isFinite && value.status.duration > 0.0 && value.status.duration < Double(Int32.max) ? Int(value.status.duration.rounded()) : 0
                    var resource: EngineMediaResource?
                    if let source = value.item.playbackData?.source, case let .telegramFile(fileReference, _, _) = source {
                        resource = EngineMediaResource(fileReference.media.resource)
                    }
                    let resourceId = resource?.id.stringRepresentation ?? String(describing: value.item.stableId)
                    let keyParts = [title ?? "", performer ?? "", String(durationKey), resourceId]
                    let trackKey = (try? JSONEncoder().encode(keyParts)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if itemUpdated || trackKey != strongSelf.currentTrackKey {
                        strongSelf.currentTrackKey = trackKey
                        if itemUpdated || strongSelf.ayuResourceId != resourceId {
                            strongSelf.ayuResourceId = resourceId
                            let tools = AyuTrackTools(key: "\(strongSelf.account.id).\(resourceId)", russian: strongSelf.presentationData.strings.baseLanguageCode.hasPrefix("ru"))
                            tools.changed = { [weak self] in self?.updateAyuPlayer() }
                            strongSelf.ayuTools = tools
                            tools.ayuAccount = String(describing: strongSelf.account.id)
                            strongSelf.currentAlbumArtInitialized = false
                        }
                        strongSelf.qualityAsset?.cancelLoading()
                        strongSelf.qualityAsset = nil
                        strongSelf.qualityRate = nil
                        strongSelf.qualityPath = nil
                        strongSelf.qualityFile = nil
                        if let source = value.item.playbackData?.source, case let .telegramFile(reference, _, _) = source {
                            strongSelf.qualityFile = reference.media
                        }
                        strongSelf.updateQuality()
                        strongSelf.lyricsResourceDisposable.set(nil)
                        strongSelf.lyricsNode.setTrack(title: title, performer: performer, duration: value.status.duration, trackId: resourceId)
                        if let resource {
                            // Observe caching only: this does not fetch the audio resource.
                            strongSelf.lyricsResourceDisposable.set((strongSelf.engine.resources.data(resource: resource)
                            |> filter { $0.isComplete }
                            |> take(1)
                            |> deliverOnMainQueue).start(next: { [weak self] data in
                                guard let self, self.currentTrackKey == trackKey else { return }
                                self.lyricsNode.updateCachedFilePath(data.path, trackId: resourceId)
                                self.qualityPath = data.path
                                self.updateQuality()
                            }))
                        }
                    }
                } else if strongSelf.currentTrackKey != nil {
                    strongSelf.lyricsResourceDisposable.set(nil)
                    strongSelf.currentTrackKey = nil
                    strongSelf.lyricsNode.setTrack(title: nil, performer: nil)
                }
                strongSelf.lyricsNode.updateStatus(value.status)
            } else {
                strongSelf.playPauseButton.isEnabled = false
                strongSelf.backwardButton.isEnabled = false
                strongSelf.forwardButton.isEnabled = false
                strongSelf.rateButton.isHidden = true
                strongSelf.lyricsNode.updateStatus(nil)
                strongSelf.currentTrackKey = nil
                strongSelf.lyricsResourceDisposable.set(nil)
                strongSelf.lyricsNode.setTrack(title: nil, performer: nil)
                displayData = nil
            }
            
            if strongSelf.displayData != displayData || itemUpdated || !strongSelf.currentAlbumArtInitialized {
                strongSelf.displayData = displayData
                          
                if let (_, valueOrLoading, _) = value, case let .state(value) = valueOrLoading, let source = value.item.playbackData?.source {
                    switch source {
                        case let .telegramFile(fileReference, _, _):
                            strongSelf.currentFileReference = fileReference
                            if let size = fileReference.media.size {
                                strongSelf.scrubberNode.bufferingStatus = strongSelf.engine.resources.resourceRangesStatus(resource: EngineMediaResource(fileReference.media.resource))
                                |> map { ranges -> (RangeSet<Int64>, Int64) in
                                    return (ranges, size)
                                }
                            } else {
                                strongSelf.scrubberNode.bufferingStatus = nil
                            }
                    }
                } else {
                    strongSelf.currentFileReference = nil
                    strongSelf.scrubberNode.bufferingStatus = nil
                }
                strongSelf.updateLabels(transition: .immediate)
            }
            
            if let (_, valueOrLoading, _) = value, case let .state(value) = valueOrLoading, let source = value.item.playbackData?.source {
                switch source {
                case let .telegramFile(_, isCopyProtected, isViewOnce):
                    let message = (value.item as? MessageMediaPlaylistItem)?.message
                    strongSelf.ayuTools?.canExport = !isCopyProtected && !forceCopyProtected && !isViewOnce && message?.paidContent == nil && message?.minAutoremoveOrClearTimeout == nil && message?.id.peerId.namespace != Namespaces.Peer.SecretChat
                    strongSelf.shareNode.isHidden = isCopyProtected || forceCopyProtected
                }
            }
            
            if strongSelf.currentTrackKey == nil, strongSelf.ayuTools != nil {
                strongSelf.ayuTools = nil
                strongSelf.ayuResourceId = nil
                strongSelf.updateAyuPlayer()
            }
            if strongSelf.currentTrackKey == nil, strongSelf.qualityFile != nil {
                strongSelf.qualityFile = nil
                strongSelf.updateQuality()
            }
            if itemUpdated {
                strongSelf.requestLayout?(.animated(duration: 0.2, curve: .easeInOut))
            }
        })
                
        self.chapterDisposable = combineLatest(queue: Queue.mainQueue(), mappedStatus, self.chaptersPromise.get())
        .startStrict(next: { [weak self] status, chapters in
            if let strongSelf = self, status.duration > 1.0, chapters.count > 0 {
                let previousChapter = strongSelf.currentChapter
                var currentChapter: MediaPlayerScrubbingChapter?
                for chapter in chapters {
                    if chapter.start > status.timestamp {
                        break
                    } else {
                        currentChapter = chapter
                    }
                }
                
                if let chapter = currentChapter, chapter != previousChapter {
                    strongSelf.currentChapter = chapter
                    
                    if strongSelf.scrubberNode.isScrubbing {
                        strongSelf.hapticFeedback.impact(.light)
                    }
                    
                    if let previousChapter = previousChapter, !strongSelf.infoNode.alpha.isZero {
                        if let snapshotView = strongSelf.infoNode.view.snapshotView(afterScreenUpdates: false) {
                            snapshotView.frame = strongSelf.infoNode.frame
                            strongSelf.infoNode.view.superview?.addSubview(snapshotView)
                            
                            let offset: CGFloat = 30.0
                            let snapshotTargetPosition: CGPoint
                            let nodeStartPosition: CGPoint
                            if previousChapter.start < chapter.start {
                                snapshotTargetPosition = CGPoint(x: -offset, y: 0.0)
                                nodeStartPosition = CGPoint(x: offset, y: 0.0)
                            } else {
                                snapshotTargetPosition = CGPoint(x: offset, y: 0.0)
                                nodeStartPosition = CGPoint(x: -offset, y: 0.0)
                            }
                            snapshotView.layer.animatePosition(from: CGPoint(), to: snapshotTargetPosition, duration: 0.2, removeOnCompletion: false, additive: true)
                            snapshotView.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak snapshotView] _ in
                                snapshotView?.removeFromSuperview()
                            })
                            strongSelf.infoNode.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.2)
                            strongSelf.infoNode.layer.animatePosition(from: nodeStartPosition, to: CGPoint(), duration: 0.2, additive: true)
                        }
                    }
                    strongSelf.infoNode.attributedText = NSAttributedString(string: chapter.title, font: Font.regular(13.0), textColor: strongSelf.presentationData.theme.list.itemSecondaryTextColor)
                    strongSelf.requestLayout(transition: .immediate)
                }
            }
        })
        
        self.scrubberNode.seek = { [weak self] value in
            self?.control?(.seek(value))
        }
        
        self.shareNode.addTarget(self, action: #selector(self.sharePressed), forControlEvents: .touchUpInside)
        self.orderButton.addTarget(self, action: #selector(self.orderPressed), forControlEvents: .touchUpInside)
        self.loopingButton.addTarget(self, action: #selector(self.loopingPressed), forControlEvents: .touchUpInside)
        self.backwardButton.addTarget(self, action: #selector(self.backwardPressed), forControlEvents: .touchUpInside)
        self.forwardButton.addTarget(self, action: #selector(self.forwardPressed), forControlEvents: .touchUpInside)
        self.playPauseButton.addTarget(self, action: #selector(self.playPausePressed), forControlEvents: .touchUpInside)
        self.rateButton.addTarget(self, action: #selector(self.rateButtonPressed), forControlEvents: .touchUpInside)
        self.lyricsButton.addTarget(self, action: #selector(self.lyricsButtonPressed), forControlEvents: .touchUpInside)
        self.artistButton.addTarget(self, action: #selector(self.artistPressed), forControlEvents: .touchUpInside)
        
        self.artistButton.highligthedChanged = { [weak self] highlighted in
            if let strongSelf = self {
                if highlighted {
                    strongSelf.descriptionNode.layer.removeAnimation(forKey: "opacity")
                    strongSelf.descriptionNode.alpha = 0.4
                } else {
                    strongSelf.descriptionNode.alpha = 1.0
                    strongSelf.descriptionNode.layer.animateAlpha(from: 0.4, to: 1.0, duration: 0.2)
                }
            }
        }
        
        self.rateButton.contextAction = { [weak self] sourceNode, gesture in
            self?.openRateMenu(sourceNode: sourceNode, gesture: gesture)
        }
        
        self.playPauseButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.backwardButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.forwardButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
    }
    
    deinit {
        self.qualityAsset?.cancelLoading()
        self.statusDisposable?.dispose()
        self.chapterDisposable?.dispose()
        self.lyricsResourceDisposable.dispose()
    }
    
    override func didLoad() {
        super.didLoad()
        self.view.addSubview(self.qualityLabel)
        self.layer.insertSublayer(self.ayuAppearance.gradient, above: self.backgroundNode.layer)
        self.layer.addSublayer(self.ayuAppearance.meter)
        self.albumArtNode.imageUpdated = { [weak self] _ in self?.updateAyuPlayer() }
        self.ayuCoverNode.imageUpdated = { [weak self] image in self?.ayuArtworkChanged?(image ?? self?.ayuFullCover) }
        let actions = UILongPressGestureRecognizer(target: self, action: #selector(self.ayuTrackActions(_:)))
        actions.cancelsTouchesInView = false
        self.albumArtNode.view.addGestureRecognizer(actions)
        self.updateAyuPlayer()
        
        let coverTap = UITapGestureRecognizer(target: self, action: #selector(self.albumArtTap(_:)))
        coverTap.require(toFail: actions)
        self.albumArtNode.view.addGestureRecognizer(coverTap)
        
        let backwardLongPressGestureRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(self.seekBackwardLongPress(_:)))
        backwardLongPressGestureRecognizer.minimumPressDuration = 0.3
        self.backwardButton.view.addGestureRecognizer(backwardLongPressGestureRecognizer)
        
        let forwardLongPressGestureRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(self.seekForwardLongPress(_:)))
        forwardLongPressGestureRecognizer.minimumPressDuration = 0.3
        self.forwardButton.view.addGestureRecognizer(forwardLongPressGestureRecognizer)
    }
    
    private var wasPlaying = false
    @objc private func seekBackwardLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
        switch gestureRecognizer.state {
            case .began:
                self.wasPlaying = !(self.currentIsPaused ?? true)
                self.backwardButton.isPressing = true
                self.previousRate = self.currentRate
                self.control?(.playback(.pause))
                
                var time: Double = 0.0
                let seekTimer = SwiftSignalKit.Timer(timeout: 0.1, repeat: true, completion: { [weak self] in
                    if let strongSelf = self {
                        var delta: Double = 0.8
                        if time >= 4.0 {
                            delta = 3.2
                        } else if time >= 2.0 {
                            delta = 1.6
                        }
                        time += 0.1
                        
                        let newPosition = strongSelf.currentPosition - delta
                        strongSelf.currentPosition = newPosition
                        strongSelf.control?(.seek(newPosition))
                    }
                }, queue: Queue.mainQueue())
                self.seekTimer = seekTimer
                seekTimer.start()
            case .ended, .cancelled:
                self.backwardButton.isPressing = false
                self.seekTimer?.invalidate()
                self.seekTimer = nil
                if self.wasPlaying {
                    self.control?(.playback(.play))
                }
                self.previousRate = nil
            default:
                break
        }
    }
    
    @objc private func seekForwardLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
        switch gestureRecognizer.state {
            case .began:
                self.wasPlaying = !(self.currentIsPaused ?? true)
                self.forwardButton.isPressing = true
                self.previousRate = self.currentRate
                self.seekRate = .x4
                self.control?(.playback(.play))
                self.control?(.setBaseRate(self.seekRate))
                let seekTimer = SwiftSignalKit.Timer(timeout: 2.0, repeat: true, completion: { [weak self] in
                    if let strongSelf = self {
                        if strongSelf.seekRate == .x4 {
                            strongSelf.seekRate = .x8
                        } else if strongSelf.seekRate == .x8 {
                            strongSelf.seekRate = .x16
                        }
                        strongSelf.control?(.setBaseRate(strongSelf.seekRate))
                        if strongSelf.seekRate == .x16 {
                            strongSelf.seekTimer?.invalidate()
                            strongSelf.seekTimer = nil
                        }
                    }
                }, queue: Queue.mainQueue())
                self.seekTimer = seekTimer
                seekTimer.start()
            case .ended, .cancelled:
                self.forwardButton.isPressing = false
                self.control?(.setBaseRate(self.previousRate ?? .x1))
                self.seekTimer?.invalidate()
                self.seekTimer = nil
                if !self.wasPlaying {
                    self.control?(.playback(.pause))
                }
                self.previousRate = nil
            default:
                break
        }
    }
    
    func updatePresentationData(_ presentationData: PresentationData) {
        guard self.presentationData.theme !== presentationData.theme else {
            return
        }
        self.presentationData = presentationData
        
        self.playPauseButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.backwardButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.forwardButton.circleColor = presentationData.theme.list.controlSecondaryColor.withAlphaComponent(0.35)
        self.updateAyuPlayer()
        
        self.backgroundNode.image = self.hasPlainBackground ? generatePlainBackground(theme: presentationData.theme) : generateBackground(theme: presentationData.theme)
        self.shareNode.setImage(generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Share"), color: presentationData.theme.list.itemPrimaryTextColor), for: [])
        self.lyricsButton.icon = generateTintedImage(image: UIImage(bundleImageName: "Chat List/Search/Music"), color: self.lyricsVisible ? presentationData.theme.list.itemAccentColor : presentationData.theme.list.itemPrimaryTextColor)
        self.lyricsNode.updateTheme(presentationData)
        self.scrubberNode.updateColors(backgroundColor: presentationData.theme.list.controlSecondaryColor.withMultipliedAlpha(0.5), foregroundColor: self.ayuAppearance.accent ?? presentationData.theme.list.itemPrimaryTextColor)
        self.leftDurationLabel.textColor = presentationData.theme.list.itemSecondaryTextColor
        self.qualityLabel.textColor = presentationData.theme.list.itemSecondaryTextColor
        self.rightDurationLabel.textColor = presentationData.theme.list.itemSecondaryTextColor
        self.backwardButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Previous"), color: presentationData.theme.list.itemPrimaryTextColor)
        self.forwardButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Next"), color: presentationData.theme.list.itemPrimaryTextColor)
        if let isPaused = self.currentIsPaused {
            self.updatePlayPauseButton(paused: isPaused, animated: false)
        }
        if let order = self.currentOrder {
            self.updateOrderButton(order)
        }
        if let looping = self.currentLooping {
            self.updateLoopButton(looping)
        }
        if let rate = self.currentRate {
            self.updateRateButton(rate)
        }
        self.separatorNode.backgroundColor = presentationData.theme.list.itemPlainSeparatorColor
        
        self.updateLabels(transition: .immediate)
    }
    
    private func updateLabels(transition: ContainedViewLayoutTransition) {
        guard let (width, leftInset, rightInset, _, _, _) = self.validLayout else {
            return
        }
        
        let sideInset: CGFloat = 20.0
        
        let infoLabelsLeftInset: CGFloat = 53.0
        let infoLabelsRightInset: CGFloat = 32.0
        
        let infoVerticalOrigin: CGFloat = 21.0
        
        let (titleString, descriptionString, hasArtist, caption) = stringsForDisplayData(self.displayData, presentationData: self.presentationData)
        
        if self.previousCaption?.string != caption?.string {
            self.previousCaption = caption
            let chapters = caption.flatMap { parseMediaPlayerChapters($0) } ?? []
            self.chaptersPromise.set(chapters)
            self.scrubberNode.updateContent(.standard(lineHeight: 7.0, lineCap: .round, scrubberHandle: .none, backgroundColor: self.presentationData.theme.list.controlSecondaryColor.withMultipliedAlpha(0.5), foregroundColor: self.ayuAppearance.accent ?? self.presentationData.theme.list.itemPrimaryTextColor, bufferingColor: self.presentationData.theme.list.itemPrimaryTextColor.withAlphaComponent(0.4), chapters: chapters))
        }
        
        self.artistButton.isUserInteractionEnabled = hasArtist
        
        let makeTitleLayout = TextNode.asyncLayout(self.titleNode)
        let (titleLayout, titleApply) = makeTitleLayout(TextNodeLayoutArguments(attributedString: titleString, backgroundColor: nil, maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: width - sideInset * 2.0 - leftInset - rightInset - infoLabelsLeftInset - infoLabelsRightInset, height: CGFloat.greatestFiniteMagnitude), alignment: .left, lineSpacing: 0.0, cutout: nil, insets: UIEdgeInsets()))
        
        let titleSize = self.title.update(
            transition: .immediate,
            component: AnyComponent(
                MarqueeComponent(attributedText: titleString ?? NSAttributedString())
            ),
            environment: {},
            containerSize: CGSize(width: width - sideInset * 2.0 - leftInset - rightInset - infoLabelsLeftInset - infoLabelsRightInset, height: CGFloat.greatestFiniteMagnitude)
        )
        if let titleView = self.title.view {
            if titleView.superview == nil {
                self.view.addSubview(titleView)
            }
            transition.updateFrame(view: titleView, frame: CGRect(origin: CGPoint(x: self.isExpanded ? floor((width - titleSize.width) / 2.0) : (leftInset + sideInset + infoLabelsLeftInset), y: infoVerticalOrigin), size: titleSize))
        }
        
        let makeDescriptionLayout = TextNode.asyncLayout(self.descriptionNode)
        let (descriptionLayout, descriptionApply) = makeDescriptionLayout(TextNodeLayoutArguments(attributedString: descriptionString, backgroundColor: nil, maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: width - sideInset * 2.0 - leftInset - rightInset - infoLabelsLeftInset - infoLabelsRightInset, height: CGFloat.greatestFiniteMagnitude), alignment: .left, lineSpacing: 0.0, cutout: nil, insets: UIEdgeInsets()))
        
        transition.updateFrame(node: self.titleNode, frame: CGRect(origin: CGPoint(x: self.isExpanded ? floor((width - titleLayout.size.width) / 2.0) : (leftInset + sideInset + infoLabelsLeftInset), y: infoVerticalOrigin + 1.0), size: titleLayout.size))
        let _ = titleApply()
        
        let descriptionFrame = CGRect(origin: CGPoint(x: self.isExpanded ? floor((width - descriptionLayout.size.width) / 2.0) : (leftInset + sideInset + infoLabelsLeftInset), y: infoVerticalOrigin + 24.0), size: descriptionLayout.size)
        transition.updateFrame(node: self.descriptionNode, frame: descriptionFrame)
        let _ = descriptionApply()
        
        self.artistButton.frame = descriptionFrame.insetBy(dx: -8.0, dy: -8.0)
        
        var albumArt: SharedMediaPlaybackAlbumArt?
        if let displayData = self.displayData {
            switch displayData {
                case let .music(_, _, value, _, _):
                    albumArt = value
                default:
                    break
            }
        }
        if self.currentAlbumArt != albumArt || !self.currentAlbumArtInitialized {
            self.currentAlbumArtInitialized = true
            self.currentAlbumArt = albumArt
            self.ayuLoadingCover = false
            self.ayuCoverNode.reset()
            self.albumArtNode.reset()
            self.albumArtNode.setSignal(playerAlbumArt(engine: self.engine, fileReference: self.currentFileReference, albumArt: albumArt, thumbnail: true))
            self.updateAyuPlayer()
            self.requestAlbumArtDisplay?(nil)
        }
    }
    
    private func updatePlayPauseButton(paused: Bool, animated: Bool) {
        self.playPauseIconNode.customColor = self.presentationData.theme.list.itemPrimaryTextColor
        if paused {
            self.playPauseIconNode.enqueueState(.play, animated: animated)
        } else {
            self.playPauseIconNode.enqueueState(.pause, animated: animated)
        }
    }
    
    private func updateOrderButton(_ order: MusicPlaybackSettingsOrder) {
        let accent = self.ayuAppearance.accent ?? self.presentationData.theme.list.itemAccentColor
        switch order {
            case .regular:
                self.orderButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/OrderReverse"), color: self.presentationData.theme.list.itemSecondaryTextColor)
            case .reversed:
                self.orderButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/OrderReverse"), color: accent)
            case .random:
                self.orderButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/OrderRandom"), color: accent)
        }
    }
    
    private func updateLoopButton(_ looping: MusicPlaybackSettingsLooping) {
        let accent = self.ayuAppearance.accent ?? self.presentationData.theme.list.itemAccentColor
        let baseColor = self.presentationData.theme.list.itemSecondaryTextColor
        switch looping {
            case .none:
                self.loopingButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Repeat"), color: baseColor)
            case .item:
                self.loopingButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/RepeatOne"), color: accent)
            case .all:
                self.loopingButton.icon = generateTintedImage(image: UIImage(bundleImageName: "GlobalMusicPlayer/Repeat"), color: accent)
        }
    }
    
    private func updateRateButton(_ playbackBaseRate: AudioPlaybackRate) {
        let rate = self.previousRate ?? playbackBaseRate
        
        self.rateButton.setContent(.image(optionsRateImage(rate: rate.stringValue.uppercased(), color: self.presentationData.theme.list.itemSecondaryTextColor)))
    }
    
    static let basePanelHeight: CGFloat = 190.0
    
    static func heightForLayout(width: CGFloat, leftInset: CGFloat, rightInset: CGFloat, bottomInset: CGFloat, maxHeight: CGFloat, isExpanded: Bool, savedMusic: Bool?, lyricsHeight: CGFloat = 0.0) -> CGFloat {
        var panelHeight: CGFloat = OverlayAudioPlayerControlsNode.basePanelHeight
        if isExpanded {
            let sideInset: CGFloat = 20.0
            panelHeight += width - leftInset - rightInset - sideInset * 2.0 + 24.0
        }
        panelHeight += lyricsHeight
        var height = min(panelHeight, maxHeight)
        if let _ = savedMusic {
            height += 52.0
            let buttonInsets = ContainerViewLayout.concentricInsets(bottomInset: bottomInset, innerDiameter: 52.0, sideInset: 30.0)
            height += buttonInsets.bottom
        } else {
            height += 8.0
        }
        return height
    }
    
    func requestLayout(transition: ContainedViewLayoutTransition) {
        guard let layout = self.validLayout else {
            return
        }
        let _ = self.updateLayout(width: layout.width, leftInset: layout.leftInset, rightInset: layout.rightInset, bottomInset: layout.bottomInset, maxHeight: layout.maxHeight, savedMusic: layout.savedMusic, transition: transition)
    }
    
    func updateLayout(width: CGFloat, leftInset: CGFloat, rightInset: CGFloat, bottomInset: CGFloat, maxHeight: CGFloat, savedMusic: Bool?, transition: ContainedViewLayoutTransition) -> CGFloat {
        let previousWidth = self.validLayout?.width
        self.validLayout = (width, leftInset, rightInset, bottomInset, maxHeight, savedMusic)
    
        var transition = transition
        if !self.hasCompletedLayout || previousWidth == nil || previousWidth?.isZero == true {
            transition = .immediate
        }

        var isMusic = false
        if let displayData = self.displayData, case .music = displayData {
            isMusic = true
        }
        self.lyricsEnabled = SGSimpleSettings.shared.lyricsInPlayer || OverlayAudioPlayerLyricsNode.pluginEnabled
        if !self.lyricsEnabled || !isMusic {
            self.lyricsVisible = false
        }
        let controlsHeight = Self.heightForLayout(width: width, leftInset: leftInset, rightInset: rightInset, bottomInset: bottomInset, maxHeight: maxHeight, isExpanded: self.isExpanded, savedMusic: savedMusic)
        let availableHeight = maxHeight - controlsHeight
        let lyricsDisplayed = self.lyricsVisible && availableHeight >= 44.0
        let lyricsHeight: CGFloat = lyricsDisplayed ? min(220.0, availableHeight) : 0.0

        let finalPanelHeight = OverlayAudioPlayerControlsNode.heightForLayout(width: width, leftInset: leftInset, rightInset: rightInset, bottomInset: bottomInset, maxHeight: maxHeight, isExpanded: self.isExpanded, savedMusic: savedMusic, lyricsHeight: lyricsHeight)
        let panelHeight = OverlayAudioPlayerControlsNode.heightForLayout(width: width, leftInset: leftInset, rightInset: rightInset, bottomInset: bottomInset, maxHeight: maxHeight, isExpanded: self.isExpanded, savedMusic: nil, lyricsHeight: lyricsHeight)
        
        transition.updateFrame(node: self.separatorNode, frame: CGRect(origin: CGPoint(x: 0.0, y: panelHeight), size: CGSize(width: width, height: UIScreenPixel)))
                
        let sideInset: CGFloat = 16.0
        let sideButtonsInset: CGFloat = sideInset + 60.0
        
        let infoVerticalOrigin: CGFloat = 21.0
        
        self.updateLabels(transition: transition)
        
        transition.updateFrame(node: self.shareNode, frame: CGRect(origin: CGPoint(x: width - rightInset - sideInset - 34.0, y: infoVerticalOrigin), size: CGSize(width: 42.0, height: 42.0)))
        
        let albumArtSize = CGSize(width: 46.0, height: 46.0)
        let makeAlbumArtLayout = self.albumArtNode.asyncLayout()
        let applyAlbumArt = makeAlbumArtLayout(TransformImageArguments(corners: ImageCorners(radius: 10.0), imageSize: albumArtSize, boundingSize: albumArtSize, intrinsicInsets: UIEdgeInsets()))
        applyAlbumArt()
        let albumArtFrame = CGRect(origin: CGPoint(x: leftInset + sideInset, y: infoVerticalOrigin - 3.0), size: albumArtSize)
        transition.updateFrame(node: self.albumArtNode, frame: albumArtFrame)
        
        let scrubberVerticalOrigin: CGFloat = infoVerticalOrigin + 58.0
        let scrubberInset: CGFloat = 9.0
        
        // The scrubber, the info label and the centre buttons keep to the band between the side insets (iPhone Duo's
        // side strip), like the duration labels and the side buttons.
        transition.updateFrame(node: self.scrubberNode, frame: CGRect(origin: CGPoint(x: leftInset + sideInset + scrubberInset, y: scrubberVerticalOrigin - 8.0), size: CGSize(width: width - leftInset - rightInset - (sideInset + scrubberInset) * 2.0, height: 10.0 + 8.0 * 2.0)))
        
        let leftLabelVerticalOffset: CGFloat = self.leftDurationLabelPushed ? 6.0 : 0.0
        transition.updateFrame(node: self.leftDurationLabel, frame: CGRect(origin: CGPoint(x: leftInset + sideInset + scrubberInset, y: scrubberVerticalOrigin + 19.0 + leftLabelVerticalOffset), size: CGSize(width: 100.0, height: 20.0)))
        
        let rightLabelVerticalOffset: CGFloat = self.rightDurationLabelPushed ? 6.0 : 0.0
        transition.updateFrame(node: self.rightDurationLabel, frame: CGRect(origin: CGPoint(x: width - sideInset - rightInset - 100.0 - scrubberInset, y: scrubberVerticalOrigin + 19.0 + rightLabelVerticalOffset), size: CGSize(width: 100.0, height: 20.0)))
        
        let infoLabelVerticalOffset: CGFloat = self.infoNodePushed ? 6.0 : 0.0
                
        let infoSize = self.infoNode.measure(CGSize(width: width - leftInset - rightInset - 60.0 * 2.0 - 100.0, height: 100.0))
        self.infoNode.bounds = CGRect(origin: CGPoint(), size: infoSize)
        transition.updatePosition(node: self.infoNode, position: CGPoint(x: leftInset + (width - leftInset - rightInset) / 2.0, y: scrubberVerticalOrigin + 14.0 + infoLabelVerticalOffset + infoSize.height / 2.0))
        
        
        let rateRightOffset = timestampLabelWidthForDuration(self.currentDuration)
        let qualityLeft = leftInset + sideInset + scrubberInset + rateRightOffset + 4.0
        let qualityRight = width - sideInset - rightInset - rateRightOffset - 76.0
        self.qualityLabel.frame = CGRect(x: qualityLeft, y: scrubberVerticalOrigin + (infoSize.height > 0 ? 31 : 19), width: max(0, qualityRight - qualityLeft), height: 16)
        transition.updateFrame(node: self.rateButton, frame: CGRect(origin: CGPoint(x: width - sideInset - rightInset - rateRightOffset - 38.0, y: scrubberVerticalOrigin + 10.0 + rightLabelVerticalOffset - 6.0 + UIScreenPixel), size: CGSize(width: 24.0, height: 44.0)))
        self.lyricsButton.isHidden = !isMusic || !self.lyricsEnabled || availableHeight < 44.0
        self.lyricsButton.icon = generateTintedImage(image: UIImage(bundleImageName: "Chat List/Search/Music"), color: self.lyricsVisible ? self.presentationData.theme.list.itemAccentColor : self.presentationData.theme.list.itemPrimaryTextColor)
        transition.updateFrame(node: self.lyricsButton, frame: CGRect(origin: CGPoint(x: width - sideInset - rightInset - rateRightOffset - 38.0 - 32.0, y: scrubberVerticalOrigin + 10.0 + rightLabelVerticalOffset - 6.0 + UIScreenPixel), size: CGSize(width: 24.0, height: 44.0)))
        
        transition.updateFrame(node: self.backgroundNode, frame: CGRect(origin: CGPoint(x: 0.0, y: -8.0), size: CGSize(width: width, height: finalPanelHeight + 8.0)))
        self.ayuAppearance.layout(width: width, height: finalPanelHeight, left: leftInset + sideInset, right: rightInset + sideInset)
        
        let buttonSize = CGSize(width: 64.0, height: 64.0)
        let buttonsWidth = min(width - leftInset - rightInset - sideButtonsInset * 2.0, 320.0)
        let buttonsRect = CGRect(origin: CGPoint(x: leftInset + floor((width - leftInset - rightInset - buttonsWidth) / 2.0), y: scrubberVerticalOrigin + 34.0), size: CGSize(width: buttonsWidth, height: buttonSize.height))
        
        transition.updateFrame(node: self.orderButton, frame: CGRect(origin: CGPoint(x: leftInset + sideInset - 12.0, y: buttonsRect.minY), size: buttonSize))
        transition.updateFrame(node: self.loopingButton, frame: CGRect(origin: CGPoint(x: width - rightInset - sideInset - buttonSize.width + 12.0, y: buttonsRect.minY), size: buttonSize))
        
        transition.updateFrame(node: self.backwardButton, frame: CGRect(origin: buttonsRect.origin, size: buttonSize))
        transition.updateFrame(node: self.forwardButton, frame: CGRect(origin: CGPoint(x: buttonsRect.maxX - buttonSize.width, y: buttonsRect.minY), size: buttonSize))
        
        let playPauseFrame = CGRect(origin: CGPoint(x: buttonsRect.minX + floor((buttonsRect.width - buttonSize.width) / 2.0), y: buttonsRect.minY), size: buttonSize)
        transition.updateFrame(node: self.playPauseButton, frame: playPauseFrame)
        transition.updateFrame(node: self.playPauseIconNode, frame: CGRect(origin: CGPoint(x: -6.0, y: -6.0), size: CGSize(width: 76.0, height: 76.0)))

        let lyricsFrame = CGRect(origin: CGPoint(x: leftInset, y: buttonsRect.maxY), size: CGSize(width: width - leftInset - rightInset, height: lyricsHeight))
        transition.updateFrame(node: self.lyricsNode, frame: lyricsFrame)
        self.lyricsNode.isHidden = !lyricsDisplayed
        self.lyricsNode.setDisplayed(lyricsDisplayed)
        if lyricsDisplayed {
            self.lyricsNode.updateLayout(size: lyricsFrame.size, transition: transition)
        }
                                 
        if let savedMusic {
            var profileAudioTransition = transition
            if self.profileAudio == nil {
                profileAudioTransition = .immediate
            }
            let profileAudio: ComponentView<Empty> = self.profileAudio ?? {
                let componentView = ComponentView<Empty>()
                self.profileAudio = componentView
                return componentView
            }()
                        
            let profileAudioButtonContent: AnyComponentWithIdentity<Empty>
            var buttonBackgroundColor = self.presentationData.theme.list.itemCheckColors.fillColor
            if savedMusic {
                profileAudioButtonContent =  AnyComponentWithIdentity(id: "removeFromProfile", component: AnyComponent(
                    MultilineTextComponent(text: .plain(NSAttributedString(string: self.presentationData.strings.MediaPlayer_SavedMusic_RemoveFromProfileShort, font: Font.semibold(17.0), textColor: self.presentationData.theme.list.itemPrimaryTextColor)))
                ))
                buttonBackgroundColor = self.presentationData.theme.list.controlSecondaryColor.withMultipliedAlpha(0.5)
            } else {
                profileAudioButtonContent = AnyComponentWithIdentity(id: "addToProfile", component: AnyComponent(
                    HStack([
                        AnyComponentWithIdentity(id: "icon", component: AnyComponent(
                            BundleIconComponent(name: "Peer Info/SaveMusic", tintColor: self.presentationData.theme.list.itemCheckColors.foregroundColor)
                        )),
                        AnyComponentWithIdentity(id: "label", component: AnyComponent(
                            MultilineTextComponent(text: .plain(NSAttributedString(string: self.presentationData.strings.MediaPlayer_SavedMusic_AddToProfile, font: Font.semibold(17.0), textColor: self.presentationData.theme.list.itemCheckColors.foregroundColor)))
                        ))
                    ], spacing: 8.0)
                ))
            }
            
            let buttonInsets = ContainerViewLayout.concentricInsets(bottomInset: bottomInset, innerDiameter: 52.0, sideInset: 30.0)
            let profileAudioSize = profileAudio.update(
                transition: ComponentTransition(profileAudioTransition),
                component: AnyComponent(ButtonComponent(
                    background: ButtonComponent.Background(
                        style: .glass,
                        color: buttonBackgroundColor,
                        foreground: self.presentationData.theme.list.itemCheckColors.foregroundColor,
                        pressedColor: buttonBackgroundColor
                    ),
                    content: profileAudioButtonContent,
                    action: { [weak self] in
                        guard let self, let file = self.currentFileReference else {
                            return
                        }
                        if savedMusic {
                            self.requestRemoveFromProfile?(file)
                        } else {
                            self.requestSaveToProfile?(file)
                        }
                    }
                )),
                environment: {},
                containerSize: CGSize(width: width - leftInset - rightInset - buttonInsets.left - buttonInsets.right, height: 52.0)
            )
            let profileAudioOrigin: CGFloat = finalPanelHeight - profileAudioSize.height - buttonInsets.bottom
            // In the band between the side insets (the bottom-edge insets beside iPhone Duo's strip: clear of a bottom corner block).
            let profileAudioFrame = CGRect(origin: CGPoint(x: leftInset + floor((width - leftInset - rightInset - profileAudioSize.width) / 2.0), y: profileAudioOrigin), size: profileAudioSize)
            if let profileAudioView = profileAudio.view {
                if profileAudioView.superview == nil {
                    self.view.addSubview(profileAudioView)
                }
                profileAudioTransition.updateFrame(view: profileAudioView, frame: profileAudioFrame)
            }
        } else if let profileAudio = self.profileAudio {
            self.profileAudio = nil
            if let profileAudioView = profileAudio.view {
                profileAudioView.removeFromSuperview()
            }
        }
        
        self.hasCompletedLayout = true
        return finalPanelHeight
    }
    
    func collapse() {
        if self.isExpanded {
            self.isExpanded = false
            self.updateIsExpanded?()
        }
    }
    
    @objc func collapsePressed() {
        self.requestCollapse?()
    }
    
    @objc func sharePressed() {
        if let itemId = self.currentItemId as? PeerMessagesMediaPlaylistItemId {
            if itemId.messageId.namespace == Namespaces.Message.Cloud {
                let _ = (self.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: itemId.messageId))
                |> deliverOnMainQueue).startStandalone(next: { [weak self] message in
                    guard let message else {
                        return
                    }
                    self?.requestShare?(.messages([message._asMessage()]))
                })
            } else if let fileReference = self.currentFileReference {
                self.requestShare?(.media(fileReference.abstract, nil))
            }
        }
    }
    
    @objc func orderPressed() {
        if let order = self.currentOrder {
            let nextOrder: MusicPlaybackSettingsOrder
            switch order {
                case .regular:
                    nextOrder = .reversed
                case .reversed:
                    nextOrder = .random
                case .random:
                    nextOrder = .regular
            }
            let _ = updateMusicPlaybackSettingsInteractively(accountManager: self.accountManager, {
                return $0.withUpdatedOrder(nextOrder)
            }).startStandalone()
            self.control?(.setOrder(nextOrder))
        }
    }
    
    @objc func loopingPressed() {
        if let looping = self.currentLooping {
            let nextLooping: MusicPlaybackSettingsLooping
            switch looping {
                case .none:
                    nextLooping = .item
                case .item:
                    nextLooping = .all
                case .all:
                    nextLooping = .none
            }
            let _ = updateMusicPlaybackSettingsInteractively(accountManager: self.accountManager, {
                return $0.withUpdatedLooping(nextLooping)
            }).startStandalone()
            self.control?(.setLooping(nextLooping))
        }
    }
    
    @objc func backwardPressed() {
        self.control?(.previous)
    }
    
    @objc func forwardPressed() {
        self.control?(.next)
    }
    
    @objc func playPausePressed() {
        self.control?(.playback(.togglePlayPause))
    }
    
    @objc func rateButtonPressed() {
        var nextRate: AudioPlaybackRate
        if let rate = self.currentRate {
            switch rate {
            case .x0_5, .x2:
                nextRate = .x1
            case .x1:
                nextRate = .x1_5
            case .x1_5:
                nextRate = .x2
            default:
                if rate.doubleValue < 0.5 {
                    nextRate = .x0_5
                } else if rate.doubleValue < 1.0 {
                    nextRate = .x1
                } else if rate.doubleValue < 1.5 {
                    nextRate = .x1_5
                } else if rate.doubleValue < 2.0 {
                    nextRate = .x2
                } else {
                    nextRate = .x1
                }
            }
        } else {
            nextRate = .x1_5
        }
        self.control?(.setBaseRate(nextRate))
    }

    @objc func lyricsButtonPressed() {
        self.lyricsVisible = !self.lyricsVisible
        self.requestLayout?(.animated(duration: 0.25, curve: .easeInOut))
    }
    
    private func speedList(strings: PresentationStrings) -> [(String, String, AudioPlaybackRate)] {
        let speedList: [(String, String, AudioPlaybackRate)] = [
            ("0.5x", "0.5x", .x0_5),
            (strings.PlaybackSpeed_Normal, "1x", .x1),
            ("1.5x", "1.5x", .x1_5),
            ("2x", "2x", .x2)
        ]
        return speedList
    }
    
    private func contextMenuSpeedItems(scheduleTooltip: @escaping (MediaNavigationAccessoryPanel.ChangeType?) -> Void) -> Signal<ContextController.Items, NoError> {
        var presetItems: [ContextMenuItem] = []
                
        let previousRate = self.currentRate
        let previousValue = self.currentRate?.doubleValue ?? 1.0
        let sliderValuePromise = ValuePromise<Double?>(nil)
        let sliderItem: ContextMenuItem = .custom(SliderContextItem(minValue: 0.2, maxValue: 2.5, value: previousValue, valueChanged: { [weak self] newValue, finished in
            let newValue = normalizeValue(newValue)
            self?.control?(.setBaseRate(AudioPlaybackRate(newValue)))
            sliderValuePromise.set(newValue)
            if finished {
                scheduleTooltip(.sliderCommit(previousValue, newValue))
            }
        }), true)
 
        let theme = self.presentationData.theme
        for (text, _, rate) in self.speedList(strings: self.presentationData.strings) {
            let isSelected = self.currentRate == rate
            presetItems.append(.action(ContextMenuActionItem(text: text, icon: { _ in return nil }, iconSource: ContextMenuActionItemIconSource(size: CGSize(width: 24.0, height: 24.0), signal: sliderValuePromise.get()
            |> map { value in
                if isSelected && value == nil {
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Check"), color: theme.contextMenu.primaryColor)
                } else {
                    return UIImage()
                }
            }), action: { [weak self] _, f in
                scheduleTooltip(nil)
                f(.default)
                
                self?.control?(.setBaseRate(rate))
                if let previousRate, previousRate.isPreset {
                    self?.presentAudioRateTooltip(baseRate: rate, changeType: .preset)
                } else {
                    self?.presentAudioRateTooltip(baseRate: rate, changeType: .sliderCommit(previousValue, rate.doubleValue))
                }
            })))
        }

        return .single(ContextController.Items(content: .twoLists(presetItems, [sliderItem])))
    }
    
    private func openRateMenu(sourceNode: ASDisplayNode, gesture: ContextGesture?) {
        guard let controller = self.getParentController() else {
            return
        }
        var scheduledTooltip: MediaNavigationAccessoryPanel.ChangeType?
        let items = self.contextMenuSpeedItems(scheduleTooltip: { change in
            scheduledTooltip = change
        })
        
        let contextController = makeContextController(presentationData: self.presentationData, source: .reference(HeaderContextReferenceContentSource(controller: controller, sourceNode: self.rateButton.referenceNode, shouldBeDismissed: .single(false))), items: items, gesture: gesture)
        contextController.dismissed = { [weak self] in
            if let scheduledTooltip, let self, let rate = self.currentRate {
                self.presentAudioRateTooltip(baseRate: rate, changeType: scheduledTooltip)
            }
        }
        controller.presentInGlobalOverlay(contextController)
    }
    
    private func presentAudioRateTooltip(baseRate: AudioPlaybackRate, changeType: MediaNavigationAccessoryPanel.ChangeType) {
        guard let controller = self.getParentController() else {
            return
        }
        
        let presentationData = self.presentationData
        let text: String?
        let rate: CGFloat?
        if case let .sliderCommit(previousValue, newValue) = changeType {
            let value = String(format: "%0.1f", baseRate.doubleValue)
            if baseRate == .x1 {
                text = presentationData.strings.Conversation_AudioRateTooltipNormal
            } else {
                text = presentationData.strings.Conversation_AudioRateTooltipCustom(value).string
            }
            if newValue > previousValue {
                rate = .infinity
            } else if newValue < previousValue {
                rate = -.infinity
            } else {
                rate = nil
            }
        } else if baseRate == .x1 {
            text = presentationData.strings.Conversation_AudioRateTooltipNormal
            rate = 1.0
        } else if baseRate == .x1_5 {
            text = presentationData.strings.Conversation_AudioRateTooltip15X
            rate = 1.5
        } else if baseRate == .x2 {
            text = presentationData.strings.Conversation_AudioRateTooltipSpeedUp
            rate = 2.0
        } else {
            text = nil
            rate = nil
        }
        var showTooltip = true
        if case .sliderChange = changeType {
            showTooltip = false
        }
        if let rate, let text, showTooltip {
            controller.presentInGlobalOverlay(
                UndoOverlayController(
                    presentationData: presentationData,
                    content: .audioRate(
                        rate: rate,
                        text: text
                    ),
                    elevatedLayout: false,
                    animateInAsReplacement: false,
                    action: { action in
                        return true
                    }
                )
            )
        }
    }
    
    @objc func albumArtTap(_ recognizer: UITapGestureRecognizer) {
        if case .ended = recognizer.state {
            if self.ayuReopen?() == true { return }
            if let supernode = self.supernode {
                let bounds = supernode.bounds
                if bounds.width > bounds.height {
                    return
                }
            }
            if let currentFileReference = self.currentFileReference, let currentAlbumArt = self.currentAlbumArt {
                self.requestAlbumArtDisplay?((currentFileReference, currentAlbumArt))
            }
        }
    }
    
    @objc func artistPressed() {
        let (_, descriptionString, _, _) = stringsForDisplayData(self.displayData, presentationData: self.presentationData)
        if let artist = descriptionString?.string {
            self.requestSearchByArtist?(artist)
        }
    }
    
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        if result == self.view {
            return nil
        }
        return result
    }
}

private enum PlayPauseIconNodeState: Equatable {
    case play
    case pause
}

private final class PlayPauseIconNode: ManagedAnimationNode {
    private let duration: Double = 0.35
    private var iconState: PlayPauseIconNodeState = .pause
    
    init() {
        super.init(size: CGSize(width: 76.0, height: 76.0))
        
        self.trackTo(item: ManagedAnimationItem(source: .local("anim_playpause"), frames: .range(startFrame: 41, endFrame: 41), duration: 0.01))
    }
    
    func enqueueState(_ state: PlayPauseIconNodeState, animated: Bool) {
        guard self.iconState != state else {
            return
        }
        
        let previousState = self.iconState
        self.iconState = state
        
        switch previousState {
            case .pause:
                switch state {
                    case .play:
                        if animated {
                            self.trackTo(item: ManagedAnimationItem(source: .local("anim_playpause"), frames: .range(startFrame: 41, endFrame: 83), duration: self.duration))
                        } else {
                            self.trackTo(item: ManagedAnimationItem(source: .local("anim_playpause"), frames: .range(startFrame: 0, endFrame: 0), duration: 0.01))
                        }
                    case .pause:
                        break
                }
            case .play:
                switch state {
                    case .pause:
                        if animated {
                            self.trackTo(item: ManagedAnimationItem(source: .local("anim_playpause"), frames: .range(startFrame: 0, endFrame: 41), duration: self.duration))
                        } else {
                            self.trackTo(item: ManagedAnimationItem(source: .local("anim_playpause"), frames: .range(startFrame: 41, endFrame: 41), duration: 0.01))
                        }
                    case .play:
                        break
                }
        }
    }
}

private final class HeaderContextReferenceContentSource: ContextReferenceContentSource {
    private let controller: ViewController
    private let sourceNode: ContextReferenceContentNode

    var shouldBeDismissed: Signal<Bool, NoError>
    
    init(controller: ViewController, sourceNode: ContextReferenceContentNode, shouldBeDismissed: Signal<Bool, NoError>) {
        self.controller = controller
        self.sourceNode = sourceNode
        self.shouldBeDismissed = shouldBeDismissed
    }
    
    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceNode.view, contentAreaInScreenSpace: mainWindowScreenBounds)
    }
}
