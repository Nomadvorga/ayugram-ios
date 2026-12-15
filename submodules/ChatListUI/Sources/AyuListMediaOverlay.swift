import UIKit
import AVFoundation
import SwiftSignalKit
import AccountContext
import UniversalMediaPlayer
import TelegramCore

final class AyuListMediaOverlay: NSObject {
    private let handle = UIButton(type: .system)
    private let player = UIButton(type: .system)
    private let fab = UIButton(type: .system)
    private let particles = CAEmitterLayer()
    private var glyph = ""
    private var volume: NSKeyValueObservation?
    private var playback: Disposable?
    private var scroll: ((CGFloat) -> Void)?
    private weak var host: UIView?
    private weak var context: AccountContext?

    override init() {
        super.init()
        self.fab.backgroundColor = .systemBlue
        self.fab.tintColor = .white
        self.fab.layer.cornerRadius = 24
        self.fab.addTarget(self, action: #selector(self.tapButton), for: .touchUpInside)
        self.fab.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(self.holdButton(_:))))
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
        self.suspend()
    }

    func suspend() {
        self.volume?.invalidate()
        self.volume = nil
        self.playback?.dispose()
        self.playback = nil
        self.player.isHidden = true
        self.scroll = nil
        self.handle.removeFromSuperview()
        self.player.removeFromSuperview()
        self.fab.removeFromSuperview()
        self.particles.removeFromSuperlayer()
    }

    private weak var controller: ChatListControllerImpl?

    static func buttonAction(_ action: Int, hold: String?, longPress: Bool, qps: Bool) -> String? {
        guard action != 1, let hold, ["chat", "search", "compose", "tools", "QPS"].contains(hold) else { return nil }
        if longPress { return hold == "QPS" && !qps ? "tools" : hold }
        switch action {
        case 2: return "search"
        case 3: return "chat"
        case 4: return "tools"
        default: return "compose"
        }
    }

    private func action(longPress: Bool) -> String? {
        guard let account = self.context?.account.peerId else { return nil }
        return Self.buttonAction(AyuProfileTools.integer("custom_fab", "action"), hold: AyuProfileTools.value("custom_fab", account, account), longPress: longPress, qps: AyuProfileTools.enabled("QPS"))
    }

    @objc private func tapButton() { self.performButton(longPress: false) }
    @objc private func holdButton(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { self.performButton(longPress: true) }
    }

    private func performButton(longPress: Bool) {
        guard self.fab.window != nil, let host = self.controller, host.location == .chatList(groupId: .root),
              host.context.account.id == self.context?.account.id, !host.context.isFrozen, host.presentedViewController == nil,
              let action = self.action(longPress: longPress) else { return }
        switch action {
        case "search": host.activateSearch(filter: .chats, query: nil)
        case "chat": AyuDialogTools.resolve(host, query: AyuProfileTools.text("custom_fab", "chat_id"), plugin: "custom_fab")
        case "QPS": AyuDialogTools.pluginList(host, mode: action)
        case "tools": host.ayuDialogTools()
        default: host.activateCompose()
        }
    }

    static func frames(size: CGSize, top: CGFloat, bottom: CGFloat, player: Bool, fab: Bool, left: Bool) -> (player: CGRect, fab: CGRect, wave: CGRect) {
        var edge = size.height - max(60, bottom) - 10
        let button = fab && size.width >= 80 && edge - top >= 48 ? CGRect(x: size.width - 64, y: edge - 48, width: 48, height: 48) : .zero
        if !button.isEmpty { edge = button.minY - 8 }
        let music = player && size.width >= 120 && edge - top >= 44 ? CGRect(x: 28, y: edge - 44, width: size.width - 56, height: 44) : .zero
        if !music.isEmpty { edge = music.minY - 8 }
        let wave = size.width >= 48 && edge - top >= 58 ? waveFrame(size: size, top: top, bottom: size.height - edge, left: left) : .zero
        return (music, button, wave)
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        self.scroll?(-gesture.translation(in: self.host).y * 5)
        gesture.setTranslation(.zero, in: self.host)
    }

    @objc private func toggle() {
        self.context?.sharedContext.mediaManager.playlistControl(.playback(.togglePlayPause), type: .music)
    }

    static func waveFrame(size: CGSize, top: CGFloat, bottom: CGFloat, left: Bool) -> CGRect {
        let y = max(top, min(size.height * 0.52, size.height - bottom - 58))
        return CGRect(x: left ? 6 : max(6, size.width - 42), y: y, width: 36, height: 58)
    }

#if targetEnvironment(simulator)
    static func layoutProbe() -> Bool {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 402, height: 874), CGSize(width: 568, height: 320), CGSize(width: 240, height: 192)] {
            for left in [true, false] {
                for bottom: CGFloat in [34, 142] {
                    let layout = frames(size: size, top: 96, bottom: bottom, player: true, fab: true, left: left)
                    let visible = [layout.wave, layout.player, layout.fab].filter { !$0.isEmpty }
                    if size.height >= 568 && visible.count != 3 { return false }
                    for (i, frame) in visible.enumerated() {
                        guard frame.minX >= 0, frame.maxX <= size.width, frame.minY >= 96,
                              frame.maxY <= size.height - bottom,
                              visible.dropFirst(i + 1).allSatisfy({ frame.maxY + 8 <= $0.minY }) else { return false }
                    }
                }
            }
        }
        return buttonAction(2, hold: "chat", longPress: false, qps: false) == "search"
            && buttonAction(2, hold: "chat", longPress: true, qps: false) == "chat"
            && buttonAction(4, hold: "QPS", longPress: true, qps: true) == "QPS"
            && buttonAction(4, hold: "QPS", longPress: true, qps: false) == "tools"
            && buttonAction(1, hold: "chat", longPress: false, qps: false) == nil
            && buttonAction(0, hold: nil, longPress: false, qps: false) == nil
    }
