import UIKit

enum AyuPlaybackAdapter {
    static func updateLibrary<Entry: Codable>(_ type: Entry.Type, defaults: UserDefaults, key: String, change: (inout [Entry]) -> Void) {
        guard defaults.bool(forKey: "ayu.plugin.runtime.voice_collector") else { return }
        var entries: [Entry] = []
        if let data = defaults.data(forKey: key) {
            guard let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return }
            entries = saved
        }
        change(&entries)
        if let data = try? JSONEncoder().encode(Array(entries.prefix(100))) { defaults.set(data, forKey: key) }
    }

    static func startTime(requested: Double?, switching: Bool, reset: Bool) -> Double? {
        if switching && reset { return 0 }
        guard let requested, requested.isFinite, requested >= 0 else { return nil }
        return requested
    }

    static func seek(position: Double, delta: Double, duration: Double) -> Double? {
        guard position.isFinite, delta.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(duration, max(0, position + delta))
    }

    static func earlySkip(position: Double, duration: Double, listened: Double) -> Bool {
        return duration > 0 && position < duration * 0.3 && listened < 30 && listened < duration * 0.5
    }

    static func adjacent(current: Int32, next: Int32, sameChat: Bool) -> Bool {
        return sameChat && abs(Int64(current) - Int64(next)) == 1
    }

    static func chapters(_ values: [Int], adding second: Int? = nil, removing removed: Int? = nil) -> [Int] {
        var valid = Set(values.filter { $0 >= 0 && $0 <= Int(Int32.max) && $0 != removed })
        if let second, valid.count < 50, second >= 0, second <= Int(Int32.max) { valid.insert(second) }
        return Array(valid.sorted().prefix(50))
    }
}

enum AyuListenCounts {
    struct Session {
        private let defaults: UserDefaults

        init(defaults: UserDefaults = .standard) {
            self.defaults = defaults
        }

        private var last: (position: Double, clock: Double, rate: Double, seek: Int)?
        private var pausedAt: Double?
        private var started = false
        private var counted = false
        private var skipped = false
        private var pending = 0.0
        private(set) var listened = 0.0

        mutating func update(account: String, position: Double, duration: Double, clock: Double, rate: Double, seek: Int, stats: Bool) {
            guard position.isFinite, clock.isFinite, rate.isFinite else { return }
            if let last, (last.seek == seek && position < 5 && last.position - position > 10) || (pausedAt.map { clock - $0 > 120 } ?? false) {
                self.finish(account: account)
            }
            if let last, last.rate > 0, last.seek == seek, clock > last.clock, position > last.position {
                // A faster playback rate advances the file faster, not the listening clock.
                let seconds = min(clock - last.clock, (position - last.position) / last.rate)
                self.listened += seconds
                if stats { self.pending += seconds }
            }
            self.last = (position, clock, rate, seek)
            self.pausedAt = rate > 0 ? nil : self.pausedAt ?? clock
            guard stats else { return }
            if !self.started && rate > 0 {
                self.started = true
                AyuListenCounts.increment(account: account, skipped: false, defaults: self.defaults)
            }
            if !self.counted && self.listened >= 2 && (self.listened >= 30 || (duration > 0 && self.listened >= duration * 0.5)) {
                self.counted = true
                let key = "ayu.music.count.\(account).play"
                self.defaults.set(self.defaults.integer(forKey: key) + 1, forKey: key)
            }
            if self.pending >= 10 || rate == 0 { self.flush(account: account) }
        }

        mutating func skip(account: String) {
            guard self.started, !self.skipped, !self.counted else { return }
            self.skipped = true
            AyuListenCounts.increment(account: account, skipped: true, defaults: self.defaults)
        }

        private mutating func flush(account: String) {
            guard self.pending > 0 else { return }
            let key = "ayu.music.count.\(account).seconds"
            self.defaults.set(self.defaults.double(forKey: key) + self.pending, forKey: key)
            self.pending = 0
        }

        mutating func finish(account: String) {
            self.flush(account: account)
            self = Session(defaults: self.defaults)
        }
    }

    static func increment<T>(account: T, skipped: Bool, defaults: UserDefaults = .standard) {
        let key = "ayu.music.count.\(account)." + (skipped ? "skip" : "start")
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }

    static func summary(account: String, russian: Bool, defaults: UserDefaults = .standard) -> String {
        let key = "ayu.music.count.\(account)."
        let seconds = Int(defaults.double(forKey: key + "seconds"))
        let time = String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        if !russian {
            return "Starts: \(defaults.integer(forKey: key + "start"))\nPlays: \(defaults.integer(forKey: key + "play"))\nTime: \(time)\nEarly skips: \(defaults.integer(forKey: key + "skip"))"
        }
        return "Запусков: \(defaults.integer(forKey: key + "start"))\nПрослушиваний: \(defaults.integer(forKey: key + "play"))\nВремя: \(time)\nРанних пропусков: \(defaults.integer(forKey: key + "skip"))"
    }

    static func card(song: String, time: String, fraction: Double) -> UIImage {
        let size = CGSize(width: 420, height: 220)
        return UIGraphicsImageRenderer(size: size).image { context in
            let ink = UIColor(red: 0.07, green: 0.14, blue: 0.19, alpha: 1)
            let mint = UIColor(red: 0.54, green: 0.94, blue: 0.8, alpha: 1)
            ink.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (song as NSString).draw(in: CGRect(x: 28, y: 30, width: 364, height: 104), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.white])
            (time as NSString).draw(at: CGPoint(x: 28, y: 146), withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .medium), .foregroundColor: mint])
            UIColor.white.withAlphaComponent(0.2).setFill()
            context.fill(CGRect(x: 28, y: 182, width: 364, height: 5))
            mint.setFill()
            context.fill(CGRect(x: 28, y: 182, width: 364 * CGFloat(min(1, max(0, fraction))), height: 5))
        }
    }
}
