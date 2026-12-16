import Foundation
import UIKit
import ComponentFlow
import Display
import TelegramPresentationData

/// Immutable keyboard presentation. The account model and all mutations stay in the input node.
public struct AyuMediaFoldersKeyboardConfiguration: Equatable {
    public struct Tab: Equatable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct Bar: Equatable {
        public let tabs: [Tab]
        public let selectedId: String
        public let subtabs: [Tab]
        public let selectedSubtabId: String
        public let pageIndex: Int
        public let pageCount: Int
        public let isLoading: Bool
        public let status: String?

        public init(tabs: [Tab], selectedId: String, subtabs: [Tab] = [], selectedSubtabId: String = "items", pageIndex: Int = 0, pageCount: Int = 1, isLoading: Bool = false, status: String? = nil) {
            self.tabs = tabs
            self.selectedId = selectedId
            self.subtabs = subtabs
            self.selectedSubtabId = selectedSubtabId
            self.pageIndex = pageIndex
            self.pageCount = pageCount
            self.isLoading = isLoading
            self.status = status
        }

        var hasSubtabs: Bool { !self.subtabs.isEmpty || self.pageCount > 1 || self.status != nil }
        var height: CGFloat { AyuMediaFoldersBarView.height * (self.hasSubtabs ? 2.0 : 1.0) }
    }

    public let revision: UInt64
    public let generation: String
    public let bars: [String: Bar]
    public let collapseOnScroll: Bool
    public let backgroundColor: UIColor?
    public let textColor: UIColor?
    public let selectedBackgroundColor: UIColor?
    public let selectedTextColor: UIColor?
    public let glass: Bool
    public let glassTabs: Bool
    public let glassAlpha: CGFloat
    public let select: (String, String) -> Void
    public let manage: (String, String?, UIView, CGRect) -> Void

    public init(revision: UInt64, generation: String, bars: [String: Bar], collapseOnScroll: Bool, backgroundColor: UIColor?, textColor: UIColor?, selectedBackgroundColor: UIColor?, selectedTextColor: UIColor?, glass: Bool, glassTabs: Bool, glassAlpha: CGFloat, select: @escaping (String, String) -> Void, manage: @escaping (String, String?, UIView, CGRect) -> Void) {
        self.revision = revision
        self.generation = generation
        self.bars = bars
        self.collapseOnScroll = collapseOnScroll
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.selectedBackgroundColor = selectedBackgroundColor
        self.selectedTextColor = selectedTextColor
        self.glass = glass
        self.glassTabs = glassTabs
        self.glassAlpha = glassAlpha
        self.select = select
        self.manage = manage
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        return lhs.revision == rhs.revision && lhs.generation == rhs.generation && lhs.bars == rhs.bars && lhs.collapseOnScroll == rhs.collapseOnScroll && lhs.backgroundColor == rhs.backgroundColor && lhs.textColor == rhs.textColor && lhs.selectedBackgroundColor == rhs.selectedBackgroundColor && lhs.selectedTextColor == rhs.selectedTextColor && lhs.glass == rhs.glass && lhs.glassTabs == rhs.glassTabs && lhs.glassAlpha == rhs.glassAlpha
    }
}

/// The production folder row, also hosted directly by the simulator preview.
final class AyuMediaFoldersBarView: UIView {
    static let height: CGFloat = 44.0

    private let scrollView = UIScrollView()
    private let manageButton = UIButton(type: .system)
    private let backgroundView = UIView()
    private var blurView: UIVisualEffectView?
    private var blurIsDark: Bool?
    private var buttons: [String: UIButton] = [:]
    private var buttonWidths: [String: CGFloat] = [:]
    private var configuration: AyuMediaFoldersKeyboardConfiguration?
    private var contentId: String = ""
    private var selectedId: String?
    private var bar: AyuMediaFoldersKeyboardConfiguration.Bar?
    private var sideInsets: (left: CGFloat, right: CGFloat) = (0.0, 0.0)
    private var renderedIsDark: Bool?
    private var renderedBackground: UIColor?
    private var renderedForeground: UIColor?
    private let isSubtab: Bool
    private var visibleTabs: [AyuMediaFoldersKeyboardConfiguration.Tab] = []
    private var renderedReduceTransparency: Bool?

