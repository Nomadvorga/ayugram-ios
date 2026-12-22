import Foundation
import SwiftSignalKit
import TelegramCore
import UIKit

/// Adopted only by screens with an explicit lifecycle mapping. The observer is
/// owned by one controller and never retains the controller or its account.
public protocol AyuPluginObservedScreen: AnyObject {
    @MainActor var ayuScreen: AyuScreenObserver { get }
}

public final class AyuScreenObserver {
    private let identity = UUID()
    private weak var context: AccountContext?
    private var kind: String?
    private var observedAccount: Int64?
    private var appeared = false
    public private(set) var revision: UInt64 = 0

    public init() {}

    // Construction only: synchronous factories supply identity before publishing
    // the controller. No UIKit or account state is accessed until appearance.
    public func configure(kind: String, context: AccountContext) {
        guard self.kind == nil else { return }
        self.kind = kind
        self.context = context
    }

    @MainActor public func willAppear() {
        self.revision &+= 1
        self.appeared = false
    }

    @MainActor public func didAppear(_ controller: UIViewController, revision: UInt64) {
        // super.viewDidAppear may run a handler that navigates away synchronously.
        guard revision == self.revision, !self.appeared else { return }
        self.appeared = true
        self.emit("appeared", controller)
    }

    @MainActor public func willDisappear(_ controller: UIViewController) {
        self.revision &+= 1
        self.appeared = false
        self.emit("leaving", controller)
    }

    @MainActor public func didDisappear(_ controller: UIViewController) {
        self.revision &+= 1
        self.appeared = false
        self.emit("disappeared", controller)
    }

    @MainActor public func recapture(_ controller: UIViewController, account: AccountContext) {
        guard self.appeared, self.context === account,
              let view = controller.viewIfLoaded, view.window != nil, !view.isHidden, view.alpha > 0.01,
              controller.transitionCoordinator == nil, !controller.isBeingPresented, !controller.isBeingDismissed,
              !controller.isMovingToParent, !controller.isMovingFromParent else { return }
        self.emit("appeared", controller)
    }

    @MainActor private func emit(_ phase: String, _ controller: UIViewController) {
        guard let kind = self.kind, let context = self.context,
              (controller as? AyuPluginObservedScreen)?.ayuScreen === self,
              phase == "appeared" || self.observedAccount != nil else { return }
        let shared = context.sharedContext
        guard shared.applicationBindings.isMainApp else { return }
        var permitted = false
        (combineLatest(shared.activeAccountContexts, shared.appLockContext.isPasscodeLocked,
                       shared.applicationBindings.applicationInForeground, shared.applicationBindings.applicationIsActive)
        |> take(1)).start(next: { accounts, locked, foreground, active in
            permitted = !locked && foreground && active && accounts.primary === context
        }).dispose()
        guard permitted else { return }
        let key = context.account.id.int64
        self.observedAccount = key
        NotificationCenter.default.post(name: Notification.Name("AyuPluginScreenVisibility"), object: controller, userInfo: [
            "kind": kind, "phase": phase, "identity": self.identity, "account_key": key
        ])
    }

    deinit {
        // The binding revalidates the pinned lifetime on main, including for an
        // off-main release. No UIKit reference is read or sent from here.
        guard let kind = self.kind, let key = self.observedAccount else { return }
        NotificationCenter.default.post(name: Notification.Name("AyuPluginScreenVisibility"), object: nil, userInfo: [
            "kind": kind, "phase": "destroyed", "identity": self.identity, "account_key": key
        ])
    }
}
