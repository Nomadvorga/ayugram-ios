import Foundation
import UIKit

/// Observers of the real chat-list/profile controllers. Their modules post one
/// synchronous native notification per UIKit transition or verified recapture,
/// never per drawn frame.
/// The application binding resolves the emitting controller's account; the service
/// supplies only its current SDK generations. Native senders use the bounded relay.
final class AyuPluginScreenLifecycle: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, AyuPluginWindowSnapshotHost, @unchecked Sendable {
    static let operation = "telegram.hooks.screen_lifecycle"
    enum Kind: String, CaseIterable { case dialogs, profile }
    enum Method: String, CaseIterable { case onResume, onBecomeFullyVisible, onPause, onBecomeFullyHidden }
    enum Phase: String { case appeared, leaving, disappeared }
    private struct Key: Hashable { let kind: Kind; let method: Method }
    /// Snapshots travel to the host worker and its delivery queue. Revocation must
    /// remain readable there without touching main or retaining a controller.
    private final class Epoch: @unchecked Sendable {
        private let lock = NSLock()
        private var live = true
        var isCurrent: Bool {
            self.lock.lock(); defer { self.lock.unlock() }
            return self.live
        }
        func revoke() {
            self.lock.lock(); self.live = false; self.lock.unlock()
        }
    }
    private struct Subscription: Sendable {
        let callback: AyuBridgeNativeCallback
        let epoch = Epoch()
    }
    private let base: AyuPluginHostProvider
    private let lock = NSLock()
    private var observers: [Key: [String: Subscription]] = [:]
    private var deliveryEpoch = Epoch()
    private final class Tracked {
        weak var controller: UIViewController?
        let kind: Kind
        let account: AyuPluginTelegramAccount
        let dialogID: Int64?
        let generations: [String: String]
        var phase: Phase = .appeared
        init(controller: UIViewController, kind: Kind, account: AyuPluginTelegramAccount, dialogID: Int64?, generations: [String: String]) {
            self.controller = controller; self.kind = kind; self.account = account
            self.dialogID = dialogID; self.generations = generations
        }
    }
    @MainActor private var tracked: [UUID: Tracked] = [:]

    init(_ base: AyuPluginHostProvider) { self.base = base }

    var capabilities: [String] {
        let available = self.base.capabilities
        return ["telegram.screen", "telegram.navigation.open", "telegram.peer"].allSatisfy(available.contains)
            ? available + [Self.operation] : available
    }

