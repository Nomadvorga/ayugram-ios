#if targetEnvironment(simulator)
import Foundation
import UIKit

private enum AyuMediaFoldersPreviewError: Error {
    case invalid(String)
}

@MainActor private final class AyuMediaFoldersPreviewView: UIView {
    let bar = AyuMediaFoldersBarView(frame: .zero)
    let clipView = UIView()
    let panelView = UIView()
    let caption = UILabel()
    let input = UILabel()
    let search = UILabel()
    let packs = UILabel()
    let media = UILabel()
    let bottom = UIStackView()
    var sceneWidth: CGFloat = 320.0
    var isDark = false
    var contentId = "emoji"
    var selected: [String: String] = [:]
    var visibility: CGFloat = 1.0
    var managed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addSubview(self.panelView)
        for label in [self.caption, self.input, self.search, self.media] {
            self.addSubview(label)
            label.font = UIFont.systemFont(ofSize: 16.0)
            label.textAlignment = .center
            label.layer.cornerRadius = 12.0
            label.clipsToBounds = true
        }
        self.caption.font = UIFont.systemFont(ofSize: 15.0, weight: .medium)
        self.input.text = "Message"
        self.search.text = "Search"
        self.media.numberOfLines = 0
        self.media.font = UIFont.systemFont(ofSize: 30.0)
        self.media.text = "😀   🥰   😎   🥳   🫶\n🌻   🌱   🌈   ☀️   🌙\n🎈   🎁   🎉   💙   ⭐️"
        self.packs.text = "◷     ♡     🐱     🌻     ⭐️"
        self.packs.textAlignment = .center
        self.panelView.addSubview(self.packs)
        self.clipView.clipsToBounds = true
        self.panelView.addSubview(self.clipView)
        self.clipView.addSubview(self.bar)
        self.bottom.axis = .horizontal
        self.bottom.distribution = .fillEqually
        for (id, title) in [("gifs", "GIFs"), ("stickers", "Stickers"), ("emoji", "Emoji")] {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.accessibilityIdentifier = id
            button.addTarget(self, action: #selector(self.switchContent(_:)), for: .touchUpInside)
            self.bottom.addArrangedSubview(button)
        }
        self.addSubview(self.bottom)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render() {
        self.overrideUserInterfaceStyle = self.isDark ? .dark : .light
        let background = self.isDark ? UIColor(white: 0.10, alpha: 1.0) : UIColor(white: 0.94, alpha: 1.0)
        let foreground = self.isDark ? UIColor.white : UIColor.black
        self.backgroundColor = background
        self.panelView.backgroundColor = background
        self.caption.text = "Media folders · \(Int(self.sceneWidth)) pt · \(self.isDark ? "Dark" : "Light")"
        for label in [self.caption, self.input, self.search, self.packs] { label.textColor = foreground }
        self.input.backgroundColor = foreground.withAlphaComponent(0.08)
        self.search.backgroundColor = foreground.withAlphaComponent(0.08)
        let longName = "A very long folder name that stays on one line — любимое 🫶"
        var bars: [String: AyuMediaFoldersKeyboardConfiguration.Bar] = [:]
        for (id, title) in [("gifs", "All GIFs"), ("stickers", "All Stickers"), ("emoji", "All Emoji")] {
            bars[id] = .init(tabs: [.init(id: "all", name: title), .init(id: "work", name: "Work"), .init(id: "long", name: longName), .init(id: "friends", name: "Friends")], selectedId: self.selected[id] ?? "all")
        }
        let configuration = AyuMediaFoldersKeyboardConfiguration(revision: 1, generation: "simulator-preview", bars: bars, collapseOnScroll: true, backgroundColor: nil, textColor: nil, selectedBackgroundColor: nil, selectedTextColor: nil, glass: true, glassTabs: true, glassAlpha: 0.75, select: { [weak self] contentId, id in
            guard let self else { return }
            self.selected[contentId] = id
            self.render()
        }, manage: { [weak self] _, _, _, _ in
            self?.managed = true
        })
        self.layoutIfNeeded()
        self.bar.update(configuration: configuration, contentId: self.contentId, isDark: self.isDark, background: background, foreground: self.tintColor, sideInsets: (left: 12.0, right: 20.0))
        self.setNeedsLayout()
        self.layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(self.bounds.width, self.sceneWidth)
        let x = floor((self.bounds.width - width) / 2.0)
        let panelY = max(150.0, self.bounds.height - 310.0)
        self.caption.frame = CGRect(x: x + 12.0, y: max(44.0, self.safeAreaInsets.top + 8.0), width: width - 24.0, height: 44.0)
        self.input.frame = CGRect(x: x + 12.0, y: panelY - 104.0, width: width - 24.0, height: 44.0)
        self.search.frame = CGRect(x: x + 12.0, y: panelY - 54.0, width: width - 24.0, height: 44.0)
        self.panelView.frame = CGRect(x: x, y: panelY, width: width, height: 78.0)
        self.media.frame = CGRect(x: x + 12.0, y: panelY + 82.0, width: width - 24.0, height: 150.0)
        self.bottom.frame = CGRect(x: x + 12.0, y: min(self.bounds.height - self.safeAreaInsets.bottom - 44.0, panelY + 238.0), width: width - 24.0, height: 44.0)
        self.applyVisibility()
    }

    func applyVisibility() {
        let frames = ayuMediaFoldersVisibleFrames(totalHeight: 78.0, folderFrame: CGRect(x: 0.0, y: 34.0, width: self.panelView.bounds.width, height: 44.0), visibility: self.visibility)
        self.clipView.frame = frames.clip
        self.bar.frame = frames.content
        self.bar.alpha = self.visibility
        self.clipView.isUserInteractionEnabled = self.visibility > 0.99
        self.packs.frame = CGRect(x: 0.0, y: -39.0 * (1.0 - self.visibility), width: self.panelView.bounds.width, height: 34.0)
        self.packs.alpha = self.visibility
    }

    @objc private func switchContent(_ sender: UIButton) {
        guard let id = sender.accessibilityIdentifier else { return }
        self.contentId = id
        self.render()
    }
}

@MainActor private func ayuAnimateMediaFoldersPreview(_ animations: @escaping () -> Void) async {
    await withCheckedContinuation { continuation in
        UIView.animate(withDuration: 0.2, delay: 0.12, options: [.curveEaseInOut, .beginFromCurrentState], animations: animations, completion: { _ in continuation.resume() })
    }
}

/// Hosts the production folder row without an account, network requests, or persistent state changes.
/// The input, search, and bottom controls are stationary recording markers. This preview verifies
/// the row's layout and hit testing; a chat recording still verifies the native pager integration.
@MainActor public func ayuMediaFoldersBarPreview(_ window: UIWindow) async throws -> Bool {
    let host = AyuMediaFoldersPreviewView(frame: window.bounds)
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(host)
    defer { host.removeFromSuperview() }
    for width in [CGFloat(320.0), window.bounds.width] {
        for dark in [false, true] {
            host.sceneWidth = width
            host.isDark = dark
            host.visibility = 1.0
            for contentId in ["gifs", "stickers", "emoji"] {
                try Task.checkCancellation()
                host.contentId = contentId
                host.render()
                let stationary = [host.input.frame, host.search.frame, host.bottom.frame]
                guard let first = host.bar.previewButton("all"), let long = host.bar.previewButton("long"), first.bounds.height >= 44.0, long.bounds.height >= 44.0, long.bounds.width > 320.0, host.bar.previewScrollView.contentSize.width > host.bar.previewScrollView.bounds.width else {
                    throw AyuMediaFoldersPreviewError.invalid("Folder targets or horizontal overflow")
                }
                await ayuAnimateMediaFoldersPreview {
                    host.bar.previewScrollView.contentOffset = CGPoint(x: max(0.0, long.frame.midX - host.bar.previewScrollView.bounds.width / 2.0), y: 0.0)
                }
                long.sendActions(for: .touchUpInside)
                guard host.selected[contentId] == "long", long.accessibilityTraits.contains(.selected) else {
                    throw AyuMediaFoldersPreviewError.invalid("Folder selection")
                }
                await ayuAnimateMediaFoldersPreview {
                    host.visibility = 0.0
                    host.applyVisibility()
                }
                guard host.clipView.frame.height == 0.0, host.clipView.hitTest(.zero, with: nil) == nil else {
                    throw AyuMediaFoldersPreviewError.invalid("Collapsed row intercepts touches")
                }
                await ayuAnimateMediaFoldersPreview {
                    host.visibility = 1.0
                    host.applyVisibility()
                }
                let visibleButton = long.convert(long.bounds, to: host.bar).intersection(host.bar.bounds)
                guard host.clipView.frame.height == 44.0, !visibleButton.isEmpty, host.bar.hitTest(CGPoint(x: visibleButton.midX, y: visibleButton.midY), with: nil) != nil, stationary == [host.input.frame, host.search.frame, host.bottom.frame] else {
                    throw AyuMediaFoldersPreviewError.invalid("Restored row layout or stationary controls")
                }
                first.sendActions(for: .touchUpInside)
                guard host.selected[contentId] == "all" else { throw AyuMediaFoldersPreviewError.invalid("All folder restore") }
            }
        }
    }
    return true
}
#endif
