import UIKit
import ChatListHeaderComponent

struct AyuPillHeaderLayout {
    let hideTitle: Bool
    let expandedOnly: Bool
    let alignRight: Bool
    let left: CGFloat
    let right: CGFloat
    let top: CGFloat

    func frame(row: CGRect, band: CGRect, expanded: Bool, title: CGRect, occupied: [CGRect]) -> CGRect? {
        guard !self.expandedOnly || expanded, row.height >= 28 else { return nil }
        let y = max(row.minY, min(row.maxY - 28, floor(row.midY - 14 + self.top)))
        let available = row.intersection(band)
        guard !available.isNull, available.width >= 72, y >= available.minY, y + 28 <= available.maxY else { return nil }
        var spans = [available.minX ... available.maxX]
        let obstacles = self.hideTitle ? occupied : occupied + [title]
        for rect in obstacles where !rect.isEmpty && rect.minY < y + 28 && rect.maxY > y {
            let x1 = rect.minX - 8
            let x2 = rect.maxX + 8
            spans = spans.flatMap { span -> [ClosedRange<CGFloat>] in
                guard x1 < span.upperBound, x2 > span.lowerBound else { return [span] }
                var result: [ClosedRange<CGFloat>] = []
                if x1 - span.lowerBound >= 72 { result.append(span.lowerBound ... x1) }
                if span.upperBound - x2 >= 72 { result.append(x2 ... span.upperBound) }
                return result
            }
        }
        let ordered = self.alignRight ? Array(spans.reversed()) : spans
        for span in ordered {
            let width = min(132, floor(span.upperBound - span.lowerBound))
            guard width >= 72 else { continue }
            let desired = self.alignRight ? row.maxX - self.right - width : row.minX + self.left
            let x = max(span.lowerBound, min(span.upperBound - width, desired))
            return CGRect(x: x, y: y, width: width, height: 28)
        }
        return nil
    }
}

#if targetEnvironment(simulator)
extension AyuPillHeaderLayout {
    static func behaviorProbe() -> Bool {
        let row = CGRect(x: 0, y: 20, width: 390, height: 44)
        let band = row.insetBy(dx: 60, dy: 0)
        let title = row.insetBy(dx: 161, dy: 10)
        let lock = CGRect(x: 125, y: 20, width: 36, height: 44)
        let keep = Self(hideTitle: false, expandedOnly: false, alignRight: false, left: 0, right: 0, top: -8)
        let hide = Self(hideTitle: true, expandedOnly: true, alignRight: true, left: 0, right: 80, top: 8)
        return keep.frame(row: row, band: band, expanded: false, title: title, occupied: []) == CGRect(x: 60, y: 20, width: 93, height: 28)
            && keep.frame(row: row, band: band, expanded: true, title: title, occupied: [lock]) == CGRect(x: 237, y: 20, width: 93, height: 28)
            && hide.frame(row: row, band: band, expanded: true, title: title, occupied: [lock]) == CGRect(x: 178, y: 36, width: 132, height: 28)
            && hide.frame(row: row, band: band, expanded: false, title: title, occupied: []) == nil
            && hide.frame(row: row, band: band, expanded: true, title: title, occupied: [row]) == nil
    }
}

@MainActor public func ayuPillHeaderPreview(_ window: UIWindow) async throws -> Bool {
    let page = UIViewController()
    window.rootViewController = page
    page.view.backgroundColor = .systemGroupedBackground
    window.layoutIfNeeded()
    for width in [CGFloat(320), window.bounds.width] {
        let bar = ChatListNavigationBar.View(frame: CGRect(x: floor((window.bounds.width - width) / 2), y: window.safeAreaInsets.top + 32, width: width, height: 44))
        page.view.addSubview(bar)
        defer { bar.removeFromSuperview() }
        bar.ayuPrepareWidgetPreview()
        let host = bar.ayuWidgetHost
        host.backgroundColor = .secondarySystemGroupedBackground
        let stories = UIControl(frame: host.bounds)
        host.addSubview(stories)
        let title = UILabel(frame: host.bounds.insetBy(dx: (width - 80) / 2, dy: 0))
        title.text = "Чаты"
        title.textAlignment = .center
        title.font = .boldSystemFont(ofSize: 17)
        host.addSubview(title)
        let buttons = [UIButton(type: .system), UIButton(type: .system)]
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: i == 0 ? 8 : width - 52, y: 0, width: 44, height: 44)
            button.setImage(UIImage(systemName: i == 0 ? "ellipsis.circle" : "square.and.pencil"), for: .normal)
            host.addSubview(button)
        }
        let pill = UIButton(type: .system)
        pill.setTitle("12:34", for: .normal)
        pill.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
        pill.layer.cornerRadius = 14
        host.addSubview(pill)
        var previous: CGRect?
        for step in 0 ... 2 {
            let settings = AyuPillHeaderLayout(hideTitle: true, expandedOnly: true, alignRight: step == 1, left: 16, right: 16, top: 1)
            let frame = settings.frame(row: host.bounds, band: host.bounds.insetBy(dx: 60, dy: 0), expanded: step < 2, title: title.frame, occupied: buttons.map(\.frame))
            pill.isHidden = frame == nil
            title.isHidden = frame != nil && settings.hideTitle
            if let frame { pill.frame = frame }
            try await Task.sleep(nanoseconds: 400_000_000)
            for button in buttons where bar.hitTest(button.center, with: nil) !== button { return false }
            if step == 2 {
                guard !title.isHidden, pill.isHidden, bar.hitTest(title.center, with: nil) === stories else { return false }
            } else {
                guard let frame, title.isHidden, bar.hitTest(pill.center, with: nil) === pill else { return false }
                if let previous, frame.minX <= previous.minX { return false }
                previous = frame
            }
        }
    }
    return true
}
#endif
