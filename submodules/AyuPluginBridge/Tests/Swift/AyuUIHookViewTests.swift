import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Native originals behind the View instance hook catalog, exercised through java.invoke.
@MainActor
final class AyuUIHookViewTests: XCTestCase {
    func testInheritedTransformsComposeWithoutMovingTheLayoutAnchor() async throws {
        let session = try await AyuMemberTestHost()
        let image = try await session.construct("android.widget.ImageView")
        let native = try await session.mount(image)
        let anchor = native.layer.anchorPoint
        let position = native.layer.position
        let properties: [(String, Double)] = [
            ("Alpha", 0.5), ("TranslationX", 12.5), ("TranslationY", -7),
            ("ScaleX", 1.5), ("ScaleY", 0.75), ("CameraDistance", 512),
            ("PivotX", 17), ("PivotY", 23), ("Rotation", 30), ("RotationX", -15), ("RotationY", 45),
        ]
        for (name, value) in properties {
            ayuExpect(try await session.invoke(image, "set" + name, [.number(value)]), .null, name)
            if name == "CameraDistance" {
                try await session.flush(image)
                let transform = native.layer.transform
                XCTAssertEqual(transform.m11, 1.5, accuracy: 0.0001)
                XCTAssertEqual(transform.m22, 0.75, accuracy: 0.0001)
                XCTAssertEqual(transform.m41, 12.5, accuracy: 0.0001)
                XCTAssertEqual(transform.m42, -7, accuracy: 0.0001)
                XCTAssertEqual(transform.m34, -1.0 / 512, accuracy: 0.00001)
            }
        }
        for (name, value) in properties {
            ayuExpect(try await session.invoke(image, "get" + name), .number(value), name)
        }
        XCTAssertEqual(native.alpha, 0.5)
        XCTAssertNotEqual(native.layer.transform.m13, 0)
        XCTAssertNotEqual(native.layer.transform.m23, 0)
        XCTAssertEqual(native.layer.anchorPoint, anchor)
        XCTAssertEqual(native.layer.position, position)
        let error = await session.failure { try await session.invoke(image, "setCameraDistance", [.number(0)]) }
        XCTAssertEqual(error, "INVALID_ARGUMENTS")
        ayuExpect(try await session.invoke(image, "getCameraDistance"), .number(512))
    }

    func testDescriptionPaddingAndVisibilityOnTextView() async throws {
        let session = try await AyuMemberTestHost()
        let text = try await session.construct("android.widget.TextView")
        let native = try await session.mount(text)
        let label = try XCTUnwrap(native.label)
        _ = try await session.invoke(text, "setContentDescription", [.string("Read aloud")])
        _ = try await session.invoke(text, "setPadding", [.integer(3), .integer(5), .integer(7), .integer(9)])
        ayuExpect(try await session.invoke(text, "getContentDescription"), .string("Read aloud"))
        XCTAssertEqual(label.accessibilityLabel, "Read aloud")
        XCTAssertEqual(native.padding, UIEdgeInsets(top: 5, left: 3, bottom: 9, right: 7))
        for (edge, inset) in zip(["Left", "Top", "Right", "Bottom"], [3, 5, 7, 9]) {
            ayuExpect(try await session.invoke(text, "getPadding" + edge), .integer(Int64(inset)), edge)
        }
        _ = try await session.invoke(text, "setContentDescription", [.null])
        ayuExpect(try await session.invoke(text, "getContentDescription"), .null)
        XCTAssertNotEqual(label.accessibilityLabel, "Read aloud")
        for visibility: Int64 in [4, 8, 0] {
            _ = try await session.invoke(text, "setVisibility", [.integer(visibility)])
            ayuExpect(try await session.invoke(text, "getVisibility"), .integer(visibility))
            XCTAssertEqual(native.isHidden, visibility != 0)
        }
    }

    func testBackgroundHandleThenColorSnapshotThenClear() async throws {
        let session = try await AyuMemberTestHost()
        let view = try await session.construct("android.view.View")
        let native = try await session.mount(view)
        let red = try await session.construct("android.graphics.drawable.ColorDrawable", [.integer(-65536)])
        _ = try await session.invoke(view, "setBackground", [red])
        try await session.flush(view)
        ayuExpect(try await session.invoke(view, "getBackground"), red)
        XCTAssertEqual(native.backgroundColor, UIColor(red: 1, green: 0, blue: 0, alpha: 1))

        _ = try await session.invoke(view, "setBackgroundColor", [.integer(-16711936)])
        try await session.flush(view)
        let green = try await session.invoke(view, "getBackground")
        ayuExpect(try await session.invoke(green, "getColor"), .integer(-16711936))
        XCTAssertEqual(native.backgroundColor, UIColor(red: 0, green: 1, blue: 0, alpha: 1))
        _ = try await session.invoke(view, "setBackground", [.null])
        try await session.flush(view)
        ayuExpect(try await session.invoke(view, "getBackground"), .null)
        XCTAssertEqual(native.backgroundColor?.cgColor.alpha ?? 0, 0)
    }
}
