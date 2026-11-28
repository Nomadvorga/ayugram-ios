import AVFoundation
import Foundation

/// `audio.*` (`Python/protocol.md`, "Audio"): what `android.media.AudioManager` can read on iOS, and audio focus.
///
/// The volume is the output volume of the application's audio session, the only one iOS tells an
/// application. Audio focus is that session: a request makes it a playback session that mixes with
/// other applications (as the bridge's players do, `AyuPluginAudioSession`), and an interruption of
/// it is reported to the requester as a transient loss, its end as a gain.
final class AyuBridgeAudio: @unchecked Sendable {
    struct Environment: Sendable {
        /// 0 to 1.
        var volume: @Sendable () -> Double
        /// Makes the session one that plays; false when the system refused.
        var activate: @Sendable () -> Bool
        /// Calls back with true when an interruption begins and false when it ends, until the token is released.
        var observeInterruptions: @Sendable (@escaping @Sendable (Bool) -> Void) -> NSObjectProtocol

        static let system = Environment(volume: { Double(AVAudioSession.sharedInstance().outputVolume) }, activate: {
            AyuPluginAudioSession.prepareForPlayback()
            return (try? AVAudioSession.sharedInstance().setActive(true)) != nil
        }, observeInterruptions: { report in
            NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                report(type == .began)
            }
        })
    }

    static let operations = ["audio.volume", "audio.focus"]
    static let shared = AyuBridgeAudio()
    /// `AudioManager.AUDIOFOCUS_LOSS_TRANSIENT` and `AUDIOFOCUS_GAIN`.
    static let lossTransient: Int64 = -2, gain: Int64 = 1

    private let environment: Environment
    private let lock = NSLock()
    /// Plugins that hold the focus, with the listener of each that gave one.
    private var holders: [String: AyuBridgeNativeCallback?] = [:]
    private var observer: NSObjectProtocol?

    init(environment: Environment = .system) { self.environment = environment }

    func perform(_ operation: String, _ arguments: [String: AyuBridgeValue], owner: String,
                 callback: (AyuBridgeValue) throws -> AyuBridgeNativeCallback) throws -> AyuBridgeValue {
        switch operation {
        case "audio.volume":
            guard arguments.isEmpty else { throw AyuBridgeFailure("invalid_arguments", "audio.volume takes no arguments") }
            let volume = self.environment.volume()
            return .object(["volume": .number(volume.isFinite ? min(1, max(0, volume)) : 0)])
        case "audio.focus":
            guard Set(arguments.keys).isSubset(of: ["gain", "on_change"]), case let .bool(gain)? = arguments["gain"],
                  gain || arguments["on_change"] == nil else { throw AyuBridgeFailure("invalid_arguments", "Invalid audio focus request") }
            guard gain else { self.detach(owner: owner); return .bool(true) }
            let listener = try arguments["on_change"].flatMap { $0 == .null ? nil : try callback($0) }
            guard self.environment.activate() else { listener?.release(); return .bool(false) }
            self.lock.lock()
            let previous = self.holders.updateValue(listener, forKey: owner)
            if self.observer == nil {
                self.observer = self.environment.observeInterruptions { [weak self] began in self?.interrupted(began) }
            }
            self.lock.unlock()
            if let previous { previous?.release() }
            return .bool(true)
        default: throw AyuBridgeFailure.unsupported(operation)
        }
    }

    private func interrupted(_ began: Bool) {
        self.lock.lock(); let listeners = self.holders.values.compactMap { $0 }; self.lock.unlock()
        for listener in listeners { listener.send([.integer(began ? Self.lossTransient : Self.gain)]) }
    }

    /// The plugin abandoned the focus or ended: its listener hears nothing more.
    func detach(owner: String) {
        self.lock.lock()
        let removed = self.holders.removeValue(forKey: owner)
        let observer = self.holders.isEmpty ? self.observer : nil
        if self.holders.isEmpty { self.observer = nil }
        self.lock.unlock()
        if let removed { removed?.release() }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