#endif

    static func volumeDelta(increased: Bool, step: Int) -> CGFloat {
        let distance = CGFloat(min(800, max(40, step)))
        return increased ? distance : -distance
    }

    static func particleGlyph(_ text: String?) -> String {
        guard let glyph = text?.first(where: { !$0.isWhitespace }) else { return "❄️" }
        return String(glyph)
    }

    static func playerText(title: String?, artist: String?, playing: Bool) -> String {
        let parts = [title, artist].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return "  " + (playing ? "Ⅱ" : "▶") + "   " + parts.joined(separator: " — ") + "  "
    }

    func update(host: UIView, controller: ChatListControllerImpl?, context: AccountContext, size: CGSize, insets: UIEdgeInsets, scroll: @escaping (CGFloat) -> Void) {
        self.host = host
        self.controller = controller
        self.context = context
        self.scroll = scroll
        let defaults = UserDefaults.standard
        let prefix = "ayu.plugin.runtime."
        let action = self.action(longPress: false)
        let showButton = action != nil && self.controller?.location == .chatList(groupId: .root)
        let safe = host.safeAreaInsets
        let top = max(insets.top, safe.top)
        let left = max(insets.left, safe.left)
        let available = CGSize(width: size.width - left - max(insets.right, safe.right), height: size.height)
        let layout = Self.frames(size: available, top: top, bottom: max(insets.bottom, safe.bottom), player: defaults.bool(forKey: prefix + "player_below"), fab: showButton, left: defaults.bool(forKey: prefix + "wave.left"))
        if !layout.fab.isEmpty {
            self.fab.frame = layout.fab.offsetBy(dx: left, dy: 0)
            let icons = ["chat": "bubble.left", "search": "magnifyingglass", "tools": "ellipsis.circle"]
            self.fab.setImage(UIImage(systemName: icons[action ?? ""] ?? "square.and.pencil"), for: .normal)
            self.fab.accessibilityLabel = ["chat": "Открыть чат", "search": "Поиск", "tools": "Инструменты списка"][action ?? ""] ?? "Новое сообщение"
            host.addSubview(self.fab)
        } else { self.fab.removeFromSuperview() }
        if defaults.bool(forKey: prefix + "wave"), !layout.wave.isEmpty {
            self.handle.frame = layout.wave.offsetBy(dx: left, dy: 0)
            host.addSubview(self.handle)
        } else { self.handle.removeFromSuperview() }
        if defaults.bool(forKey: prefix + "volume_scroll") {
            if self.volume == nil {
                self.volume = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
                    guard let old = change.oldValue, let new = change.newValue, new != old else { return }
                    DispatchQueue.main.async {
                        guard let self, let host = self.host, host.window?.isKeyWindow == true, host.window?.rootViewController?.presentedViewController == nil, UIApplication.shared.applicationState == .active, self.volume != nil, let hit = host.window?.hitTest(host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: host.window), with: nil), hit.isDescendant(of: host) else { return }
                        self.scroll?(Self.volumeDelta(increased: new > old, step: defaults.integer(forKey: prefix + "volume_scroll.step")))
                    }
                }
            }
        } else { self.volume?.invalidate(); self.volume = nil }
        if !layout.player.isEmpty {
            self.player.frame = layout.player.offsetBy(dx: left, dy: 0)
            host.addSubview(self.player)
            if self.playback == nil {
                self.playback = (context.sharedContext.mediaManager.musicMediaPlayerState |> deliverOnMainQueue).start(next: { [weak self] value in
                    guard let self else { return }
                    guard let value, value.0.id == self.context?.account.id, case let .state(state) = value.1, case let .music(title, artist, _, _, _) = state.item.displayData else { self.player.isHidden = true; return }
                    let playing: Bool
                    if case .playing = state.status.status { playing = true } else { playing = false }
                    self.player.setTitle(Self.playerText(title: title, artist: artist, playing: playing), for: .normal)
                    self.player.isHidden = false
                })
            }
        } else { self.playback?.dispose(); self.playback = nil; self.player.removeFromSuperview(); self.player.isHidden = true }
        if defaults.bool(forKey: prefix + "AtmosFX"), !UIAccessibility.isReduceMotionEnabled {
            let glyph = Self.particleGlyph(defaults.string(forKey: prefix + "AtmosFX.emoji"))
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
            self.particles.emitterPosition = CGPoint(x: size.width / 2, y: top)
            self.particles.emitterSize = CGSize(width: size.width, height: 1)
            if self.particles.superlayer !== host.layer { host.layer.addSublayer(self.particles) }
        } else { self.particles.removeFromSuperlayer(); self.particles.emitterCells = nil }
    }
}
