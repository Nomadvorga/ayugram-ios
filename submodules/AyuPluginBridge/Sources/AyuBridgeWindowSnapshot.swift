import UIKit

/// A provider that lets plugins read the application's window as pixels (`window.snapshot`).
///
/// The operation is declared only while `bridgeWindowSnapshotAvailable` is true: the bridge alone
/// never gives a picture of the screen. The provider keeps what the application keeps out of
/// captures: it refuses with `screen_unavailable` while protected content is on screen, sends no
/// screenshot notice, and captures with `AyuBridgeWindowSnapshot.capture` only.
public protocol AyuPluginWindowSnapshotHost: AnyObject {
    var bridgeWindowSnapshotAvailable: Bool { get }
    /// The part `source` of the window (nil: all of it), in points, scaled into `size` pixels.
    @MainActor func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage
}

public enum AyuBridgeWindowSnapshot {
    static let operation = "window.snapshot"
    /// Snapshots one plugin may ask for in any second.
    static let perSecond = 4

    /// What the screen shows of `view`, through the render server only: `layer.render(in:)` would draw
    /// the contents of layers the application hides from captures.
    @MainActor public static func capture(_ view: UIView, source: CGRect?, size: CGSize) throws -> CGImage {
        let bounds = view.bounds
        let part = (source ?? bounds).intersection(bounds)
        guard !part.isEmpty, size.width >= 1, size.height >= 1 else {
            throw AyuBridgeFailure("screen_unavailable", "Nothing of the window to copy")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let (sx, sy) = (size.width / part.width, size.height / part.height)
        var drawn = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            drawn = view.drawHierarchy(in: CGRect(x: -part.minX * sx, y: -part.minY * sy, width: bounds.width * sx, height: bounds.height * sy),
                                       afterScreenUpdates: false)
        }
        guard drawn, let result = image.cgImage else { throw AyuBridgeFailure("screen_unavailable", "The window cannot be copied now") }
        return result
    }

    static func isServed(by provider: AyuPluginHostProvider) -> Bool {
        (provider as? AyuPluginWindowSnapshotHost)?.bridgeWindowSnapshotAvailable == true
    }

    /// `{image, source: [left, top, right, bottom] | null}`: the window, scaled into an image the plugin
    /// already holds, so the picture takes nothing beyond the plugin's image quota. Worker only.
    static func perform(_ arguments: [String: AyuBridgeValue], owner: String, generation: UUID, provider: AyuPluginHostProvider,
                        images: AyuBridgeImageService) throws -> AyuBridgeValue {
        guard Set(arguments.keys).isSubset(of: ["image", "source"]), case let .string(id)? = arguments["image"] else {
            throw AyuBridgeFailure("invalid_arguments", "window.snapshot takes an image and a source rectangle")
        }
        var source: CGRect?
        if let value = arguments["source"], value != .null {
            let edges = (value.array ?? []).compactMap(AyuBridgeImageArguments.integer)
            guard edges.count == 4, value.array?.count == 4, edges[2] > edges[0], edges[3] > edges[1] else {
                throw AyuBridgeFailure("invalid_arguments", "window.snapshot source must be a non-empty rectangle")
            }
            source = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
        }
        guard let host = provider as? AyuPluginWindowSnapshotHost, host.bridgeWindowSnapshotAvailable else {
            throw AyuBridgeFailure.unsupported(self.operation)
        }
        let size = try images.size(owner: owner, image: id)
        let picture: CGImage = try DispatchQueue.main.sync {
            let state = AyuBridgeWindows.state(generation)
            let now = CACurrentMediaTime()
            state.snapshots.removeAll { now - $0 >= 1 }
            guard state.snapshots.count < self.perSecond else {
                throw AyuBridgeFailure("resource_limit", "Too many window snapshots in a second")
            }
            state.snapshots.append(now)
            return try host.bridgeWindowSnapshot(pluginID: owner, source: source, size: CGSize(width: size.width, height: size.height))
        }
        try images.replace(owner: owner, image: id, with: picture)
        return .null
    }
}
