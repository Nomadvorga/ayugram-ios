import XCTest
import CoreGraphics
@testable import EntityKeyboard

final class AyuMediaFoldersGeometryTests: XCTestCase {
    func testCollapseClipsTheRowToTheNativePanelAtEveryFraction() {
        for width: CGFloat in [320.0, 402.0, 466.0] {
            for packHeight: CGFloat in [0.0, 34.0, 48.0] {
                for folderHeight: CGFloat in [44.0, 88.0] {
                    let height = packHeight + folderHeight
                    let folder = CGRect(x: 0.0, y: packHeight, width: width, height: folderHeight)
                    for step in 0 ... 100 {
                        let fraction = CGFloat(step) / 100.0
                        let frames = ayuMediaFoldersVisibleFrames(totalHeight: height, folderFrame: folder, visibility: fraction)
                        XCTAssertGreaterThanOrEqual(frames.clip.minY, 0.0)
                        XCTAssertGreaterThanOrEqual(frames.clip.height, 0.0)
                        if frames.clip.height > 0.0 { XCTAssertLessThanOrEqual(frames.clip.maxY, height * fraction + 0.0001) }
                        XCTAssertEqual(frames.content.height, folderHeight)
                        XCTAssertEqual(frames.content.width, width)
                        XCTAssertEqual(frames.clip.minY + frames.content.minY, folder.minY - height / 2.0 * (1.0 - fraction), accuracy: 0.0001)
                    }
                    let collapsed = ayuMediaFoldersVisibleFrames(totalHeight: height, folderFrame: folder, visibility: 0.0)
                    let expanded = ayuMediaFoldersVisibleFrames(totalHeight: height, folderFrame: folder, visibility: 1.0)
                    XCTAssertEqual(collapsed.clip.height, 0.0)
                    XCTAssertEqual(expanded.clip, folder)
                    XCTAssertEqual(expanded.content, CGRect(x: 0.0, y: 0.0, width: width, height: folderHeight))
                }
            }
        }
    }
}
