import XCTest
import UIKit
@testable import AyuPluginBridge

/// The runner has no window, so these drive the progress dialog up to its presentation.
@MainActor final class AyuWave5DialogsTests: XCTestCase {
    func testSpinnerDialogDrawsOnlyTheSpinnerAndReportsEveryTouch() {
        var touches = 0
        let dialog = AyuPluginProgressDialogController(spinner: true, title: nil, message: nil, progress: 0, cancelable: false, buttons: [])
        dialog.onTouch = { touches += 1 }
        dialog.loadViewIfNeeded()
        XCTAssertEqual(dialog.modalPresentationStyle, .overFullScreen)
        XCTAssertTrue(dialog.indicator.isAnimating)
        XCTAssertTrue(dialog.indicator.isDescendant(of: dialog.box))
        XCTAssertFalse(dialog.bar.isDescendant(of: dialog.view))
        XCTAssertEqual(dialog.view.backgroundColor, .clear)
        dialog.touched(inside: true); dialog.touched(inside: false)
        XCTAssertEqual(touches, 2)
    }

    func testLoadingDialogShowsProgressButtonsAndCancelsOutsideOnlyWhileCancelable() {
        var touches = 0, pressed: [String] = []
        let dialog = AyuPluginProgressDialogController(spinner: false, title: "Download", message: "file.bin", progress: 25, cancelable: true,
                                                       buttons: [.init(title: "Stop") { pressed.append("stop") }, .init(title: "Hide") { pressed.append("hide") }])
        dialog.onTouch = { touches += 1 }
        dialog.loadViewIfNeeded()
        XCTAssertFalse(dialog.indicator.isDescendant(of: dialog.view))
        XCTAssertTrue(dialog.bar.isDescendant(of: dialog.box))
        XCTAssertEqual(dialog.percent.text, "25%")
        XCTAssertEqual(dialog.bar.progress, 0.25, accuracy: 0.001)
        dialog.setProgress(140)
        XCTAssertEqual(dialog.percent.text, "140%")
        XCTAssertEqual(dialog.bar.progress, 1, accuracy: 0.001)
        XCTAssertEqual(dialog.progress, 140)
        let labels = Self.views(in: dialog.box).compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(labels.contains("Download") && labels.contains("file.bin"))
        let buttons = Self.views(in: dialog.box).compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.map { $0.title(for: .normal) }, ["Stop", "Hide"])
        dialog.pressed(buttons[1])
        XCTAssertEqual(pressed, ["hide"])
        dialog.touched(inside: true)
        XCTAssertEqual(touches, 0)
        dialog.touched(inside: false)
        XCTAssertEqual(touches, 1)
        dialog.cancelable = false
        dialog.touched(inside: false)
        XCTAssertEqual(touches, 1)
    }

    func testLoadingDialogFitsShortScreensAndStacksLongActions() throws {
        let dialog = AyuPluginProgressDialogController(spinner: false, title: "Import", message: String(repeating: "file\n", count: 50),
            progress: 40, cancelable: true, buttons: [.init(title: "Continue in the background") {}, .init(title: "Stop downloading") {}])
        dialog.loadViewIfNeeded()
        func layout(_ width: CGFloat) {
            dialog.view.frame = CGRect(x: 0, y: 0, width: width, height: 320)
            dialog.view.setNeedsLayout()
            dialog.view.layoutIfNeeded()
        }
        layout(320)
        XCTAssertEqual(dialog.box.bounds.width, 272, accuracy: 0.5)
        XCTAssertLessThanOrEqual(dialog.box.bounds.height, 272)
        let scroll = try XCTUnwrap(dialog.box.subviews.first as? UIScrollView)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let buttons = Self.views(in: dialog.box).compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.count, 2)
        let first = try XCTUnwrap(buttons.first), last = try XCTUnwrap(buttons.last)
        XCTAssertGreaterThanOrEqual(first.bounds.height, 44)
        XCTAssertGreaterThanOrEqual(last.frame.minY, first.frame.maxY)
        dialog.setMessage("")
        layout(600)
        XCTAssertTrue(dialog.messageLabel.isHidden)
        XCTAssertEqual(dialog.box.bounds.width, 356, accuracy: 0.5)
        XCTAssertLessThanOrEqual(scroll.contentSize.height, scroll.bounds.height + 0.5)
    }

    func testEscapeRespectsLiveCancelabilityAndReportsThroughTouch() {
        let dialog = AyuPluginProgressDialogController(spinner: false, title: "Import", message: "", progress: 1, cancelable: false, buttons: [])
        var touches = 0
        dialog.onTouch = { touches += 1 }
        dialog.loadViewIfNeeded()
        XCTAssertTrue(dialog.view.accessibilityViewIsModal)
        XCTAssertTrue(dialog.titleLabel.accessibilityTraits.contains(.header))
        XCTAssertTrue(dialog.messageLabel.isHidden)
        XCTAssertFalse(dialog.accessibilityPerformEscape())
        dialog.cancelable = true
        XCTAssertTrue(dialog.accessibilityPerformEscape())
        XCTAssertEqual(touches, 1)
    }

    private static func views(in view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + self.views(in: $0) }
    }
}
