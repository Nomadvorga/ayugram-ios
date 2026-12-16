import UniformTypeIdentifiers
import UIKit
import AVFoundation
import TelegramCore
#if targetEnvironment(simulator)
import AccountContext
import ChatMessageInteractiveFileNode
import MediaPlayer
import UniversalMediaPlayer
import PeerMessagesMediaPlaylist
#endif

private struct AyuTrackInfo: Equatable {
    let generation: String
    let language: String
    let tags: Bool
    let estimate: Bool

    init(_ defaults: UserDefaults = .standard, system: String = Locale.preferredLanguages.first ?? "en") {
        let prefix = "ayu.plugin.runtime.femboyaudioscope."
        self.generation = defaults.string(forKey: prefix + "native_generation") ?? ""
        self.tags = defaults.object(forKey: prefix + "include_tags") as? Bool ?? true
        self.estimate = defaults.object(forKey: prefix + "estimate_bitrate") as? Bool ?? true
        switch defaults.integer(forKey: prefix + "language") {
        case 1: self.language = "en"
        case 2: self.language = "ru"
        case 3: self.language = "uk"
        default: self.language = String(system.lowercased().prefix(2))
        }
    }

    private func text(_ en: String, _ ru: String, _ uk: String) -> String {
        return self.language == "ru" ? ru : self.language == "uk" ? uk : en
    }

    var title: String { self.text("Track information", "Информация о треке", "Інформація про трек") }
    var assetKeys: [String] { self.tags ? ["tracks", "commonMetadata"] : ["tracks"] }

