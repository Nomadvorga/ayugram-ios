import Foundation
import XCTest
@testable import AyuPluginBridge

/// `android.media.ToneGenerator` used by a synthetic plugin through the real interpreter, the real
/// SDK and the system's audio output. The tones are silent (volume 0).
@MainActor
final class AyuPluginEndToEndToneTests: XCTestCase {
    private static let plugin = AyuEndToEnd.recorder + #"""

    from android.media import AudioManager, ToneGenerator
    from base_plugin import BasePlugin


    class Plugin(BasePlugin, Recorder):
        def on_plugin_load(self):
            tones = ToneGenerator(AudioManager.STREAM_MUSIC, 0)
            self.record("constants", lambda: [ToneGenerator.TONE_PROP_BEEP, ToneGenerator.TONE_PROP_ACK, ToneGenerator.TONE_PROP_PROMPT,
                                              ToneGenerator.TONE_DTMF_0, ToneGenerator.TONE_DTMF_D, ToneGenerator.MAX_VOLUME])
            self.record("played", lambda: [tones.startTone(ToneGenerator.TONE_PROP_BEEP, 80), tones.startTone(ToneGenerator.TONE_PROP_ACK),
                                           tones.startTone(ToneGenerator.TONE_DTMF_5), tones.stopTone(), tones.startTone(500), tones.startTone(-1)])
            self.record("supervisory", lambda: tones.startTone(16))
            self.record("released", lambda: [tones.release(), tones.release()])
            self.record("after", lambda: tones.startTone(ToneGenerator.TONE_PROP_BEEP))
            self.record("stream", lambda: ToneGenerator(99, 50))
    """#

    func testAPluginPlaysAndroidsTones() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_tones", Self.plugin))
        let stored = stack.stored(id)
        await stack.remove(id)
        XCTAssertEqual(stored["constants"], .array([.integer(24), .integer(25), .integer(27), .integer(0), .integer(15), .integer(100)]))
        XCTAssertEqual(stored["played"], .array([.bool(true), .bool(true), .bool(true), .null, .bool(false), .bool(false)]))
        XCTAssertEqual(stored["supervisory"], .string("!UnsupportedAPI: UNSUPPORTED_API: ToneGenerator tone type 16 is not provided"))
        XCTAssertEqual(stored["released"], .array([.null, .null]))
        XCTAssertEqual(stored["after"]?.string?.hasPrefix("!RuntimeException"), true, "\(stored["after"] ?? .null)")
        XCTAssertEqual(stored["stream"]?.string?.hasPrefix("!RuntimeException"), true, "\(stored["stream"] ?? .null)")
    }
}
