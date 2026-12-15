import Foundation
import UIKit
import AccountContext
import TelegramCore
import TelegramUIPreferences
import SwiftSignalKit

final class AyuRuntimeSurface: NSObject {
    private let defaults = UserDefaults.standard
    private let prefix = "ayu.plugin.runtime."
    private var dock: UIStackView?
    private var dockPeer: EnginePeer.Id?
    private var dockKey = ""
    private var targets: [EnginePeer.Id] = []
    private var open: ((EnginePeer.Id) -> Void)?
    private var subscriptions = DisposableSet()
    private var pet: AyuWalkingPet?
    private var weather: AyuWeatherTint?

    deinit { self.subscriptions.dispose() }

    func switchTheme(_ context: AccountContext) {
        let key = self.prefix + "theme_per_account"
        let account = String(context.account.peerId.toInt64())
        let defaults = self.defaults
        let target = defaults.bool(forKey: key) ? account : nil
        // Read the outgoing settings inside the same serialized transaction as the switch.
        let _ = updatePresentationThemeSettingsInteractively(accountManager: context.sharedContext.accountManager) { current in
            Self.theme(current, target: target, defaults: defaults, key: key)
        }.startStandalone()
    }

    private static func theme(_ current: PresentationThemeSettings, target: String?, defaults: UserDefaults, key: String) -> PresentationThemeSettings {
        let active = key + ".activeAccount"
        let previous = defaults.string(forKey: active)
        guard previous != target else { return current }
        let storage = key + ".saved."
        func applying(_ source: PresentationThemeSettings, to base: PresentationThemeSettings) -> PresentationThemeSettings {
            var result = base
            result.theme = source.theme
            result.themeSpecificAccentColors = source.themeSpecificAccentColors
            result.themePreferredBaseTheme = source.themePreferredBaseTheme
            result.automaticThemeSwitchSetting = source.automaticThemeSwitchSetting
            return result
        }
        guard let data = EnginePreferencesEntry(applying(current, to: .defaultSettings))?.data else { return current }
        defaults.set(data, forKey: storage + (previous ?? "shared"))
        defaults.set(target, forKey: active)
        for name in [target ?? "shared", "shared"] {
            if let saved = defaults.data(forKey: storage + name), let settings = EnginePreferencesEntry(data: saved).get(PresentationThemeSettings.self) {
                return applying(settings, to: current)
            }
        }
        return current
    }

    func reset(_ id: String) {
        switch id {
        case "docky":
            self.subscriptions.dispose()
            self.subscriptions = DisposableSet()
            self.dock?.removeFromSuperview()
            self.dock = nil
            self.dockPeer = nil
            self.open = nil
        case "shimeji":
            self.pet?.layer.removeAllAnimations()
            self.pet?.removeFromSuperview()
            self.pet = nil
        case "dynamic_backgrounds":
            self.weather?.removeFromSuperview()
            self.weather = nil
        default: break
        }
    }

