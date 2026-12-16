#if targetEnvironment(simulator)
import Foundation
import UIKit
import ComponentFlow
import PagerComponent
import TelegramPresentationData

enum AyuMediaFoldersLayoutError: Error, CustomStringConvertible {
    case invariant(String)

    var description: String {
        switch self {
        case let .invariant(message): return message
        }
    }
}

private func ayuLayoutDescendants<T: UIView>(_ root: UIView, _ type: T.Type) -> [T] {
    return (root as? T).map { [$0] } ?? root.subviews.flatMap { ayuLayoutDescendants($0, type) }
}

/// A measuring child, not an emoji/sticker/GIF implementation. Insets, scroll callbacks and
/// background exclusion heights come from PagerComponent; no visibility fraction is injected.
private struct AyuMediaFoldersLayoutContent: Component {
    typealias EnvironmentType = (Empty, PagerComponentChildEnvironment)
    let id: String

    final class View: UIView, PagerContentViewWithBackground {
        let viewport = UIView()
        let items = UILabel()
        let exclusionEdge = UIView()
        var pagerEnvironment: PagerComponentChildEnvironment?
        var offset: CGFloat = 0.0
        var exclusionHeight: CGFloat = 0.0
        private var size = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            self.viewport.clipsToBounds = true
            self.viewport.backgroundColor = UIColor.systemTeal.withAlphaComponent(0.08)
            self.addSubview(self.viewport)
            self.items.numberOfLines = 0
            self.items.font = .monospacedSystemFont(ofSize: 16.0, weight: .medium)
            self.items.textColor = .label
            self.viewport.addSubview(self.items)
            self.exclusionEdge.backgroundColor = .systemOrange
            self.exclusionEdge.isUserInteractionEnabled = false
            self.addSubview(self.exclusionEdge)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func layout(transition: ComponentTransition) {
            let insets = self.pagerEnvironment?.containerInsets ?? .zero
            transition.setFrame(view: self.viewport, frame: CGRect(x: 0.0, y: self.exclusionHeight, width: self.size.width, height: max(0.0, self.size.height - self.exclusionHeight)))
            transition.setFrame(view: self.exclusionEdge, frame: CGRect(x: 0.0, y: self.exclusionHeight, width: self.size.width, height: 1.0))
            transition.setFrame(view: self.items, frame: CGRect(x: insets.left + 8.0, y: insets.top - self.offset - self.exclusionHeight, width: max(0.0, self.size.width - insets.left - insets.right - 16.0), height: 900.0))
        }

        func scroll(to offset: CGFloat, transition: ComponentTransition = .immediate) {
            let delta = offset - self.offset
            self.offset = offset
            self.layout(transition: transition)
            self.pagerEnvironment?.onChildScrollingUpdate(.init(relativeOffset: delta, absoluteOffsetToTopEdge: offset, absoluteOffsetToBottomEdge: 1000.0, isReset: false, isInteracting: true, transition: transition))
        }

        func pagerUpdateBackground(backgroundFrame: CGRect, topPanelHeight: CGFloat, bottomPanelHeight: CGFloat, externalTintMaskContainer: UIView?, transition: ComponentTransition) {
            self.exclusionHeight = topPanelHeight
            self.layout(transition: transition)
        }

        func update(id: String, size: CGSize, environment: PagerComponentChildEnvironment, transition: ComponentTransition) {
            self.size = size
            self.pagerEnvironment = environment
            self.accessibilityIdentifier = "layout-content-" + id
            self.items.text = "Synthetic \(id) content\n01     02     03     04\n05     06     07     08\n09     10     11     12\n13     14     15     16\n17     18     19     20"
            environment.scrollToTop.connect { [weak self] _ in self?.scroll(to: 0.0) }
            self.layout(transition: transition)
        }
    }

    func makeView() -> View { View(frame: .zero) }

    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<EnvironmentType>, transition: ComponentTransition) -> CGSize {
        view.update(id: self.id, size: availableSize, environment: environment[PagerComponentChildEnvironment.self].value, transition: transition)
        return availableSize
    }
}

