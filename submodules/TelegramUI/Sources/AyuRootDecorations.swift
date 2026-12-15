import Darwin
import UIKit
#if targetEnvironment(simulator)
import ChatListUI
import PeerInfoScreen
import Display
#endif

final class AyuRootDecorations: NSObject, UIContextMenuInteractionDelegate {
    var openPlugins: (() -> Void)?
    var isRussian = false
    private let defaults: UserDefaults
    private let ram = "ayu.plugin.runtime.ram_info_pill"
    private let snow = "ayu.plugin.runtime.custom_snow"
    private var emitter: CAEmitterLayer?
    private var pill: UILabel?
    private var timer: Timer?
    private var batteryOwner = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification, UIApplication.didReceiveMemoryWarningNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
    }

    deinit { reset() }

    func reset() {
        emitter?.removeFromSuperlayer()
        emitter = nil
        resetPill()
    }

    private func resetPill() {
        timer?.invalidate()
        timer = nil
        pill?.removeFromSuperview()
        pill = nil
        if batteryOwner { UIDevice.current.isBatteryMonitoringEnabled = false; batteryOwner = false }
    }

    func update(in view: UIView, visible: Bool, chats: Bool) {
        guard visible else { reset(); return }
        if chats && defaults.bool(forKey: snow) && !UIAccessibility.isReduceMotionEnabled && (defaults.bool(forKey: snow + ".always_enable") || [1, 12].contains(Calendar.current.component(.month, from: Date()))) {
            let size = CGSize(width: view.bounds.width, height: view.safeAreaInsets.top + 56)
            if emitter?.bounds.size != size {
                emitter?.removeFromSuperlayer()
                let layer = makeEmitter(size)
                view.layer.addSublayer(layer)
                emitter = layer
            }
        } else { emitter?.removeFromSuperlayer(); emitter = nil }
        guard defaults.bool(forKey: ram), defaults.bool(forKey: ram + ".enable_pill") || defaults.bool(forKey: ram + ".enable_battery") else {
            resetPill()
            return
        }
        if pill == nil {
            let label = UILabel()
            label.textAlignment = .center
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            label.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            label.layer.cornerRadius = 9
            label.clipsToBounds = true
            label.isUserInteractionEnabled = true
            label.accessibilityTraits = .button
            label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(refresh)))
            label.addInteraction(UIContextMenuInteraction(delegate: self))
            pill = label
            view.addSubview(label)
            if defaults.bool(forKey: ram + ".enable_battery"), !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
                batteryOwner = true
            }
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: Double(max(1, min(60, defaults.integer(forKey: ram + ".update_interval")))), repeats: true) { [weak self] _ in self?.refresh() }
        }
        if let pill {
            pill.center = CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top + 51)
            if view.subviews.last !== pill { view.bringSubviewToFront(pill) }
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let label = pill, label === interaction.view else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak label] _ in
            guard let self, let label, self.pill === label else { return nil }
            let refresh = UIAction(title: self.isRussian ? "Обновить" : "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self, weak label] _ in
                guard let label, self?.pill === label else { return }
                self?.refresh()
            }
            let settings = UIAction(title: self.isRussian ? "Плагины" : "Plugins", image: UIImage(systemName: "gear")) { [weak self, weak label] _ in
                guard let label, self?.pill === label else { return }
                self?.openPlugins?()
            }
            return UIMenu(title: label.text ?? "", children: [refresh, settings])
        }
    }

    @objc private func refresh() {
        guard pill != nil else { return }
        var parts: [String] = []
        if defaults.bool(forKey: ram + ".enable_pill") {
            var stats = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
            let capacity = Int(count)
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            let result = withUnsafeMutablePointer(to: &stats) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
            }
            if result == KERN_SUCCESS {
                let total = ProcessInfo.processInfo.physicalMemory
                let free = min(total, (UInt64(stats.free_count) + UInt64(stats.inactive_count)) * UInt64(vm_kernel_page_size))
                parts.append(Self.memoryText(total: total, free: free, mode: defaults.integer(forKey: ram + ".show_type")))
            }
        }
        if defaults.bool(forKey: ram + ".enable_battery"), UIDevice.current.batteryLevel >= 0 {
            let format = defaults.integer(forKey: ram + ".battery_format")
            let icon = format == 1 ? "🔋" : (format == 0 && UIDevice.current.batteryState == .charging ? "⚡" : "")
            parts.append(icon + String(Int((UIDevice.current.batteryLevel * 100).rounded())) + "%")
        }
        let mode = defaults.integer(forKey: ram + ".color_mode")
        let colors: [UIColor] = [.white, .white, .systemGreen, .systemRed, .systemBlue]
        pill?.textColor = colors.indices.contains(mode) ? colors[mode] : .white
        if mode == 5, let text = defaults.string(forKey: ram + ".custom_hex_color"), let value = UInt32(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) {
            pill?.textColor = UIColor(red: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        pill?.isHidden = parts.isEmpty
        pill?.text = "  " + parts.joined(separator: " · ") + "  "
        let center = pill?.center ?? .zero
        pill?.sizeToFit()
        pill?.bounds.size.height = 18
        pill?.center = center
    }

    fileprivate static func memoryText(total: UInt64, free: UInt64, mode: Int) -> String {
        func gb(_ bytes: UInt64) -> String { String(format: "%.1f GB", Double(bytes) / 1073741824) }
        let available = min(total, free)
        switch mode {
        case 1: return gb(total - available)
        case 2: return gb(available)
        default: return gb(total - available) + " / " + gb(total)
        }
    }

    fileprivate func makeEmitter(_ size: CGSize) -> CAEmitterLayer {
        let layer = CAEmitterLayer()
        layer.frame = CGRect(origin: .zero, size: size)
        layer.masksToBounds = true
        layer.emitterPosition = CGPoint(x: size.width / 2, y: -10)
        layer.emitterSize = CGSize(width: size.width, height: 1)
        layer.emitterShape = .line
        let mode = min(4, max(0, defaults.integer(forKey: snow + ".particle_mode")))
        let glyphs = [["❄", "❅"], ["🌸"], ["0", "1"], ["│"], ["🍁", "🍂"]][mode]
        func multiplier(_ key: String) -> CGFloat {
            guard let text = defaults.string(forKey: snow + key), let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return 1 }
            return CGFloat(max(0.2, min(3, value)))
        }
        let speed = multiplier(".particle_speed")
        let rotation = multiplier(".rotation_speed")
        let amount = Float(min(300, max(20, defaults.integer(forKey: snow + ".particle_count"))))
        layer.emitterCells = glyphs.map { glyph in
            let cell = CAEmitterCell()
            let color: UIColor = mode == 2 ? .systemGreen : (mode == 3 ? .systemBlue : .white)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
                (glyph as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: color])
            }
            cell.contents = image.cgImage
            cell.contentsScale = image.scale
            cell.velocity = (mode == 3 ? 140 : 32) * speed
            cell.lifetime = Float((size.height + 24) / cell.velocity)
            cell.birthRate = amount / Float(glyphs.count) / cell.lifetime
            cell.emissionLongitude = .pi / 2
            cell.emissionRange = mode == 3 ? 0 : 0.25
            cell.spinRange = mode == 3 || mode == 2 ? 0 : 3 * rotation
            cell.scale = 0.55
            cell.scaleRange = 0.25
            return cell
        }
        layer.opacity = Float(min(100, max(10, defaults.object(forKey: snow + ".particle_alpha") as? Int ?? 100))) / 100
        return layer
    }
}

