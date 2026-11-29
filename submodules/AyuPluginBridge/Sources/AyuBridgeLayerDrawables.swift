import Foundation
import QuartzCore
import UIKit

/// `LayerDrawable` and `ClipDrawable` as values, for `ProgressBar.setProgressDrawable`: every layer is drawn in the
/// bar's bounds and a `ClipDrawable` layer is cut to the progress, as Android's level (0...10000) cuts it.
/// A layer is the drawable as it is when the `LayerDrawable` is built; a later change to it is not followed.
enum AyuBridgeLayerDrawables {
    static let layerName = "android.graphics.drawable.LayerDrawable"
    static let clipName = "android.graphics.drawable.ClipDrawable"
    static let maximumLayers = 8
    static let progressID: Int64 = 0x0102_000d
    static let noID: Int64 = -1
    static let horizontal: Int64 = 1, vertical: Int64 = 2

    /// A drawable as a layer: `style`, and `gravity`/`orientation` when it is a `ClipDrawable`.
    static func layer(_ drawable: AyuBridgeAdapterSnapshot) throws -> [String: AyuBridgeValue] {
        switch drawable.className {
        case Self.clipName:
            return drawable.state
        case AyuBridgeDrawables.colorName:
            guard let color = drawable.state["color"]?.integer else { throw AyuBridgeFailure("invalid_arguments", "Invalid ColorDrawable state") }
            return ["style": .object(["color": .integer(color), "shape": .integer(0), "corner_radius": .number(0)])]
        case AyuBridgeDrawables.gradientName, AyuBridgeDrawables.shapeName:
            return ["style": .object(drawable.state)]
        default:
            throw AyuBridgeFailure.unsupported("a " + drawable.className + " as a drawable layer")
        }
    }

    static func validateClip(_ state: [String: AyuBridgeValue]) throws {
        guard Set(state.keys) == ["style", "gravity", "orientation"], state["style"]?.object != nil, state["gravity"]?.integer != nil,
              let orientation = state["orientation"]?.integer, [Self.horizontal, Self.vertical, Self.horizontal | Self.vertical].contains(orientation) else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid ClipDrawable state")
        }
    }

    static func validateLayers(_ state: [String: AyuBridgeValue]) throws {
        guard Set(state.keys) == ["layers"], let layers = state["layers"]?.array, (1...Self.maximumLayers).contains(layers.count),
              layers.allSatisfy({ $0.object?["style"]?.object != nil && $0.object?["id"]?.integer != nil }) else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid LayerDrawable state")
        }
    }

    /// The argument of the `setProgressDrawable` UI command. `ProgressBar` sets the level of the layer named
    /// `android.R.id.progress`, or of the whole drawable when no layer has that id; any other layer stays at level 0.
    static func progressLayers(_ value: AyuBridgeValue, resolve: (AyuBridgeValue) throws -> AyuBridgeAdapterSnapshot) throws -> AyuBridgeValue {
        guard value != .null else { throw AyuBridgeFailure.unsupported("ProgressBar.setProgressDrawable(null)") }
        let drawable = try resolve(value)
        var layers: [[String: AyuBridgeValue]]
        if drawable.className == Self.layerName {
            try Self.validateLayers(drawable.state)
            layers = (drawable.state["layers"]?.array ?? []).compactMap(\.object)
        } else {
            layers = [try Self.layer(drawable)]
        }
        let named = layers.contains { $0["id"]?.integer == Self.progressID }
        return .array(layers.map { layer in
            var layer = layer
            layer["follows"] = .bool(!named || layer["id"]?.integer == Self.progressID)
            layer["id"] = nil
            return .object(layer)
        })
    }

    /// `ClipDrawable.onDraw`: the part of `bounds` left at `level` (0...1) for the gravity and orientation.
    static func clipRect(bounds: CGRect, level: CGFloat, gravity: Int64, orientation: Int64) -> CGRect {
        let level = min(max(level, 0), 1)
        var width = bounds.width, height = bounds.height
        if orientation & Self.horizontal != 0 { width *= level }
        if orientation & Self.vertical != 0 { height *= level }
        // `Gravity.apply`: START and END are read as left and right; a filling axis is not cut.
        var rect = CGRect(x: bounds.minX, y: bounds.minY, width: width, height: height)
        switch gravity & 7 {
        case 5: rect.origin.x = bounds.maxX - width
        case 1: rect.origin.x = bounds.midX - width / 2
        case 7: rect.size.width = bounds.width
        default: break
        }
        switch gravity & 112 {
        case 80: rect.origin.y = bounds.maxY - height
        case 16: rect.origin.y = bounds.midY - height / 2
        case 112: rect.size.height = bounds.height
        default: break
        }
        return rect
    }
}

