import UIKit
import CoreImage
import ImageIO

final class AyuProfileWallpaper: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private static let prefix = "ayu.plugin.runtime.profile_wallpaper."
    private static let filename = "ayu-profile-wallpaper.jpg"
    private static let queue = DispatchQueue(label: "ayu.profile.wallpaper", qos: .userInitiated)
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(filename)
    }

    let view = UIImageView()
    private let shade = UIView()
    private var renderedKey: String?
    private var revision = 0
    private var opacity: CGFloat = 1
    var blockOpacity: CGFloat { self.view.image == nil ? 1 : self.opacity }
    var changed: (() -> Void)?

    override init() {
        super.init()
        self.view.contentMode = .scaleAspectFill
        self.view.clipsToBounds = true
        self.view.isUserInteractionEnabled = false
        self.view.addSubview(self.shade)
    }

    func choose(from controller: UIViewController) {
        guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) else { return }
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.delegate = self
        picker.modalPresentationStyle = .pageSheet
        controller.present(picker, animated: true)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage else { return }
        Self.queue.async {
            let limit = max(1, max(image.size.width, image.size.height) / 2048)
            let size = CGSize(width: image.size.width / limit, height: image.size.height / limit)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            do {
                try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: Self.file, options: .atomic)
                DispatchQueue.main.async {
                    UserDefaults.standard.set(Self.filename, forKey: Self.prefix + "image_path")
                    NotificationCenter.default.post(name: Notification.Name("AyuPluginRuntimeChanged"), object: nil)
                }
            } catch {
                DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }

    func invalidate() {
        self.revision &+= 1
        self.renderedKey = nil
    }

    private static func fraction(_ value: Int) -> CGFloat {
        CGFloat(max(0, min(20, value))) / 20
    }

    #if targetEnvironment(simulator)
    static func behaviorProbe() -> Bool {
        fraction(6) == 0.3 && fraction(10) == 0.5 && fraction(-1) == 0 && fraction(21) == 1
    }
    #endif

    func update(size: CGSize) {
        self.view.frame = CGRect(origin: .zero, size: size)
        self.shade.frame = self.view.bounds
        let defaults = UserDefaults.standard
        func fraction(_ key: String, _ fallback: Int) -> CGFloat {
            let name = Self.prefix + key
            let value = defaults.object(forKey: name) == nil ? fallback : defaults.integer(forKey: name)
            return Self.fraction(value)
        }
        self.shade.backgroundColor = UIColor.black.withAlphaComponent(fraction("dim_pct", 6))
        self.opacity = fraction("opacity_pct", 10)
        let path = defaults.string(forKey: Self.prefix + "image_path") ?? ""
        let blur = max(0, min(5, defaults.integer(forKey: Self.prefix + "blur")))
        let key = "\(blur):\(path)"
        guard self.renderedKey != key else { return }
        self.renderedKey = key
        self.revision &+= 1
        let revision = self.revision
        guard !path.isEmpty else {
            self.view.image = nil
            self.view.isHidden = true
            return
        }
        self.view.isHidden = self.view.image == nil
        let url = path == Self.filename ? Self.file : URL(fileURLWithPath: path)
        Self.queue.async { [weak self] in
            let image = Self.render(url: url, blur: blur)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == revision else { return }
                self.view.image = image
                self.view.isHidden = image == nil
                self.changed?()
            }
        }
    }

    private static func render(url: URL, blur: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if blur == 0 { return UIImage(cgImage: cg) }
        let input = CIImage(cgImage: cg)
        let output = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur * 5])
        return UIImage(cgImage: CIContext().createCGImage(output, from: input.extent) ?? cg)
    }
}