    func details(name: String?, mime: String, bytes: Int64?, duration: Double, streamRate: Double?) -> [String] {
        var lines = [name, mime].compactMap { $0 }.filter { !$0.isEmpty }
        if let bytes { lines.append(self.text("Size", "Размер", "Розмір") + " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        if duration.isFinite && duration > 0 { lines.append(self.text("Duration", "Длительность", "Тривалість") + String(format: " · %.1f s", duration)) }
        let quality = AyuAudioQuality.label(name: name, mime: mime, bytes: self.estimate ? bytes : nil, duration: duration, streamRate: streamRate)
        lines.append(self.text("Format", "Формат", "Формат") + " · " + quality)
        return lines
    }
}

enum AyuTrackAdapter {
    static func clock(position: Double, duration: Double) -> String? {
        guard position.isFinite, duration.isFinite, duration > 0, duration <= Double(Int32.max) else { return nil }
        let current = Int(min(duration, max(0, position)))
        let total = Int(duration)
        return String(format: "%d:%02d / %d:%02d", current / 60, current % 60, total / 60, total % 60)
    }

    static func genius(_ song: String) -> URL? {
        var url = URLComponents(string: "https://genius.com/search")
        url?.queryItems = [URLQueryItem(name: "q", value: song)]
        let query = url?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        url?.percentEncodedQuery = query
        return url?.url
    }

    static func clipPosition(position: Double, elapsed: Double, rate: Double, duration: Double) -> Double? {
        guard position.isFinite, elapsed.isFinite, rate.isFinite, duration.isFinite, duration > 0 else { return nil }
        let time = max(0, position) + max(0, elapsed) * max(0, rate)
        return time.isFinite ? time.truncatingRemainder(dividingBy: duration) : nil
    }

    static func trimRange(start: Double, end: Double) -> CMTimeRange? {
        guard start.isFinite, end.isFinite, start >= 0, end - start >= 0.25, end <= Double(Int32.max) else { return nil }
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
    }
}

#if targetEnvironment(simulator)
@MainActor func ayuMediaBehaviorProbe() async -> [String: Bool] {
    let suite = "ayu.media.probe." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { return [:] }
    defer { defaults.removePersistentDomain(forName: suite) }
    var checks = ayuPlaybackDSPProbe(defaults: defaults)
    checks["second_voice"] = ayuVoiceTimesProbe()
    checks["subtitles_plus"] = AyuSubtitles.probe(defaults)
    checks["aj_music_plus"] = ayuMusicQueueProbe()
    checks["media_folders"] = await Task.detached(priority: .utility) {
        AyuMediaFolders.behaviorProbe() && AyuMediaFolders.backupBehaviorProbe()
    }.value
    let prefix = "ayu.plugin.runtime."
    let library = prefix + "voice_collector.library.local"
    defaults.set(true, forKey: prefix + "voice_collector")
    let libraryIsolation = AyuVoiceLibrary.probe(defaults)
    AyuPlaybackAdapter.updateLibrary(Int.self, defaults: defaults, key: library) { $0 = Array(0...100) }
    AyuPlaybackAdapter.updateLibrary(Int.self, defaults: defaults, key: library) { $0.removeAll { $0 == 10 } }
    defaults.set(false, forKey: prefix + "voice_collector")
    AyuPlaybackAdapter.updateLibrary(Int.self, defaults: defaults, key: library) { $0.removeAll() }
    let saved = defaults.data(forKey: library).flatMap { try? JSONDecoder().decode([Int].self, from: $0) }
    checks["voice_collector"] = libraryIsolation && saved == Array(0..<100).filter { $0 != 10 }
    checks["ok_playlists"] = AyuPlaybackAdapter.startTime(requested: 47, switching: true, reset: true) == 0 && AyuPlaybackAdapter.startTime(requested: 47, switching: false, reset: true) == 47
    var session = AyuListenCounts.Session(defaults: defaults)
    func tick(_ position: Double, _ time: Double, _ seek: Int) {
        session.update(account: "local", position: position, duration: 180, clock: time, rate: 2, seek: seek, stats: true)
    }
    tick(0, 0, 0)
    tick(40, 20, 0)
    tick(0, 21, 1)
    tick(20, 31, 1)
    session.skip(account: "local")
    session.finish(account: "local")
    checks["femboys_music_stats"] = AyuListenCounts.summary(account: "local", russian: false, defaults: defaults) == "Starts: 1\nPlays: 1\nTime: 0:00:30\nEarly skips: 0"
    checks["my_wave"] = AyuPlaybackAdapter.earlySkip(position: 5, duration: 180, listened: 5) && !AyuPlaybackAdapter.earlySkip(position: 5, duration: 180, listened: 35)
    checks["no_auto_play"] = AyuPlaybackAdapter.adjacent(current: 9, next: 8, sameChat: true) && !AyuPlaybackAdapter.adjacent(current: 9, next: 11, sameChat: true) && !AyuPlaybackAdapter.adjacent(current: 9, next: 10, sameChat: false)
    checks["music_player_actions_cactus"] = AyuPlaybackAdapter.seek(position: 4, delta: -15, duration: 60) == 0 && AyuPlaybackAdapter.seek(position: 57, delta: 15, duration: 60) == 60
    let marks = AyuPlaybackAdapter.chapters([10, 2, 2, -1], adding: 5)
    checks["voice_chapters"] = marks == [2, 5, 10] && AyuPlaybackAdapter.chapters(marks, removing: 5) == [2, 10]
    checks["audio_quality_chip"] = AyuAudioQuality.label(name: "a.flac", mime: "audio/flac", bytes: 320000, duration: 10, streamRate: .nan) == "FLAC • 256 kbps"
    let infoKey = prefix + "femboyaudioscope."
    let initial = AyuTrackInfo(defaults, system: "uk-UA")
    defaults.set(2, forKey: infoKey + "language")
    defaults.set(false, forKey: infoKey + "include_tags")
    defaults.set(false, forKey: infoKey + "estimate_bitrate")
    let minimal = AyuTrackInfo(defaults)
    func audioFormat(_ info: AyuTrackInfo, _ rate: Double? = nil) -> String? {
        info.details(name: nil, mime: "audio/aac; codecs=mp4a", bytes: 240000, duration: 10, streamRate: rate).last
    }
    checks["femboyaudioscope"] = initial.title == "Інформація про трек" && initial.assetKeys.contains("commonMetadata")
        && audioFormat(initial) == "Формат · AAC • 192 kbps" && minimal.title == "Информация о треке"
        && minimal.assetKeys == ["tracks"] && audioFormat(minimal) == "Формат · AAC" && audioFormat(minimal, 128000) == "Формат · AAC • 128 kbps"
    checks["nowMediaRn"] = AyuTrackAdapter.clock(position: 67.9, duration: 182) == "1:07 / 3:02" && AyuTrackAdapter.clock(position: .infinity, duration: 20) == nil
    let genius = AyuTrackAdapter.genius("A+B & C")
    checks["lyrics_genius"] = genius?.host == "genius.com" && genius?.absoluteString.contains("A%2BB%20%26%20C") == true
    checks["player_clip"] = AyuTrackAdapter.clipPosition(position: 9, elapsed: 2, rate: 1.5, duration: 10) == 2 && AyuTrackAdapter.clipPosition(position: 9, elapsed: 2, rate: 0, duration: 10) == 9
    let lyrics = ExteraLyricsParser.parse("[00:01.00]<00:01.00>One <00:02.00>two\n[00:04.00]End", provider: "LRCLIB")
    checks["lyrics"] = AyuLyricsAdapter.source(provider: nil, lyrics: true) == .lrclib && lyrics?.activeLine(at: 0) == nil && lyrics?.activeLine(at: 4) == 1
    checks["ayu_lyrics_sources"] = AyuLyricsAdapter.source(provider: 2, lyrics: true) == .lrcmux && AyuLyricsAdapter.source(provider: 4, lyrics: true) == .embeddedOnly
    checks["femboy_lyricsPP_plugin"] = lyrics?.lines.first?.words.count == 2 && lyrics?.lines.first?.words.last?.start == 2
    checks["whyfantiq_lyricsplus_plugin"] = AyuLyricsAdapter.seek(2, offset: -500, duration: 10) == 1.5 && AyuLyricsAdapter.seek(10, offset: 500, duration: 10) == 10
    let entry = AyuMusicEntry(title: " ", artist: " Café ", filename: "Track 2.mp3")
    checks["music_tab"] = entry.label == "Café — Track 2.mp3" && AyuMusicSource.probe(defaults)
    checks["music_dl"] = entry.matches("track cafe", performer: nil) && !entry.matches("track 3", performer: nil)
    checks["soundgram"] = AyuMusicEntry.artists([entry, AyuMusicEntry(title: "Other", artist: "CAFÉ", filename: nil)]) == ["Café"] && entry.matches("", performer: "café")
    checks["telegram_jam"] = AyuChatMedia.jamInvite("♫ Jam 12 130", sent: 100)?.id == 12 && AyuChatMedia.jamInvite("♫ Jam 12 161", sent: 100) == nil
    checks["unlimited_rounds"] = AyuChatMedia.segmentLength(remaining: 60.25) == 59.25 && AyuChatMedia.segmentLength(remaining: 121) == 60
    checks["voicer"] = AyuChatMedia.transcriptHits([("Go", 62), ("Home", 63)], query: "go home") == ["01:02  Go Home"]
    checks["downloader"] = AyuChatMedia.downloadURL(" https://example.org/a.mp4 ")?.pathExtension == "mp4" && AyuChatMedia.downloadURL("file:///a.mp4") == nil
    let stats = Data(#"{"item":{"track":{"name":" A ","artists":[{"name":"B"}]}}}"#.utf8)
    checks["pill_stats_fm"] = AyuChatMedia.currentSong(stats) == "A — B" && AyuChatMedia.currentSong(Data()) == nil
    checks["direct_drop_send"] = AyuDropRoute.filename("../audio", fallback: "file", ext: "m4a") == "audio.m4a" && AyuDropRoute.resolve(plainText: false, named: true, fork: false, textEnabled: false, preview: true, canSendFile: false) == nil
    checks["direct_drop_send_fork"] = AyuDropRoute.resolve(plainText: true, named: false, fork: true, textEnabled: true, preview: true, canSendFile: false) == .draft && AyuDropRoute.resolve(plainText: true, named: true, fork: true, textEnabled: true, preview: true, canSendFile: true) == .file(confirm: true)

    let speech = AyuChatMedia.utterance("  Hello ", speed: 90)
    checks["edge_tts_voiceover"] = speech?.speechString == "Hello" && speech?.rate == 0.7 && AyuChatMedia.utterance(" ", speed: 50) == nil
    let size = CGSize(width: 1280, height: 720)
    let codec = await Task.detached { AyuChatMedia.probeRecordingCodec() }.value
    let original = AyuRecordingOptions.read("circlet", defaults: defaults)
    defaults.set(false, forKey: prefix + "circlet.round_upload_status")
    let resolutions = [240, 384, 480, 640].enumerated().allSatisfy { index, side in
        defaults.set(index, forKey: prefix + "circlet.round_resolution")
        defaults.set(index, forKey: prefix + "circlet.bitrate")
        let options = AyuRecordingOptions.read("circlet", defaults: defaults)
        guard let transform = AyuChatMedia.roundTransform(size: size, preferred: .identity, options: options) else { return false }
        let center = CGPoint(x: 640, y: 360).applying(transform)
        return abs(center.x - CGFloat(side) / 2) < 0.001 && abs(center.y - CGFloat(side) / 2) < 0.001
            && options.bitrate == Int32(64000 + 32000 * index) && options.outgoingInfo(video: false).isEmpty
            && options.outgoingInfo(video: true).first?.flags.contains(.disableRoundUploadActivity) == true
    }
    checks["circlet"] = codec && resolutions && original.side == 640 && original.uploadStatus && original.bitrate == 64000
    let transformer = prefix + "media_transformer_ecubz."
    defaults.set(100, forKey: transformer + "crop_pct_v")
    defaults.set(0, forKey: transformer + "crop_pct_h")
    defaults.set("#8040a0", forKey: transformer + "vignette_color_hex")
    let options = AyuRecordingOptions.read("media_transformer_ecubz", defaults: defaults)
    let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 720, ty: 0)
    let rotated = AyuChatMedia.roundTransform(size: size, preferred: rotation, options: options)
    let edgeAligned = rotated.map { transform -> Bool in
        let edge = CGPoint(x: 560, y: 720).applying(transform)
        return abs(edge.x) < 0.001 && abs(edge.y) < 0.001
    } ?? false
    let roundComposition = AVMutableVideoComposition()
    options.applyVignette(to: roundComposition)
    let left = AyuChatMedia.roundTransform(size: size, preferred: .identity, options: options)?.tx
    checks["media_transformer_ecubz"] = codec && edgeAligned && left == 0 && options.size.width == 480
        && options.bitrate == nil && options.uploadStatus && options.color == 0x8040a0 && options.waveform
        && roundComposition.animationTool != nil && AyuRecordingOptions.read("unlimited_rounds", defaults: defaults) == AyuRecordingOptions()
    defaults.set(true, forKey: prefix + "extera_rpc")
    defaults.set(" Alias ", forKey: prefix + "extera_rpc.title")
    defaults.set("Band", forKey: prefix + "extera_rpc.artist")
    let labels = AyuExteraNowPlaying.Labels(defaults: defaults)
    let music = AyuExteraNowPlaying.metadata([MPMediaItemPropertyArtist: "Original", MPMediaItemPropertyAlbumTitle: "Album"], labels: labels)
    let voice = AyuExteraNowPlaying.metadata([MPMediaItemPropertyTitle: "Voice"], labels: labels)
    checks["extera_rpc"] = music?[MPMediaItemPropertyTitle] as? String == "Alias" && music?[MPMediaItemPropertyAlbumTitle] == nil && voice?[MPMediaItemPropertyTitle] as? String == "Voice"
    checks["music_editor"] = AyuTrackAdapter.trimRange(start: 1.25, end: 3.75)?.duration.seconds == 2.5 && AyuTrackAdapter.trimRange(start: 1, end: 0) == nil
    let composition = AVMutableComposition()
    func ramp(_ percent: Int, at time: Double, start: Float, end: Float) -> Bool {
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
        let mix = AyuChatMedia.overlayMix(track: track, duration: CMTime(value: 600, timescale: 600), percent: percent)
        var a: Float = 0, b: Float = 0
        var range = CMTimeRange.zero
        guard let parameters = mix.inputParameters.first, parameters.getVolumeRamp(for: CMTime(seconds: time, preferredTimescale: 600), startVolume: &a, endVolume: &b, timeRange: &range) else { return false }
        return a == start && b == end && parameters.trackID == track.trackID
    }
    checks["voice_soundpad"] = ramp(40, at: 0.005, start: 0, end: 0.4)
    checks["ayu_soundpad"] = ramp(75, at: 0.995, start: 0.75, end: 0)
    let card = AyuListenCounts.card(song: "Track", time: "0:30", fraction: 0.5)
    checks["nowfy"] = card.size == CGSize(width: 420, height: 220) && card.pngData() != AyuListenCounts.card(song: "Track", time: "0:30", fraction: 0).pngData()
    let stage = AyuPlayerStage(frame: .zero)
    defaults.set(true, forKey: prefix + "fullscreen_music_player")
    stage.artwork.image = card
    stage.refresh(defaults: defaults)
    let visible = !stage.isHidden
    stage.artwork.image = nil
    stage.refresh(defaults: defaults)
    checks["fullscreen_music_player"] = visible && stage.isHidden
    let appearance = AyuPlayerAppearance()
    defaults.set(true, forKey: prefix + "player_skins")
    defaults.set(2, forKey: prefix + "player_skins.theme")
    appearance.update(image: card, active: true, dark: false, defaults: defaults)
    checks["player_skins"] = appearance.accent == UIColor.systemOrange.withAlphaComponent(0.72) && !appearance.gradient.isHidden
    defaults.set(true, forKey: prefix + "gradient_mini_player")
    defaults.set(35, forKey: prefix + "gradient_mini_player.opacity")
    defaults.set(true, forKey: prefix + "audiovizualizer_plugin")
    defaults.set(32, forKey: prefix + "audiovizualizer_plugin.max_height_dp")
    appearance.update(image: card, active: true, dark: true, defaults: defaults)
    appearance.layout(width: 200, height: 80, left: 20, right: 20)
    let colors = appearance.gradient.colors as? [CGColor]
    checks["gradient_mini_player"] = colors?.count == 2 && abs((colors?.first?.alpha ?? 0) - 0.35) < 0.001
    appearance.level(Notification(name: Notification.Name("AyuMusicLevel"), object: NSNumber(value: 0.5)))
    let trace = appearance.meter.mask as? CAShapeLayer
    let drawn = (trace?.path?.boundingBox.height ?? 0) > 10
    appearance.update(image: nil, active: false, dark: false, defaults: defaults)
    checks["audiovizualizer_plugin"] = drawn && appearance.meter.isHidden && trace?.path == nil
    return checks
}
#endif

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

    func update(image: UIImage?, active: Bool, dark: Bool, defaults: UserDefaults = .standard) {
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

    @objc fileprivate func level(_ notification: Notification) {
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

    func refresh(defaults: UserDefaults = .standard) {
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
        let elapsed = self.clock.time > 0 ? CACurrentMediaTime() - self.clock.time : 0
        if let target = AyuTrackAdapter.clipPosition(position: self.clock.position, elapsed: elapsed, rate: self.clock.rate, duration: duration) {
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
        let song = [artist, title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " — ")
        if self.canExport, !song.isEmpty {
            if defaults.bool(forKey: "ayu.plugin.runtime.lyrics_genius") {
                add("Текст на Genius") { tools in
                    guard tools.canExport, defaults.bool(forKey: "ayu.plugin.runtime.lyrics_genius") else { return }
                    if let url = AyuTrackAdapter.genius(song) { UIApplication.shared.open(url) }
                }
            }
            for (id, label) in [("nowMediaRn", "Поделиться названием и временем"), ("nowfy", "Поделиться карточкой") ] where defaults.bool(forKey: "ayu.plugin.runtime." + id) {
                add(label) { [weak source] tools in
                    guard tools.canExport, let source, defaults.bool(forKey: "ayu.plugin.runtime." + id), let clock = AyuTrackAdapter.clock(position: position, duration: duration) else { return }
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
            let info = AyuTrackInfo(defaults)
            add(info.title) { tools in
                guard defaults.bool(forKey: "ayu.plugin.runtime.femboyaudioscope"), info == AyuTrackInfo(defaults) else { return }
                tools.inspect(file: file, path: path, duration: duration, info: info)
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

    private func inspect(file: TelegramMediaFile, path: String?, duration: Double, info: AyuTrackInfo) {
        guard let path else {
            self.message(info.details(name: file.fileName, mime: file.mimeType, bytes: file.size, duration: duration, streamRate: nil).joined(separator: "\n"))
            return
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        asset.loadValuesAsynchronously(forKeys: info.assetKeys) { [weak self] in
            let track = asset.tracks(withMediaType: .audio).first
            var result = info.details(name: file.fileName, mime: file.mimeType, bytes: file.size, duration: duration, streamRate: track.map { Double($0.estimatedDataRate) })
            if let format = track?.formatDescriptions.first {
                let description = format as! CMAudioFormatDescription
                if let audio = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    var codec = audio.mFormatID.bigEndian
                    let name = withUnsafeBytes(of: &codec) { String(decoding: $0, as: UTF8.self) }
                    result.append("\(name) · \(audio.mSampleRate) Hz · \(audio.mChannelsPerFrame) ch")
                    if audio.mBitsPerChannel > 0 { result.append("\(audio.mBitsPerChannel) bit") }
                }
            }
            if info.tags {
                for item in asset.commonMetadata.prefix(16) {
                    if let key = item.commonKey, let text = item.stringValue { result.append("\(key.rawValue) · \(text.prefix(128))") }
                }
            }
            let text = result.joined(separator: "\n")
            DispatchQueue.main.async {
                guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.femboyaudioscope"), info == AyuTrackInfo(),
                      let parent = self?.parent, parent.viewIfLoaded?.window != nil, parent.presentedViewController == nil else { return }
                self?.message(text)
            }
        }
    }

    private func trim(path: String, end: Double) {
        guard self.canExport, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.music_editor"), self.export == nil, let range = AyuTrackAdapter.trimRange(start: self.start, end: end) else { return }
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
        exporter.timeRange = range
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
