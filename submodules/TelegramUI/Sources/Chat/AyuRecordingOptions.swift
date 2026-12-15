import AVFoundation
import UIKit
import TelegramCore

struct AyuRecordingOptions: Equatable {
    var side = 480
    var bitrate: Int32?
    var uploadStatus = true
    var cropX: CGFloat = 0.5
    var cropY: CGFloat = 0.5
    var color: UInt32 = 0
    var alpha: CGFloat = 0
    var waveform = false
    var blur = false
    var plane = false
    var signature = false
    var diagnostics = false

    static func read(_ plugin: String, defaults: UserDefaults = .standard) -> Self {
        let prefix = "ayu.plugin.runtime." + plugin + "."
        func flag(_ key: String, _ fallback: Bool = true) -> Bool {
            defaults.object(forKey: prefix + key) as? Bool ?? fallback
        }
        func number(_ key: String, default fallback: Int, maximum: Int = 100) -> Int {
            guard let raw = defaults.string(forKey: prefix + key), let value = Int(raw) else { return fallback }
            return min(maximum, max(0, value))
        }
        var options = Self()
        if plugin == "circlet" {
            options.side = [240, 384, 480, 640][number("round_resolution", default: 3, maximum: 3)]
            options.bitrate = [64000, 96000, 128000, 160000][number("bitrate", default: 0, maximum: 3)]
            options.uploadStatus = flag("round_upload_status")
        } else if plugin == "media_transformer_ecubz" {
            options.cropX = CGFloat(number("crop_pct_h", default: 50)) / 100
            options.cropY = CGFloat(number("crop_pct_v", default: 50)) / 100
            options.alpha = CGFloat(number("vignette_alpha_perc", default: 25)) / 100
            let raw = defaults.string(forKey: prefix + "vignette_color_hex") ?? ""
            let hex = raw.hasPrefix("#") ? raw.dropFirst() : raw[...]
            if hex.count == 6 && hex.allSatisfy({ $0.isHexDigit }) { options.color = UInt32(hex, radix: 16) ?? 0 }
            options.waveform = flag("voice_waveform_enabled")
            options.blur = flag("round_blur_enabled")
            options.plane = flag("round_plane_enabled")
            options.signature = flag("round_text_enabled")
            options.diagnostics = flag("debug_mode_enabled", false)
        }
        return options
    }

    var size: CGSize { CGSize(width: self.side, height: self.side) }

    func cropOrigin(_ bounds: CGRect) -> CGPoint {
        let span = min(bounds.width, bounds.height)
        return CGPoint(x: bounds.minX + (bounds.width - span) * self.cropX,
                       y: bounds.minY + (bounds.height - span) * self.cropY)
    }

    func applyVignette(to composition: AVMutableVideoComposition) {
        guard self.alpha > 0 else { return }
        let frame = CGRect(origin: .zero, size: self.size)
        let container = CALayer()
        container.frame = frame
        let video = CALayer()
        video.frame = frame
        container.addSublayer(video)
        let gradient = CAGradientLayer()
        gradient.frame = frame
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        let tint = UIColor(red: CGFloat(self.color >> 16) / 255, green: CGFloat((self.color >> 8) & 255) / 255, blue: CGFloat(self.color & 255) / 255, alpha: self.alpha)
        gradient.colors = [tint.withAlphaComponent(0).cgColor, tint.cgColor]
        gradient.locations = [0.48, 1]
        container.addSublayer(gradient)
        composition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: container)
    }

    func outgoingInfo(video: Bool) -> [OutgoingContentInfoMessageAttribute] {
        video && !self.uploadStatus ? [OutgoingContentInfoMessageAttribute(flags: [.disableRoundUploadActivity])] : []
    }
}

final class AyuRecordingProgress: UIView {
    private let plane = UIImageView(image: UIImage(systemName: "paperplane.fill"))
    private let title = UILabel()
    private let cancel = UIButton(type: .system)
    private let progress = UIProgressView(progressViewStyle: .default)
    private var timer: Timer?

    init(host: UIView, options: AyuRecordingOptions, progressValue: @escaping () -> Float, onCancel: @escaping () -> Void) {
        super.init(frame: host.bounds)
        self.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.accessibilityViewIsModal = true
        if options.blur && !UIAccessibility.isReduceTransparencyEnabled {
            let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            backdrop.frame = self.bounds
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.addSubview(backdrop)
        } else {
            self.backgroundColor = .systemBackground
        }
        self.plane.isHidden = !options.plane
        self.plane.contentMode = .scaleAspectFit
        self.title.text = options.signature ? "Media Transformer" : "Подготовка кружка"
        self.title.textAlignment = .center
        self.title.font = .preferredFont(forTextStyle: .headline)
        self.title.adjustsFontSizeToFitWidth = true
        self.title.minimumScaleFactor = 0.45
        self.cancel.setTitle("Отменить", for: .normal)
        self.cancel.addAction(UIAction { _ in onCancel() }, for: .touchUpInside)
        self.addSubview(self.title)
        self.addSubview(self.plane)
        self.addSubview(self.progress)
        self.addSubview(self.cancel)
        host.addSubview(self)
        if options.plane && !UIAccessibility.isReduceMotionEnabled {
            let motion = CABasicAnimation(keyPath: "transform.translation.x")
            motion.fromValue = -20
            motion.toValue = 20
            motion.duration = 0.85
            motion.autoreverses = true
            motion.repeatCount = .infinity
            motion.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            self.plane.layer.add(motion, forKey: "flight")
        }
        self.timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.progress.setProgress(progressValue(), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = self.bounds.inset(by: self.safeAreaInsets)
        let width = min(320, max(0, area.width - 40))
        let left = area.midX - width / 2
        let top = area.midY - (self.plane.isHidden ? 56 : 80)
        self.plane.frame = CGRect(x: area.midX - 16, y: top, width: 32, height: 32)
        self.title.frame = CGRect(x: left, y: top + (self.plane.isHidden ? 0 : 44), width: width, height: 36)
        self.progress.frame = CGRect(x: left, y: self.title.frame.maxY + 12, width: width, height: 4)
        self.cancel.frame = CGRect(x: left, y: self.progress.frame.maxY + 16, width: width, height: 48)
    }

    func finish() {
        self.timer?.invalidate()
        self.timer = nil
        self.removeFromSuperview()
    }

    #if targetEnvironment(simulator)
    static func preview(_ window: UIWindow) async throws -> Bool {
        let start = CACurrentMediaTime()
        var cancelled = false
        let overlay = AyuRecordingProgress(host: window, options: .read("media_transformer_ecubz"), progressValue: {
            min(1, Float((CACurrentMediaTime() - start) / 1.7))
        }, onCancel: { cancelled = true })
        defer { overlay.finish() }
        overlay.layoutIfNeeded()
        let initial = [overlay.title.frame, overlay.progress.frame, overlay.cancel.frame]
        try await Task.sleep(nanoseconds: 1_800_000_000)
        let center = overlay.cancel.center
        guard overlay.hitTest(center, with: nil) === overlay.cancel else { return false }
        overlay.cancel.sendActions(for: .touchUpInside)
        return cancelled && overlay.progress.progress > 0.8 && overlay.plane.frame.maxY < initial[0].minY
            && initial[0].maxY < initial[1].minY && initial[1].maxY < initial[2].minY && initial[2].height >= 44
            && initial == [overlay.title.frame, overlay.progress.frame, overlay.cancel.frame]
    }
    #endif
}
