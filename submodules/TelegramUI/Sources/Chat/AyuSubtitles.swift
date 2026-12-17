import Foundation
import AVFoundation
import UIKit

struct AyuSubtitles {
    enum Preference: Int { case auto, russian, english, ukrainian, file, off }
    let preference: Preference
    let scale: Double

    init(_ defaults: UserDefaults = .standard) {
        let prefix = "ayu.plugin.runtime.subtitles_plus."
        self.preference = Preference(rawValue: defaults.integer(forKey: prefix + "language_ui")) ?? .auto
        let sizes = [0.8, 0.9, 1.0, 1.1, 1.25, 1.5]
        let index = Int(defaults.string(forKey: prefix + "scale_ui") ?? "") ?? 2
        self.scale = sizes.indices.contains(index) ? sizes[index] : 1
    }

    func preferred(_ languages: [String], system: [String] = Locale.preferredLanguages) -> Int? {
        func code(_ value: String) -> String {
            let short = String(value.lowercased().prefix { $0 != "-" && $0 != "_" })
            return ["rus": "ru", "eng": "en", "ukr": "uk"][short] ?? short
        }
        let codes = languages.map(code)
        let choices: [String]
        switch self.preference {
        case .auto: choices = system.map(code)
        case .russian: choices = ["ru"]
        case .english: choices = ["en"]
        case .ukrainian: choices = ["uk"]
        case .file, .off: return nil
        }
        for language in choices where !language.isEmpty {
            if let index = codes.firstIndex(of: language) { return index }
        }
        return nil
    }

    struct Timeline {
        private struct Cue {
            let start: Int
            let end: Int
            let text: String
        }
        private let cues: [Cue]
        private let ends: [Int]

        private static func timestamp(_ input: Substring) -> Int? {
            let parts = input.trimmingCharacters(in: .whitespaces).split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "." })
            guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let h = Int(parts[0]), h < 100, let m = Int(parts[1]), m < 60, let s = Int(parts[2]), s < 60,
                  (1...3).contains(parts[3].count), let ms = Int(parts[3]) else { return nil }
            return ((h * 60 + m) * 60 + s) * 1000 + ms * [0, 100, 10, 1][parts[3].count]
        }

        init?(_ data: Data) {
            guard data.count <= 2 * 1024 * 1024, let source = String(data: data, encoding: .utf8), !source.utf8.contains(0) else { return nil }
            var cues: [Cue] = []
            var events = false
            var columns = (start: 1, end: 2, text: 9)
            for raw in source.split(whereSeparator: { $0.isNewline }) {
                let line = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
                if line.hasPrefix("[") { events = line.lowercased() == "[events]"; continue }
                guard events, line.utf8.count <= 8192, let colon = line.firstIndex(of: ":") else { continue }
                let body = line[line.index(after: colon)...]
                switch line[..<colon].lowercased() {
                case "format":
                    let names = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    guard names.count <= 32, names.last == "text", let start = names.firstIndex(of: "start"), let end = names.firstIndex(of: "end") else { return nil }
                    columns = (start, end, names.count - 1)
                case "dialogue":
                    let values = body.split(separator: ",", maxSplits: columns.text, omittingEmptySubsequences: false)
                    guard values.count > columns.text, let start = Self.timestamp(values[columns.start]), let end = Self.timestamp(values[columns.end]), start < end else { continue }
                    // Read only dialogue text. Ignore ASS instructions, drawings and embedded resources.
                    var text = ""
                    var inside = false
                    for char in values[columns.text] {
                        if char == "{" { inside = true }
                        else if char == "}" { inside = false }
                        else if !inside { text.append(char) }
                    }
                    text = text.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, text.utf16.count <= 1024, !values[columns.text].contains("\\p1") else { continue }
                    guard cues.count < 20000 else { return nil }
                    cues.append(Cue(start: start, end: end, text: text))
                default: break
                }
            }
            guard !cues.isEmpty else { return nil }
            cues.sort { $0.start < $1.start }
            var maximum = 0
            self.ends = cues.map { maximum = max(maximum, $0.end); return maximum }
            self.cues = cues
        }

        func text(at seconds: Double) -> String? {
            guard seconds.isFinite, seconds >= 0, seconds < 360000 else { return nil }
            let time = Int((seconds * 1000).rounded())
            var low = 0, high = self.cues.count
            while low < high {
                let mid = (low + high) / 2
                if self.cues[mid].start <= time { low = mid + 1 } else { high = mid }
            }
            var lines: [String] = []
            for i in (max(0, low - 64)..<low).reversed() {
                if self.ends[i] <= time || lines.count == 3 { break }
                let cue = self.cues[i]
                if cue.end > time { lines.append(cue.text) }
            }
            return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
        }
    }

    #if targetEnvironment(simulator)
    static func probe(_ defaults: UserDefaults) -> Bool {
        let data = Data("\u{feff}[Events]\r\nFormat: Start, End, Text\r\nDialogue: 0:00:02.00,0:00:03.00,👋\r\nDialogue: 0:00:01.25,0:00:02.50,{\\i1}Привет, мир\\Nтест\r\nDialogue: 0:00:15.01,0:00:01.00,skip".utf8)
        guard let timeline = Timeline(data), timeline.text(at: 0.5) == nil, timeline.text(at: 2.2) == "Привет, мир\nтест\n👋",
              timeline.text(at: 2.5) == "👋", timeline.text(at: 3) == nil, timeline.text(at: 1.25) == "Привет, мир\nтест",
              timeline.text(at: .nan) == nil, Timeline(Data("[Events]\nDialogue: bad".utf8)) == nil else { return false }
        let languages = ["ukr", "ru-RU", "en_US"]
        for (index, expected) in [2, 1, 2, 0, nil, nil].enumerated() {
            defaults.set(index, forKey: "ayu.plugin.runtime.subtitles_plus.language_ui")
            defaults.set(index, forKey: "ayu.plugin.runtime.subtitles_plus.scale_ui")
            let setting = Self(defaults)
            guard setting.preferred(languages, system: ["de", "en"]) == expected, setting.scale == [0.8, 0.9, 1.0, 1.1, 1.25, 1.5][index] else { return false }
        }
        return true
    }
    #endif
}