extension AyuBridgeJavaRuntime {
    static var layerDrawableAdapters: [AyuBridgeClassAdapter] { [clipDrawable, layerDrawable] }

    static var clipDrawable: AyuBridgeClassAdapter {
        AyuBridgeClassAdapter(name: AyuBridgeLayerDrawables.clipName,
            constants: ["HORIZONTAL": .integer(AyuBridgeLayerDrawables.horizontal), "VERTICAL": .integer(AyuBridgeLayerDrawables.vertical)],
            constructor: { args, context in
                guard args.count == 3, args[0] != .null, let gravity = args[1].integer, Int32(exactly: gravity) != nil,
                      let orientation = args[2].integer else { throw AyuBridgeFailure.unsupported("ClipDrawable constructor overload") }
                let inner = try context.snapshot(of: args[0])
                guard inner.className != AyuBridgeLayerDrawables.clipName else { throw AyuBridgeFailure.unsupported("a ClipDrawable of a ClipDrawable") }
                var state = try AyuBridgeLayerDrawables.layer(inner)
                state["gravity"] = .integer(gravity)
                state["orientation"] = .integer(orientation)
                try AyuBridgeLayerDrawables.validateClip(state)
                return state
            },
            validateState: { try AyuBridgeLayerDrawables.validateClip($0) })
    }

    static var layerDrawable: AyuBridgeClassAdapter {
        AyuBridgeClassAdapter(name: AyuBridgeLayerDrawables.layerName,
            constructor: { args, context in
                guard args.count == 1, let drawables = args[0].array, (1...AyuBridgeLayerDrawables.maximumLayers).contains(drawables.count) else {
                    throw AyuBridgeFailure.unsupported("LayerDrawable takes an array of 1 to \(AyuBridgeLayerDrawables.maximumLayers) drawables")
                }
                return ["layers": .array(try drawables.map { drawable in
                    guard drawable != .null else { throw AyuBridgeFailure.unsupported("a null drawable layer") }
                    var layer = try AyuBridgeLayerDrawables.layer(try context.snapshot(of: drawable))
                    layer["id"] = .integer(AyuBridgeLayerDrawables.noID)
                    return .object(layer)
                })]
            },
            methods: [
                "setId": { state, args, _ in
                    var layers = state["layers"]?.array ?? []
                    guard args.count == 2, let index = args[0].integer, let id = args[1].integer, Int32(exactly: id) != nil else {
                        throw AyuBridgeFailure("invalid_arguments", "setId takes a layer index and an id")
                    }
                    guard layers.indices.contains(Int(clamping: index)), var layer = layers[Int(index)].object else {
                        throw AyuBridgeFailure("invalid_arguments", "IndexOutOfBoundsException: layer \(index)")
                    }
                    layer["id"] = .integer(id)
                    layers[Int(index)] = .object(layer)
                    state["layers"] = .array(layers)
                    return .value(.null)
                },
                "getId": { state, args, _ in
                    let layers = state["layers"]?.array ?? []
                    guard args.count == 1, let index = args[0].integer, layers.indices.contains(Int(clamping: index)) else {
                        throw AyuBridgeFailure("invalid_arguments", "IndexOutOfBoundsException: layer")
                    }
                    return .value(layers[Int(index)].object?["id"] ?? .integer(AyuBridgeLayerDrawables.noID))
                },
                "getNumberOfLayers": { state, args, _ in
                    guard args.isEmpty else { throw AyuBridgeFailure("invalid_arguments", "getNumberOfLayers takes no arguments") }
                    return .value(.integer(Int64(state["layers"]?.array?.count ?? 0)))
                },
            ],
            validateState: { try AyuBridgeLayerDrawables.validateLayers($0) })
    }
}