struct AyuMediaFoldersLayoutSample: Codable {
    let phase: String
    let uptime: Double
    let kind: String
    let width: CGFloat
    let dark: Bool
    let rowHeight: CGFloat
    let external: Bool
    let searching: Bool
    let collapseOnScroll: Bool
    let visibility: CGFloat
    let reservedTopInset: CGFloat
    let panelStateHeight: CGFloat
    let visiblePanelHeight: CGFloat
    let panelHostFrame: CGRect
    let contentExclusionHeight: CGFloat
    let contentStartY: CGFloat
    let scrollOffset: CGFloat
    let nativeTranslationY: CGFloat?
    let rowTranslationY: CGFloat?
    let clipFrame: CGRect?
    let presentationPanelHostFrame: CGRect
    let presentationContentExclusionHeight: CGFloat
    let presentationNativeTranslationY: CGFloat?
    let presentationRowTranslationY: CGFloat?
    let rowHit: Bool
    let stationaryMarkers: [CGRect]
    let bottomFrame: CGRect
}

/// Hosts the production pager, top container, native pack panel, folder rows and bottom panel.
/// Input/search and media are explicitly synthetic measuring surfaces. In particular this does
/// not construct ChatEntityKeyboardInputNode, AccountContext or EntitySearchContentComponent.
@MainActor final class AyuMediaFoldersKeyboardLayoutHarness: UIView {
    private let pagerHost = ComponentHostView<Empty>()
    private let externalTop = PagerExternalTopPanelContainer()
    private let input = UILabel()
    private let search = UILabel()
    private let caption = UILabel()
    private let activeItems = ["emoji", "stickers", "gifs"].reduce(into: [String: ActionSlot<(AnyHashable, AnyHashable?, ComponentTransition)>]()) { $0[$1] = ActionSlot() }
    var sceneWidth: CGFloat = 320.0
    var rowHeight: CGFloat = 44.0
    var hasExternalContainer = true
    var collapseOnScroll = true
    var searching = false
    var dark = false
    var selected: [String: String] = [:]
    private(set) var phase = "initial"
    private var panelState = PagerComponentPanelState(topPanelHeight: 0.0, scrollingPanelOffsetToTopEdge: 0.0)

    private var pager: PagerComponent<Empty, EntityKeyboardTopContainerPanelEnvironment>.View? {
        return self.pagerHost.componentView as? PagerComponent<Empty, EntityKeyboardTopContainerPanelEnvironment>.View
    }

    private var kind: String { self.pager?.centralId?.base as? String ?? "emoji" }

