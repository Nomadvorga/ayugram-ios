@preconcurrency import ImageIO
import QuartzCore
import UIKit

public struct AyuBridgeAnimationLimits: Sendable {
    /// Animations one plugin may have running at once.
    public var runningPerPlugin = 32
    /// Decoder memory of one plugin's running animations: each costs three frames (shown, next, the decoder's canvas).
    public var decoderBytesPerPlugin = 67_108_864
    /// Open animated drawables of one plugin, running or not.
    public var animationsPerPlugin = 1_024
    public var fileBytes = 33_554_432
    public var framePixels = 4_194_304
    public init() {}
}

/// When each frame of an animation is shown. Delays are in seconds.
struct AyuBridgeAnimationTimeline: Equatable {
    static let infinite = -1
    let delays: [Double]
    var total: Double { self.delays.reduce(0, +) }

    /// Android's `AnimatedImageDrawable::adjustFrameDuration` (AOSP `libs/hwui/hwui/AnimatedImageDrawable.cpp`):
    /// a GIF frame that asks for 10 ms or less is shown for 100 ms, as browsers do; other formats keep what
    /// they state. Durations are whole milliseconds there, hence the half-millisecond margin.
    static func delay(_ stated: Double, gif: Bool = true) -> Double { gif && stated <= 0.0105 ? 0.1 : stated }

    /// The frame shown `elapsed` seconds after the start. `repeatCount` is how often the animation
    /// repeats after its first run (-1: forever); when the runs are over the last frame stays.
    func position(elapsed: Double, repeatCount: Int) -> (frame: Int, ended: Bool) {
        let total = self.total
        guard total > 0, !self.delays.isEmpty else { return (max(0, self.delays.count - 1), true) }
        let time = max(0, elapsed)
        if repeatCount >= 0, time >= total * Double(repeatCount + 1) { return (self.delays.count - 1, true) }
        var rest = time.truncatingRemainder(dividingBy: total)
        for (index, delay) in self.delays.enumerated() {
            // A nanosecond of slack: sums of decimal delays are not exact in binary.
            if rest < delay - 1e-9 { return (index, false) }
            rest -= delay
        }
        return (self.delays.count - 1, false)
    }
}

/// What shows the frames of an animation: a bridge image view, or a stand-in in tests.
protocol AyuBridgeAnimationTarget: AnyObject {
    @MainActor func showAnimationFrame(_ image: CGImage)
}

extension AyuBridgeView: AyuBridgeAnimationTarget {
    @MainActor func showAnimationFrame(_ image: CGImage) { self.setBridgeImage(UIImage(cgImage: image)) }
}

/// One animated file of one plugin, shared by every drawable decoded from it: the mapped bytes,
/// the timing, and the two frames every drawable rests on (the first and the last).
final class AyuBridgeAnimationSource: @unchecked Sendable {
    let key: String
    let data: Data
    let width: Int
    let height: Int
    let timeline: AyuBridgeAnimationTimeline
    /// The file's loop count as Android's repeat count: -1 forever, else that many repeats.
    let repeatCount: Int
    var users = 0
    var first: CGImage?
    var last: CGImage?

    var frames: Int { self.timeline.delays.count }
    var frameBytes: Int { self.width * self.height * 4 }

