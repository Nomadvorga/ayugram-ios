import Foundation
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `ViewGroup.requestFocus()`: a container is not focusable in touch mode, so the answer is whether a descendant
/// took the focus. The runner has no window, so nothing can: the answer is Android's false, not a refusal.
@MainActor final class AyuViewGroupFocusTests: XCTestCase {
    func testAContainerWithoutAFocusableDescendantAnswersFalse() async throws {
        let host = try await AyuMemberTestHost()
        for name in ["android.widget.LinearLayout", "android.widget.FrameLayout", "android.widget.ScrollView"] {
            ayuExpect(try await host.invoke(try await host.construct(name), "requestFocus"), .bool(false))
        }
        let layout = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(layout, "addView", [try await host.construct("android.widget.TextView")])
        _ = try await host.invoke(layout, "addView", [try await host.construct("android.widget.EditText")])
        // The field is not in a window here, so it cannot take the focus either.
        ayuExpect(try await host.invoke(layout, "requestFocus"), .bool(false))
    }

    func testAPlainViewStillRefuses() async throws {
        let host = try await AyuMemberTestHost()
        let label = try await host.construct("android.widget.TextView")
        let code = await host.failure { try await host.invoke(label, "requestFocus") }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        let layout = try await host.construct("android.widget.LinearLayout")
        let arguments = await host.failure { try await host.invoke(layout, "requestFocus", [.integer(130)]) }
        XCTAssertEqual(arguments, "INVALID_ARGUMENTS")
    }
}
