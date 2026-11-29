import AVFoundation
import Foundation
import ImageIO

/// One frame of a movie, as `MediaMetadataRetriever.getFrameAtTime` asks for it.
public struct AyuPluginMediaFrameRequest: Sendable, Equatable {
    /// Android's `OPTION_*`, by their values.
    public enum Option: Int64, Sendable, CaseIterable { case previousSync = 0, nextSync = 1, closestSync = 2, closest = 3 }

    /// Negative: Android ignores the time and the option and answers a frame it considers representative.
    public let timeMicroseconds: Int64
    public let option: Option
    /// The box of `getScaledFrameAtTime`; nil for the frame's own size.
    public let width: Int?
    public let height: Int?

    public init(timeMicroseconds: Int64, option: Option, width: Int? = nil, height: Int? = nil) {
        self.timeMicroseconds = timeMicroseconds; self.option = option; self.width = width; self.height = height
    }
}

/// `media.frame`: one video frame of a local file, written as a PNG into a file the SDK made for it.
public final class AyuPluginMediaFrameBridge: @unchecked Sendable {
    public static let shared = AyuPluginMediaFrameBridge()
    public static let operations = ["media.frame"]
    static let maximumSide: Int64 = 16_384

    /// Worker: the PNG of the frame, or nil when the file has no video frame to give.
    public typealias Reader = @Sendable (URL, AyuPluginMediaFrameRequest) throws -> Data?

    private let reader: Reader

    /// AVFoundation's frame.
    public static let system: Reader = { try AyuPluginSystemMediaFrames.frame(of: $0, $1) }

    public init(reader: @escaping Reader = AyuPluginMediaFrameBridge.system) { self.reader = reader }

    public var capabilities: [String] { Self.operations }

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        guard operation == "media.frame" else { throw AyuBridgeFailure.unsupported(operation) }
        let keys = Set(arguments.keys)
        guard keys.isSuperset(of: ["path", "time_us", "option", "output"]), keys.isSubset(of: ["path", "time_us", "option", "output", "width", "height"]),
              let path = arguments["path"]?.string, let output = arguments["output"]?.string, let time = arguments["time_us"]?.integer,
              let option = arguments["option"]?.integer.flatMap(AyuPluginMediaFrameRequest.Option.init(rawValue:)) else {
            throw Self.invalid("Invalid media.frame arguments")
        }
        var size: (Int, Int)?
        if keys.contains("width") || keys.contains("height") {
            guard let width = arguments["width"]?.integer, let height = arguments["height"]?.integer,
                  (1...Self.maximumSide).contains(width), (1...Self.maximumSide).contains(height) else { throw Self.invalid("width and height must be positive") }
            size = (Int(width), Int(height))
        }
        let source = try AyuPluginMediaExtractorBridge.file(path)
        // The SDK creates the file the frame goes to: an existing, still empty regular file.
        let target = try AyuPluginMediaExtractorBridge.file(output)
        guard (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 else { throw Self.invalid("output must be an empty file") }
        let request = AyuPluginMediaFrameRequest(timeMicroseconds: time, option: option, width: size?.0, height: size?.1)
        let data: Data?
        do { data = try self.reader(source, request) } catch { throw Self.invalid("The file is not media the system can read") }
        guard let data else { return AyuBridgeProviderResult(.value(.object(["found": .bool(false)]))) }
        do { try data.write(to: target) } catch { throw AyuBridgeFailure("io_error", "The frame could not be written") }
        return AyuBridgeProviderResult(.value(.object(["found": .bool(true)])))
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// AVFoundation's frame of a movie file.
enum AyuPluginSystemMediaFrames {
    static func frame(of url: URL, _ request: AyuPluginMediaFrameRequest) throws -> Data? {
        // As for the tracks: a file whose name does not say what it holds is read through a link that does.
        guard let kind = AyuPluginSystemMediaReader.kind(of: url), !kind.contains(url.pathExtension.lowercased()) else { return try Self.read(url, request) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginMedia-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = directory.appendingPathComponent("media." + kind[0])
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        return try Self.read(link, request)
    }

    /// How far from the asked time the frame may be: a sync frame costs nothing to reach, so an infinite
    /// tolerance on a side lets the generator take the nearest one there; `closest` allows none.
    static func tolerances(_ option: AyuPluginMediaFrameRequest.Option) -> (before: CMTime, after: CMTime) {
        switch option {
        case .previousSync: return (.positiveInfinity, .zero)
        case .nextSync: return (.zero, .positiveInfinity)
        case .closestSync: return (.positiveInfinity, .positiveInfinity)
        case .closest: return (.zero, .zero)
        }
    }

    /// Android's `getScaledFrameAtTime`: the frame fills the box as far as its shape allows, made smaller or larger.
    static func fittedSize(width: Int, height: Int, boxWidth: Int, boxHeight: Int) -> (width: Int, height: Int) {
        let factor = min(Float(boxWidth) / Float(width), Float(boxHeight) / Float(height))
        return (Int((Float(width) * factor).rounded()), Int((Float(height) * factor).rounded()))
    }

    private static func fitted(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let size = Self.fittedSize(width: image.width, height: image.height, boxWidth: width, boxHeight: height)
        if size.width == image.width && size.height == image.height { return image }
        guard size.width > 0, size.height > 0,
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    private static func read(_ url: URL, _ request: AyuPluginMediaFrameRequest) throws -> Data? {
        let asset = AVURLAsset(url: url)
        guard asset.isReadable else { throw AyuBridgeFailure("invalid_arguments", "The file is not media the system can read") }
        guard !asset.tracks(withMediaType: .video).isEmpty else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        // Android turns the frame by the track's rotation.
        generator.appliesPreferredTrackTransform = true
        // A negative time: the first sync frame stands for Android's "representative" one.
        let representative = request.timeMicroseconds < 0
        let tolerances = Self.tolerances(representative ? .closestSync : request.option)
        generator.requestedTimeToleranceBefore = tolerances.before
        generator.requestedTimeToleranceAfter = tolerances.after
        let time = representative ? CMTime.zero : CMTime(value: request.timeMicroseconds, timescale: 1_000_000)
        guard var image = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        if let width = request.width, let height = request.height {
            guard let scaled = Self.fitted(image, width: width, height: height) else { return nil }
            image = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