/// The layers a `ProgressBar` draws instead of the system bar. Main-only.
@MainActor final class AyuBridgeProgressLayers {
    private struct Entry {
        let renderer: AyuBridgeDrawableRenderer
        let clip: (gravity: Int64, orientation: Int64)?
        let follows: Bool
        let mask: CALayer?
    }

    let root = CALayer()
    private var entries: [Entry] = []
    private(set) var level: CGFloat = 0

    init(_ layers: [AyuBridgeValue]) {
        for value in layers {
            guard let layer = value.object, var style = layer["style"]?.object else { continue }
            // The renderer draws what the plain view path does not; equal radii per corner make it draw this too.
            if style["corner_radii"] == nil {
                style["corner_radii"] = .array(Array(repeating: .number(max(0, style["corner_radius"]?.number ?? 0)), count: 8))
            }
            guard let parsed = AyuBridgeDrawableStyle(style: style) else { continue }
            let renderer = AyuBridgeDrawableRenderer(style: parsed)
            var clip: (gravity: Int64, orientation: Int64)?
            var mask: CALayer?
            if let gravity = layer["gravity"]?.integer, let orientation = layer["orientation"]?.integer {
                clip = (gravity, orientation)
                let cut = CALayer()
                cut.backgroundColor = UIColor.black.cgColor
                renderer.container.mask = cut
                mask = cut
            }
            self.entries.append(Entry(renderer: renderer, clip: clip, follows: layer["follows"]?.bool ?? true, mask: mask))
            self.root.addSublayer(renderer.container)
        }
    }

    /// The clip of each `ClipDrawable` layer in the bar's bounds, for tests and layout.
    func clipRects(in bounds: CGRect) -> [CGRect?] {
        self.entries.map { entry in
            entry.clip.map { AyuBridgeLayerDrawables.clipRect(bounds: bounds, level: entry.follows ? self.level : 0, gravity: $0.gravity, orientation: $0.orientation) }
        }
    }

    func layout(frame: CGRect, level: CGFloat) {
        self.level = min(max(level, 0), 1)
        let bounds = CGRect(origin: .zero, size: frame.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.root.frame = frame
        let clips = self.clipRects(in: bounds)
        for (index, entry) in self.entries.enumerated() {
            entry.renderer.layout(bounds: bounds)
            if let clip = clips[index] { entry.mask?.frame = clip }
        }
        CATransaction.commit()
    }
}

extension AyuBridgeViewMemberState {
    /// `ProgressBar.setProgressDrawable`: the layers replace the system bar's own track and fill.
    func setProgressLayers(_ layers: [AyuBridgeValue], view: AyuBridgeView) {
        guard let progress = view.progressBar else { return }
        self.progressLayers?.root.removeFromSuperlayer()
        let drawn = AyuBridgeProgressLayers(layers)
        self.progressLayers = drawn
        progress.alpha = 0
        view.layer.addSublayer(drawn.root)
        self.layoutProgressLayers(view)
    }

    func layoutProgressLayers(_ view: AyuBridgeView) {
        guard let drawn = self.progressLayers, let progress = view.progressBar else { return }
        // Android: `level = (int) (10000 * (progress - min) / (float) range)`.
        let maximum = view.progressMaximum
        let level = maximum > 0 && !self.indeterminate ? CGFloat(Int64(10_000 * Double(view.progressValue) / Double(maximum))) / 10_000 : 0
        drawn.layout(frame: progress.frame, level: level)
    }
}
