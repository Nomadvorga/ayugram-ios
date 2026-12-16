#if targetEnvironment(simulator)
import XCTest
import UIKit
@testable import EntityKeyboard

/// Runs real component updates and PagerComponent scroll/navigation callbacks without a UIWindow,
/// AccountContext, network or PresentationStrings. This is a production layout integration test
/// with measuring children, not a chat test or rendered-animation acceptance.
final class AyuMediaFoldersIntegratedLayoutTests: XCTestCase {
    private func assertEqualFrames(_ lhs: CGRect, _ rhs: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.minX, rhs.minX, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(lhs.minY, rhs.minY, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(lhs.width, rhs.width, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(lhs.height, rhs.height, accuracy: 0.001, file: file, line: line)
    }

    func testReservationCollapseResumeAndSearchAcrossKinds() async throws {
        try await MainActor.run {
            for width: CGFloat in [320.0, 402.0, 466.0] {
                for external in [false, true] {
                    for height: CGFloat in [44.0, 88.0] {
                        let host = AyuMediaFoldersKeyboardLayoutHarness(frame: CGRect(x: 0.0, y: 0.0, width: width, height: 874.0))
                        host.sceneWidth = width
                        host.rowHeight = height
                        host.hasExternalContainer = external
                        host.render(phase: "initial")
                        let stationary = try host.sample().stationaryMarkers
                        for kind in ["emoji", "stickers", "gifs"] {
                            try host.switchKind(kind)
                            try host.scroll(visibility: 1.0)
                            for step in 0 ... 20 {
                                let visibility = 1.0 - CGFloat(step) / 20.0
                                try host.scroll(visibility: visibility)
                                let sample = try host.sample()
                                try host.validate(sample, expectedVisibility: visibility)
                                XCTAssertEqual(sample.stationaryMarkers, stationary)
                                if kind != "gifs" { XCTAssertNotNil(sample.nativeTranslationY) }
                            }
                            for step in 0 ... 20 {
                                let visibility = CGFloat(step) / 20.0
                                try host.scroll(visibility: visibility)
                                try host.validate(host.sample(), expectedVisibility: visibility)
                            }
                            try host.tapFolder("all")
                            try host.tapFolder("work")
                            let beforeSearch = host.selected[kind]
                            host.searching = true
                            host.render(phase: "search hide")
                            var sample = try host.sample()
                            try host.validate(sample, expectedVisibility: 0.0)
                            XCTAssertFalse(sample.rowHit)
                            XCTAssertEqual(sample.stationaryMarkers, stationary)
                            host.searching = false
                            host.render(phase: "search close")
                            sample = try host.sample()
                            try host.validate(sample, expectedVisibility: 1.0)
                            XCTAssertEqual(sample.stationaryMarkers, stationary)
                            XCTAssertEqual(host.selected[kind], beforeSearch)
                        }
                    }
                }
            }
        }
    }

    func testNativeBottomTabsHaveNoFolderInducedShift() async throws {
        try await MainActor.run {
            for external in [false, true] {
                let baseline = AyuMediaFoldersKeyboardLayoutHarness(frame: CGRect(x: 0.0, y: 0.0, width: 402.0, height: 874.0))
                baseline.sceneWidth = 402.0
                baseline.rowHeight = 0.0
                baseline.hasExternalContainer = external
                baseline.render(phase: "no-folder baseline")
                let withFolders = AyuMediaFoldersKeyboardLayoutHarness(frame: baseline.bounds)
                withFolders.sceneWidth = 402.0
                withFolders.hasExternalContainer = external
                for kind in ["emoji", "stickers"] {
                    try baseline.switchKind(kind)
                    try baseline.scroll(visibility: 1.0)
                    for height: CGFloat in [44.0, 88.0] {
                        withFolders.rowHeight = height
                        withFolders.render(phase: "folder comparison")
                        try withFolders.switchKind(kind)
                        try withFolders.scroll(visibility: 1.0)
                        let nativeInset = try baseline.sample().reservedTopInset
                        let folderInset = try withFolders.sample().reservedTopInset
                        XCTAssertEqual(folderInset - nativeInset, height, accuracy: 0.001)
                        for step in 0 ... 20 {
                            let visibility = 1.0 - CGFloat(step) / 20.0
                            try baseline.scroll(visibility: visibility)
                            try withFolders.scroll(visibility: visibility)
                            let native = try baseline.sample()
                            let folders = try withFolders.sample()
                            self.assertEqualFrames(folders.bottomFrame, native.bottomFrame)
                            XCTAssertEqual(folders.stationaryMarkers, native.stationaryMarkers)
                            XCTAssertEqual(folders.panelStateHeight - native.panelStateHeight, height * visibility, accuracy: 0.001)
                        }
                        try baseline.scroll(visibility: 1.0)
                        try withFolders.scroll(visibility: 1.0)
                        baseline.searching = true
                        withFolders.searching = true
                        baseline.render(phase: "native search hide")
                        withFolders.render(phase: "folder search hide")
                        self.assertEqualFrames(try baseline.sample().bottomFrame, try withFolders.sample().bottomFrame)
                        baseline.searching = false
                        withFolders.searching = false
                        baseline.render(phase: "native search close")
                        withFolders.render(phase: "folder search close")
                    }
                }
            }
        }
    }

    func testRowRelayoutAndCollapseDisabledKeepAnchorsAndTabsStationary() async throws {
        try await MainActor.run {
            let host = AyuMediaFoldersKeyboardLayoutHarness(frame: CGRect(x: 0.0, y: 0.0, width: 402.0, height: 874.0))
            host.collapseOnScroll = false
            host.render(phase: "collapse disabled")
            let stationary = try host.sample().stationaryMarkers
            let bottom = try host.sample().bottomFrame
            for kind in ["emoji", "gifs", "stickers", "emoji"] {
                try host.switchKind(kind)
                for height: CGFloat in [0.0, 44.0, 88.0, 44.0] {
                    host.rowHeight = height
                    host.render(phase: "row relayout")
                    for requested: CGFloat in [1.0, 0.75, 0.0, 1.0] {
                        try host.scroll(visibility: requested)
                        let sample = try host.sample()
                        try host.validate(sample, expectedVisibility: 1.0)
                        XCTAssertEqual(sample.stationaryMarkers, stationary)
                        XCTAssertEqual(sample.bottomFrame, bottom)
                    }
                }
            }
        }
    }

    func testRevealingAndSwitchingFromCollapsedKindUsesPagerState() async throws {
        try await MainActor.run {
            let host = AyuMediaFoldersKeyboardLayoutHarness(frame: CGRect(x: 0.0, y: 0.0, width: 402.0, height: 874.0))
            host.render(phase: "initial")
            try host.scroll(visibility: 0.0)
            try host.validate(host.sample(), expectedVisibility: 0.0)
            host.reveal()
            let resumed = try host.sample()
            // revealHiddenPanels restores panel state; the scroll offset deliberately remains.
            XCTAssertEqual(resumed.panelStateHeight, resumed.reservedTopInset, accuracy: 0.001)
            XCTAssertEqual(resumed.contentExclusionHeight, resumed.panelStateHeight, accuracy: 0.001)
            XCTAssertTrue(resumed.rowHit)
            try host.scroll(visibility: 1.0)
            try host.validate(host.sample(), expectedVisibility: 1.0)
            try host.scroll(visibility: 0.0)
            try host.switchKind("gifs")
            try host.validate(host.sample(), expectedVisibility: 1.0)
            try host.switchKind("stickers")
            try host.validate(host.sample(), expectedVisibility: 1.0)
        }
    }
}
#endif
