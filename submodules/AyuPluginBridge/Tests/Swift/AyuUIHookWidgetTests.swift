import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Exercise the native originals through owned java.invoke targets and inspect their UIKit controls.
@MainActor
final class AyuUIHookWidgetTests: XCTestCase {
    func testImageButtonInheritsScaleAndFilterOperations() async throws {
        let session = try await AyuMemberTestHost()
        let button = try await session.construct("android.widget.ImageButton")
        let native = try await session.mount(button)
        let image = try XCTUnwrap(native.image)
        let crop = try await session.field("android.widget.ImageView$ScaleType", "CENTER_CROP")
        _ = try await session.invoke(button, "setScaleType", [crop])
        try await session.flush(button)
        XCTAssertEqual(image.contentMode, .scaleAspectFill)

        let bitmap = try await session.call("image.create", [
            "mode": .string("RGBA"), "width": .integer(1), "height": .integer(1),
            "color": .array([.integer(255), .integer(255), .integer(255), .integer(255)])
        ])
        _ = try await session.invoke(button, "setImageDrawable", [.object(["image": bitmap["image"]])])
        _ = try await session.invoke(button, "setAdjustViewBounds", [.bool(true)])
        let mode = try await session.field("android.graphics.PorterDuff$Mode", "MULTIPLY")
        let filter = try await session.construct("android.graphics.PorterDuffColorFilter", [.integer(-65536), mode])
        _ = try await session.invoke(button, "setColorFilter", [filter])
        try await session.flush(button)
        ayuExpect(try await session.invoke(button, "getAdjustViewBounds"), .bool(true))
        XCTAssertEqual(image.contentMode, .scaleAspectFit)
        ayuExpect(try await session.invoke(button, "getColorFilter"), filter)
        let tinted = try XCTUnwrap(image.image?.cgImage)
        XCTAssertEqual(try AyuBridgeImageCodec.pixels(tinted, mode: .rgba).data, [255, 0, 0, 255])

        _ = try await session.invoke(button, "clearColorFilter")
        try await session.flush(button)
        ayuExpect(try await session.invoke(button, "getColorFilter"), .null)
        let original = try XCTUnwrap(image.image?.cgImage)
        XCTAssertEqual(try AyuBridgeImageCodec.pixels(original, mode: .rgba).data, [255, 255, 255, 255])
        _ = try await session.invoke(button, "setImageResource", [.integer(0)])
        try await session.flush(button)
        XCTAssertNil(image.image)
    }

    func testCompoundButtonsReportChangesOnTheirOwnHandle() async throws {
        for name in ["android.widget.CheckBox", "android.widget.Switch"] {
            let provider = AyuPluginApplicationBridge()
            provider.updateAccounts([AyuPluginAccountSnapshot(index: 0, identity: UUID(), userID: 42)], selected: 0)
            let session = try await AyuMemberTestHost(provider: provider, registry: provider.classRegistry())
            let context = try await session.field("org.telegram.messenger.ApplicationLoader", "applicationContext")
            let target = try await session.construct(name, [context])
            let native = try await session.mount(target)
            let button = try XCTUnwrap(native.checkBoxButton)
            let listener = try await session.proxy("android.widget.CompoundButton$OnCheckedChangeListener", ["onCheckedChanged": "changed"])
            let tint = try await session.invokeStatic("android.content.res.ColorStateList", "valueOf", [.integer(-65536)])
            _ = try await session.invoke(target, "setButtonTintList", [tint])
            _ = try await session.invoke(target, "setOnCheckedChangeListener", [listener])
            _ = try await session.invoke(target, "setChecked", [.bool(true)])
            _ = try await session.invoke(target, "setChecked", [.bool(true)])
            try await session.flush(target)
            XCTAssertTrue(button.isSelected)
            XCTAssertEqual(button.tintColor, UIColor(red: 1, green: 0, blue: 0, alpha: 1))
            if name == "android.widget.Switch" {
                let toggle = try XCTUnwrap(native.switchControl)
                XCTAssertTrue(toggle.isOn)
                XCTAssertEqual(toggle.onTintColor, button.tintColor)
                toggle.isOn = false
                toggle.sendActions(for: .valueChanged)
            } else {
                _ = try await session.invoke(target, "setChecked", [.bool(false)])
            }
            ayuExpect(try await session.invoke(target, "isChecked"), .bool(false))
            let changes = await session.deliveredCallbacks(count: 2)
            XCTAssertEqual(changes.map(\.id), ["changed", "changed"])
            XCTAssertEqual(changes.map(\.arguments), [[target, .bool(true)], [target, .bool(false)]])
        }
    }

    func testSliderOnlyOverloadAndLimitsVersusHorizontalProgressFraction() async throws {
        let session = try await AyuMemberTestHost()
        let bar = try await session.construct("android.widget.ProgressBar", [.null, .null, .integer(0x0101_0078)])
        let seek = try await session.construct("android.widget.SeekBar")
        let root = try await session.construct("android.widget.LinearLayout")
        _ = try await session.invoke(root, "addView", [bar])
        _ = try await session.invoke(root, "addView", [seek])
        let native = try await session.mount(root)
        let progress = try XCTUnwrap(native.bridgeChildren.first?.progressBar)
        let slider = try XCTUnwrap(native.bridgeChildren.last?.seekBar)
        for target in [bar, seek] {
            _ = try await session.invoke(target, "setMax", [.integer(40)])
            _ = try await session.invoke(target, "setProgress", [.integer(10)])
        }
        let rejected = await session.failure { try await session.invoke(bar, "setProgress", [.integer(30), .bool(true)]) }
        XCTAssertEqual(rejected, "INVALID_ARGUMENTS")
        _ = try await session.invoke(seek, "setMin", [.integer(12)])
        ayuExpect(try await session.invoke(seek, "getProgress"), .integer(12))
        _ = try await session.invoke(seek, "setProgress", [.integer(30), .bool(true)])
        _ = try await session.invoke(seek, "incrementProgressBy", [.integer(15)])
        try await session.flush(root)
        XCTAssertEqual([slider.minimumValue, slider.maximumValue, slider.value], [12, 40, 40])
        XCTAssertEqual(progress.progress, 0.25, accuracy: 0.001)
        ayuExpect(try await session.invoke(bar, "getProgress"), .integer(10))
        ayuExpect(try await session.invoke(seek, "getProgress"), .integer(40))
    }
}
