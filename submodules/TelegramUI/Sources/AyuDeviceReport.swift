import UIKit
import TelegramCore
import AyuPluginBridge

@MainActor enum AyuDeviceReport {
    static func make(account: Int64, connection: AccountNetworkState, screen: UIScreen) -> String {
        let device = UIDevice.current
        let info = ProcessInfo.processInfo
        var rows: [String] = []
        func show(_ field: String) -> Bool { UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.debug.show_" + field) }
        if show("device_info") { rows.append("\(device.model) · \(device.systemName) \(device.systemVersion)") }
        if show("app_info") {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            rows.append("AyuGram \(version) (\(build))")
        }
        if show("connection") {
            switch connection {
            case .online: rows.append("В сети")
            case .connecting: rows.append("Подключение")
            case .updating: rows.append("Обновление")
            case .waitingForNetwork: rows.append("Ожидание сети")
            }
        }
        if show("account") { rows.append("ID: \(account)") }
        if show("storage"), let values = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()), let free = values[.systemFreeSize] as? NSNumber {
            rows.append("Свободно: " + ByteCountFormatter.string(fromByteCount: free.int64Value, countStyle: .file))
        }
        if show("memory") { rows.append("ОЗУ: " + ByteCountFormatter.string(fromByteCount: Int64(info.physicalMemory), countStyle: .memory)) }
        if show("system") { rows.append("CPU: \(info.activeProcessorCount) · \(Locale.current.identifier) · \(TimeZone.current.identifier)") }
        if show("display") { rows.append("\(Int(screen.nativeBounds.width))×\(Int(screen.nativeBounds.height)) · \(screen.maximumFramesPerSecond) Hz") }
        if show("battery") {
            let previous = device.isBatteryMonitoringEnabled
            device.isBatteryMonitoringEnabled = true
            if device.batteryLevel >= 0 { rows.append("Заряд: \(Int((device.batteryLevel * 100).rounded()))%") }
            device.isBatteryMonitoringEnabled = previous
        }
        if show("plugins") {
            let plugins = AyuPluginService.shared.plugins
            rows.append("Плагины (\(plugins.count))")
            rows += plugins.map { ($0.isEnabled ? "✓ " : "– ") + $0.id + " " + $0.version }
        }
        return String(rows.joined(separator: "\n").prefix(4000))
    }
}