    init?(key: String, data: Data, limits: AyuBridgeAnimationLimits) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) >= 2,
              let header = try? AyuBridgeImageCodec.header(data), header.width * header.height <= limits.framePixels else { return nil }
        var delays: [Double] = []
        let gif = (CGImageSourceGetType(source) as String?) == "com.compuserve.gif"
        for index in 0..<CGImageSourceGetCount(source) {
            let stated = (try? AyuBridgeImageCodec.header(data, frame: index))?.duration ?? 0
            delays.append(AyuBridgeAnimationTimeline.delay(Double(stated) / 1000, gif: gif))
        }
        self.key = key; self.data = data; self.width = header.width; self.height = header.height
        self.timeline = AyuBridgeAnimationTimeline(delays: delays)
        // A GIF without the loop extension plays once; a count of 0 means forever.
        self.repeatCount = header.loop.map { $0 == 0 ? AyuBridgeAnimationTimeline.infinite : $0 } ?? 0
        self.first = Self.frame(source, 0)
    }

    func cursor() -> CGImageSource? { CGImageSourceCreateWithData(self.data as CFData, nil) }

    /// Decodes now, on the calling queue, so that no frame is decoded lazily on main when it is drawn.
    static func frame(_ source: CGImageSource, _ index: Int) -> CGImage? {
        CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

/// Animated drawables behind `image.animation`. Operations arrive on the host worker; frames are
/// decoded on a background queue, one ahead of the one shown, by a decoder of the drawable's own
/// that walks the file in order; a display link on main hands each due frame to the views. Python
/// is not called per frame: it hears of a run's start and end only.
public final class AyuBridgeAnimatedImages: @unchecked Sendable {
    public static let shared = AyuBridgeAnimatedImages()
    public static let operation = "image.animation"

    private final class Weak { weak var target: AyuBridgeAnimationTarget?; init(_ target: AyuBridgeAnimationTarget) { self.target = target } }

    private final class Animation: @unchecked Sendable {
        let id: String
        let owner: String
        let source: AyuBridgeAnimationSource
        var repeatCount: Int
        var running = false
        var startTime = 0.0
        var cursor: CGImageSource?
        var current: (index: Int, image: CGImage)?
        var next: (index: Int, image: CGImage)?
        var decoding = false
        var shown: Int?
        var targets: [Weak] = []
        var hadTarget = false
        var onStart: AyuBridgeNativeCallback?
        var onEnd: AyuBridgeNativeCallback?
        init(id: String, owner: String, source: AyuBridgeAnimationSource) {
            self.id = id; self.owner = owner; self.source = source; self.repeatCount = source.repeatCount
        }
    }

    public var limits = AyuBridgeAnimationLimits()
    /// Replaced by tests, together with `usesDisplayLink`, to step time by hand.
    var now: @Sendable () -> Double = { CACurrentMediaTime() }
    var usesDisplayLink = true
    private let lock = NSLock()
    private var sources: [String: [String: AyuBridgeAnimationSource]] = [:]
    private var animations: [String: Animation] = [:]
    private let decoders = DispatchQueue(label: "ayu.plugin.animation.decode", qos: .userInitiated, attributes: .concurrent)
    @MainActor private var link: CADisplayLink?
    @MainActor private var proxy: LinkProxy?

    public struct Usage: Equatable, Sendable {
        public let animations: Int
        public let running: Int
        public let sources: Int
        public let decoderBytes: Int
    }

    public func usage(owner: String) -> Usage {
        self.lock.lock(); defer { self.lock.unlock() }
        let owned = self.animations.values.filter { $0.owner == owner }
        return Usage(animations: owned.count, running: owned.filter(\.running).count, sources: self.sources[owner]?.count ?? 0,
                     decoderBytes: owned.filter(\.running).reduce(0) { $0 + 3 * $1.source.frameBytes })
    }

    // MARK: Worker

    public func perform(owner: String, arguments: [String: AyuBridgeValue], callback: (AyuBridgeValue) throws -> AyuBridgeNativeCallback) throws -> AyuBridgeValue {
        if let path = arguments["open"] {
            guard Set(arguments.keys) == ["open"], let path = path.string, path.hasPrefix("/"), path.utf8.count <= 4_096 else { throw Self.invalid() }
            return try self.open(owner: owner, path: path)
        }
        guard let id = arguments["animation"]?.string, arguments.count == 2 else { throw Self.invalid() }
        var notify: AyuBridgeNativeCallback?
        var released: [AyuBridgeNativeCallback?] = []
        self.lock.lock()
        guard let animation = self.animations[id], animation.owner == owner else {
            self.lock.unlock()
            throw AyuBridgeFailure("invalid_handle", "Unknown animation for this plugin")
        }
        var result: AyuBridgeValue = .null
        do {
            defer { self.lock.unlock() }
            if arguments["start"] != nil {
                if !animation.running {
                    let running = self.animations.values.filter { $0.owner == owner && $0.running }
                    let bytes = running.reduce(3 * animation.source.frameBytes) { $0 + 3 * $1.source.frameBytes }
                    guard running.count < self.limits.runningPerPlugin, bytes <= self.limits.decoderBytesPerPlugin else {
                        throw AyuBridgeFailure("resource_limit", "Too many animations are running")
                    }
                    animation.running = true
                    animation.startTime = self.now()
                    animation.cursor = animation.source.cursor()
                    animation.next = nil
                    notify = animation.onStart
                }
            } else if arguments["stop"] != nil {
                // The frame that is shown stays, as on Android.
                if animation.running { self.halt(animation); notify = animation.onEnd }
            } else if let count = arguments["repeat"] {
                guard let count = count.integer, (-1...1_000_000).contains(count) else { throw Self.invalid() }
                animation.repeatCount = Int(count)
            } else if arguments["running"] != nil {
                result = .bool(animation.running)
            } else if let callbacks = arguments["callbacks"] {
                guard let callbacks = callbacks.object, Set(callbacks.keys) == ["start", "end"] else { throw Self.invalid() }
                let start = callbacks["start"] == .null ? nil : try callback(callbacks["start"]!)
                let end = callbacks["end"] == .null ? nil : try callback(callbacks["end"]!)
                released = [animation.onStart, animation.onEnd]
                animation.onStart = start; animation.onEnd = end
            } else if arguments["release"] != nil {
                released = self.remove(animation)
            } else {
                throw Self.invalid()
            }
        }
        for item in released { item?.release() }
        notify?.send([])
        if arguments["start"] != nil { DispatchQueue.main.async { self.ensureLink() } }
        return result
    }

    private func open(owner: String, path: String) throws -> AyuBridgeValue {
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw AyuBridgeFailure("io_error", "Cannot read the file") }
        guard Int(status.st_size) <= self.limits.fileBytes else { throw AyuBridgeFailure("resource_limit", "File is too large") }
        let key = "\(path)|\(status.st_size)|\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)"
        self.lock.lock()
        // Drawables whose views are all gone can show nothing any more.
        var released: [AyuBridgeNativeCallback?] = []
        for animation in self.animations.values where animation.owner == owner && animation.hadTarget && !animation.targets.contains(where: { $0.target != nil }) {
            released += self.remove(animation)
        }
        let known = self.sources[owner]?[key]
        let count = self.animations.values.filter { $0.owner == owner }.count
        self.lock.unlock()
        for item in released { item?.release() }
        guard count < self.limits.animationsPerPlugin else { throw AyuBridgeFailure("resource_limit", "Too many animated drawables") }
        var source = known
        if source == nil {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { throw AyuBridgeFailure("io_error", "Cannot read the file") }
            let header = try AyuBridgeImageCodec.header(data)
            // One frame: not an animation. The caller decodes it as an ordinary bitmap.
            guard header.frames >= 2 else { return .object(["frames": .integer(1), "width": .integer(Int64(header.width)), "height": .integer(Int64(header.height))]) }
            guard let made = AyuBridgeAnimationSource(key: key, data: data, limits: self.limits) else { throw AyuBridgeFailure("resource_limit", "The animation is too large") }
            source = made
        }
        guard let source else { throw AyuBridgeFailure("io_error", "Cannot read the file") }
        let id = UUID().uuidString
        self.lock.lock()
        let shared = self.sources[owner]?[key] ?? source
        self.sources[owner, default: [:]][key] = shared
        shared.users += 1
        self.animations[id] = Animation(id: id, owner: owner, source: shared)
        self.lock.unlock()
        return .object(["animation": .string(id), "frames": .integer(Int64(shared.frames)), "width": .integer(Int64(shared.width)), "height": .integer(Int64(shared.height)),
                        "repeat": .integer(Int64(shared.repeatCount)), "duration_ms": .integer(Int64((shared.timeline.total * 1000).rounded()))])
    }

    /// Locked. Stops decoding; what the views show stays.
    private func halt(_ animation: Animation) {
        animation.running = false
        animation.cursor = nil
        animation.next = nil
    }

    /// Locked. Forgets the drawable and, with its last user, the file.
    private func remove(_ animation: Animation) -> [AyuBridgeNativeCallback?] {
        self.halt(animation)
        self.animations.removeValue(forKey: animation.id)
        animation.source.users -= 1
        if animation.source.users <= 0 { self.sources[animation.owner]?.removeValue(forKey: animation.source.key) }
        return [animation.onStart, animation.onEnd]
    }

    public func owns(owner: String, animation id: String) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.animations[id]?.owner == owner
    }

    /// Unload: every drawable, decoder and file of the plugin goes.
    public func removeAll(owner: String) {
        self.lock.lock()
        var released: [AyuBridgeNativeCallback?] = []
        for animation in self.animations.values where animation.owner == owner { released += self.remove(animation) }
        self.sources.removeValue(forKey: owner)
        self.lock.unlock()
        for item in released { item?.release() }
    }

    private static func invalid() -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", "Invalid image.animation arguments") }

    // MARK: Main

    /// `ImageView.setImageDrawable(animated)`: the view shows the drawable's current frame and follows it.
    @MainActor func attach(_ target: AyuBridgeAnimationTarget, animation id: String) {
        self.detach(target)
        self.lock.lock()
        guard let animation = self.animations[id] else { self.lock.unlock(); return }
        animation.targets.removeAll { $0.target == nil }
        animation.targets.append(Weak(target))
        animation.hadTarget = true
        let image = animation.current?.image ?? animation.source.first
        self.lock.unlock()
        if let image { target.showAnimationFrame(image) }
    }

    /// The view shows something else now.
    @MainActor func detach(_ target: AyuBridgeAnimationTarget) {
        self.lock.lock(); defer { self.lock.unlock() }
        for animation in self.animations.values { animation.targets.removeAll { $0.target == nil || $0.target === target } }
    }

    @MainActor private func ensureLink() {
        guard self.usesDisplayLink, self.link == nil else { return }
        let proxy = LinkProxy { [weak self] in self?.tick() }
        let link = CADisplayLink(target: proxy, selector: #selector(LinkProxy.fire))
        link.add(to: .main, forMode: .common)
        self.proxy = proxy; self.link = link
    }

    /// One step of the clock: every running animation shows the frame that is due and asks for the next one.
    @MainActor func tick() {
        let now = self.now()
        var shows: [(CGImage, [AyuBridgeAnimationTarget])] = []
        var ended: [AyuBridgeNativeCallback] = []
        self.lock.lock()
        var running = 0
        for animation in self.animations.values where animation.running {
            // Its views are gone (the overlay was closed): nothing can show it, so its decoder goes too.
            if animation.hadTarget, !animation.targets.contains(where: { $0.target != nil }) { self.halt(animation); continue }
            let source = animation.source
            let position = source.timeline.position(elapsed: now - animation.startTime, repeatCount: animation.repeatCount)
            if let next = animation.next, next.index == position.frame {
                animation.current = next
                animation.next = nil
            }
            if position.frame == source.frames - 1, let current = animation.current, current.index == position.frame, source.last == nil { source.last = current.image }
            var image: CGImage?
            if animation.current?.index == position.frame { image = animation.current?.image }
            else if position.ended, let last = source.last { image = last; animation.current = (position.frame, last) }
            else if position.frame == 0, let first = source.first { image = first; animation.current = (0, first) }
            if let image, animation.shown != position.frame || position.ended {
                animation.shown = position.frame
                shows.append((image, animation.targets.compactMap(\.target)))
            }
            if position.ended, image != nil {
                // The last frame stays on the views; the decoder goes.
                self.halt(animation)
                if let callback = animation.onEnd { ended.append(callback) }
                continue
            }
            running += 1
            // The frame that is due if it is late, else the one after it.
            let wanted = image == nil ? position.frame : (position.frame + 1) % source.frames
            if !animation.decoding, animation.next?.index != wanted, let cursor = animation.cursor {
                animation.decoding = true
                self.decoders.async { [weak self] in
                    let decoded = AyuBridgeAnimationSource.frame(cursor, wanted)
                    guard let self else { return }
                    self.lock.lock()
                    animation.decoding = false
                    if animation.cursor === cursor, let decoded { animation.next = (wanted, decoded) }
                    self.lock.unlock()
                }
            }
        }
        self.lock.unlock()
        for (image, targets) in shows { for target in targets { target.showAnimationFrame(image) } }
        for callback in ended { callback.send([]) }
        if running == 0, let link = self.link {
            link.invalidate()
            self.link = nil; self.proxy = nil
        }
    }

    /// Tests: returns when no frame is being decoded.
    func waitForDecoders() { self.decoders.sync(flags: .barrier) {} }
}

private final class LinkProxy: NSObject {
    private let body: @MainActor () -> Void
    init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    @MainActor @objc func fire() { self.body() }
}