    init(frame: CGRect, isSubtab: Bool = false) {
        self.isSubtab = isSubtab
        super.init(frame: frame)
        self.clipsToBounds = true
        self.addSubview(self.backgroundView)
        self.scrollView.showsHorizontalScrollIndicator = false
        self.scrollView.alwaysBounceHorizontal = true
        self.scrollView.delaysContentTouches = false
        self.scrollView.contentInsetAdjustmentBehavior = .never
        self.addSubview(self.scrollView)
        self.manageButton.setImage(UIImage(systemName: "folder.badge.plus"), for: .normal)
        self.manageButton.accessibilityLabel = "Manage media folders"
        self.manageButton.addTarget(self, action: #selector(self.managePressed), for: .touchUpInside)
        self.addSubview(self.manageButton)
        self.manageButton.isHidden = isSubtab
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(configuration: AyuMediaFoldersKeyboardConfiguration, contentId: String, theme: PresentationTheme, sideInsets: (left: CGFloat, right: CGFloat)) {
        self.update(configuration: configuration, contentId: contentId, isDark: theme.overallDarkAppearance, background: theme.chat.inputMediaPanel.backgroundColor, foreground: theme.chat.inputPanel.panelControlAccentColor, sideInsets: sideInsets)
    }

    func update(configuration: AyuMediaFoldersKeyboardConfiguration, contentId: String, isDark: Bool, background: UIColor, foreground: UIColor, sideInsets: (left: CGFloat, right: CGFloat)) {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        if self.configuration == configuration, self.contentId == contentId, self.renderedIsDark == isDark, self.renderedBackground == background, self.renderedForeground == foreground, self.sideInsets == sideInsets, self.renderedReduceTransparency == reduceTransparency {
            return
        }
        let contentChanged = self.contentId != contentId
        self.renderedIsDark = isDark
        self.renderedBackground = background
        self.renderedForeground = foreground
        self.renderedReduceTransparency = reduceTransparency
        self.configuration = configuration
        self.contentId = contentId
        self.sideInsets = sideInsets
        let bar = configuration.bars[contentId]
        let selectedId = self.isSubtab ? bar?.selectedSubtabId : bar?.selectedId
        let selectionChanged = self.selectedId != selectedId || contentChanged
        self.selectedId = selectedId
        self.bar = bar
        var tabs = self.isSubtab ? bar?.subtabs ?? [] : bar?.tabs ?? []
        if self.isSubtab, let bar, bar.pageCount > 1 {
            if bar.pageIndex > 0 { tabs.append(.init(id: "page:previous", name: "Previous")) }
            tabs.append(.init(id: "page:label", name: "\(bar.pageIndex + 1) / \(bar.pageCount)"))
            if bar.pageIndex + 1 < bar.pageCount { tabs.append(.init(id: "page:next", name: "Next")) }
        }
        if self.isSubtab, let status = bar?.status { tabs.append(.init(id: "page:status", name: status)) }
        self.visibleTabs = tabs
        let fill = configuration.backgroundColor ?? background
        self.backgroundView.backgroundColor = fill.withAlphaComponent(configuration.glass && !reduceTransparency ? configuration.glassAlpha : 1.0)
        if configuration.glass && !reduceTransparency {
            let blurView: UIVisualEffectView
            if let current = self.blurView {
                blurView = current
            } else {
                blurView = UIVisualEffectView()
                blurView.isUserInteractionEnabled = false
                self.blurView = blurView
                self.insertSubview(blurView, at: 0)
            }
            let style: UIBlurEffect.Style = isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight
            if self.blurIsDark != isDark || blurView.effect == nil {
                blurView.effect = UIBlurEffect(style: style)
                self.blurIsDark = isDark
            }
        } else if let blurView = self.blurView {
            self.blurView = nil
            blurView.removeFromSuperview()
        }
        let validIds = Set(tabs.map(\.id))
        for id in Array(self.buttons.keys) where !validIds.contains(id) {
            self.buttons.removeValue(forKey: id)?.removeFromSuperview()
            self.buttonWidths.removeValue(forKey: id)
        }
        for tab in tabs {
            let button: UIButton
            if let current = self.buttons[tab.id] {
                button = current
            } else {
                button = UIButton(type: .system)
                button.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
                button.titleLabel?.numberOfLines = 1
                button.accessibilityIdentifier = tab.id
                button.addTarget(self, action: #selector(self.tabPressed(_:)), for: .touchUpInside)
                button.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(self.tabHeld(_:))))
                self.buttons[tab.id] = button
                self.scrollView.addSubview(button)
            }
            if button.currentTitle != tab.name {
                button.setTitle(tab.name, for: .normal)
                self.buttonWidths[tab.id] = max(44.0, ceil(button.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: Self.height)).width) + 24.0)
            }
            let selected = tab.id == selectedId
            button.isEnabled = tab.id != "page:label" && tab.id != "page:status"
            button.setTitleColor(selected ? (configuration.selectedTextColor ?? foreground) : (configuration.textColor ?? foreground), for: .normal)
            let selectionFill = configuration.selectedBackgroundColor ?? foreground.withAlphaComponent(0.12)
            button.backgroundColor = selected ? selectionFill.withMultipliedAlpha(configuration.glassTabs ? configuration.glassAlpha : 1.0) : .clear
            button.layer.cornerRadius = 12.0
            button.accessibilityTraits = selected ? [.button, .selected] : [.button]
            button.accessibilityHint = self.isSubtab ? (tab.id.hasPrefix("pack:") ? "Hold to edit pack" : nil) : "Hold to edit folder"
        }
        self.manageButton.tintColor = configuration.textColor ?? foreground
        self.layoutContents()
        if contentChanged {
            self.scrollView.setContentOffset(.zero, animated: false)
        }
        if selectionChanged, let id = self.selectedId, let button = self.buttons[id] {
            self.scrollView.scrollRectToVisible(button.frame.insetBy(dx: -8.0, dy: 0.0), animated: false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.layoutContents()
    }

    private func layoutContents() {
        self.backgroundView.frame = self.bounds
        self.blurView?.frame = self.bounds
        let left = max(0.0, self.sideInsets.left)
        let right = max(0.0, self.sideInsets.right)
        let manageWidth: CGFloat = self.isSubtab ? 0.0 : 44.0
        self.manageButton.frame = CGRect(x: max(left, self.bounds.width - right - manageWidth), y: 0.0, width: manageWidth, height: Self.height)
        self.scrollView.frame = CGRect(x: left, y: 0.0, width: max(0.0, self.bounds.width - left - right - manageWidth), height: Self.height)
        var x: CGFloat = 6.0
        for tab in self.visibleTabs {
            guard let button = self.buttons[tab.id] else { continue }
            let width = self.buttonWidths[tab.id] ?? 44.0
            button.frame = CGRect(x: x, y: 0.0, width: width, height: Self.height)
            x += width + 4.0
        }
        self.scrollView.contentSize = CGSize(width: x + 2.0, height: Self.height)
    }

    @objc private func tabPressed(_ sender: UIButton) {
        guard let id = sender.accessibilityIdentifier else { return }
        self.configuration?.select(self.contentId, self.isSubtab && !id.hasPrefix("page:") ? "sub:" + id : id)
    }

    @objc private func tabHeld(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let button = recognizer.view as? UIButton, let id = button.accessibilityIdentifier else { return }
        if self.isSubtab && !id.hasPrefix("pack:") { return }
        self.configuration?.manage(self.contentId, self.isSubtab ? "sub:" + id : id, button, button.bounds)
    }

    @objc private func managePressed() {
        self.configuration?.manage(self.contentId, nil, self.manageButton, self.manageButton.bounds)
    }

    #if targetEnvironment(simulator)
    var previewScrollView: UIScrollView { self.scrollView }
    func previewButton(_ id: String) -> UIButton? { self.buttons[id] }
    #endif
}

struct AyuMediaFoldersEmptyPanelComponent: Component {
    typealias EnvironmentType = EntityKeyboardTopContainerPanelEnvironment

    func makeView() -> UIView { UIView() }
    func update(view: UIView, availableSize: CGSize, state: EmptyComponentState, environment: Environment<EnvironmentType>, transition: ComponentTransition) -> CGSize {
        return CGSize(width: availableSize.width, height: 0.0)
    }
}

func ayuMediaFoldersVisibleFrames(totalHeight: CGFloat, folderFrame: CGRect, visibility: CGFloat) -> (clip: CGRect, content: CGRect) {
    let fraction = max(0.0, min(1.0, visibility))
    let top = folderFrame.minY - totalHeight / 2.0 * (1.0 - fraction)
    let visibleTop = max(0.0, top)
    let visibleBottom = min(totalHeight * fraction, top + folderFrame.height)
    let clip = CGRect(x: folderFrame.minX, y: visibleTop, width: folderFrame.width, height: max(0.0, visibleBottom - visibleTop))
    return (clip, CGRect(x: 0.0, y: top - visibleTop, width: folderFrame.width, height: folderFrame.height))
}
