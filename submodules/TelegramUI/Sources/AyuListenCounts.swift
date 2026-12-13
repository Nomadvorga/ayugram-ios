import UIKit

enum AyuListenCounts {
    static func increment<T>(account: T, skipped: Bool) {
        let key = "ayu.music.count.\(account)." + (skipped ? "skip" : "start")
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }

    static func summary(account: String) -> String {
        let key = "ayu.music.count.\(account)."
        let defaults = UserDefaults.standard
        return "Запусков: \(defaults.integer(forKey: key + "start"))\nРанних пропусков: \(defaults.integer(forKey: key + "skip"))"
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
