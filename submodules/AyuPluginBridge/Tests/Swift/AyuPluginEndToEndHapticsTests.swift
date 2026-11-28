import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.os.Vibrator` and `VibrationEffect` used by a synthetic plugin through the real
/// interpreter, the real SDK and the system's haptics, whatever this machine has of them.
@MainActor
final class AyuPluginEndToEndHapticsTests: XCTestCase {
    private static let plugin = AyuEndToEnd.recorder + #"""

    from android.content import Context
    from android.os import VibrationEffect, Vibrator
    from base_plugin import BasePlugin
    from org.telegram.messenger import ApplicationLoader


    class Plugin(BasePlugin, Recorder):
        def on_plugin_load(self):
            context = ApplicationLoader.applicationContext
            vibrator = context.getSystemService(Context.VIBRATOR_SERVICE)
            self.record("service", lambda: [isinstance(vibrator, Vibrator), context.getSystemService("vibrator") is vibrator])
            self.record("able", lambda: [vibrator.hasVibrator(), vibrator.hasAmplitudeControl()])
            self.record("played", lambda: [
                vibrator.vibrate(30), vibrator.vibrate([0, 20, 20, 20], -1),
                vibrator.vibrate(VibrationEffect.createOneShot(20, VibrationEffect.DEFAULT_AMPLITUDE)),
                vibrator.vibrate(VibrationEffect.createOneShot(20, 60)),
                vibrator.vibrate(VibrationEffect.createWaveform([0, 20, 20], [0, 255, 0], 0)),
                vibrator.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)),
                vibrator.vibrate(0), vibrator.cancel()])
            self.record("refused", lambda: vibrator.vibrate(VibrationEffect.createWaveform([10, 20, 30], 1)))
            self.record("invalid", lambda: VibrationEffect.createOneShot(20, 0))
            self.record("outside", lambda: vibrator.vibrate([10, 20], 2))
    """#

    func testAPluginVibratesThroughTheSystemServiceAndLearnsWhatTheDeviceCanDo() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_haptics", Self.plugin))
        let stored = stack.stored(id)
        await stack.remove(id)
        let supported = AyuPluginHapticsBridge.Environment.system.supported()
        XCTAssertEqual(stored["service"], .array([.bool(true), .bool(true)]))
        XCTAssertEqual(stored["able"], .array([.bool(supported), .bool(supported)]))
        XCTAssertEqual(stored["played"], .array(Array(repeating: .null, count: 8)))
        XCTAssertEqual(stored["refused"], .string("!UnsupportedAPI: UNSUPPORTED_API: A vibration repeats only from its beginning on iOS"))
        XCTAssertEqual(stored["invalid"]?.string?.hasPrefix("!IllegalArgumentException: java.lang.IllegalArgumentException: amplitude must either be DEFAULT_AMPLITUDE"), true,
                       "\(stored["invalid"] ?? .null)")
        XCTAssertEqual(stored["outside"]?.string?.hasPrefix("!ArrayIndexOutOfBoundsException"), true, "\(stored["outside"] ?? .null)")
    }
}
