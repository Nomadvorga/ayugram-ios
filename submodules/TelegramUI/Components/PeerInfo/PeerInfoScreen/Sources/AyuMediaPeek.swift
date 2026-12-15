import UIKit
import AsyncDisplayKit
import AccountContext
import ContextUI
import Display
import GalleryUI
import PeerInfoPaneNode
import SwiftSignalKit
import TelegramCore

/// Both shared-media grids send their existing context gestures to PeerInfoScreenNode.
/// Keep selection owned by the screen throughout the preview.
final class AyuMediaPeek {
    private static let plugin = "IPhonePeek"
    let request = MetaDisposable()
    private weak var overlay: ContextController?
    private var state: State
    private let pane: PeerInfoPaneKey
    private let selection: Set<EngineMessage.Id>

    private struct State {
        let generation: String
        let closeOnRelease: Bool
        var cancelled = false

        mutating func finish(released: Bool) {
            if !released || self.closeOnRelease { self.cancelled = true }
        }

        func accepts(_ generation: String, sameSource: Bool) -> Bool {
            !self.cancelled && sameSource && !generation.isEmpty && self.generation == generation
        }
    }

    private static var generation: String {
        AyuProfileTools.enabled(plugin) ? AyuProfileTools.text(plugin, "native_generation") : ""
    }

    private init(pane: PeerInfoPaneKey, selection: Set<EngineMessage.Id>, state: State) {
        self.pane = pane
        self.selection = selection
        self.state = state
    }

    deinit { self.request.dispose() }

    static func begin(in screen: PeerInfoScreenNode, message: EngineRawMessage, gesture: ContextGesture) -> AyuMediaPeek? {
        let generation = self.generation
        guard !generation.isEmpty, let pane = screen.paneContainerNode.currentPaneKey,
              pane == .media || pane == .photos || pane == .videos,
              let selection = screen.state.selectedMessageIds, let data = screen.data,
              !peerInfoIsCopyProtected(data: data, sharedMediaFromForumTopic: screen.sharedMediaFromForumTopic),
              message.id.peerId.namespace != Namespaces.Peer.SecretChat, message.minAutoremoveOrClearTimeout == nil,
              !message.isCopyProtected(), !EngineMessage(message).containsSecretMedia,
              !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }),
              !message.isSensitiveContent(platform: "ios", contentSettings: screen.context.currentContentSettings.with { $0 }),
              message.media.contains(where: { $0 is TelegramMediaImage || ($0 as? TelegramMediaFile)?.isVideo == true }) else { return nil }
        let peek = AyuMediaPeek(pane: pane, selection: selection, state: State(generation: generation, closeOnRelease: AyuProfileTools.flag(plugin, "close_on_release")))
        gesture.externalEnded = { [weak peek] point in peek?.finish(released: point != nil) }
        gesture.externalCancelled = { [weak peek] in peek?.cancel() }
        return peek
    }

    private func current(_ screen: PeerInfoScreenNode, node: ASDisplayNode) -> Bool {
        self.state.accepts(Self.generation, sameSource: screen.state.selectedMessageIds == self.selection && screen.paneContainerNode.currentPaneKey == self.pane && node.view.window != nil && screen.controller?.viewIfLoaded?.window != nil && !screen.context.isFrozen)
    }

    func present(_ gallery: GalleryController, from screen: PeerInfoScreenNode, node: ASDisplayNode, rect: CGRect) {
        guard self.current(screen, node: node), let host = screen.controller else { self.cancel(); return }
        gallery.setHintWillBePresentedInPreviewingContext(true)
        let source = ContextControllerContentSourceImpl(controller: gallery, sourceNode: node, sourceRect: rect)
        let controller = makeContextController(presentationData: screen.presentationData, source: .controller(source), items: .single(ContextController.Items(content: .list([]))))
        self.overlay = controller
        controller.dismissed = { [weak self] in
            self?.overlay = nil
            self?.cancel()
        }
        // Presentation waits for the gallery to be ready. A release during that wait
        // must hide the pending view and dismiss only once it has a presenter.
        host.present(controller, in: .window(.root), completion: { [weak self, weak controller, weak screen, weak node] in
            guard let self, let screen, let node, self.current(screen, node: node) else {
                controller?.dismissNow()
                return
            }
        })
    }

    func cancel() { self.finish(released: false) }

    private func finish(released: Bool) {
        guard !self.state.cancelled else { return }
        self.state.finish(released: released)
        guard self.state.cancelled else { return }
        self.request.dispose()
        if let overlay = self.overlay {
            self.overlay = nil
            if overlay.viewIfLoaded?.window == nil { overlay.view.isHidden = true }
            else { overlay.dismiss(completion: nil) }
        }
    }

    #if targetEnvironment(simulator)
    static func behaviorProbe() -> Bool {
        for close in [false, true] {
            var state = State(generation: "active", closeOnRelease: close)
            guard state.accepts("active", sameSource: true), !state.accepts("active", sameSource: false),
                  !state.accepts("reloaded", sameSource: true), !state.accepts("", sameSource: true) else { return false }
            state.finish(released: true)
            guard state.accepts("active", sameSource: true) == !close else { return false }
            state.finish(released: false)
            state.finish(released: true)
            guard !state.accepts("active", sameSource: true) else { return false }
        }
        return true
    }
    #endif
}
