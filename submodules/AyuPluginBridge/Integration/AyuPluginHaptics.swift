import CoreHaptics
import Foundation

/// One step of a vibration.
public enum AyuPluginHapticStep: Sendable, Equatable {
    /// The motor runs for `milliseconds` at `intensity`, above 0 and at most 1.
    case buzz(milliseconds: Int64, intensity: Double)
    /// Nothing for `milliseconds`.
    case pause(milliseconds: Int64)
    /// One tap, `intensity` and `sharpness` from 0 to 1.
    case tap(intensity: Double, sharpness: Double)
}

/// What plays a vibration. Called on the haptics queue only. Tests supply a fake.
public protocol AyuPluginHapticPlayer: AnyObject {
    /// Plays the steps one after another in place of what was playing; with `loop` they start over until `stop`.
    func play(_ steps: [AyuPluginHapticStep], loop: Bool)
    func stop()
}

/// `haptics.*` (`Python/protocol.md`, "Haptics"): the vibrations of `android.os.Vibrator`.
/// Calls arrive on the host worker and only validate; the vibration is started on a queue of its own
/// after the call returned. As on Android one vibration plays at a time: a new one replaces it.
public final class AyuPluginHapticsBridge: @unchecked Sendable {
    public static let shared = AyuPluginHapticsBridge()
    public static let operations = ["haptics.capabilities", "haptics.vibrate", "haptics.effect", "haptics.cancel"]

    public struct Environment: Sendable {
        /// Whether this device plays haptics of a chosen length and strength.
        public let supported: @Sendable () -> Bool
        /// Haptics queue: the player, made at the first vibration.
        public let makePlayer: @Sendable () -> AyuPluginHapticPlayer

        public init(supported: @escaping @Sendable () -> Bool, makePlayer: @escaping @Sendable () -> AyuPluginHapticPlayer) {
            self.supported = supported; self.makePlayer = makePlayer
        }

        public static let system = Environment(supported: { CHHapticEngine.capabilitiesForHardware().supportsHaptics }, makePlayer: { AyuPluginSystemHapticPlayer() })
    }

    static let maximumSteps = 128
    static let maximumStepMilliseconds: Int64 = 30_000
    /// Android's predefined effects (`VibrationEffect.EFFECT_*`), whose feel Android leaves to the device, as taps.
    static let effects: [Int64: [AyuPluginHapticStep]] = [
        0: [.tap(intensity: 0.7, sharpness: 0.6)],                                                                       // EFFECT_CLICK
        1: [.tap(intensity: 0.7, sharpness: 0.6), .pause(milliseconds: 100), .tap(intensity: 0.7, sharpness: 0.6)],      // EFFECT_DOUBLE_CLICK
        2: [.tap(intensity: 0.4, sharpness: 0.9)],                                                                       // EFFECT_TICK
        5: [.tap(intensity: 1.0, sharpness: 0.4)],                                                                       // EFFECT_HEAVY_CLICK
    ]