#if targetEnvironment(simulator)
@MainActor func ayuAppearanceBehaviorProbe() -> [String: Bool] {
    var result = ayuDialogBehaviorProbe()
    result.merge(ayuProfileBehaviorProbe()) { $0 && $1 }
    let suite = "ayu.appearance.probe." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { return result }
    defer { defaults.removePersistentDomain(forName: suite) }
    result.merge(AyuRuntimeSurface.behaviorProbe(defaults: defaults)) { $0 && $1 }
    let snow = "ayu.plugin.runtime.custom_snow."
    defaults.set(3, forKey: snow + "particle_mode")
    defaults.set("1,5", forKey: snow + "particle_speed")
    defaults.set(50, forKey: snow + "particle_alpha")
    let emitter = AyuRootDecorations(defaults: defaults).makeEmitter(CGSize(width: 320, height: 80))
    result["custom_snow"] = emitter.opacity == 0.5 && emitter.emitterCells?.count == 1 && emitter.emitterCells?.first?.velocity == 210
    let gb: UInt64 = 1073741824
    let memory = AyuRootDecorations.memoryText(total: 4 * gb, free: gb, mode: 0)
    result["ram_info_pill"] = memory == "3.0 GB / 4.0 GB" && AyuRootDecorations.memoryText(total: gb, free: 2 * gb, mode: 1) == "0.0 GB"
    result["altushka_clicker_pg"] = AyuTapGame.idleIncome(now: 40000, stamp: 1, rate: 2) == 57600 && AyuTapGame.idleIncome(now: 100, stamp: 101, rate: 10) == 0
    let area = CGRect(x: 16, y: 44, width: 300, height: 500)
    result["stella"] = AyuStella.initialFrame(width: 128, area: area) == CGRect(x: 188, y: 230, width: 128, height: 128)
    let traits = UITraitCollection()
    result["color_inspector"] = AyuColorInspector.hex(AyuColorInspector.parse("-65536"), traits: traits) == "#FFFF0000" && AyuColorInspector.parse("#nope") == nil
    result["color_picker_plugin"] = {
        guard let bitmap = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        bitmap.fill(CGRect(x: 1, y: 0, width: 1, height: 2))
        let pixel = AyuChatColorPicker.pixel(bitmap, x: 1, y: 1)
        return pixel?.0 == 255 && pixel?.1 == 0 && pixel?.2 == 0 && AyuChatColorPicker.pixel(bitmap, x: 2, y: 0) == nil
    }()
    return result
}
#endif
