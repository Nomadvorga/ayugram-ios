import UniformTypeIdentifiers
import UIKit
import AVFoundation
import TelegramCore

final class AyuPlayerAppearance: NSObject {
    let gradient = CAGradientLayer()
    let meter = CAGradientLayer()
    private let trace = CAShapeLayer()
    private let peaks = CAShapeLayer()
    private var peakValues: [CGFloat] = []
    private var mirror = false
    private var shape = 0
    private var direction = 0
    private var sensitivity: CGFloat = 1.1
    private var meterHeight: CGFloat = 32
    private var levelColors: [UIColor] = []
    private(set) var accent: UIColor?
    private var levels = [CGFloat](repeating: 0, count: 48)

    override init() {
        super.init()
        self.gradient.isHidden = true
        self.meter.isHidden = true
        self.gradient.startPoint = CGPoint(x: 0, y: 0)
        self.gradient.endPoint = CGPoint(x: 1, y: 1)
        self.meter.mask = self.trace
        self.peaks.strokeColor = UIColor.white.cgColor
        self.peaks.fillColor = nil
        self.trace.addSublayer(self.peaks)
        NotificationCenter.default.addObserver(self, selector: #selector(self.level(_:)), name: Notification.Name("AyuMusicLevel"), object: nil)
    }

    static func colors(_ image: UIImage?) -> [UIColor] {
        guard let bitmap = image?.cgImage else { return [.systemBlue, .systemPurple] }
        var pixels = [UInt8](repeating: 0, count: 8)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .high
            context?.draw(bitmap, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        }
        return [0, 4].map { i in
            UIColor(red: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255, blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
        }
    }

    func update(image: UIImage?, active: Bool, dark: Bool) {
        let defaults = UserDefaults.standard
        let skin = active && defaults.bool(forKey: "ayu.plugin.runtime.player_skins")
        let dynamic = active && defaults.bool(forKey: "ayu.plugin.runtime.gradient_mini_player") && (defaults.object(forKey: "ayu.plugin.runtime.gradient_mini_player.full_player") as? Bool ?? true)
        let palette: [[UIColor]] = [[.systemGreen, .systemTeal], [.systemYellow, .systemRed], [.systemOrange, .systemPink]]
        let style = palette[max(0, min(2, defaults.integer(forKey: "ayu.plugin.runtime.player_skins.theme")))]
        self.accent = skin ? style[0].withAlphaComponent(0.72) : nil
        self.gradient.isHidden = !dynamic && !skin
        if !self.gradient.isHidden {
            let alpha = dynamic ? CGFloat(min(60, max(0, defaults.object(forKey: "ayu.plugin.runtime.gradient_mini_player.opacity") as? Int ?? 28))) / 100 : 0.18
            self.gradient.colors = (dynamic ? Self.colors(image) : style).map { $0.withAlphaComponent(alpha).cgColor }
        }
        let key = "ayu.plugin.runtime.audiovizualizer_plugin"
        self.meter.isHidden = !active || !defaults.bool(forKey: key)
        guard !self.meter.isHidden else {
            self.trace.path = nil
            self.peaks.path = nil
            self.levels.removeAll()
            self.peakValues.removeAll()
            return
        }
        func setting(_ name: String) -> Int { defaults.integer(forKey: key + "." + name) }
        self.shape = setting("shape_mode")
        self.direction = setting("render_direction")
        self.mirror = defaults.bool(forKey: key + ".radial_mirror")
        self.peaks.isHidden = !defaults.bool(forKey: key + ".peak_hold")
        self.meterHeight = CGFloat(max(8, min(48, setting("max_height_dp"))))
        let gain = Double((defaults.string(forKey: key + ".sensitivity") ?? "").replacingOccurrences(of: ",", with: ".")) ?? 1.1
        self.sensitivity = gain.isFinite ? CGFloat(max(0.1, min(5, gain))) : 1.1
        let count = max(8, min(128, setting("num_bars")))
        if self.levels.count != count || self.peakValues.count != count {
            self.levels = Array(repeating: 0, count: count)
            self.peakValues = self.levels
        }
        let colors: [UIColor]
        switch setting("color_mode") {
        case 1: colors = [.systemRed, .systemYellow]
        case 2: colors = [.systemPink, .systemOrange]
        case 3: colors = [.systemGreen, .systemTeal]
        case 4: colors = [.white, .white]
        case 5:
            let color = self.accent ?? (dark ? UIColor.white : UIColor.systemBlue)
            colors = [color, color]
        case 6:
            let custom: [UIColor] = (defaults.string(forKey: key + ".custom_hex") ?? "").split(separator: ",").compactMap { field in
                let hex = field.trimmingCharacters(in: CharacterSet(charactersIn: " #"))
                guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
                return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
            colors = custom.count >= 2 ? custom : Array(repeating: custom.first ?? .systemBlue, count: 2)
        case 7: colors = Self.colors(image)
        default: colors = [.cyan, .systemPurple]
        }
        self.levelColors = setting("gradient_orientation") == 2 ? colors : []
        self.meter.colors = colors.map { $0.cgColor }
        self.meter.startPoint = .zero
        self.meter.endPoint = setting("gradient_orientation") == 1 ? CGPoint(x: 0, y: 1) : CGPoint(x: 1, y: 0)
        self.trace.fillColor = self.shape == 3 || self.shape == 6 ? UIColor.white.cgColor : nil
        self.trace.strokeColor = UIColor.white.cgColor
        self.trace.lineCap = self.shape == 1 ? .round : .butt
        self.trace.shadowColor = UIColor.white.cgColor
        self.trace.shadowOpacity = defaults.bool(forKey: key + ".bloom_effect") ? 0.8 : 0
        self.trace.shadowOffset = .zero
        self.trace.shadowRadius = 3
    }

    func layout(width: CGFloat, height: CGFloat, left: CGFloat, right: CGFloat) {
        self.gradient.frame = CGRect(x: 0, y: 0, width: width, height: height)
        self.meter.frame = CGRect(x: left, y: 2, width: max(0, width - left - right), height: self.meterHeight)
        self.trace.frame = self.meter.bounds
        self.peaks.frame = self.trace.bounds
    }

    @objc private func level(_ notification: Notification) {
        guard !self.meter.isHidden, !self.levels.isEmpty, let value = notification.object as? NSNumber, value.doubleValue.isFinite else { return }
        let level = min(1, max(0, CGFloat(value.doubleValue) * self.sensitivity))
        self.levels.removeFirst()
        self.levels.append(level)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if !self.levelColors.isEmpty {
            let color = self.levelColors[min(self.levelColors.count - 1, Int(level * CGFloat(self.levelColors.count)))].cgColor
            self.meter.colors = [color, color]
        }
        let path = CGMutablePath()
        let markers = CGMutablePath()
        let spacing = self.meter.bounds.width / CGFloat(self.levels.count)
        let height = self.meter.bounds.height
        let base: CGFloat = self.direction == 0 ? height : (self.direction == 1 ? 0 : height / 2)
        let extent = self.direction == 1 ? height : -base
        self.trace.lineWidth = self.shape < 2 ? max(1, spacing * 0.65) : 1.2
        for i in self.levels.indices {
            let index = self.shape == 5 && self.mirror ? 2 * min(i, self.levels.count - 1 - i) : i
            let sample = self.levels[index]
            let x = (CGFloat(i) + 0.5) * spacing
            let point = CGPoint(x: x, y: base + extent * sample)
            self.peakValues[i] = max(sample, self.peakValues[i] - 0.015)
            if self.shape == 5 {
                let angle = CGFloat(i) * 2 * .pi / CGFloat(self.levels.count)
                func radial(_ radius: CGFloat) -> CGPoint {
                    CGPoint(x: self.meter.bounds.midX + cos(angle) * radius, y: height / 2 + sin(angle) * radius)
                }
                path.move(to: radial(height * 0.18))
                path.addLine(to: radial(height * (0.18 + sample * 0.31)))
                let radius = height * (0.18 + self.peakValues[i] * 0.31)
                markers.move(to: radial(radius - 1)); markers.addLine(to: radial(radius))
                continue
            }
            let peak = base + extent * self.peakValues[i]
            markers.move(to: CGPoint(x: x - 1, y: peak)); markers.addLine(to: CGPoint(x: x + 1, y: peak))
            switch self.shape {
            case 3, 4:
                if i == 0 { path.move(to: self.shape == 3 ? CGPoint(x: x, y: base) : point) }
                path.addLine(to: point)
                if self.shape == 3 && i == self.levels.count - 1 { path.addLine(to: CGPoint(x: x, y: base)); path.closeSubpath() }
            case 6:
                let radius = min(spacing * 0.45, 1 + sample * 3)
                path.addEllipse(in: CGRect(x: x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            default:
                path.move(to: CGPoint(x: x, y: self.direction == 2 ? height - point.y : base))
                path.addLine(to: point)
            }
        }
        self.peaks.path = self.peaks.isHidden ? nil : markers
        self.trace.path = path
    }
}

final class AyuPlayerStage: UIView {
    let artwork = UIImageView()
    private let video = AVPlayerLayer()
    private lazy var queue: AVQueuePlayer = {
        let player = AVQueuePlayer()
        player.isMuted = true
        self.video.player = player
        return player
    }()
    private var loop: AVPlayerLooper?
    private var itemObservation: NSKeyValueObservation?
    private var readiness: NSKeyValueObservation?
    private var clock: (position: Double, time: Double, rate: Double) = (0, 0, 0)
    private var foreground = UIApplication.shared.applicationState == .active
    private var url: URL?
    private var showingList = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isHidden = true
        self.clipsToBounds = true
        self.backgroundColor = .black
        self.artwork.contentMode = .scaleAspectFit
        self.addSubview(self.artwork)
        self.video.videoGravity = .resizeAspectFill
        self.layer.addSublayer(self.video)
        self.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.showList)))
        NotificationCenter.default.addObserver(self, selector: #selector(self.activity(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.activity(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        self.itemObservation?.invalidate()
        self.readiness?.invalidate()
        self.loop?.disableLooping()
        self.video.player?.pause()
        self.video.player = nil
    }

    @objc private func activity(_ event: Notification) {
        self.foreground = event.name == UIApplication.didBecomeActiveNotification
        self.refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.artwork.frame = self.bounds.insetBy(dx: 12, dy: 12)
        self.video.frame = self.bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.refresh()
    }

    func refresh() {
        let defaults = UserDefaults.standard
        let full = defaults.bool(forKey: "ayu.plugin.runtime.fullscreen_music_player") && self.artwork.image != nil
        self.isHidden = self.showingList || (!full && self.url == nil)
        self.video.opacity = [0.85, 0.65, 0.45][min(2, max(0, defaults.object(forKey: "ayu.plugin.runtime.player_clip.dimming") as? Int ?? 1))]
        let ready = self.url != nil && self.queue.currentItem?.status == .readyToPlay
        self.video.isHidden = !ready
        self.artwork.isHidden = ready
        guard self.url != nil else { return }
        guard ready, self.foreground, !self.isHidden, self.window != nil else { self.queue.pause(); return }
        self.synchronize()
    }

    private func synchronize() {
        guard let item = self.queue.currentItem, item.status == .readyToPlay else { return }
        let duration = item.duration.seconds
        if duration.isFinite && duration > 0 {
            let elapsed = self.clock.time > 0 ? max(0, CACurrentMediaTime() - self.clock.time) : 0
            let target = (self.clock.position + elapsed * self.clock.rate).truncatingRemainder(dividingBy: duration)
            if abs(item.currentTime().seconds - target) > (self.clock.rate == 0 ? 0.04 : 0.35) {
                let tolerance = CMTime(seconds: 0.03, preferredTimescale: 600)
                self.queue.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
            }
        }
        if self.queue.rate != Float(self.clock.rate) { self.queue.rate = Float(self.clock.rate) }
    }

    func updateClock(position: Double, time: Double, rate: Double) {
        guard position.isFinite, time.isFinite, rate.isFinite else { return }
        self.clock = (max(0, position), time, max(0, min(4, rate)))
        if self.url != nil && self.foreground && !self.isHidden && self.window != nil { self.synchronize() }
    }

    @objc private func showList() {
        self.showingList = true
        self.refresh()
    }

    func reopen() {
        self.showingList = false
        self.refresh()
    }

    func updateClip(_ url: URL?) {
        if self.url != url {
            self.itemObservation = nil
            self.readiness = nil
            self.url = url
            self.queue.pause()
            self.loop?.disableLooping()
            self.loop = nil
            self.queue.removeAllItems()
            if let url {
                self.showingList = false
                self.loop = AVPlayerLooper(player: self.queue, templateItem: AVPlayerItem(url: url))
                self.itemObservation = self.queue.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
                    DispatchQueue.main.async {
                        guard let self, self.url == url else { return }
                        self.readiness = self.queue.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                            DispatchQueue.main.async { self?.refresh() }
                        }
                    }
                }
            }
        }
        self.refresh()
    }
}