    private var content: AyuMediaFoldersLayoutContent.View? {
        return ayuLayoutDescendants(self.pagerHost, AyuMediaFoldersLayoutContent.View.self).first { $0.accessibilityIdentifier == "layout-content-" + self.kind }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addSubview(self.pagerHost)
        self.addSubview(self.externalTop)
        self.externalTop.clipsToBounds = false
        for (label, text) in [(self.input, "Input marker · synthetic"), (self.search, "Search marker · synthetic"), (self.caption, "")] {
            label.text = text
            label.textColor = .label
            label.font = .monospacedSystemFont(ofSize: 12.0, weight: .medium)
            label.numberOfLines = 0
            label.backgroundColor = .secondarySystemBackground
            label.isUserInteractionEnabled = true
            self.addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(phase: String, transition: ComponentTransition = .immediate) {
        self.phase = phase
        self.overrideUserInterfaceStyle = self.dark ? .dark : .light
        self.backgroundColor = .systemBackground
        let width = min(self.sceneWidth, self.bounds.width)
        let x = floor((self.bounds.width - width) / 2.0)
        let y = max(210.0, self.bounds.height - self.safeAreaInsets.bottom - 340.0)
        self.caption.frame = CGRect(x: x + 8.0, y: max(48.0, self.safeAreaInsets.top), width: width - 16.0, height: 70.0)
        self.caption.text = "SYNTHETIC · production pager/layout\n\(phase) · \(self.kind) · \(Int(self.rowHeight)) pt\nInput/search/content are measuring markers"
        self.input.frame = CGRect(x: x + 8.0, y: y - 92.0, width: width - 16.0, height: 40.0)
        self.search.frame = CGRect(x: x + 8.0, y: y - 48.0, width: width - 16.0, height: 40.0)
        self.pagerHost.frame = CGRect(x: x, y: y, width: width, height: 300.0)
        self.externalTop.frame = CGRect(x: x, y: y, width: width, height: 0.0)
        let theme = self.dark ? defaultDarkPresentationTheme : defaultPresentationTheme
        let insets = UIEdgeInsets(top: 0.0, left: 12.0, bottom: 0.0, right: width >= 466.0 ? 84.0 : 12.0)
        let bars: [String: AyuMediaFoldersKeyboardConfiguration.Bar] = self.rowHeight == 0.0 ? [:] : Dictionary(uniqueKeysWithValues: ["emoji", "stickers", "gifs"].map { id in
            (id, .init(tabs: [.init(id: "all", name: "All"), .init(id: "work", name: "Work"), .init(id: "long", name: "A long folder name · любимое 🫶")], selectedId: self.selected[id] ?? "work", subtabs: self.rowHeight == 88.0 ? [.init(id: "items", name: "Individual items"), .init(id: "pack:1", name: "Pack alias")] : []))
        })
        let configuration = AyuMediaFoldersKeyboardConfiguration(revision: 1, generation: "synthetic-layout", bars: bars, collapseOnScroll: self.collapseOnScroll, backgroundColor: nil, textColor: nil, selectedBackgroundColor: nil, selectedTextColor: nil, glass: true, glassTabs: true, glassAlpha: 0.75, select: { [weak self] kind, id in
            self?.selected[kind] = id
            self?.render(phase: "folder selection")
        }, manage: { _, _, _, _ in })
        var topPanels: [AnyComponentWithIdentity<EntityKeyboardTopContainerPanelEnvironment>] = []
        for id in ["emoji", "stickers"] {
            let items: [EntityKeyboardTopPanelComponent.Item] = [("recent", EntityKeyboardIconTopPanelComponent.Icon.recent), ("saved", .saved), ("liked", .liked)].map { name, icon in
                return .init(id: name, isReorderable: false, content: AnyComponent(EntityKeyboardIconTopPanelComponent(icon: icon, theme: theme, useAccentColor: false, customTintColor: nil, title: name, pressed: {})))
            }
            topPanels.append(.init(id: id, component: AnyComponent(EntityKeyboardTopPanelComponent(id: id, theme: theme, customTintColor: nil, items: items, containerSideInset: 12.0, activeContentItemIdUpdated: self.activeItems[id]!, reorderItems: { _ in }))))
        }
        topPanels.append(.init(id: "gifs", component: AnyComponent(AyuMediaFoldersEmptyPanelComponent())))
        let component = PagerComponent<Empty, EntityKeyboardTopContainerPanelEnvironment>(
            isContentInFocus: !self.searching,
            contentInsets: insets,
            contents: ["emoji", "stickers", "gifs"].map { .init(id: $0, component: AnyComponent(AyuMediaFoldersLayoutContent(id: $0))) },
            contentTopPanels: topPanels,
            contentIcons: ["emoji", "stickers", "gifs"].map { .init(id: $0, imageName: "", title: $0) },
            contentAccessoryLeftButtons: [], contentAccessoryRightButtons: [], defaultId: "emoji", contentBackground: nil,
            topPanel: AnyComponent(EntityKeyboardTopContainerPanelComponent.keyboardPanel(theme: theme, overflowHeight: 0.0, hasExternalContainer: self.hasExternalContainer, displayBackground: .opaque, containerInsets: insets, mediaFolders: configuration)),
            externalTopPanelContainer: self.hasExternalContainer ? self.externalTop : nil,
            bottomPanel: AnyComponent(EntityKeyboardBottomPanelComponent(theme: theme, containerInsets: insets, deleteBackwards: {})),
            externalBottomPanelContainer: nil, externalTintMaskContainer: nil,
            panelStateUpdated: { [weak self] state, _ in self?.panelState = state },
            isTopPanelExpandedUpdated: { _, _ in }, isTopPanelHiddenUpdated: { _, _ in }, contentIdUpdated: { _ in },
            panelHideBehavior: entityKeyboardPanelHideBehavior(isSearching: self.searching, hidePanels: false, isExpanded: false, alwaysShowsTopPanel: false, mediaFolders: configuration),
            clipContentToTopPanel: true, isExpanded: false
        )
        let _ = self.pagerHost.update(transition: transition, component: AnyComponent(component), environment: {}, forceUpdate: true, containerSize: self.pagerHost.bounds.size)
        self.layoutIfNeeded()
    }

    func switchKind(_ kind: String, animated: Bool = false) throws {
        guard let pager = self.pager else { throw AyuMediaFoldersLayoutError.invariant("Missing production pager") }
        self.render(phase: "kind switch: " + kind)
        pager.navigateToContentId(kind)
        if !animated { self.render(phase: "kind switch: " + kind) }
        guard self.kind == kind else { throw AyuMediaFoldersLayoutError.invariant("Pager did not navigate to " + kind) }
    }

    func scroll(visibility: CGFloat) throws {
        guard let content = self.content else { throw AyuMediaFoldersLayoutError.invariant("Missing measuring child") }
        content.scroll(to: max(0.0, (content.pagerEnvironment?.containerInsets.top ?? 0.0) * (1.0 - visibility)))
    }

    func beginPhase(_ phase: String) {
        self.phase = phase
        self.caption.text = "SYNTHETIC · production pager/layout\n\(phase) · \(self.kind) · \(Int(self.rowHeight)) pt\nInput/search/content are measuring markers"
    }

    func reveal() {
        self.pager?.revealHiddenPanels()
    }

    func tapFolder(_ id: String) throws {
        guard let panel = self.pager?.topPanelComponentView,
              let row = ayuLayoutDescendants(panel, AyuMediaFoldersBarView.self).first,
              let button = row.previewButton(id) else { throw AyuMediaFoldersLayoutError.invariant("Folder button missing") }
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self)
        guard let hit = self.hitTest(point, with: nil), hit === button || hit.isDescendant(of: button) else {
            throw AyuMediaFoldersLayoutError.invariant("Expanded folder button not reachable through root hit testing")
        }
        button.sendActions(for: .touchUpInside)
        guard self.selected[self.kind] == id else { throw AyuMediaFoldersLayoutError.invariant("Production folder selection callback missing") }
    }

    func sample() throws -> AyuMediaFoldersLayoutSample {
        guard let pager = self.pager, let panel = pager.topPanelComponentView as? EntityKeyboardTopContainerPanelComponent.View, let panelHost = panel.superview, let content = self.content, let environment = content.pagerEnvironment,
              let bottom = ayuLayoutDescendants(pager, EntityKeyboardBottomPanelComponent.View.self).first else {
            throw AyuMediaFoldersLayoutError.invariant("Production layout hierarchy missing")
        }
        let rows = ayuLayoutDescendants(panel, AyuMediaFoldersBarView.self)
        let row = rows.first
        let clip = row?.superview?.superview
        let native = ayuLayoutDescendants(panel, EntityKeyboardTopPanelComponent.View.self).first { $0.matches(tag: EntityKeyboardTopPanelComponent.Tag(id: self.kind)) }
        let total = environment.containerInsets.top
        let visibleHeight = self.hasExternalContainer ? panelHost.frame.height : max(0.0, total + panelHost.frame.minY)
        let visibility = total == 0.0 ? (self.searching ? 0.0 : 1.0) : visibleHeight / total
        var rowHit = false
        // Route through the root AND production container, including points in the former row
        // region. Checking a disabled clip in isolation cannot catch an ancestor's hit override.
        for candidate in rows {
            for button in ayuLayoutDescendants(candidate, UIButton.self) {
                let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self)
                for hit in [self.hitTest(point, with: nil), panel.hitTest(self.convert(point, to: panel), with: nil)] {
                    if let hit, hit === candidate || hit.isDescendant(of: candidate) { rowHit = true }
                }
            }
        }
        // Also probe the old reserved band and the current clip, even when no button's centre
        // lies there. Hit testing must reject the entire hidden row, not just one target.
        for x in stride(from: CGFloat(4.0), to: self.pagerHost.bounds.width, by: 32.0) {
            for y in [-1.0, 0.0, total / 4.0, total / 2.0, total * 0.75, total - 1.0, total + 1.0] {
                let point = CGPoint(x: x, y: y)
                for hit in [self.hitTest(panel.convert(point, to: self), with: nil), panel.hitTest(point, with: nil)] {
                    if let hit, rows.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) { rowHit = true }
                }
            }
        }
        let nativeTranslation = native?.superview?.layer.sublayerTransform.m42
        let rowTranslation = row.map { $0.convert(CGPoint.zero, to: panel).y - (total - self.rowHeight) }
        let drawnClip = clip.map { ($0.layer.presentation() ?? $0.layer).frame }
        let drawnRowContent = (row?.superview).map { ($0.layer.presentation() ?? $0.layer).frame }
        let drawnNative = (native?.superview).map { ($0.layer.presentation() ?? $0.layer).sublayerTransform.m42 }
        let drawnRow = drawnClip.flatMap { clip in drawnRowContent.map { clip.minY + $0.minY - (total - self.rowHeight) } }
        return AyuMediaFoldersLayoutSample(phase: self.phase, uptime: ProcessInfo.processInfo.systemUptime, kind: self.kind, width: self.pagerHost.bounds.width, dark: self.dark, rowHeight: self.rowHeight, external: self.hasExternalContainer, searching: self.searching, collapseOnScroll: self.collapseOnScroll, visibility: visibility,
            reservedTopInset: total, panelStateHeight: self.panelState.topPanelHeight, visiblePanelHeight: visibleHeight, panelHostFrame: panelHost.frame, contentExclusionHeight: content.exclusionHeight,
            contentStartY: content.items.convert(CGPoint.zero, to: content).y, scrollOffset: content.offset, nativeTranslationY: nativeTranslation, rowTranslationY: rowTranslation, clipFrame: clip?.frame,
            presentationPanelHostFrame: (panelHost.layer.presentation() ?? panelHost.layer).frame,
            presentationContentExclusionHeight: (content.viewport.layer.presentation() ?? content.viewport.layer).frame.minY,
            presentationNativeTranslationY: drawnNative, presentationRowTranslationY: drawnRow, rowHit: rowHit,
            stationaryMarkers: [self.input.frame, self.search.frame, self.pagerHost.frame], bottomFrame: bottom.convert(bottom.bounds, to: self))
    }

    func validate(_ sample: AyuMediaFoldersLayoutSample, expectedVisibility: CGFloat) throws {
        func equal(_ lhs: CGFloat, _ rhs: CGFloat, _ message: String) throws {
            guard abs(lhs - rhs) < 0.01 else { throw AyuMediaFoldersLayoutError.invariant("\(sample.phase)/\(sample.kind): \(message): \(lhs) != \(rhs)") }
        }
        let nativeHeight: CGFloat = sample.kind == "gifs" ? 0.0 : (sample.external ? 34.0 : 48.0)
        let gifInset: CGFloat = sample.kind == "gifs" && !sample.external && sample.rowHeight > 0.0 ? 8.0 : 0.0
        try equal(sample.reservedTopInset, nativeHeight + gifInset + sample.rowHeight, "full child inset / row reservation")
        try equal(sample.visiblePanelHeight, sample.reservedTopInset * expectedVisibility, "visible reservation / visibility")
        // Pager .hide overrides the external host and visibility slot after computing its raw
        // panelStateHeight. EntityKeyboard suppresses that raw extension callback during search.
        // Preserve this distinction: the synthetic search marker is not its account-backed overlay.
        try equal(sample.panelStateHeight, sample.reservedTopInset * (sample.searching ? 1.0 : expectedVisibility), "raw pager panel state")
        try equal(sample.contentExclusionHeight, sample.panelStateHeight, "content exclusion / pager reservation")
        try equal(sample.contentStartY, sample.reservedTopInset - sample.scrollOffset, "content inset / scroll shift")
        if let pagerFrame = sample.stationaryMarkers.last {
            try equal(sample.bottomFrame.minY, pagerFrame.maxY - sample.bottomFrame.height * expectedVisibility, "native bottom tab policy / no folder displacement")
        }
        if sample.external {
            try equal(sample.panelHostFrame.height, sample.visiblePanelHeight, "external host / visible reservation")
        } else {
            try equal(sample.panelHostFrame.minY, -sample.reservedTopInset * (1.0 - expectedVisibility), "internal host offset")
        }
        if sample.collapseOnScroll && !sample.searching {
            try equal(sample.contentStartY, sample.panelStateHeight, "scrolling content / visible reservation")
        }
        if let rowTranslation = sample.rowTranslationY {
            try equal(rowTranslation, -sample.reservedTopInset / 2.0 * (1.0 - expectedVisibility), "folder translation")
            if let nativeTranslation = sample.nativeTranslationY {
                try equal(nativeTranslation, rowTranslation, "native panel / folder shift")
            }
            if let clip = sample.clipFrame {
                guard clip.minY >= 0.0, clip.height >= 0.0, clip.height == 0.0 || clip.maxY <= sample.visiblePanelHeight + 0.01 else {
                    throw AyuMediaFoldersLayoutError.invariant("Folder clip extends beyond reserved height")
                }
            }
            if expectedVisibility <= 0.99 && sample.rowHit {
                throw AyuMediaFoldersLayoutError.invariant("Hidden/partly collapsed production row received a root/container hit")
            }
            if expectedVisibility == 1.0 && !sample.rowHit {
                throw AyuMediaFoldersLayoutError.invariant("Expanded production row is unreachable")
            }
        } else if sample.rowHeight != 0.0 {
            throw AyuMediaFoldersLayoutError.invariant("Configured production folder row missing")
        }
    }

    func validatePresentation(_ sample: AyuMediaFoldersLayoutSample) throws {
        if let native = sample.presentationNativeTranslationY, let row = sample.presentationRowTranslationY, abs(native - row) > 1.0 {
            throw AyuMediaFoldersLayoutError.invariant("Presentation-layer native panel and folder row diverged")
        }
        if sample.external && sample.phase != "search hide" && sample.phase != "search close" && abs(sample.presentationPanelHostFrame.height - sample.presentationContentExclusionHeight) > 1.0 {
            throw AyuMediaFoldersLayoutError.invariant("Presentation-layer reservation and content exclusion diverged")
        }
    }
}

