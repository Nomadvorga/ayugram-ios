#if targetEnvironment(simulator)
import Foundation
import UIKit

/// Drives the production sheet in a real application window for the simulator recording.
@MainActor public enum AyuBridgeQRCodeProbe {
    public enum Failure: String, Error {
        case presentationDurationUnavailable = "qr_presentation_duration_unavailable"
        case presentationDurationIncorrect = "qr_presentation_duration_incorrect"
        case rasterOrLayoutUnavailable = "qr_raster_or_layout_unavailable"
    }

    public static func preview(window: UIWindow) async throws -> [[String: Any]] {
        var samples: [[String: Any]] = []
        for dark in [false, true] {
            for details in [true, false] {
                let page = UIViewController()
                window.overrideUserInterfaceStyle = dark ? .dark : .light
                window.rootViewController = page
                page.view.backgroundColor = .systemGroupedBackground
                let label = UILabel()
                label.text = "QR sheet · " + (dark ? "Dark" : "Light") + (details ? " · With text" : " · Code only")
                label.textColor = .label
                label.textAlignment = .center
                label.frame = CGRect(x: 16, y: 120, width: window.bounds.width - 32, height: 40)
                label.autoresizingMask = [.flexibleWidth]
                page.view.addSubview(label)
                window.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 400_000_000)

                var qr: [String: AyuBridgeValue] = [
                    "link": .string("https://t.me/synthetic_channel?start=bridge"),
                    "share_title": .string("Share QR Code"),
                ]
                if details {
                    qr["help"] = .string("Scan the code with a camera to open the chat.")
                    qr["share_link_title"] = .string("Share Link")
                }
                var fields: [String: AyuBridgeValue] = ["qr": .object(qr)]
                if details {
                    fields["title"] = .string("Synthetic channel")
                    fields["big_title"] = .bool(true)
                }
                let sheet = AyuBridgeSheetViewController(configuration: try AyuBridgeSheetConfiguration(fields), content: nil)
                let opened = Date().timeIntervalSince1970
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    page.present(sheet, animated: true) { continuation.resume() }
                }
                guard let presentationDuration = sheet.presentationTransitionDuration else {
                    throw Failure.presentationDurationUnavailable
                }
                guard abs(presentationDuration - 0.35) < 0.001 else {
                    throw Failure.presentationDurationIncorrect
                }
                try await Task.sleep(nanoseconds: 600_000_000)
                var descendants = [sheet.card]
                var picture: UIImageView?
                while let view = descendants.popLast() {
                    if let image = view as? UIImageView { picture = image; break }
                    descendants.append(contentsOf: view.subviews)
                }
                guard let picture, let code = picture.image?.cgImage, code.width >= 512, code.width == code.height,
                      abs(picture.bounds.width - 220) < 0.5, abs(picture.bounds.height - 220) < 0.5,
                      sheet.card.bounds.contains(picture.convert(picture.bounds, to: sheet.card)),
                      abs(sheet.card.frame.maxY - window.bounds.height) < 0.5 else {
                    throw Failure.rasterOrLayoutUnavailable
                }
                func rect(_ value: CGRect) -> [Double] {
                    [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)]
                }
                var sample: [String: Any] = [
                    "dark": dark, "details": details, "opened_at": opened,
                    "presentation_duration": presentationDuration,
                    "settled_at": Date().timeIntervalSince1970, "pixels": code.width,
                    "card": rect(sheet.card.frame), "code": rect(picture.convert(picture.bounds, to: window)),
                ]
                sample["close_at"] = Date().timeIntervalSince1970
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    sheet.dismiss(animated: true) { continuation.resume() }
                }
                sample["closed_at"] = Date().timeIntervalSince1970
                samples.append(sample)
                try await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        return samples
    }
}
#endif