final class AyuTrackTools: NSObject, UIDocumentPickerDelegate {
    var ayuAccount = ""
    private let key: String
    private let russian: Bool
    private weak var parent: UIViewController?
    private var start: Double = 0
    private var tags: (title: String, artist: String)?
    var canExport = false {
        didSet { if !self.canExport { self.export?.cancelExport() } }
    }
    private var export: AVAssetExportSession?
    var changed: (() -> Void)?

    init(key: String, russian: Bool) {
        self.key = "ayu.plugin.runtime.player_clip.track." + key
        self.russian = russian
        super.init()
    }

    deinit { self.export?.cancelExport() }

    private var folder: URL {
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AyuPlayerClips", isDirectory: true)
    }

    var currentClip: URL? {
        guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.player_clip"), let name = UserDefaults.standard.string(forKey: self.key),
              (name as NSString).lastPathComponent == name, UUID(uuidString: (name as NSString).deletingPathExtension) != nil else { return nil }
        let url = self.folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func present(from parent: UIViewController, source: UIView, path: String?, file: TelegramMediaFile?, duration: Double, position: Double, title: String?, artist: String?) {
        guard parent.presentedViewController == nil else { return }
        self.parent = parent
        let menu = UIAlertController(title: file?.fileName, message: nil, preferredStyle: .actionSheet)
        let defaults = UserDefaults.standard
        func add(_ title: String, _ action: @escaping (AyuTrackTools) -> Void) {
            menu.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                if let self { action(self) }
            })
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.femboys_music_stats") {
            add(self.russian ? "Статистика прослушиваний" : "Listening statistics") { tools in
                guard defaults.bool(forKey: "ayu.plugin.runtime.femboys_music_stats") else { return }
                let stats = AyuListenCounts.summary(account: tools.ayuAccount, russian: tools.russian)
                let alert = UIAlertController(title: tools.russian ? "Музыка" : "Music", message: stats, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                tools.parent?.present(alert, animated: true)
            }
        }
        let song = [artist, title].compactMap { $0 }.joined(separator: " — ")
        if self.canExport, !song.isEmpty {
            if defaults.bool(forKey: "ayu.plugin.runtime.lyrics_genius") {
                add("Текст на Genius") { tools in
                    guard tools.canExport, defaults.bool(forKey: "ayu.plugin.runtime.lyrics_genius") else { return }
                    var url = URLComponents(string: "https://genius.com/search")
                    url?.queryItems = [URLQueryItem(name: "q", value: song)]
                    if let url = url?.url { UIApplication.shared.open(url) }
                }
            }
            for (id, label) in [("nowMediaRn", "Поделиться названием и временем"), ("nowfy", "Поделиться карточкой") ] where defaults.bool(forKey: "ayu.plugin.runtime." + id) {
                add(label) { [weak source] tools in
                    guard tools.canExport, let source, defaults.bool(forKey: "ayu.plugin.runtime." + id), position.isFinite, duration.isFinite else { return }
                    let clock = String(format: "%d:%02d / %d:%02d", Int(position)/60, Int(position)%60, Int(duration)/60, Int(duration)%60)
                    let content: Any = id == "nowfy" ? AyuListenCounts.card(song: song, time: clock, fraction: position / max(duration, 1)) as Any : "♫ \(song) · \(clock)" as Any
                    let sheet = UIActivityViewController(activityItems: [content], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = source
                    sheet.popoverPresentationController?.sourceRect = source.bounds
                    tools.parent?.present(sheet, animated: true)
                }
            }
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.player_clip") {
            add(self.russian ? "Выбрать клип" : "Choose clip") { tools in
                guard defaults.bool(forKey: "ayu.plugin.runtime.player_clip") else { return }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.movie], asCopy: true)
                picker.delegate = tools
                tools.parent?.present(picker, animated: true)
            }
            if self.currentClip != nil {
                add(self.russian ? "Удалить клип" : "Remove clip") { tools in
                    guard defaults.bool(forKey: "ayu.plugin.runtime.player_clip") else { return }
                    if let url = tools.currentClip { try? FileManager.default.removeItem(at: url) }
                    defaults.removeObject(forKey: tools.key)
                    tools.changed?()
                }
            }
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.femboyaudioscope"), let file {
            add(self.russian ? "Информация о треке" : "Track information") { tools in
                guard defaults.bool(forKey: "ayu.plugin.runtime.femboyaudioscope") else { return }
                tools.inspect(file: file, path: path, duration: duration)
            }
        }
        if self.canExport && defaults.bool(forKey: "ayu.plugin.runtime.music_editor"), duration > 0, duration.isFinite, position.isFinite {
            add(self.russian ? "Теги M4A" : "M4A tags") { tools in
                let alert = UIAlertController(title: "M4A", message: nil, preferredStyle: .alert)
                alert.addTextField { $0.placeholder = tools.russian ? "Название" : "Title"; $0.text = tools.tags?.title ?? title }
                alert.addTextField { $0.placeholder = tools.russian ? "Исполнитель" : "Artist"; $0.text = tools.tags?.artist ?? artist }
                alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak tools, weak alert] _ in
                    guard let fields = alert?.textFields else { return }
                    tools?.tags = (fields[0].text ?? "", fields[1].text ?? "")
                })
                alert.addAction(UIAlertAction(title: tools.russian ? "Отмена" : "Cancel", style: .cancel))
                tools.parent?.present(alert, animated: true)
            }
            if position < duration - 0.25 {
                add((self.russian ? "Начало отрезка" : "Mark start") + String(format: " · %.1f s", position)) { $0.start = max(0, position) }
            }
            if self.start > 0 { add(self.russian ? "Сбросить начало" : "Reset start") { $0.start = 0 } }
            let end = position > self.start + 0.25 ? min(duration, position) : duration
            add(String(format: "M4A · %.1f – %.1f s", self.start, end)) { tools in
                guard let path else { tools.message(tools.russian ? "Сначала загрузите трек полностью" : "Download the full track first"); return }
                tools.trim(path: path, end: end)
            }
        }
        guard !menu.actions.isEmpty else { return }
        menu.addAction(UIAlertAction(title: self.russian ? "Отмена" : "Cancel", style: .cancel))
        menu.popoverPresentationController?.sourceView = source
        menu.popoverPresentationController?.sourceRect = source.bounds
        parent.present(menu, animated: true)
    }

    private func message(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        self.parent?.present(alert, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let source = urls.first, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.player_clip") else { return }
        let target = self.folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension.isEmpty ? "mov" : source.pathExtension)
        let folder = self.folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let asset = AVURLAsset(url: source)
                guard asset.isPlayable, asset.duration.seconds.isFinite, asset.duration.seconds > 0, !asset.tracks(withMediaType: .video).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: target)
                DispatchQueue.main.async {
                    guard let self, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.player_clip") else { try? FileManager.default.removeItem(at: target); return }
                    if let old = self.currentClip { try? FileManager.default.removeItem(at: old) }
                    UserDefaults.standard.set(target.lastPathComponent, forKey: self.key)
                    self.changed?()
                }
            } catch {
                try? FileManager.default.removeItem(at: target)
                DispatchQueue.main.async { self?.message(error.localizedDescription) }
            }
        }
    }

    private func inspect(file: TelegramMediaFile, path: String?, duration: Double) {
        var fields = [file.fileName ?? "", file.mimeType]
        if let size = file.size { fields.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        if duration.isFinite && duration > 0 { fields.append(String(format: "%.1f s", duration)) }
        if let bytes = file.size, duration > 0 { fields.append(String(format: "%.0f kb/s", Double(bytes) * 0.008 / duration)) }
        guard let path else { self.message(fields.joined(separator: "\n")); return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        asset.loadValuesAsynchronously(forKeys: ["tracks", "commonMetadata"]) { [weak self] in
            var result = fields
            if let track = asset.tracks(withMediaType: .audio).first, let format = track.formatDescriptions.first {
                let description = format as! CMAudioFormatDescription
                if let audio = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    var codec = audio.mFormatID.bigEndian
                    let name = withUnsafeBytes(of: &codec) { String(decoding: $0, as: UTF8.self) }
                    result.append("\(name) · \(audio.mSampleRate) Hz · \(audio.mChannelsPerFrame) ch")
                    if audio.mBitsPerChannel > 0 { result.append("\(audio.mBitsPerChannel) bit") }
                }
            }
            for item in asset.commonMetadata.prefix(16) {
                if let key = item.commonKey, let text = item.stringValue { result.append("\(key.rawValue) · \(text.prefix(128))") }
            }
            let text = result.joined(separator: "\n")
            DispatchQueue.main.async {
                guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.femboyaudioscope") else { return }
                self?.message(text)
            }
        }
    }

    private func trim(path: String, end: Double) {
        guard self.canExport, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.music_editor"), self.export == nil, end > self.start else { return }
        guard let exporter = AVAssetExportSession(asset: AVURLAsset(url: URL(fileURLWithPath: path)), presetName: AVAssetExportPresetAppleM4A) else {
            self.message(self.russian ? "Формат не поддерживается" : "Unsupported format")
            return
        }
        if let tags = self.tags {
            let values: [(AVMetadataIdentifier, String)] = [(.commonIdentifierTitle, tags.title), (.commonIdentifierArtist, tags.artist)]
            exporter.metadata = values.map { identifier, value in
                let item = AVMutableMetadataItem()
                item.identifier = identifier
                item.value = value as NSString
                return item
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        exporter.outputURL = url
        exporter.outputFileType = .m4a
        exporter.timeRange = CMTimeRange(start: CMTime(seconds: self.start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        self.export = exporter
        exporter.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                self?.export = nil
                guard let self, self.canExport, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.music_editor"), let parent = self.parent, parent.viewIfLoaded?.window != nil, parent.presentedViewController == nil, exporter.status == .completed else {
                    try? FileManager.default.removeItem(at: url)
                    if let error = exporter.error { self?.message(error.localizedDescription) }
                    return
                }
                let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                share.popoverPresentationController?.sourceView = parent.view
                share.popoverPresentationController?.sourceRect = CGRect(x: parent.view.bounds.midX, y: parent.view.bounds.midY, width: 1, height: 1)
                share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
                parent.present(share, animated: true)
            }
        }
    }
}
