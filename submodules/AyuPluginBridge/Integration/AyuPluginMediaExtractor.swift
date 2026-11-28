import AVFoundation
import Foundation

/// One track of a media file as the system reads it. Tests make their own.
public struct AyuPluginMediaTrack: Sendable, Equatable {
    /// The track's number in its file.
    public var id: Int64
    /// The four characters CoreMedia names the track's coding by ("avc1", "aac "); nil when they are not printable.
    public var codec: String?
    /// Microseconds.
    public var duration: Int64
    /// As the file states it ("eng", "und"); nil when it states none.
    public var language: String?
    /// Bits per second, averaged over the track; nil when the system does not measure it.
    public var bitrate: Int64?
    /// The coded picture, before the rotation is applied.
    public var width: Int64?
    public var height: Int64?
    /// Clockwise degrees the picture is turned for display: 0, 90, 180 or 270.
    public var rotation: Int64?
    /// Frames per second, averaged over the track.
    public var frameRate: Double?
    public var sampleRate: Int64?
    public var channels: Int64?

    public init(id: Int64, codec: String?, duration: Int64, language: String? = nil, bitrate: Int64? = nil, width: Int64? = nil, height: Int64? = nil,
                rotation: Int64? = nil, frameRate: Double? = nil, sampleRate: Int64? = nil, channels: Int64? = nil) {
        self.id = id; self.codec = codec; self.duration = duration; self.language = language; self.bitrate = bitrate
        self.width = width; self.height = height; self.rotation = rotation; self.frameRate = frameRate
        self.sampleRate = sampleRate; self.channels = channels
    }
}

/// `media.describe` (`Python/protocol.md`, "Media description"): the tracks behind
/// `android.media.MediaExtractor` and the video keys of `MediaMetadataRetriever`. The file is read on
/// the host worker; nothing is kept between calls, so there is nothing to free at unload.
public final class AyuPluginMediaExtractorBridge: @unchecked Sendable {
    public static let shared = AyuPluginMediaExtractorBridge()
    public static let operations = ["media.describe"]

    public struct Environment: Sendable {
        /// Worker: the tracks of a local file, in file order; throws when the system cannot read it as media.
        public let describe: @Sendable (URL) throws -> [AyuPluginMediaTrack]

        public init(describe: @escaping @Sendable (URL) throws -> [AyuPluginMediaTrack]) { self.describe = describe }

        public static let system = Environment(describe: { try AyuPluginSystemMediaReader.tracks(of: $0) })
    }

    static let maximumPathBytes = 8192
    static let maximumTracks = 64
    private static let integers: ClosedRange<Int64> = 0...Int64(Int32.max)

    private let environment: Environment

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        guard operation == "media.describe" else { throw AyuBridgeFailure.unsupported(operation) }
        guard Set(arguments.keys) == ["path"], let path = arguments["path"]?.string else { throw Self.invalid("Invalid media.describe arguments") }
        let url = try Self.file(path)
        let tracks: [AyuPluginMediaTrack]
        do { tracks = try self.environment.describe(url) } catch { throw Self.invalid("The file is not media the system can read") }
        guard !tracks.isEmpty else { throw Self.invalid("The file is not media the system can read") }
        guard tracks.count <= Self.maximumTracks else { throw AyuBridgeFailure("resource_limit", "The file has too many tracks") }
        return AyuBridgeProviderResult(.value(.object(["tracks": .array(try tracks.map(Self.value))])))
    }

    /// An existing regular file named by an absolute path: what the players and the pools accept.
    static func file(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), path.utf8.count <= Self.maximumPathBytes, !path.utf8.contains(0) else { throw Self.invalid("Invalid path") }
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw Self.invalid("The path is not a file") }
        return URL(fileURLWithPath: path)
    }

    private static func value(_ track: AyuPluginMediaTrack) throws -> AyuBridgeValue {
        func integer(_ value: Int64?, from first: Int64 = 0) throws -> AyuBridgeValue {
            guard let value else { return .null }
            guard value >= first, value <= Int64(Int32.max) else { throw Self.unreadable }
            return .integer(value)
        }
        if let codec = track.codec {
            guard codec.utf8.count == 4, codec.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { throw Self.unreadable }
        }
        if let language = track.language {
            guard (1...35).contains(language.utf8.count), language.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw Self.unreadable }
        }
        guard track.duration >= 0, Self.integers.contains(track.id), track.rotation.map({ [0, 90, 180, 270].contains($0) }) ?? true,
              track.frameRate.map({ $0.isFinite && $0 > 0 && $0 <= 100_000 }) ?? true else { throw Self.unreadable }
        return .object([
            "id": .integer(track.id), "codec": track.codec.map { .string($0) } ?? .null, "duration": .integer(track.duration),
            "language": track.language.map { .string($0) } ?? .null, "bitrate": try integer(track.bitrate, from: 1),
            "width": try integer(track.width, from: 1), "height": try integer(track.height, from: 1), "rotation": try integer(track.rotation),
            "frame_rate": track.frameRate.map { .number($0) } ?? .null,
            "sample_rate": try integer(track.sampleRate, from: 1), "channels": try integer(track.channels, from: 1),
        ])
    }

    private static var unreadable: AyuBridgeFailure { AyuBridgeFailure("io_error", "The file's tracks could not be described") }
    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

