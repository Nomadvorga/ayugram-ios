import CoreImage
import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `ui.present` of a sheet (Telegram's `BottomSheet`), against a dialog host that records what it is asked to present.
@MainActor final class AyuBottomSheetTests: XCTestCase {
    private final class DialogProvider: AyuPluginHostProvider, AyuPluginDialogHost, @unchecked Sendable {
        let dismissed = AyuTestBox<[String]>([])
        let presented = AyuTestBox<[UIViewController]>([])
        var capabilities: [String] { ["ui.present"] }
        func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
            throw AyuBridgeFailure.unsupported(operation)
        }
        func detach(pluginID: String) {}
        func reserveDialogToken(_ token: String, pluginID: String) throws {}
        @MainActor func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
            self.presented.update { $0.append(controller) }
        }
        func dismissBridgeDialog(token: String, pluginID: String) { self.dismissed.update { $0.append(token) } }
    }

    private nonisolated static let screen = CGSize(width: 390, height: 844)

    private func argb(_ value: UInt32) -> AyuBridgeValue { .integer(Int64(Int32(bitPattern: value))) }

    private func present(_ host: AyuMemberTestHost, _ provider: DialogProvider, _ config: [String: AyuBridgeValue],
                         size: CGSize = AyuBottomSheetTests.screen) async throws -> AyuBridgeSheetViewController {
        let reference = try await host.call("ui.present", ["kind": .string("sheet"), "config": .object(config)])
        XCTAssertEqual(reference["$class"], .string("org.telegram.ui.ActionBar.AlertDialog"))
        let sheet = try XCTUnwrap(provider.presented.value.last as? AyuBridgeSheetViewController)
        sheet.loadViewIfNeeded()
        self.layout(sheet, size)
        return sheet
    }

    private func layout(_ sheet: UIViewController, _ size: CGSize) {
        sheet.view.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<3 { sheet.view.setNeedsLayout(); sheet.view.layoutIfNeeded() }
    }

    private func snapshot(_ sheet: UIViewController, _ name: String) {
        guard let directory = ProcessInfo.processInfo.environment["AYU_PLUGIN_TEST_SNAPSHOT_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: sheet.view.bounds).image { context in
            // What a chat would leave behind the dimmed screen.
            UIColor(white: 0.93, alpha: 1).setFill(); context.fill(sheet.view.bounds)
            sheet.view.layer.render(in: context.cgContext)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private func views<Kind: UIView>(of kind: Kind.Type, in view: UIView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { self.views(of: kind, in: $0) }
    }

    private func text(_ host: AyuMemberTestHost, _ value: String, size: Int64, color: UInt32 = 0xFF22_2222, bold: Bool = false, padding: [Int64] = [0, 0, 0, 0]) async throws -> AyuBridgeValue {
        let view = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(view, "setText", [.string(value)])
        _ = try await host.invoke(view, "setTextSize", [.integer(1), .integer(size)])
        _ = try await host.invoke(view, "setGravity", [.integer(17)])
        _ = try await host.invoke(view, "setTextColor", [self.argb(color)])
        _ = try await host.invoke(view, "setPadding", padding.map(AyuBridgeValue.integer))
        if bold { _ = try await host.invoke(view, "setTypeface", [try await host.invokeStatic("android.graphics.Typeface", "defaultFromStyle", [.integer(1)])]) }
        return view
    }

    private func linear(_ host: AyuMemberTestHost, _ width: Int64, _ height: Int64, weight: Double? = nil) async throws -> AyuBridgeValue {
        try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(width), .integer(height)] + (weight.map { [.number($0)] } ?? []))
    }

    /// The layout of a "pick a time" sheet: a title, four labelled wheels in a row, a divider and two buttons.
    private func timeSheetContent(_ host: AyuMemberTestHost) async throws -> (root: AyuBridgeValue, pickers: [AyuBridgeValue]) {
        let root = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(root, "setOrientation", [.integer(1)])
        _ = try await host.invoke(root, "setPadding", [.integer(16), .integer(8), .integer(16), .integer(24)])
        _ = try await host.invoke(root, "addView", [try await self.text(host, "When to delete?", size: 20, bold: true, padding: [0, 12, 0, 4]), try await self.linear(host, -1, -2)])
        _ = try await host.invoke(root, "addView", [try await self.text(host, "Pick the date and the time", size: 13, color: 0xFF8A_8A8A, padding: [0, 0, 0, 12]), try await self.linear(host, -1, -2)])
        let row = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(row, "setOrientation", [.integer(0)])
        _ = try await host.invoke(row, "setGravity", [.integer(17)])
        var pickers: [AyuBridgeValue] = []
        for (title, maximum, value) in [("Day", 30, 0), ("Hour", 23, 14), ("Min", 59, 37), ("Sec", 59, 0)] {
            let column = try await host.construct("android.widget.LinearLayout")
            _ = try await host.invoke(column, "setOrientation", [.integer(1)])
            _ = try await host.invoke(column, "setGravity", [.integer(17)])
            _ = try await host.invoke(column, "addView", [try await self.text(host, title, size: 11, color: 0xFF8A_8A8A), try await self.linear(host, -2, -2)])
            let picker = try await host.construct("android.widget.NumberPicker")
            _ = try await host.invoke(picker, "setMinValue", [.integer(0)])
            _ = try await host.invoke(picker, "setMaxValue", [.integer(Int64(maximum))])
            if title == "Day" {
                let days = ["Today", "Tomorrow"] + (2...30).map { String(format: "%02d Dec", $0) }
                _ = try await host.invoke(picker, "setDisplayedValues", [.array(days.map(AyuBridgeValue.string))])
            }
            _ = try await host.invoke(picker, "setValue", [.integer(Int64(value))])
            _ = try await host.invoke(column, "addView", [picker, try await self.linear(host, -2, -2)])
            _ = try await host.invoke(row, "addView", [column, try await self.linear(host, -2, -2, weight: 1)])
            pickers.append(picker)
        }
        _ = try await host.invoke(root, "addView", [row, try await self.linear(host, -1, -2)])
        let divider = try await host.construct("android.view.View")
        _ = try await host.invoke(divider, "setBackgroundColor", [self.argb(0xFFD9_D9D9)])
        let dividerParams = try await self.linear(host, -1, 1)
        _ = try await host.invoke(dividerParams, "setMargins", [.integer(0), .integer(16), .integer(0), .integer(8)])
        _ = try await host.invoke(root, "addView", [divider, dividerParams])
        let done = try await self.text(host, "Done", size: 16, color: 0xFFFF_FFFF, bold: true, padding: [0, 14, 0, 14])
        _ = try await host.invoke(done, "setBackgroundColor", [self.argb(0xFF33_90EC)])
        _ = try await host.invoke(done, "setClickable", [.bool(true)])
        _ = try await host.invoke(done, "setOnClickListener", [.object(["$callback": .string("done")])])
        _ = try await host.invoke(root, "addView", [done, try await self.linear(host, -1, -2)])
        _ = try await host.invoke(root, "addView", [try await self.text(host, "Cancel", size: 16, color: 0xFFE5_3935, padding: [0, 14, 0, 14]), try await self.linear(host, -1, -2)])
        return (root, pickers)
    }

    func testASheetHoldsThePluginViewAtTheBottomEdge() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let content = try await self.timeSheetContent(host)
        let sheet = try await self.present(host, provider, [
            "context": .null, "view": content.root, "apply_top_padding": .bool(false), "apply_bottom_padding": .bool(false),
            "on_dismiss": .object(["$callback": .string("gone")]),
        ])
        XCTAssertEqual(provider.dismissed.value, [], "The reservation of a presented sheet stays")
        let root = try XCTUnwrap(self.views(of: AyuBridgeView.self, in: sheet.view).first)
        XCTAssertTrue(root.superview === sheet.scroll)
        // The card is as tall as the view and sits on the bottom edge; the view spans its width.
        XCTAssertEqual(sheet.card.frame.width, 390)
        XCTAssertEqual(sheet.card.frame.maxY, 844)
        XCTAssertEqual(root.frame.width, 390)
        XCTAssertEqual(sheet.card.frame.height, root.frame.height, accuracy: 0.5, "No sheet padding was asked for")
        XCTAssertGreaterThan(root.frame.height, 180 + 100)
        XCTAssertLessThan(root.frame.height, 500)
        XCTAssertFalse(sheet.scroll.isScrollEnabled)
        let wheels = self.views(of: AyuBridgeNumberPickerView.self, in: sheet.view)
        XCTAssertEqual(wheels.count, 4)
        XCTAssertTrue(wheels.allSatisfy { $0.frame.height == 180 && $0.frame.width >= 64 })
        XCTAssertEqual(wheels.map(\.model.value), [0, 14, 37, 0])
        // Four columns share the row; none leaves the sheet.
        let frames = wheels.map { $0.convert($0.bounds, to: sheet.card) }
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 0.5 }, "\(frames)")
        XCTAssertTrue(frames.allSatisfy { $0.minX >= 16 && $0.maxX <= 374 }, "\(frames)")
        self.snapshot(sheet, "bottom-sheet-pickers.png")

        // The user turns a wheel and the plugin reads it.
        wheels[1].userSelected(row: wheels[1].wheel.selectedRow(inComponent: 0) + 3)
        ayuExpect(try await host.invoke(content.pickers[1], "getValue"), .integer(17))

        // The same view cannot be on a second sheet at once.
        let again = await host.failure { try await host.call("ui.present", ["kind": .string("sheet"), "config": .object(["view": content.root])]) }
        XCTAssertEqual(again, "INVALID_STATE")
        XCTAssertEqual(provider.dismissed.value.count, 1, "The reservation of the refused sheet is returned")

        // The host removes the sheet (the plugin's dismiss()): the reservation goes and the plugin is told once.
        sheet.dismiss(animated: false)
        sheet.dismiss(animated: false)
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.map(\.id), ["gone"])
        XCTAssertEqual(delivered.first?.arguments, [])
        XCTAssertEqual(provider.dismissed.value.count, 2)
        XCTAssertNil(root.superview, "The view is free for the next sheet")
        let reused = try await self.present(host, provider, ["view": content.root, "title": .string("Again")])
        XCTAssertEqual(reused.card.frame.height, 8 + 48 + root.frame.height + 8, accuracy: 0.5, "Android's 8dp paddings and the 48dp title")
        XCTAssertEqual(reused.scroll.frame.minY, 56)
    }

    /// A date-range sheet: two rows of five formatted wheels inside the plugin's own ScrollView, then buttons.
    func testFormattedWheelsInsideAScrollViewFillTheSheet() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let root = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(root, "setOrientation", [.integer(1)])
        _ = try await host.invoke(root, "setPadding", [.integer(16), .integer(8), .integer(16), .integer(24)])
        let scroll = try await host.construct("android.widget.ScrollView")
        let container = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(container, "setOrientation", [.integer(1)])
        _ = try await host.invoke(container, "addView", [try await self.text(host, "Select a range", size: 20, bold: true, padding: [0, 12, 0, 16]), try await self.linear(host, -1, -2)])
        var pickers: [AyuBridgeValue] = []
        for caption in ["From", "To"] {
            _ = try await host.invoke(container, "addView", [try await self.text(host, caption, size: 14, bold: true, padding: [0, 8, 0, 4]), try await self.linear(host, -1, -2)])
            let row = try await host.construct("android.widget.LinearLayout")
            _ = try await host.invoke(row, "setGravity", [.integer(17)])
            for (title, start) in [("Day", 49_998), ("Month", 50_003), ("Year", 50_000), ("Hour", 49_992), ("Min", 49_980)] {
                let column = try await host.construct("android.widget.LinearLayout")
                _ = try await host.invoke(column, "setOrientation", [.integer(1)])
                _ = try await host.invoke(column, "setGravity", [.integer(17)])
                _ = try await host.invoke(column, "addView", [try await self.text(host, title, size: 11, color: 0xFF8A_8A8A), try await self.linear(host, -2, -2)])
                let picker = try await host.construct("org.telegram.ui.Components.NumberPicker", [.null, .null])
                _ = try await host.invoke(picker, "setItemCount", [.integer(5)])
                _ = try await host.invoke(picker, "setMinValue", [.integer(0)])
                _ = try await host.invoke(picker, "setMaxValue", [.integer(100_000)])
                _ = try await host.invoke(picker, "setWrapSelectorWheel", [.bool(false)])
                _ = try await host.invoke(picker, "setFormatterSource", [.object(["$callback": .string(title)])])
                _ = try await host.invoke(picker, "setValue", [.integer(Int64(start))])
                _ = try await host.invoke(column, "addView", [picker, try await self.linear(host, -2, -2)])
                _ = try await host.invoke(row, "addView", [column, try await self.linear(host, -2, -2, weight: 1)])
                pickers.append(picker)
            }
            let rowParams = try await self.linear(host, -1, -2)
            _ = try await host.invoke(rowParams, "setMargins", [.integer(0), .integer(0), .integer(0), .integer(12)])
            _ = try await host.invoke(container, "addView", [row, rowParams])
        }
        _ = try await host.invoke(scroll, "addView", [container, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(-2)])])
        _ = try await host.invoke(root, "addView", [scroll, try await self.linear(host, -1, -2)])
        let done = try await self.text(host, "Find and delete", size: 16, color: 0xFFFF_FFFF, bold: true, padding: [16, 16, 16, 16])
        _ = try await host.invoke(done, "setBackgroundColor", [self.argb(0xFF33_90EC)])
        _ = try await host.invoke(root, "addView", [done, try await self.linear(host, -1, -2)])
        _ = try await host.invoke(root, "addView", [try await self.text(host, "Cancel", size: 16, color: 0xFFE5_3935, padding: [16, 16, 16, 16]), try await self.linear(host, -1, -2)])

        let sheet = try await self.present(host, provider, ["view": root, "apply_top_padding": .bool(false), "apply_bottom_padding": .bool(false)])
        // Every wheel asked for its labels; answer as a plugin's formatter would.
        let requests = await host.deliveredCallbacks(count: 50)
        XCTAssertEqual(requests.count, 50, "Ten wheels, five pages each")
        for request in requests {
            guard let first = request.arguments[1].integer, let count = request.arguments[2].integer else { return XCTFail("\(request)") }
            let labels = (first..<first + count).map { value -> AyuBridgeValue in
                switch request.id {
                case "Day": return .string(String((value - 1) % 31 + 1))
                case "Month": return .string(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][Int(((value - 1) % 12 + 12) % 12)])
                case "Year": return .string(String(2026 + (value - 50_000)))
                case "Hour": return .string(String(value % 24))
                default: return .string(String(value % 60))
                }
            }
            _ = try await host.invoke(request.arguments[0], "setFormattedValues", [.integer(first), .array(labels), request.arguments[3]])
        }
        self.layout(sheet, Self.screen)
        let wheels = self.views(of: AyuBridgeNumberPickerView.self, in: sheet.view)
        XCTAssertEqual(wheels.count, 10)
        XCTAssertEqual(wheels.map { $0.label(for: $0.model.value) }, ["26", "Nov", "2026", "0", "0", "26", "Nov", "2026", "0", "0"])
        // Five wheels share a row of the 390 pt sheet without leaving it or covering one another.
        let frames = wheels.prefix(5).map { $0.convert($0.bounds, to: sheet.card) }
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 0.5 }, "\(frames)")
        XCTAssertTrue(frames.allSatisfy { $0.minX >= 16 && $0.maxX <= 374 && $0.width >= 64 }, "\(frames)")
        XCTAssertEqual(sheet.card.frame.maxY, 844)
        XCTAssertLessThanOrEqual(sheet.card.frame.height, 836)
        self.snapshot(sheet, "bottom-sheet-date-range.png")
        // On a short screen the sheet scrolls as a whole; nothing is cut off for good.
        self.layout(sheet, CGSize(width: 390, height: 520))
        XCTAssertTrue(sheet.scroll.isScrollEnabled)
        XCTAssertEqual(sheet.card.frame.minY, 8)
    }

    func testAViewTallerThanTheScreenScrollsInsideTheSheet() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let column = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(column, "setOrientation", [.integer(1)])
        for index in 0..<20 {
            let box = try await host.construct("android.view.View")
            _ = try await host.invoke(box, "setBackgroundColor", [self.argb(index % 2 == 0 ? 0xFF22_9AF0 : 0xFF96_A2AD)])
            _ = try await host.invoke(column, "addView", [box, try await self.linear(host, -1, 60)])
        }
        let sheet = try await self.present(host, provider, ["view": column, "swipe_dismiss": .bool(false), "outside_dismiss": .bool(false), "dim": .bool(false)])
        XCTAssertEqual(sheet.scroll.contentSize.height, 1200)
        XCTAssertEqual(sheet.card.frame.maxY, 844)
        XCTAssertEqual(sheet.card.frame.minY, 8, "The sheet stops below the top edge")
        XCTAssertTrue(sheet.scroll.isScrollEnabled)
        XCTAssertNil(sheet.card.gestureRecognizers, "A sheet that must not be swiped away has no drag")
        XCTAssertFalse(sheet.accessibilityPerformEscape())
        // A wide screen keeps the sheet a column.
        self.layout(sheet, CGSize(width: 1024, height: 768))
        XCTAssertEqual(sheet.card.frame.width, 480)
        XCTAssertEqual(sheet.card.frame.midX, 512)
    }

    func testItemsCloseTheSheetAndReportTheirIndex() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let sheet = try await self.present(host, provider, [
            "title": .string("Choose an action"), "items": .array([.string("Copy link"), .null, .string("Share"), .string("Delete")]),
            "on_item": .object(["$callback": .string("item")]), "on_dismiss": .object(["$callback": .string("gone")]),
            "background": self.argb(0xFF21_2D3B), "title_color": self.argb(0xFF8B_98A7), "text_color": self.argb(0xFFFF_FFFF),
        ])
        let rows = self.views(of: UIButton.self, in: sheet.view)
        XCTAssertEqual(rows.compactMap { $0.title(for: .normal) }, ["Copy link", "Share", "Delete"], "A null item has no row")
        XCTAssertEqual(rows.map(\.tag), [0, 2, 3], "and keeps its index")
        XCTAssertEqual(rows.map(\.frame.height), [48, 48, 48])
        XCTAssertEqual(sheet.card.frame.height, 8 + 48 + 3 * 48 + 8)
        XCTAssertEqual(self.views(of: UILabel.self, in: sheet.card).first { $0.text == "Choose an action" }?.font.pointSize, 16)
        self.snapshot(sheet, "bottom-sheet-items.png")

        sheet.close(item: 2)
        sheet.close(item: 3)
        let delivered = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(delivered.map(\.id), ["item", "gone"], "The click, then the dismissal")
        XCTAssertEqual(delivered.first?.arguments, [.integer(2)])
        XCTAssertEqual(provider.dismissed.value.count, 1)

        // A swipe or a tap outside reports the dismissal alone.
        let second = try await self.present(host, provider, ["items": .array([.string("One")]), "on_item": .object(["$callback": .string("item")]),
                                                             "on_dismiss": .object(["$callback": .string("gone")])])
        XCTAssertTrue(second.accessibilityPerformEscape())
        let after = await host.deliveredCallbacks(count: 3)
        XCTAssertEqual(after.map(\.id), ["item", "gone", "gone"])
    }

    func testAQRCodeSheetDrawsTheCodeOfTheLink() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let link = "https://t.me/synthetic_channel?start=bridge"
        let sheet = try await self.present(host, provider, [
            "title": .string("Synthetic channel"), "big_title": .bool(true),
            "qr": .object(["link": .string(link), "help": .string("Scan the code with a camera to open the chat."),
                           "share_title": .string("Share QR Code"), "share_link_title": .string("Share Link")]),
        ])
        let image = try XCTUnwrap(self.views(of: UIImageView.self, in: sheet.card).first)
        XCTAssertEqual(image.frame.size, CGSize(width: 220, height: 220))
        XCTAssertEqual(image.frame.midX, 195)
        let picture = try XCTUnwrap(image.image?.cgImage)
        XCTAssertGreaterThanOrEqual(picture.width, 512)
        XCTAssertEqual(picture.width, picture.height)
        // The picture is a QR code a reader decodes back to the link.
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(),
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let padded = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400), format: { let format = UIGraphicsImageRendererFormat(); format.scale = 2; return format }()).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            UIImage(cgImage: picture).draw(in: CGRect(x: 40, y: 40, width: 320, height: 320))
        }
        let features = detector.features(in: CIImage(cgImage: try XCTUnwrap(padded.cgImage)))
        XCTAssertEqual((features.first as? CIQRCodeFeature)?.messageString, link)

        let buttons = self.views(of: UIButton.self, in: sheet.card)
        XCTAssertEqual(buttons.compactMap { $0.title(for: .normal) }, ["Share QR Code", "Share Link"])
        XCTAssertEqual(buttons.map(\.frame.height), [48, 48])
        XCTAssertTrue(self.views(of: UILabel.self, in: sheet.card).contains { $0.text == "Scan the code with a camera to open the chat." })
        XCTAssertEqual(self.views(of: UILabel.self, in: sheet.card).first { $0.text == "Synthetic channel" }?.font.pointSize, 20)
        XCTAssertEqual(sheet.card.frame.maxY, 844)
        self.snapshot(sheet, "bottom-sheet-qr.png")

        // Without the help text and the link button the sheet is shorter.
        let plain = try await self.present(host, provider, ["qr": .object(["link": .string(link), "share_title": .string("Share QR Code")])])
        XCTAssertEqual(self.views(of: UIButton.self, in: plain.card).count, 1)
        XCTAssertLessThan(plain.card.frame.height, sheet.card.frame.height - 48)
    }

    #if targetEnvironment(simulator)
    func testQRCodeRecordingProbeCompletesEveryAppearanceAndContentScenario() async throws {
        let window = try XCTUnwrap(UIApplication.shared.delegate?.window ?? nil)
        let previousRoot = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        defer {
            window.rootViewController = previousRoot
            window.overrideUserInterfaceStyle = previousStyle
        }
        let samples = try await AyuBridgeQRCodeProbe.preview(window: window)
        XCTAssertEqual(samples.count, 4, "A presentation-duration failure must not abort the first scenario")
        XCTAssertEqual(samples.compactMap { $0["dark"] as? Bool }, [false, false, true, true])
        XCTAssertEqual(samples.compactMap { $0["details"] as? Bool }, [true, false, true, false])
        for sample in samples {
            XCTAssertEqual(try XCTUnwrap(sample["presentation_duration"] as? TimeInterval), 0.35, accuracy: 0.001)
        }
    }
    #endif

    func testABulletinIsShownAboveTheSheet() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let sheet = try await self.present(host, provider, ["title": .string("Title only")])
        XCTAssertEqual(sheet.card.frame.height, 8 + 48 + 8)
        sheet.showBulletin(text: "The chosen time has passed", style: "error")
        let bulletin = try XCTUnwrap(self.views(of: UILabel.self, in: sheet.view).first { $0.text == "The chosen time has passed" })
        XCTAssertLessThanOrEqual(bulletin.frame.maxY, sheet.card.frame.minY - 8 + 0.5)
        XCTAssertFalse(bulletin.isDescendant(of: sheet.card))
    }

    func testConfigurationsOutsideTheContractAreRefused() async throws {
        let provider = DialogProvider()
        let host = try await AyuMemberTestHost(provider: provider)
        let view = try await host.construct("android.view.View")
        let parent = try await host.construct("android.widget.FrameLayout")
        let child = try await host.construct("android.view.View")
        _ = try await host.invoke(parent, "addView", [child])
        let qr: AyuBridgeValue = .object(["link": .string("https://t.me/x"), "share_title": .string("Share")])
        for (config, code) in [
            (["view": view, "shape": .string("round")], "UNSUPPORTED_API"),
            ([:], "INVALID_ARGUMENTS"),
            (["view": view, "items": .array([.string("One")])], "INVALID_ARGUMENTS"),
            (["view": view, "qr": qr], "INVALID_ARGUMENTS"),
            (["items": .array([])], "INVALID_ARGUMENTS"),
            (["items": .array([.integer(1)])], "INVALID_ARGUMENTS"),
            (["title": .string("T"), "on_item": .object(["$callback": .string("item")])], "INVALID_ARGUMENTS"),
            (["qr": .object(["link": .string(""), "share_title": .string("Share")])], "INVALID_ARGUMENTS"),
            (["qr": .object(["link": .string("https://t.me/x")])], "INVALID_ARGUMENTS"),
            (["view": view, "dim": .string("yes")], "INVALID_ARGUMENTS"),
            (["view": view, "dim_alpha": .integer(256)], "INVALID_ARGUMENTS"),
            (["view": view, "background": .string("red")], "INVALID_ARGUMENTS"),
            (["view": child], "INVALID_STATE"),
            (["view": .string("not a view")], "INVALID_HANDLE"),
        ] as [([String: AyuBridgeValue], String)] {
            let failure = await host.failure { try await host.call("ui.present", ["kind": .string("sheet"), "config": .object(config)]) }
            XCTAssertEqual(failure, code, "\(config.keys.sorted())")
        }
        XCTAssertEqual(provider.presented.value.count, 0)
        // A host without a dialog presenter has no sheets.
        let bare = try await AyuMemberTestHost()
        let other = try await bare.construct("android.view.View")
        let failure = await bare.failure { try await bare.call("ui.present", ["kind": .string("sheet"), "config": .object(["view": other])]) }
        XCTAssertEqual(failure, "UNSUPPORTED_API")
    }
}
