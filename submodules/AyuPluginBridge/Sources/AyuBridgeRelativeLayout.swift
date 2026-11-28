import UIKit

/// Child placement of an `android.widget.RelativeLayout` whose children carry no rules
/// (`RelativeLayout.LayoutParams.addRule` is not modelled, so every child is one Android anchors to
/// the layout's top-left corner): each child stands at the top-left inside its margins, and the
/// layout's gravity then moves the block of all children as one, as `RelativeLayout.onMeasure` does.
enum AyuBridgeRelativeLayout {
    static let className = "android.widget.RelativeLayout"
    static let paramsClassName = "android.widget.RelativeLayout$LayoutParams"
    /// `RelativeLayout.LayoutParams` has no gravity field.
    static let paramsFields: Set<String> = ["width", "height", "leftMargin", "topMargin", "rightMargin", "bottomMargin"]

    struct Child {
        var size: CGSize
        var margins: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)
    }

    /// Frames in the layout's content box (inside its padding), in the order of `children`.
    static func place(_ children: [Child], container: CGSize, gravity: AyuBridgeViewGravity, rightToLeft: Bool) -> [CGRect] {
        var frames = children.map { CGRect(origin: CGPoint(x: $0.margins.left, y: $0.margins.top), size: $0.size) }
        guard !children.isEmpty else { return frames }
        // The block spans the children with their margins; it starts at the corner, where every child is anchored.
        let width = zip(children, frames).map { $1.maxX + $0.margins.right }.max() ?? 0
        let height = zip(children, frames).map { $1.maxY + $0.margins.bottom }.max() ?? 0
        let horizontal: CGFloat
        switch gravity.horizontal {
        case .center: horizontal = (container.width - width) / 2
        case .right: horizontal = container.width - width
        case .end: horizontal = rightToLeft ? 0 : container.width - width
        case .start: horizontal = rightToLeft ? container.width - width : 0
        case .left, .unspecified: horizontal = 0
        }
        let vertical: CGFloat
        switch gravity.vertical {
        case .center: vertical = (container.height - height) / 2
        case .bottom: vertical = container.height - height
        case .top, .unspecified: vertical = 0
        }
        // Android computes in whole pixels.
        let offset = CGPoint(x: horizontal.rounded(.down), y: vertical.rounded(.down))
        if offset != .zero { frames = frames.map { $0.offsetBy(dx: offset.x, dy: offset.y) } }
        return frames
    }
}