/// AVFoundation's reading of a file's tracks.
enum AyuPluginSystemMediaReader {
    /// AVFoundation tells the kind of a file from its name alone, and the application's media store names
    /// files without an extension. A file whose name does not say what its first bytes say is therefore
    /// read through a temporary link that has the right extension.
    static func tracks(of url: URL) throws -> [AyuPluginMediaTrack] {
        guard let kind = Self.kind(of: url), !kind.contains(url.pathExtension.lowercased()) else { return try Self.read(url) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginMedia-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = directory.appendingPathComponent("media." + kind[0])
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        return try Self.read(link)
    }

    /// The extensions of the kind of file the first bytes of `url` show, the usual one first; nil for a kind not known here.
    static func kind(of url: URL) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var head = [UInt8]((try? handle.read(upToCount: 12)) ?? Data())
        if head.count >= 10, head.starts(with: [0x49, 0x44, 0x33]) {
            // Past the ID3v2 tag, whose size is four 7-bit bytes.
            let size = head[6...9].reduce(UInt64(0)) { $0 << 7 | UInt64($1 & 0x7F) }
            guard (try? handle.seek(toOffset: 10 + size)) != nil else { return nil }
            let tagged = [UInt8]((try? handle.read(upToCount: 4)) ?? Data())
            head = tagged.starts(with: [0x66, 0x4C, 0x61, 0x43]) || tagged.count >= 2 && tagged[0] == 0xFF && tagged[1] & 0xF6 == 0xF0 ? tagged : [0xFF, 0xFB]
        }
        if head.count >= 12, head[4...7].elementsEqual([0x66, 0x74, 0x79, 0x70]) {
            let quickTime = head[8...11].elementsEqual([0x71, 0x74, 0x20, 0x20])
            return (quickTime ? ["mov", "qt"] : ["mp4"]) + ["m4v", "m4a", "m4b", "m4r", "3gp", "3g2", "mov", "qt", "mp4"]
        }
        if head.count >= 12, head.starts(with: [0x52, 0x49, 0x46, 0x46]), head[8...11].elementsEqual([0x57, 0x41, 0x56, 0x45]) { return ["wav", "wave"] }
        if head.starts(with: [0x66, 0x4C, 0x61, 0x43]) { return ["flac"] }
        if head.count >= 2, head[0] == 0xFF, head[1] & 0xE0 == 0xE0 { return head[1] & 0xF6 == 0xF0 ? ["aac", "adts"] : ["mp3"] }
        return nil
    }

    private static func read(_ url: URL) throws -> [AyuPluginMediaTrack] {
        let asset = AVURLAsset(url: url)
        let tracks = asset.tracks
        guard asset.isReadable, !tracks.isEmpty else { throw AyuBridgeFailure("invalid_arguments", "The file is not media the system can read") }
        return tracks.map { track in
            let description = track.formatDescriptions.first.map { $0 as! CMFormatDescription }
            let duration = track.timeRange.duration
            var described = AyuPluginMediaTrack(
                id: Int64(track.trackID), codec: description.flatMap { Self.fourCharacters(CMFormatDescriptionGetMediaSubType($0)) },
                duration: duration.isNumeric ? max(0, CMTimeConvertScale(duration, timescale: 1_000_000, method: .roundTowardZero).value) : 0)
            if let language = track.languageCode, !language.isEmpty { described.language = language }
            let rate = track.estimatedDataRate
            if rate.isFinite, rate >= 1, rate <= Float(Int32.max) { described.bitrate = Int64(rate.rounded()) }
            guard let description else { return described }
            if track.mediaType == .video {
                let size = CMVideoFormatDescriptionGetDimensions(description)
                if size.width > 0, size.height > 0 { described.width = Int64(size.width); described.height = Int64(size.height) }
                described.rotation = Self.rotation(track.preferredTransform)
                let frames = track.nominalFrameRate
                if frames.isFinite, frames > 0 { described.frameRate = Double(frames) }
            } else if track.mediaType == .audio, let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                if format.mSampleRate.isFinite, format.mSampleRate >= 1, format.mSampleRate <= Double(Int32.max) { described.sampleRate = Int64(format.mSampleRate.rounded()) }
                if format.mChannelsPerFrame > 0 { described.channels = Int64(format.mChannelsPerFrame) }
            }
            return described
        }
    }

    /// The quarter turns Android's extractor recognizes in a track's matrix; any other matrix counts as upright there too.
    static func rotation(_ transform: CGAffineTransform) -> Int64 {
        switch (transform.a, transform.b, transform.c, transform.d) {
        case (0, 1, -1, 0): return 90
        case (-1, 0, 0, -1): return 180
        case (0, -1, 1, 0): return 270
        default: return 0
        }
    }

    static func fourCharacters(_ code: FourCharCode) -> String? {
        let bytes = [UInt8(code >> 24 & 0xFF), UInt8(code >> 16 & 0xFF), UInt8(code >> 8 & 0xFF), UInt8(code & 0xFF)]
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }
}
