import Display
import UIKit
import XCTest

final class AyuColorInspectorTests: XCTestCase {
    func testThemeColorRoundTrips() {
        for (text, expected) in [("#a0F", "#FFAA00FF"), ("0x00FF20", "#FF00FF20"), ("#80402010", "#80402010"), ("-65536", "#FFFF0000"), ("4294967295", "#FFFFFFFF")] {
            XCTAssertEqual(AyuColorInspector.hex(AyuColorInspector.parse(text), traits: .current), expected, text)
        }
        for text in ["", "#12345", "#1234567", "#AAZZFF", "4294967296", "-2147483649"] {
            XCTAssertNil(AyuColorInspector.parse(text), text)
        }
    }

    @MainActor func testSampleUsesPressedSubview() {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        view.backgroundColor = .red
        let child = UIView(frame: CGRect(x: 8, y: 22, width: 8, height: 8))
        child.backgroundColor = .blue
        view.addSubview(child)
        XCTAssertEqual(AyuColorInspector.hex(AyuColorInspector.sample(view, at: CGPoint(x: 10, y: 24)), traits: .current), "#FF0000FF")
        XCTAssertEqual(AyuColorInspector.hex(AyuColorInspector.sample(view, at: CGPoint(x: 10, y: 10)), traits: .current), "#FFFF0000")
        XCTAssertNil(AyuColorInspector.sample(view, at: CGPoint(x: 40, y: 10)))
    }
}
