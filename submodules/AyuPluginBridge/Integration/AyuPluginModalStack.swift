import UIKit

/// A place in a UIKit presentation chain, as the stacking rules of plugin dialogs see it. A view controller is
/// one; the tests use plain objects, since their runner has no window to present in.
@MainActor protocol AyuPluginPresentationNode: AnyObject {
    var presentedNode: (any AyuPluginPresentationNode)? { get }
}

extension UIViewController: AyuPluginPresentationNode {
    var presentedNode: (any AyuPluginPresentationNode)? { self.presentedViewController }
}

/// Android stacks dialogs: a plugin shows a dialog over its own dialog, closes them in any order, and its
/// toasts stay above all of them. UIKit has one chain of presented controllers, so a new dialog is presented
/// from the topmost thing the bridge put on screen, and a dialog closed under another one only becomes
/// invisible (a "ghost") until what is above it has left: UIKit would take the upper dialog along.
@MainActor enum AyuPluginModalStack {
    /// What a presented controller is to the bridge.
    enum Standing: Equatable {
        /// A dialog of a plugin that is on screen.
        case modal
        /// A dialog or a manager screen whose presentation is still animating: it stays, nothing is presented from it yet.
        case arriving
        /// A dialog a plugin closed under another one: invisible, still UIKit's presenter of what is above it.
        case ghost
        /// Told to leave, or leaving on its own, and not gone yet.
        case leaving
        /// A screen of the plugin manager (a plugin's settings): plugin dialogs go over it.
        case hostScreen
        /// Something the application or the system presented.
        case foreign
    }

    enum Decision {
        case present(from: any AyuPluginPresentationNode)
        /// The top of the chain is leaving or still appearing: present once that has ended.
        case wait
        /// Something that is not the bridge's covers the screen.
        case refuse
    }

    /// More dialogs than any plugin stacks; a longer chain is not walked.
    static let maximumDepth = 32

    /// The chain a new presentation joins: the bound screen's own when it presents something, otherwise its
    /// window root's. Telegram's `Display.ViewController` forwards `present` to the window's root controller,
    /// so what such a screen presented hangs there and the screen itself reports nothing presented.
    static func anchor(base: any AyuPluginPresentationNode, windowRoot: (any AyuPluginPresentationNode)?) -> any AyuPluginPresentationNode {
        if base.presentedNode != nil { return base }
        if let windowRoot, windowRoot !== base, windowRoot.presentedNode != nil { return windowRoot }
        return base
    }

    /// Where a new dialog is presented from.
    static func decide(base: any AyuPluginPresentationNode, windowRoot: (any AyuPluginPresentationNode)?,
                       standing: (any AyuPluginPresentationNode) -> Standing) -> Decision {
        var node = self.anchor(base: base, windowRoot: windowRoot)
        var depth = 0
        while let next = node.presentedNode {
            depth += 1
            guard depth <= self.maximumDepth else { return .refuse }
            switch standing(next) {
            case .modal, .hostScreen: node = next
            case .ghost:
                // A ghost with nothing above it is about to be removed.
                guard next.presentedNode != nil else { return .wait }
                node = next
            case .leaving, .arriving: return .wait
            case .foreign: return .refuse
            }
        }
        // Nothing is presented: the bound screen presents, whichever chain was looked at.
        return .present(from: depth == 0 ? base : node)
    }

    /// The topmost visible thing the bridge put on screen, where a bulletin or a toast is drawn; nil when
    /// nothing of the bridge covers the bound screen.
    static func top(base: any AyuPluginPresentationNode, windowRoot: (any AyuPluginPresentationNode)?,
                    standing: (any AyuPluginPresentationNode) -> Standing) -> (any AyuPluginPresentationNode)? {
        var node = self.anchor(base: base, windowRoot: windowRoot)
        var top: (any AyuPluginPresentationNode)?
        var depth = 0
        while let next = node.presentedNode, depth < self.maximumDepth {
            depth += 1
            switch standing(next) {
            case .modal, .arriving, .hostScreen: node = next; top = next
            case .ghost: node = next
            case .leaving, .foreign: return top
            }
        }
        return top
    }

    /// Whether closing `node` has to leave it in the chain: something that stays on screen hangs on it.
    static func closesAsGhost(_ node: any AyuPluginPresentationNode, standing: (any AyuPluginPresentationNode) -> Standing) -> Bool {
        var upper = node.presentedNode
        var depth = 0
        while let current = upper, depth < self.maximumDepth {
            depth += 1
            switch standing(current) {
            case .modal, .arriving, .hostScreen: return true
            case .ghost: upper = current.presentedNode
            // What the dialog itself presented (a share sheet, the spinner's "stop loading?") goes with it.
            case .leaving, .foreign: return false
            }
        }
        return false
    }
}

/// The navigation stack the plugin manager presents its own screens in (a plugin's settings, a report, a
/// plugin's page). Android shows plugin settings as a fragment of the same activity, so a plugin's dialogs,
/// sheets and bulletins appear over them: the bridge recognizes this controller in a presentation chain and
/// presents from it. Telegram's own navigation is below it, so a plugin that asks to go somewhere closes it.
@MainActor public final class AyuPluginScreenNavigationController: UINavigationController {
    private struct Weak { weak var controller: AyuPluginScreenNavigationController? }
    private static var live: [Weak] = []

    override public init(rootViewController: UIViewController) {
        super.init(rootViewController: rootViewController)
        Self.register(self)
    }
    override public init(nibName: String?, bundle: Bundle?) {
        super.init(nibName: nibName, bundle: bundle)
        Self.register(self)
    }
    public required init?(coder: NSCoder) { return nil }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = .systemGroupedBackground
        self.navigationBar.standardAppearance = appearance
        self.navigationBar.scrollEdgeAppearance = appearance
        self.navigationBar.compactAppearance = appearance
    }

    private static func register(_ controller: AyuPluginScreenNavigationController) {
        self.live.removeAll { $0.controller == nil }
        self.live.append(Weak(controller: controller))
    }

    /// The manager's modal screens that are on screen now.
    static var presented: [AyuPluginScreenNavigationController] {
        self.live.compactMap { $0.controller }.filter { $0.presentingViewController != nil && !$0.isBeingDismissed }
    }

    /// Closes the manager's modal screens (with whatever is shown over them) before the application navigates:
    /// a chat or a link opened below a settings screen would not be seen. Answers whether one was open.
    @discardableResult public static func closeAll(animated: Bool) -> Bool {
        let open = self.presented
        // The lowest one takes the others along.
        for controller in open where !(open.contains { $0 !== controller && $0.presentedViewController === controller }) {
            controller.presentingViewController?.dismiss(animated: animated)
        }
        return !open.isEmpty
    }
}
