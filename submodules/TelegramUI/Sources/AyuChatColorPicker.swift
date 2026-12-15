import UIKit

final class AyuChatColorPicker: UIView {
    private let sample = UILabel()
    private var bitmap: CGContext?
    private var scaleFactor: CGFloat = 1

    static func show(in view: UIView) {
        guard !view.subviews.contains(where: { $0 is AyuChatColorPicker }), view.bounds.width > 0, view.bounds.height > 0 else { return }
        let picker = AyuChatColorPicker(frame: view.bounds)
        let scale = min(view.window?.screen.scale ?? 1, 3000 / max(view.bounds.width, view.bounds.height))
        let width = Int(ceil(view.bounds.width * scale)), height = Int(ceil(view.bounds.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(bitmap)
        let drawn = view.drawHierarchy(in: picker.bounds, afterScreenUpdates: true)
        UIGraphicsPopContext()
        guard drawn else { return }
        picker.bitmap = bitmap
        picker.scaleFactor = scale
        picker.sample.textAlignment = .center
        picker.sample.numberOfLines = 2
        picker.sample.backgroundColor = .black
        picker.sample.textColor = .white
        picker.sample.text = "Коснитесь цвета"
        picker.sample.layer.cornerRadius = 14
        picker.sample.clipsToBounds = true
        picker.sample.layer.borderWidth = 1
        picker.sample.layer.borderColor = UIColor.gray.cgColor
        picker.sample.frame = CGRect(x: view.bounds.midX - 96, y: view.safeAreaInsets.top + 12, width: 192, height: 62)
        picker.addSubview(picker.sample)
        let close = UIButton(type: .system)
        close.setTitle("Отмена", for: .normal)
        close.backgroundColor = .systemBackground
        close.layer.cornerRadius = 14
        close.frame = CGRect(x: view.bounds.midX - 55, y: view.bounds.height - view.safeAreaInsets.bottom - 58, width: 110, height: 44)
        close.addTarget(picker, action: #selector(picker.closePicker), for: .touchUpInside)
        picker.addSubview(close)
        let gesture = UILongPressGestureRecognizer(target: picker, action: #selector(picker.pick(_:)))
        gesture.minimumPressDuration = 0
        gesture.delegate = picker
        picker.addGestureRecognizer(gesture)
        for name in [UIApplication.willResignActiveNotification, UIDevice.orientationDidChangeNotification, Notification.Name("AyuPluginRuntimeChanged")] {
            NotificationCenter.default.addObserver(picker, selector: #selector(picker.closePicker), name: name, object: nil)
        }
        view.addSubview(picker)
    }

    @objc private func closePicker() {
        self.bitmap = nil
        self.removeFromSuperview()
    }

    static func pixel(_ bitmap: CGContext, x: Int, y: Int) -> (Int, Int, Int)? {
        guard x >= 0, y >= 0, x < bitmap.width, y < bitmap.height, bitmap.bitsPerPixel == 32,
              let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let offset = y * bitmap.bytesPerRow + x * 4
        let alpha = Int(bytes[offset + 3])
        guard alpha > 0 else { return nil }
        func channel(_ index: Int) -> Int { min(255, (Int(bytes[offset + index]) * 255 + alpha / 2) / alpha) }
        return (channel(0), channel(1), channel(2))
    }

    @objc private func pick(_ recognizer: UILongPressGestureRecognizer) {
        let point = recognizer.location(in: self)
        guard let bitmap = self.bitmap, bounds.contains(point),
              let (r, g, b) = Self.pixel(bitmap, x: Int(point.x * scaleFactor), y: Int(point.y * scaleFactor)) else { return }
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        let rgb = "rgb(\(r), \(g), \(b))"
        self.sample.text = hex + "\n" + rgb
        self.sample.backgroundColor = UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        self.sample.textColor = r * 299 + g * 587 + b * 114 > 128000 ? .black : .white
        self.sample.center.y = point.y < bounds.midY ? bounds.maxY - safeAreaInsets.bottom - 110 : safeAreaInsets.top + 50
        if recognizer.state == .ended {
            UIPasteboard.general.string = hex + ", " + rgb
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self.closePicker()
        }
    }
}

extension AyuChatColorPicker: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !(touch.view is UIControl)
    }
}