    func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        try self.base.call(pluginID: pluginID, operation: operation, arguments: arguments)
    }

    func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard operation == Self.operation else {
            return try self.base.prepareCall(pluginID: pluginID, operation: operation, arguments: arguments, context: context)
        }
        guard self.capabilities.contains(Self.operation) else { throw AyuBridgeFailure.unsupported(operation) }
        guard !Thread.isMainThread, context.pluginID == pluginID, Set(arguments.keys) == ["kind", "method", "callback"],
              let kindName = arguments["kind"]?.string, let kind = Kind(rawValue: kindName),
              let methodName = arguments["method"]?.string, let method = Method(rawValue: methodName),
              let reference = arguments["callback"], reference == .null || reference["$callback"].string != nil else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid screen visibility subscription")
        }
        let callback = reference == .null ? nil : try context.callback(reference)
        let key = Key(kind: kind, method: method)
        return AyuBridgeProviderResult(.value(.null), rollback: { callback?.release() }, commit: { _ in
            self.replace(pluginID, key, callback)
        })
    }

    private func replace(_ owner: String, _ key: Key, _ callback: AyuBridgeNativeCallback?) {
        self.lock.lock()
        let previous = self.observers[key]?[owner]
        guard previous?.callback.id != callback?.id else { self.lock.unlock(); return }
        previous?.epoch.revoke()
        self.observers[key, default: [:]][owner] = callback.map { Subscription(callback: $0) }
        if self.observers[key]?.isEmpty == true { self.observers.removeValue(forKey: key) }
        self.lock.unlock()
        previous?.callback.release()
    }

    func detach(pluginID: String) {
        for kind in Kind.allCases {
            for method in Method.allCases { self.replace(pluginID, Key(kind: kind, method: method), nil) }
        }
        self.base.detach(pluginID: pluginID)
    }

    private func snapshot(_ kind: Kind) -> (observers: [Method: [String: Subscription]], epoch: Epoch) {
        self.lock.lock(); defer { self.lock.unlock() }
        var result: [Method: [String: Subscription]] = [:]
        for method in Method.allCases { result[method] = self.observers[Key(kind: kind, method: method)] }
        return (result, self.deliveryEpoch)
    }

    /// The resolver checks active/unlocked/primary-account state on every phase.
    /// Only appearance checks the current presenter: on exit it may be the next
    /// screen. The payload always belongs to `notification.object`, the emitter.
    @MainActor func receive(_ notification: Notification, generations: [String: String],
                            resolve: (Int64, UIViewController, Bool) -> AyuPluginTelegramAccount?) {
        guard notification.name == Notification.Name("AyuPluginScreenVisibility"),
              let controller = notification.object as? UIViewController, let info = notification.userInfo,
              let identity = info["identity"] as? UUID, let kindName = info["kind"] as? String, let kind = Kind(rawValue: kindName),
              let phaseName = info["phase"] as? String, let phase = Phase(rawValue: phaseName),
              let accountKey = info["account_key"] as? Int64 else { return }
        self.tracked = self.tracked.filter { $0.value.controller != nil }
        let snapshot = self.snapshot(kind)
        let subscriptions = snapshot.observers
        guard !subscriptions.isEmpty, let account = resolve(accountKey, controller, phase == .appeared), account.index >= 0,
              AyuPluginTelegramBridge.shared.currentEnvironment()?.account(account.index) == account else {
            self.tracked.removeValue(forKey: identity)
            return
        }
        let dialogID = info["dialog_id"] as? Int64
        guard kind == .dialogs && dialogID == nil || kind == .profile && dialogID != nil && dialogID != 0 && dialogID != Int64.min else { return }
        let state: Tracked
        let methods: [Method]
        switch phase {
        case .appeared:
            // An exit-only observer still needs to see a verified native appearance.
            let eligible = generations.filter { owner, generation in
                subscriptions.values.contains { $0[owner]?.callback.id.hasPrefix(generation + ":") == true }
            }
            if let previous = self.tracked[identity], previous.controller === controller, previous.phase == .appeared,
               previous.account == account, previous.kind == kind, previous.dialogID == dialogID,
               previous.generations == eligible { return }
            guard !eligible.isEmpty, self.tracked[identity] != nil || self.tracked.count < 64 else { return }
            state = Tracked(controller: controller, kind: kind, account: account, dialogID: dialogID, generations: eligible)
            self.tracked[identity] = state
            methods = [.onResume, .onBecomeFullyVisible]
        case .leaving, .disappeared:
            guard let previous = self.tracked[identity], previous.controller === controller, previous.account == account,
                  previous.kind == kind, previous.dialogID == dialogID else {
                self.tracked.removeValue(forKey: identity)
                return
            }
            if phase == .leaving && previous.phase != .appeared { return }
            state = previous
            state.phase = phase
            if phase == .disappeared { self.tracked.removeValue(forKey: identity) }
            methods = phase == .leaving ? [.onPause] : [.onBecomeFullyHidden]
        }
        var payload: [String: AyuBridgeValue] = ["account": .integer(account.index), "account_identity": .string(account.identity.uuidString)]
        if let dialogID { payload["dialog_id"] = .integer(dialogID) }
        let arguments: [AyuBridgeValue] = [.string(identity.uuidString), .object(payload)]
        for method in methods {
            for (owner, subscription) in subscriptions[method] ?? [:] {
                guard let generation = generations[owner], state.generations[owner] == generation,
                       subscription.callback.id.hasPrefix(generation + ":") else { continue }
                let epoch = snapshot.epoch, subscriptionEpoch = subscription.epoch
                subscription.callback.send(arguments, ifCurrent: { epoch.isCurrent && subscriptionEpoch.isCurrent })
            }
        }
    }

    /// Invalidation preserves observers, but an unsent snapshot of the previous
    /// unlocked/active/account context must never reach Python afterwards.
    @MainActor func reset() {
        self.tracked.removeAll()
        self.lock.lock()
        self.deliveryEpoch.revoke()
        self.deliveryEpoch = Epoch()
        self.lock.unlock()
    }

    func reserveDialogToken(_ token: String, pluginID: String) throws {
        guard let base = self.base as? AyuPluginDialogHost else { throw AyuBridgeFailure.unsupported("ui.present") }
        try base.reserveDialogToken(token, pluginID: pluginID)
    }
    @MainActor func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
        guard let base = self.base as? AyuPluginDialogHost else { throw AyuBridgeFailure.unsupported("ui.present") }
        try base.presentBridgeDialog(controller, token: token, pluginID: pluginID)
    }
    func dismissBridgeDialog(token: String, pluginID: String) { (self.base as? AyuPluginDialogHost)?.dismissBridgeDialog(token: token, pluginID: pluginID) }
    @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { (self.base as? AyuPluginOverlayHost)?.bridgeOverlayParent(pluginID: pluginID) }
    var bridgeWindowSnapshotAvailable: Bool { (self.base as? AyuPluginWindowSnapshotHost)?.bridgeWindowSnapshotAvailable == true }
    @MainActor func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage {
        guard let base = self.base as? AyuPluginWindowSnapshotHost else { throw AyuBridgeFailure.unsupported("window.snapshot") }
        return try base.bridgeWindowSnapshot(pluginID: pluginID, source: source, size: size)
    }
}