@MainActor private final class AyuMediaFoldersLayoutScroll: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval?
    private var continuation: CheckedContinuation<Void, Error>?
    private let frame: (CGFloat) throws -> Void
    private let duration: Double

    init(duration: Double = 0.25, frame: @escaping (CGFloat) throws -> Void) {
        self.duration = duration
        self.frame = frame
    }

    func run() async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let link = CADisplayLink(target: self, selector: #selector(self.tick(_:)))
                self.link = link
                link.add(to: .main, forMode: .common)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.finish(error: CancellationError()) }
        })
    }

    @objc private func tick(_ link: CADisplayLink) {
        if self.start == nil { self.start = link.timestamp }
        let progress = min(1.0, CGFloat((link.timestamp - (self.start ?? link.timestamp)) / self.duration))
        do {
            try self.frame(progress)
            if progress == 1.0 { self.finish(error: nil) }
        } catch { self.finish(error: error) }
    }

    private func finish(error: Error?) {
        self.link?.invalidate()
        self.link = nil
        let continuation = self.continuation
        self.continuation = nil
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }
}

private struct AyuMediaFoldersLayoutEvidence: Encodable {
    let scope = "Synthetic children with production PagerComponent, top container, pack panels and bottom tabs; no chat/account/network or native search controller"
    let bottomPolicy = "Native bottom tabs hide on scroll and search. Compare against the no-row baseline; absolute stationarity is asserted only during folder relayout and with collapse disabled."
    let searchPolicy = "Pager .hide hides the visible host and rows; its raw panelStateHeight and child background height retain the pre-hide scrolling reservation. The account-backed search overlay is outside this harness."
    let status: String
    let error: String?
    let samples: [AyuMediaFoldersLayoutSample]
}