final class AyuSubtitleOverlay: UIView {
    private let label = UILabel()
    private weak var player: AVPlayer?
    private var observation: Any?

    init(host: UIView, scale: Double) {
        super.init(frame: host.bounds)
        self.isUserInteractionEnabled = false
        self.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.label.textColor = .white
        self.label.textAlignment = .center
        self.label.numberOfLines = 0
        self.label.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        self.label.font = .systemFont(ofSize: CGFloat(18 * scale), weight: .semibold)
        self.addSubview(self.label)
        host.addSubview(self)
    }
    required init?(coder: NSCoder) { nil }

    func follow(_ player: AVPlayer, timeline: AyuSubtitles.Timeline) {
        self.player = player
        self.observation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            self?.display(timeline.text(at: time.seconds))
        }
    }

    deinit {
        if let observation { self.player?.removeTimeObserver(observation) }
    }

    private func display(_ text: String?) {
        guard self.label.text != text else { return }
        self.label.text = text
        self.label.isHidden = text == nil
        self.setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = self.bounds.inset(by: self.safeAreaInsets).insetBy(dx: 16, dy: 0)
        let bottom = rect.maxY - min(112, rect.height * 0.32)
        let available = max(0, bottom - rect.minY - 48)
        guard rect.width > 0, available > 0 else { self.label.frame = .zero; return }
        let size = self.label.sizeThatFits(CGSize(width: rect.width, height: .greatestFiniteMagnitude))
        let height = min(available, ceil(size.height) + 6)
        self.label.frame = CGRect(x: rect.minX, y: bottom - height, width: rect.width, height: height)
    }

    #if targetEnvironment(simulator)
    private static func playerLifetime(_ window: UIWindow) -> Bool {
        guard let timeline = AyuSubtitles.Timeline(Data("[Events]\nFormat: Start, End, Text\nDialogue: 0:00:00.00,0:00:01.00,Проверка".utf8)) else { return false }
        let player = AVPlayer()
        weak var attached: AyuSubtitleOverlay?
        let observed = autoreleasepool { () -> Bool in
            let overlay = AyuSubtitleOverlay(host: window, scale: 1)
            overlay.follow(player, timeline: timeline)
            attached = overlay
            return overlay.observation != nil && overlay.player === player
        }
        let retained = attached?.superview === window
        autoreleasepool { attached?.removeFromSuperview() }
        return withExtendedLifetime(player) { observed && retained && attached == nil }
    }

    static func preview(_ window: UIWindow) async throws -> Bool {
        guard Self.playerLifetime(window) else { return false }
        let overlay = AyuSubtitleOverlay(host: window, scale: 1.5)
        defer { overlay.removeFromSuperview() }
        overlay.display("Вечерний поезд\nприбывает в 20:15")
        overlay.layoutIfNeeded()
        let frame = overlay.label.frame
        try await Task.sleep(nanoseconds: 650_000_000)
        overlay.display("Встречаемся у входа 👋")
        overlay.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 650_000_000)
        let second = overlay.label.frame
        overlay.display(nil)
        return frame.height > 0 && second.height > 0 && frame.maxY == second.maxY && overlay.bounds.contains(frame) && overlay.bounds.contains(second) && overlay.label.isHidden && !overlay.isUserInteractionEnabled
    }
    #endif
}