    func update(in view: UIView, context: AccountContext, visible: Bool, chat: ChatController?, list: Bool, open: @escaping (EnginePeer.Id) -> Void) {
        if visible && (list || chat != nil) && self.defaults.bool(forKey: self.prefix + "dynamic_backgrounds") {
            if self.weather == nil {
                let weather = AyuWeatherTint(frame: view.bounds)
                view.addSubview(weather)
                self.weather = weather
                weather.refresh()
            }
            self.weather?.frame = view.bounds
        } else if self.weather != nil { self.reset("dynamic_backgrounds") }

        if visible, let id = chat?.chatLocation.peerId, self.defaults.bool(forKey: self.prefix + "docky") {
            let key = self.prefix + "docky.favorites." + String(context.account.peerId.toInt64())
            if self.dockPeer != id || self.dockKey != key {
                self.reset("docky")
                self.dockPeer = id
                self.dockKey = key
                self.open = open
                let stack = UIStackView()
                stack.axis = .vertical
                stack.spacing = 4
                self.dock = stack
                view.addSubview(stack)
                self.populateDock(context)
            }
            if let dock = self.dock {
                let left = self.defaults.bool(forKey: self.prefix + "docky.docky_invert_side")
                let height = CGFloat(dock.arrangedSubviews.count * 44 - 4)
                dock.frame = CGRect(x: left ? view.safeAreaInsets.left + 4 : view.bounds.width - view.safeAreaInsets.right - 44, y: max(view.safeAreaInsets.top, view.bounds.midY - height / 2), width: 40, height: height)
            }
        } else if self.dock != nil { self.reset("docky") }

        if visible && self.defaults.bool(forKey: self.prefix + "shimeji") {
            if self.pet == nil {
                let pet = AyuWalkingPet()
                let size = CGFloat(max(24, min(88, self.defaults.object(forKey: self.prefix + "shimeji.scale") as? Int ?? 42)))
                pet.bounds.size = CGSize(width: size + 8, height: size + 8)
                pet.text = "🐈"
                pet.textAlignment = .center
                pet.font = UIFont.systemFont(ofSize: size)
                pet.isUserInteractionEnabled = self.defaults.object(forKey: self.prefix + "shimeji.drag_enabled") as? Bool ?? true
                pet.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(self.drag(_:))))
                view.addSubview(pet)
                self.pet = pet
                let offset = CGFloat(max(0, min(300, self.defaults.object(forKey: self.prefix + "shimeji.bottom_offset") as? Int ?? 90)))
                pet.center = CGPoint(x: pet.bounds.midX + view.safeAreaInsets.left, y: max(pet.bounds.midY + view.safeAreaInsets.top, view.bounds.height - view.safeAreaInsets.bottom - offset - pet.bounds.midY))
                self.walk(pet, in: view)
            } else if let pet = self.pet, view.bounds.width > pet.bounds.width, view.bounds.height > pet.bounds.height, !view.bounds.contains(pet.frame) {
                self.reset("shimeji")
                view.setNeedsLayout()
            }
        } else if self.pet != nil { self.reset("shimeji") }
    }

    private func populateDock(_ context: AccountContext) {
        guard let dock = self.dock, let current = self.dockPeer else { return }
        self.targets = Self.favorites(self.defaults.stringArray(forKey: self.dockKey) ?? []).map { EnginePeer.Id($0) }
        let button = UIButton(type: .system)
        button.backgroundColor = .secondarySystemBackground
        button.layer.cornerRadius = 20
        button.setTitle(self.targets.contains(current) ? "★" : "☆", for: .normal)
        button.accessibilityLabel = self.targets.contains(current) ? "Убрать из дока" : "Закрепить в доке"
        button.addTarget(self, action: #selector(self.toggleFavorite), for: .touchUpInside)
        dock.addArrangedSubview(button)
        dock.distribution = .fillEqually
        for (index, id) in self.targets.enumerated() where id != current {
            let item = UIButton(type: .system)
            item.backgroundColor = .secondarySystemBackground
            item.layer.cornerRadius = 20
            item.tag = index
            item.isEnabled = false
            item.addTarget(self, action: #selector(self.openFavorite(_:)), for: .touchUpInside)
            dock.addArrangedSubview(item)
            self.subscriptions.add((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
            |> deliverOnMainQueue).start(next: { [weak item] peer in
                guard let peer else { item?.isHidden = true; return }
                item?.isEnabled = true
                item?.accessibilityLabel = peer.compactDisplayTitle
                item?.setTitle(String(peer.compactDisplayTitle.prefix(2)), for: .normal)
            }))
        }
    }

    private static func favorites(_ strings: [String]) -> [Int64] {
        var ids: [Int64] = []
        for value in strings {
            guard let id = Int64(value), id != 0, !ids.contains(id) else { continue }
            ids.append(id)
            if ids.count == 5 { break }
        }
        return ids
    }

    @objc private func toggleFavorite() {
        guard let current = self.dockPeer, let view = self.dock?.superview else { return }
        if self.targets.contains(current) { self.targets.removeAll { $0 == current } }
        else { self.targets.insert(current, at: 0) }
        self.defaults.set(self.targets.prefix(5).map { String($0.toInt64()) }, forKey: self.dockKey)
        self.reset("docky")
        view.setNeedsLayout()
    }

    @objc private func openFavorite(_ sender: UIButton) {
        if self.targets.indices.contains(sender.tag) { self.open?(self.targets[sender.tag]) }
    }

    private func walk(_ pet: UILabel, in view: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let walk = CAKeyframeAnimation(keyPath: "position.x")
        walk.values = [pet.center.x, view.bounds.width - view.safeAreaInsets.right - pet.bounds.midX, view.safeAreaInsets.left + pet.bounds.midX, pet.center.x]
        walk.calculationMode = .paced
        walk.duration = 18
        walk.repeatCount = .infinity
        pet.layer.add(walk, forKey: "walk")
        let step = CABasicAnimation(keyPath: "transform.translation.y")
        step.toValue = -4
        step.duration = 0.22
        step.autoreverses = true
        step.repeatCount = .infinity
        pet.layer.add(step, forKey: "step")
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard let pet = self.pet, let view = pet.superview else { return }
        pet.layer.removeAllAnimations()
        let p = gesture.location(in: view)
        pet.center = Self.petPosition(p, size: pet.bounds.size, area: view.safeAreaLayoutGuide.layoutFrame)
        if gesture.state == .ended || gesture.state == .cancelled { self.walk(pet, in: view) }
    }

    private static func petPosition(_ point: CGPoint, size: CGSize, area: CGRect) -> CGPoint {
        let dx = min(size.width, area.width) / 2
        let dy = min(size.height, area.height) / 2
        return CGPoint(x: min(area.maxX - dx, max(area.minX + dx, point.x)), y: min(area.maxY - dy, max(area.minY + dy, point.y)))
    }

    #if targetEnvironment(simulator)
    @MainActor static func behaviorProbe(defaults: UserDefaults) -> [String: Bool] {
        let key = "ayu.plugin.runtime.theme_per_account"
        let shared = PresentationThemeSettings.defaultSettings
        var custom = theme(shared, target: "1", defaults: defaults, key: key)
        custom.theme = .builtin(.night)
        let second = theme(custom, target: "2", defaults: defaults, key: key)
        let restored = theme(second, target: "1", defaults: defaults, key: key)
        let disabled = theme(restored, target: nil, defaults: defaults, key: key)
        let position = petPosition(CGPoint(x: -1, y: 900), size: CGSize(width: 50, height: 50), area: CGRect(x: 20, y: 40, width: 300, height: 600))
        return [
            "theme_per_account": second.theme == shared.theme && restored.theme == custom.theme && disabled.theme == shared.theme && defaults.string(forKey: key + ".activeAccount") == nil,
            "docky": favorites(["0", "1", "1", "bad", "9007199254740993", "3", "4", "5", "6"]) == [1, 9007199254740993, 3, 4, 5],
            "shimeji": position == CGPoint(x: 45, y: 615),
            "dynamic_backgrounds": AyuWeatherTint.sky(95, hour: 12) == .systemPurple && AyuWeatherTint.sky(85, hour: 12) == .white && AyuWeatherTint.sky(0, hour: 23) == .systemIndigo
        ]
    }
    #endif
}

private final class AyuWalkingPet: UILabel {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let shown = self.layer.presentation(), let parent = self.superview else { return super.point(inside: point, with: event) }
        return shown.frame.contains(self.convert(point, to: parent))
    }
}

