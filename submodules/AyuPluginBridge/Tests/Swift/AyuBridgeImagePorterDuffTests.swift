import XCTest
@testable import AyuPluginBridge

final class AyuBridgeImagePorterDuffTests: XCTestCase {
    typealias Mode = AyuBridgePorterDuff

    func testTranslucentSourceAndDestination() {
        let source = Mode.pixel(argb: 0x80FF_0000), destination = Mode.pixel(argb: 0x8000_00FF)
        let expected: [Mode: SIMD4<UInt8>] = [
            .clear: .zero, .sourceOver: [170, 0, 85, 192], .sourceIn: [255, 0, 0, 64],
            .destinationOut: [0, 0, 255, 64], .sourceAtop: [128, 0, 127, 128],
            .darken: [85, 0, 85, 192], .multiply: [0, 0, 0, 64],
        ]
        for mode in Mode.allCases {
            XCTAssertEqual(Mode.bytes(mode.blend(source, destination), hasAlpha: true), expected[mode], mode.rawValue)
        }
    }

    func testCoverageAndFilterOrder() {
        let effects = Mode.Effects(filter: .init(color: 0x80FF_0000, mode: .multiply), transfer: .destinationOut)
        let source = effects.filtered(Mode.pixel(argb: 0x80FF_FFFF))
        let original = Mode.pixel(argb: 0xFF00_FF00)
        XCTAssertEqual(Mode.bytes(source, hasAlpha: true), [255, 0, 0, 64])
        XCTAssertEqual(Mode.bytes(effects.composite(source, onto: original, coverage: 128), hasAlpha: true), [0, 255, 0, 223])
        let clear = Mode.Effects(filter: nil, transfer: .clear)
        let edge = clear.composite(.zero, onto: original, coverage: 128)
        XCTAssertEqual(Mode.bytes(edge, hasAlpha: true), [0, 255, 0, 127])
        XCTAssertEqual(Mode.bytes(edge, hasAlpha: false).y, 127)
        var buffer: [UInt8] = [100, 64, 128, 128, 255, 0, 255, 255]
        buffer.withUnsafeMutableBufferPointer { Mode.modulate($0, color: 0x8080_FF00) }
        XCTAssertEqual(buffer, [25, 32, 0, 64, 64, 0, 0, 128])
    }
}
