import UIKit
import AVFoundation
import SwiftSignalKit
import AccountContext
import UniversalMediaPlayer
import TelegramCore

final class AyuListMediaOverlay: NSObject {
    private let handle = UIButton(type: .system)
    private let player = UIButton(type: .system)
    private let particles = CAEmitterLayer()
    private var glyph = ""
    private var volume: NSKeyValueObservation?
    private var playback: Disposable?
    private var scroll: ((CGFloat) -> Void)?
    private weak var host: UIView?
    private weak var context: AccountContext?

    override init() {
        super.init()
        self.handle.setTitle("↕", for: .normal)
        self.handle.accessibilityLabel = "Прокрутка списка"
        self.handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(self.drag(_:))))
        self.player.addTarget(self, action: #selector(self.toggle), for: .touchUpInside)
        self.player.titleLabel?.lineBreakMode = .byTruncatingTail
        self.player.isHidden = true
        for button in [self.handle, self.player] {
            button.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.97)
            button.layer.cornerRadius = 18
            button.clipsToBounds = true
        }
    }

    deinit {
        self.volume?.invalidate()
        self.playback?.dispose()
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        self.scroll?(-gesture.translation(in: self.host).y * 5)
        gesture.setTranslation(.zero, in: self.host)
    }

    @objc private func toggle() {
        self.context?.sharedContext.mediaManager.playlistControl(.playback(.togglePlayPause), type: .music)
    }

    func update(host: UIView, context: AccountContext, size: CGSize, top: CGFloat, bottom: CGFloat, scroll: @escaping (CGFloat) -> Void) {
        self.host = host
        self.context = context
        self.scroll = scroll
        let defaults = UserDefaults.standard
        let prefix = "ayu.plugin.runtime."
        if defaults.bool(forKey: prefix + "wave") {
            self.handle.frame = CGRect(x: defaults.bool(forKey: prefix + "wave.left") ? 6 : size.width - 42, y: max(top, size.height * 0.52), width: 36, height: 58)
            host.addSubview(self.handle)
        } else { self.handle.removeFromSuperview() }
        if defaults.bool(forKey: prefix + "volume_scroll") {
            if self.volume == nil {
                self.volume = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
                    guard let old = change.oldValue, let new = change.newValue, new != old else { return }
                    DispatchQueue.main.async {
                        guard let self, let host = self.host, host.window?.isKeyWindow == true, host.window?.rootViewController?.presentedViewController == nil, UIApplication.shared.applicationState == .active, self.volume != nil, let hit = host.window?.hitTest(host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: host.window), with: nil), hit.isDescendant(of: host) else { return }
                        let step = CGFloat(min(800, max(40, defaults.integer(forKey: prefix + "volume_scroll.step"))))
                        self.scroll?(new > old ? step : -step)
                    }
                }
            }
        } else { self.volume?.invalidate(); self.volume = nil }
        if defaults.bool(forKey: prefix + "player_below") {
            self.player.frame = CGRect(x: 28, y: size.height - max(60, bottom) - 54, width: max(0, size.width - 56), height: 44)
            host.addSubview(self.player)
            if self.playback == nil {
                self.playback = (context.sharedContext.mediaManager.musicMediaPlayerState |> deliverOnMainQueue).start(next: { [weak self] value in
                    guard let self else { return }
                    guard let value, value.0.id == self.context?.account.id, case let .state(state) = value.1, case let .music(title, artist, _, _, _) = state.item.displayData else { self.player.isHidden = true; return }
                    let symbol: String
                    if case .playing = state.status.status { symbol = "Ⅱ" } else { symbol = "▶" }
                    self.player.setTitle("  " + symbol + "   " + [title, artist].compactMap { $0 }.joined(separator: " — ") + "  ", for: .normal)
                    self.player.isHidden = false
                })
            }
        } else { self.playback?.dispose(); self.playback = nil; self.player.removeFromSuperview(); self.player.isHidden = true }
        if defaults.bool(forKey: prefix + "AtmosFX"), !UIAccessibility.isReduceMotionEnabled {
            let glyph = String((defaults.string(forKey: prefix + "AtmosFX.emoji") ?? "❄️").prefix(1))
            if self.glyph != glyph || self.particles.emitterCells == nil {
                self.glyph = glyph
                let cell = CAEmitterCell()
                cell.contents = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28)).image { _ in (glyph as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 20)]) }.cgImage
                cell.birthRate = 4
                cell.scale = 0.3
                cell.lifetime = 3
                cell.velocity = 37
                cell.emissionLongitude = .pi / 2
                cell.emissionRange = 0.5
                cell.alphaSpeed = -0.34
                self.particles.emitterCells = [cell]
            }
            self.particles.emitterShape = .line
            self.particles.emitterPosition = CGPoint(x: size.width / 2, y: 0)
            self.particles.emitterSize = CGSize(width: size.width, height: 1)
            if self.particles.superlayer == nil { host.layer.addSublayer(self.particles) }
        } else { self.particles.removeFromSuperlayer() }
    }
}