private final class AyuWeatherTint: UIView {
    private let gradient = CAGradientLayer()
    private var request: URLSessionDataTask?
    private var timer: Foundation.Timer?
    private static var cached: (city: String, code: Int, date: Date)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.layer.addSublayer(self.gradient)
        self.timer = Foundation.Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.refresh() }
    }

    required init?(coder: NSCoder) { return nil }

    deinit {
        self.timer?.invalidate()
        self.request?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.gradient.frame = self.bounds
    }

    static func sky(_ code: Int, hour: Int) -> UIColor {
        switch code {
        case 95...99: return .systemPurple
        case 71...77, 85...86: return .white
        case 51...94: return .systemBlue
        case 3...50: return .gray
        default: return (6..<18).contains(hour) ? .systemTeal : .systemIndigo
        }
    }

    private func paint(_ code: Int) {
        let hour = Calendar.current.component(.hour, from: Date())
        let sky = Self.sky(code, hour: hour)
        let horizon: UIColor = (6...8).contains(hour) || (17...19).contains(hour) ? .systemOrange : sky
        self.gradient.colors = [sky.withAlphaComponent(0.18).cgColor, sky.withAlphaComponent(0.025).cgColor, horizon.withAlphaComponent(0.11).cgColor]
    }

    func refresh() {
        let city = UserDefaults.standard.string(forKey: "ayu.plugin.runtime.dynamic_backgrounds.city")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let cached = Self.cached, cached.city == city, Date().timeIntervalSince(cached.date) < 1800 {
            self.paint(cached.code)
            return
        }
        self.paint(0)
        guard !city.isEmpty, var address = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search") else { return }
        address.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "1")]
        guard let url = address.url else { return }
        self.request = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let match = (result["results"] as? [[String: Any]])?.first,
                  let lat = match["latitude"] as? Double, let lon = match["longitude"] as? Double,
                  let forecast = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=weather_code") else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.request = URLSession.shared.dataTask(with: forecast) { [weak self] data, _, _ in
                    guard let data, let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let current = result["current"] as? [String: Any], let code = current["weather_code"] as? Int else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        Self.cached = (city, code, Date())
                        self.paint(code)
                    }
                }
                self.request?.resume()
            }
        }
        self.request?.resume()
    }
}
