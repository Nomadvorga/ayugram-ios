import UIKit
import SceneKit

final class AyuTapGame: UIViewController {
    private let key = "ayu.plugin.runtime.altushka_clicker_pg.progress"
    private let score = UILabel()
    private let upgrade = UIButton(type: .system)
    private let idle = UIButton(type: .system)
    private var balance = 0
    private var power = 1
    private var rate = 0
    private var stamp = Int(Date().timeIntervalSince1970)
    private var clock: Timer?
    private var combo = 0
    private var lastTap: TimeInterval = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.12, green: 0.08, blue: 0.2, alpha: 1)
        if let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] {
            balance = saved["balance"] ?? 0
            power = saved["power"] ?? 1
            rate = saved["rate"] ?? 0
            stamp = saved["stamp"] ?? stamp
        }
        score.font = .monospacedDigitSystemFont(ofSize: 21, weight: .bold)
        score.textColor = .white
        score.numberOfLines = 0
        score.textAlignment = .center
        let tap = UIButton(type: .custom)
        tap.setTitle("👩🏻‍🎤", for: .normal)
        tap.titleLabel?.font = .systemFont(ofSize: 100)
        tap.accessibilityLabel = "Получить сердца"
        tap.addTarget(self, action: #selector(earn), for: .touchDown)
        upgrade.addTarget(self, action: #selector(buyPower), for: .touchUpInside)
        idle.addTarget(self, action: #selector(buyIdle), for: .touchUpInside)
        let close = UIButton(type: .system)
        close.setTitle("Закрыть", for: .normal)
        close.addTarget(self, action: #selector(finish), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [score, tap, upgrade, idle, close])
        stack.axis = .vertical
        stack.tintColor = UIColor(red: 1, green: 0.65, blue: 0.84, alpha: 1)
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor), stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor), stack.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.94)])
        update()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, AyuCommandTools.enabled("altushka_clicker_pg") else { timer.invalidate(); return }
            self.update()
        }
    }
    deinit { clock?.invalidate() }
    @objc private func finish() { dismiss(animated: true) }
    @objc private func earn() {
        let now = ProcessInfo.processInfo.systemUptime
        combo = now - lastTap < 0.7 ? min(40, combo + 1) : 0
        lastTap = now
        balance += power * (1 + combo / 10)
        update()
    }
    @objc private func buyPower() {
        guard balance >= power * 15 else { return }
        balance -= power * 15
        power += 1
        update()
    }
    @objc private func buyIdle() {
        guard balance >= (rate + 1) * 50 else { return }
        balance -= (rate + 1) * 50
        rate += 1
        update()
    }
    private func update() {
        let now = Int(Date().timeIntervalSince1970)
        balance += Self.idleIncome(now: now, stamp: stamp, rate: rate)
        stamp = now
        if ProcessInfo.processInfo.systemUptime - lastTap >= 0.7 { combo = 0 }
        score.text = "♥ \(balance)\n+\(power) × \(1 + combo / 10)   ·   +\(rate)/с"
        upgrade.setTitle("Усилить тап · \(power * 15) ♥", for: .normal)
        idle.setTitle("Автосбор · \((rate + 1) * 50) ♥", for: .normal)
        upgrade.isEnabled = balance >= power * 15
        idle.isEnabled = balance >= (rate + 1) * 50
        UserDefaults.standard.set(["balance": balance, "stamp": stamp, "power": power, "rate": rate], forKey: key)
    }

    static func idleIncome(now: Int, stamp: Int, rate: Int) -> Int {
        let elapsed = min(28800, max(0, now - max(0, stamp)))
        return elapsed * max(0, min(Int.max / 28800, rate))
    }
}