    private let environment: Environment
    private let queue = DispatchQueue(label: "ayu.plugin.haptics", qos: .userInitiated)
    private let lock = NSLock()
    /// The plugin whose vibration was started last, and which start it was.
    private var current: (owner: String, token: UInt64)?
    private var nextToken: UInt64 = 0
    /// Haptics queue only.
    private var player: AyuPluginHapticPlayer?

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    // MARK: Worker

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        switch operation {
        case "haptics.capabilities":
            guard arguments.isEmpty else { throw Self.invalid("Invalid haptics.capabilities arguments") }
            let supported = self.environment.supported()
            return AyuBridgeProviderResult(.value(.object(["vibrator": .bool(supported), "amplitude": .bool(supported)])))
        case "haptics.vibrate":
            guard Set(arguments.keys) == ["timings", "amplitudes", "repeat"], let timings = arguments["timings"]?.array, let amplitudes = arguments["amplitudes"]?.array,
                  let from = arguments["repeat"]?.integer, from == -1 || from == 0, timings.count == amplitudes.count, (1...Self.maximumSteps).contains(timings.count) else {
                throw Self.invalid("Invalid haptics.vibrate arguments")
            }
            var steps: [AyuPluginHapticStep] = []
            for (timing, amplitude) in zip(timings, amplitudes) {
                guard let milliseconds = timing.integer, (0...Self.maximumStepMilliseconds).contains(milliseconds), let level = amplitude.integer, (0...255).contains(level) else {
                    throw Self.invalid("Invalid haptics.vibrate step")
                }
                if milliseconds > 0 { steps.append(level == 0 ? .pause(milliseconds: milliseconds) : .buzz(milliseconds: milliseconds, intensity: Double(level) / 255)) }
            }
            guard !steps.isEmpty else { throw Self.invalid("A vibration needs a timing above zero") }
            return self.start(owner, steps, loop: from == 0)
        case "haptics.effect":
            guard Set(arguments.keys) == ["effect"], let effect = arguments["effect"]?.integer, let steps = Self.effects[effect] else { throw Self.invalid("Invalid haptics.effect arguments") }
            return self.start(owner, steps, loop: false)
        case "haptics.cancel":
            guard arguments.isEmpty else { throw Self.invalid("Invalid haptics.cancel arguments") }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.stop(owner) })
        default:
            throw AyuBridgeFailure.unsupported(operation)
        }
    }

    /// Unload: a vibration the plugin started stops.
    func detach(pluginID owner: String) { self.stop(owner) }

    /// Tests: returns once everything started so far has reached the player.
    func settle() { self.queue.sync {} }

    private func start(_ owner: String, _ steps: [AyuPluginHapticStep], loop: Bool) -> AyuBridgeProviderResult {
        // Without haptics a vibration does nothing, as on an Android device without a vibrator.
        guard self.environment.supported() else { return AyuBridgeProviderResult(.value(.null)) }
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            self.lock.lock()
            self.nextToken &+= 1
            let token = self.nextToken
            self.current = (owner, token)
            self.lock.unlock()
            self.queue.async {
                // Cancelled or replaced before the queue got here.
                guard self.currentToken() == token else { return }
                let player = self.player ?? self.environment.makePlayer()
                self.player = player
                player.play(steps, loop: loop)
            }
        })
    }

    private func stop(_ owner: String) {
        self.lock.lock()
        let owned = self.current?.owner == owner
        if owned { self.current = nil }
        self.lock.unlock()
        guard owned else { return }
        self.queue.async {
            // A vibration started since belongs to someone else.
            guard self.currentToken() == nil else { return }
            self.player?.stop()
        }
    }

    private func currentToken() -> UInt64? {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.current?.token
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// Core Haptics: a pattern of continuous events and taps on an engine that plays no sound and shuts
/// itself down when idle. A failure to play is silent, as a vibration Android declines to play is.
final class AyuPluginSystemHapticPlayer: AyuPluginHapticPlayer {
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?

    func play(_ steps: [AyuPluginHapticStep], loop: Bool) {
        self.stop()
        let (events, length) = Self.events(steps)
        guard !events.isEmpty else { return }
        do {
            let engine = try self.engine ?? Self.makeEngine()
            self.engine = engine
            try engine.start()
            let player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: events, parameters: []))
            if loop {
                player.loopEnabled = true
                // The pause after the last event belongs to the loop.
                player.loopEnd = length
            }
            try player.start(atTime: CHHapticTimeImmediate)
            self.player = player
        } catch {
            // The system may have reset the engine (an interruption, the background): the next vibration makes a new one.
            self.engine = nil
            self.player = nil
        }
    }

    func stop() {
        try? self.player?.stop(atTime: CHHapticTimeImmediate)
        self.player = nil
    }

    /// The events of the steps and the length of the whole pattern in seconds.
    static func events(_ steps: [AyuPluginHapticStep]) -> ([CHHapticEvent], TimeInterval) {
        var events: [CHHapticEvent] = []
        var time: TimeInterval = 0
        func parameters(_ intensity: Double, _ sharpness: Double) -> [CHHapticEventParameter] {
            [CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)), CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness))]
        }
        for step in steps {
            switch step {
            case let .buzz(milliseconds, intensity):
                let duration = Double(milliseconds) / 1000
                events.append(CHHapticEvent(eventType: .hapticContinuous, parameters: parameters(intensity, 0.5), relativeTime: time, duration: duration))
                time += duration
            case let .pause(milliseconds):
                time += Double(milliseconds) / 1000
            case let .tap(intensity, sharpness):
                events.append(CHHapticEvent(eventType: .hapticTransient, parameters: parameters(intensity, sharpness), relativeTime: time))
            }
        }
        return (events, time)
    }

    private static func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        return engine
    }
}
