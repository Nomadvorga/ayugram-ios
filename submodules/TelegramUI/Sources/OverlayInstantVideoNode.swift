import Foundation
import UIKit
import AVKit
import AsyncDisplayKit
import SwiftSignalKit
import Display
import TelegramCore
import TelegramPresentationData
import UniversalMediaPlayer
import TelegramUIPreferences
import TelegramAudio
import AccountContext

@available(iOS 15.0, *)
extension OverlayInstantVideoNode: AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { self.play() } else { self.pause() }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        return CMTimeRange(start: .zero, duration: CMTime(seconds: self.floatingStatus?.duration ?? 0, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        if case .playing = self.floatingStatus?.status { return false }
        return true
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {
        controller.invalidatePlaybackState()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion completionHandler: @escaping () -> Void) {
        if let status = self.floatingStatus { self.seek(max(0, min(status.duration, status.timestamp + interval.seconds))) }
        completionHandler()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        self.videoNode.setCanPlaybackWithoutHierarchy(true)
        self.videoNode.setNativePictureInPictureIsActive(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        self.videoNode.setNativePictureInPictureIsActive(false)
        self.videoNode.setCanPlaybackWithoutHierarchy(false)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        self.pictureInPictureControllerDidStopPictureInPicture(controller)
    }
}

final class OverlayInstantVideoNode: OverlayMediaItemNode {
    private let content: UniversalVideoContent
    private let videoNode: UniversalVideoNode
    private let decoration: OverlayInstantVideoDecoration
    
    private let close: () -> Void
    
    private var validLayoutSize: CGSize?
    var allowFloatingPlayback = false {
        didSet { if self.isNodeLoaded { self.updateFloatingPlayback() } }
    }
    private var floatingController: AVPictureInPictureController?
    private var floatingStatus: MediaPlayerStatus?
    private let floatingDisposable = MetaDisposable()

    deinit {
        self.floatingDisposable.dispose()
        self.floatingController?.stopPictureInPicture()
    }

    private func updateFloatingPlayback() {
        guard #available(iOS 15.0, *), self.allowFloatingPlayback, AVPictureInPictureController.isPictureInPictureSupported(),
              UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.floating_rounds"), let layer = self.videoNode.getVideoLayer() else {
            self.floatingController?.stopPictureInPicture()
            self.floatingController = nil
            self.floatingDisposable.set(nil)
            return
        }
        if self.floatingController == nil {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            self.floatingController = controller
            self.floatingDisposable.set((self.status |> deliverOnMainQueue).start(next: { [weak self] status in
                self?.floatingStatus = status
                self?.floatingController?.invalidatePlaybackState()
            }))
        }
    }

    func beginFloatingPlayback() -> Bool {
        self.updateFloatingPlayback()
        guard let controller = self.floatingController, controller.isPictureInPicturePossible || controller.isPictureInPictureActive else { return false }
        if !controller.isPictureInPictureActive { controller.startPictureInPicture() }
        return true
    }
    
    override var group: OverlayMediaItemNodeGroup? {
        return OverlayMediaItemNodeGroup(rawValue: 1)
    }
    
    override var isMinimizeable: Bool {
        return false
    }
    
    var canAttachContent: Bool = true {
        didSet {
            self.videoNode.canAttachContent = self.canAttachContent
        }
    }
    
    var status: Signal<MediaPlayerStatus?, NoError> {
        return self.videoNode.status
    }
    
    var playbackEnded: (() -> Void)?
    
    init(context: AccountContext, audioSession: ManagedAudioSession, manager: UniversalVideoManager, content: UniversalVideoContent, close: @escaping () -> Void) {
        self.close = close
        self.content = content
        var togglePlayPauseImpl: (() -> Void)?
        let decoration = OverlayInstantVideoDecoration(tapped: {
            togglePlayPauseImpl?()
        })
        self.videoNode = UniversalVideoNode(context: context, postbox: context.account.postbox, audioSession: audioSession, manager: manager, decoration: decoration, content: content, priority: .secondaryOverlay, snapshotContentWhenGone: true)
        self.decoration = decoration
        
        super.init()
        
        togglePlayPauseImpl = { [weak self] in
            self?.videoNode.togglePlayPause()
        }
        
        self.addSubnode(self.videoNode)
        self.videoNode.ownsContentNodeUpdated = { [weak self] value in
            if let strongSelf = self {
                let previous = strongSelf.hasAttachedContext
                strongSelf.hasAttachedContext = value
                strongSelf.updateFloatingPlayback()
                if previous != value {
                    strongSelf.hasAttachedContextUpdated?(value)
                }
            }
        }
        
        self.videoNode.playbackCompleted = { [weak self] in
            self?.playbackEnded?()
        }
        
        self.videoNode.canAttachContent = true
    }
    
    override func didLoad() {
        super.didLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(self.floatingSettingsChanged(_:)), name: Notification.Name("AyuPluginRuntimeChanged"), object: nil)
        self.updateFloatingPlayback()
    }

    @objc private func floatingSettingsChanged(_ notification: Notification) {
        self.updateFloatingPlayback()
    }
    
    override func layout() {
        self.updateLayout(self.bounds.size)
    }
    
    override func preferredSizeForOverlayDisplay(boundingSize: CGSize) -> CGSize {
        if UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.floating_rounds") {
            let limit = min(boundingSize.width, boundingSize.height)
            let percent = UserDefaults.standard.object(forKey: "ayu.plugin.runtime.floating_rounds.bubble_size_percent") as? Int ?? 100
            let side = min(max(0, limit - 16), (limit > 320 ? 150 : 120) * CGFloat(min(200, max(100, percent))) / 100)
            return CGSize(width: side, height: side)
        }
        if min(boundingSize.width, boundingSize.height) > 320.0 {
            return CGSize(width: 150.0, height: 150.0)
        } else {
            return CGSize(width: 120.0, height: 120.0)
        }
    }
    
    override func dismiss() {
        self.close()
    }
    
    override func updateLayout(_ size: CGSize) {
        if size != self.validLayoutSize {
            self.updateLayoutImpl(size)
        }
    }
    
    private func updateLayoutImpl(_ size: CGSize) {
        self.validLayoutSize = size
        
        self.videoNode.frame = CGRect(origin: CGPoint(), size: size)
        self.videoNode.updateLayout(size: size, transition: .immediate)
    }
    
    func play() {
        self.videoNode.play()
    }
    
    func playOnceWithSound(playAndRecord: Bool) {
        self.videoNode.playOnceWithSound(playAndRecord: playAndRecord)
    }
    
    func setSoundMuted(soundMuted: Bool) {
    }
    
    func continueWithOverridingAmbientMode(isAmbient: Bool) {
    }
    
    func pause() {
        self.videoNode.pause()
    }
    
    func togglePlayPause() {
        self.videoNode.togglePlayPause()
    }
    
    func seek(_ timestamp: Double) {
        self.videoNode.seek(timestamp)
    }
    
    func setSoundEnabled(_ soundEnabled: Bool) {
        if soundEnabled {
            self.videoNode.playOnceWithSound(playAndRecord: true)
        } else {
            self.videoNode.continuePlayingWithoutSound()
            self.videoNode.setBaseRate(1.0)
        }
    }
    
    func setBaseRate(_ baseRate: Double) {
        self.videoNode.setBaseRate(baseRate)
    }
    
    func setForceAudioToSpeaker(_ forceAudioToSpeaker: Bool) {
        self.videoNode.setForceAudioToSpeaker(forceAudioToSpeaker)
    }
}