private func ayuWriteMediaFoldersLayoutEvidence(_ samples: [AyuMediaFoldersLayoutSample], error: Error?, directory: URL) async throws {
    let evidence = AyuMediaFoldersLayoutEvidence(status: error == nil ? "passed" : "failed", error: error.map { String(describing: $0) }, samples: samples)
    try await Task.detached(priority: .utility) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(evidence)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("media-folders-layout.json"), options: .atomic)
    }.value
}

/// Recording companion for simctl recordVideo. The report contains model-layout observations,
/// not rendered-frame timestamps; ffprobe/animation_sheet.py remain the visual acceptance path.
@MainActor public func ayuMediaFoldersIntegratedLayoutPreview(_ window: UIWindow, evidenceDirectory: URL? = nil) async throws -> Bool {
    let host = AyuMediaFoldersKeyboardLayoutHarness(frame: window.bounds)
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(host)
    defer { host.removeFromSuperview() }
    var samples: [AyuMediaFoldersLayoutSample] = []
    let directory = evidenceDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    do {
        for width in Array(Set([CGFloat(320.0), window.bounds.width])).sorted() {
            for dark in [false, true] {
                for height: CGFloat in [44.0, 88.0] {
                    host.sceneWidth = width
                    host.dark = dark
                    host.rowHeight = height
                    host.render(phase: "expanded")
                    let stationary = try host.sample().stationaryMarkers
                    for kind in ["emoji", "stickers", "gifs"] {
                        try Task.checkCancellation()
                        try host.switchKind(kind, animated: true)
                        try await AyuMediaFoldersLayoutScroll(duration: 0.45) { _ in
                            let sample = try host.sample()
                            samples.append(sample)
                            guard sample.stationaryMarkers == stationary else { throw AyuMediaFoldersLayoutError.invariant("Kind switch moved input/search/pager anchors") }
                        }.run()
                        try host.scroll(visibility: 1.0)
                        try host.validate(host.sample(), expectedVisibility: 1.0)
                        try host.tapFolder("all")
                        try host.tapFolder("work")
                        for closing in [true, false] {
                            host.beginPhase(closing ? "scroll collapse" : "scroll resume")
                            try await AyuMediaFoldersLayoutScroll { progress in
                                let visibility = closing ? 1.0 - progress : progress
                                try host.scroll(visibility: visibility)
                                let sample = try host.sample()
                                samples.append(sample)
                                try host.validate(sample, expectedVisibility: visibility)
                                try host.validatePresentation(sample)
                                guard sample.stationaryMarkers == stationary else { throw AyuMediaFoldersLayoutError.invariant("Input/search/pager anchors moved") }
                            }.run()
                        }
                        for searching in [true, false] {
                            host.searching = searching
                            host.render(phase: searching ? "search hide" : "search close", transition: .easeInOut(duration: 0.25))
                            try await AyuMediaFoldersLayoutScroll(duration: 0.32) { _ in
                                let sample = try host.sample()
                                samples.append(sample)
                                try host.validate(sample, expectedVisibility: searching ? 0.0 : 1.0)
                                try host.validatePresentation(sample)
                                guard sample.stationaryMarkers == stationary else { throw AyuMediaFoldersLayoutError.invariant("Search changed synthetic anchors") }
                            }.run()
                        }
                        host.collapseOnScroll = false
                        host.render(phase: "collapse disabled")
                        try host.scroll(visibility: 1.0)
                        let bottom = try host.sample().bottomFrame
                        for requested: CGFloat in [0.0, 1.0] {
                            try host.scroll(visibility: requested)
                            let sample = try host.sample()
                            samples.append(sample)
                            try host.validate(sample, expectedVisibility: 1.0)
                            guard sample.bottomFrame == bottom, sample.stationaryMarkers == stationary else { throw AyuMediaFoldersLayoutError.invariant("Disabled collapse moved input/search/bottom anchors") }
                        }
                        host.collapseOnScroll = true
                        host.render(phase: "collapse enabled")
                    }
                }
            }
        }
    } catch {
        try? await ayuWriteMediaFoldersLayoutEvidence(samples, error: error, directory: directory)
        throw error
    }
    try await ayuWriteMediaFoldersLayoutEvidence(samples, error: nil, directory: directory)
    return true
}
#endif