final class AyuStella: SCNView {
    private let avatar = SCNNode()
    static func show(in host: UIView) {
        if let existing = host.subviews.first(where: { $0 is AyuStella }) { existing.removeFromSuperview(); return }
        let width = CGFloat(min(200, max(80, UserDefaults.standard.object(forKey: "ayu.plugin.runtime.stella.size") as? Int ?? 128)))
        let view = AyuStella(frame: Self.initialFrame(width: width, area: host.safeAreaLayoutGuide.layoutFrame))
        view.backgroundColor = .clear
        view.isOpaque = false
        view.autoenablesDefaultLighting = true
        view.scene = SCNScene()
        view.scene?.rootNode.addChildNode(view.avatar)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.position = SCNVector3(0, 0, 5)
        view.scene?.rootNode.addChildNode(camera)
        view.pointOfView = camera
        view.build()
        view.addGestureRecognizer(UIPanGestureRecognizer(target: view, action: #selector(drag(_:))))
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(turn)))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: view, action: #selector(hide)))
        NotificationCenter.default.addObserver(view, selector: #selector(settingsChanged), name: Notification.Name("AyuPluginRuntimeChanged"), object: nil)
        host.addSubview(view)
    }
    static func initialFrame(width: CGFloat, area: CGRect) -> CGRect {
        let side = min(width, area.width, area.height)
        return CGRect(x: area.maxX - side, y: area.midY - side / 2, width: side, height: side)
    }
    private func build() {
        func part(_ color: UIColor, _ position: SCNVector3, _ scale: SCNVector3) {
            let sphere = SCNSphere(radius: 1)
            sphere.firstMaterial?.diffuse.contents = color
            let node = SCNNode(geometry: sphere)
            node.position = position
            node.scale = scale
            avatar.addChildNode(node)
        }
        let lilac = UIColor(red: 0.53, green: 0.37, blue: 0.88, alpha: 1)
        let skin = UIColor(red: 1, green: 0.85, blue: 0.75, alpha: 1)
        part(lilac, SCNVector3(0, 0.5, -0.25), SCNVector3(1.46, 1.5, 1.2))
        part(skin, SCNVector3(0, 0.36, 0.3), SCNVector3(1.22, 1.2, 1.05))
        part(lilac, SCNVector3(0, 1.33, 0.8), SCNVector3(1.16, 0.47, 0.56))
        part(.systemPink, SCNVector3(0, -0.17, 1.27), SCNVector3(0.18, 0.08, 0.05))
        part(.systemIndigo, SCNVector3(0, -1.26, 0), SCNVector3(0.86, 0.93, 0.6))
        part(.systemYellow, SCNVector3(0, -1.05, 0.61), SCNVector3(0.17, 0.17, 0.1))
        for side: Float in [-1, 1] {
            part(lilac, SCNVector3(side * 1.45, -0.23, -0.1), SCNVector3(0.49, 1.36, 0.5))
            part(.systemPink, SCNVector3(side * 1.31, 0.9, 0.2), SCNVector3(0.33, 0.3, 0.36))
            part(.black, SCNVector3(side * 0.44, 0.36, 1.28), SCNVector3(0.17, 0.29, 0.12))
            part(.white, SCNVector3(side * 0.44, 0.47, 1.39), SCNVector3(0.065, 0.08, 0.03))
            part(skin, SCNVector3(side * 0.83, -1.3, 0.2), SCNVector3(0.2, 0.37, 0.24))
        }
    }
    @objc private func settingsChanged() { if !AyuCommandTools.enabled("stella") { hide() } }
    @objc private func hide() { removeFromSuperview() }
    @objc private func turn() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        avatar.runAction(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.8), forKey: "turn")
    }
    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let delta = pan.translation(in: host)
        let area = host.safeAreaLayoutGuide.layoutFrame.insetBy(dx: bounds.midX, dy: bounds.midY)
        center = CGPoint(x: min(area.maxX, max(area.minX, center.x + delta.x)), y: min(area.maxY, max(area.minY, center.y + delta.y)))
        pan.setTranslation(.zero, in: host)
    }
}
