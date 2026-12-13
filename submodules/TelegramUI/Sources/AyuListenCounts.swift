import UIKit

enum AyuListenCounts {
    struct Session {
        private var last: (position: Double, clock: Double, rate: Double, seek: Int)?
        private var pausedAt: Double?
        private var started = false
        private var counted = false
        private var skipped = false
        private var pending = 0.0
        private(set) var listened = 0.0

        mutating func update(account: String, position: Double, duration: Double, clock: Double, rate: Double, seek: Int, stats: Bool) {
            guard position.isFinite, clock.isFinite, rate.isFinite else { return }
            if let last, position < 5 && last.position - position > 10 || (pausedAt.map { clock - $0 > 120 } ?? false) {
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
                AyuListenCounts.increment(account: account, skipped: false)
            }
            if !self.counted && self.listened >= 2 && (self.listened >= 30 || (duration > 0 && self.listened >= duration * 0.5)) {
                self.counted = true
                let key = "ayu.music.count.\(account).play"
                UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key)
            }
            if self.pending >= 10 || rate == 0 { self.flush(account: account) }
        }

        mutating func skip(account: String) {
            guard self.started, !self.skipped else { return }
            self.skipped = true
            AyuListenCounts.increment(account: account, skipped: true)
        }

        private mutating func flush(account: String) {
            guard self.pending > 0 else { return }
            let key = "ayu.music.count.\(account).seconds"
            UserDefaults.standard.set(UserDefaults.standard.double(forKey: key) + self.pending, forKey: key)
            self.pending = 0
        }

        mutating func finish(account: String) {
            self.flush(account: account)
            self = Session()
        }
    }

    static func increment<T>(account: T, skipped: Bool) {
        let key = "ayu.music.count.\(account)." + (skipped ? "skip" : "start")
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }

    static func summary(account: String, russian: Bool) -> String {
        let key = "ayu.music.count.\(account)."
        let defaults = UserDefaults.standard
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
