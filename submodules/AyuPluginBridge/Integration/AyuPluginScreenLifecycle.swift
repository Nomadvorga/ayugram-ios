import Foundation
import UIKit

/// Observers of real native controllers. Their modules post one
/// synchronous native notification per UIKit transition or verified recapture,
/// never per drawn frame.
/// The application binding resolves the emitting controller's account; the service
/// supplies only its current SDK generations. Native senders use the bounded relay.
final class AyuPluginScreenLifecycle: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, AyuPluginWindowSnapshotHost, @unchecked Sendable {
    static let operation = "telegram.hooks.screen_lifecycle"
    enum Kind: String, CaseIterable {
        case dialogs, profile, contacts, calls, invite_contacts, blocked_users
        case sessions, data_settings, language, notification_settings
        case privacy_settings, privacy_control, passcode_settings
        case installed_stickers, featured_stickers, archived_stickers
        case proxy_list, data_usage, storage_usage, appearance, wallpapers, chat_folders
        case admin_rights, channel_members, channel_visibility, invite_links, invite_link_edit, join_requests
        case discussion_link, chat_reactions, secret_key, proxy_edit, auto_download, power_settings
        case username, auto_delete, archive_settings, folder_edit, admin_log, notification_category

        var supportsDestruction: Bool { self != .dialogs && self != .profile }
        var methods: [Method] { Method.allCases.filter { $0 != .onFragmentDestroy || self.supportsDestruction } }
    }
    enum Method: String, CaseIterable { case onResume, onBecomeFullyVisible, onPause, onBecomeFullyHidden, onFragmentDestroy }
    enum Phase: String { case appeared, leaving, disappeared, destroyed }
    private struct Key: Hashable { let kind: Kind; let method: Method }
    /// Snapshots travel to the host worker and its delivery queue. Revocation must
    /// remain readable there without touching main or retaining a controller.
    private final class Epoch: @unchecked Sendable {
        private let lock = NSLock()
        private var live = true
        let account: AyuPluginTelegramAccount?

        init(account: AyuPluginTelegramAccount? = nil) {
            self.account = account
        }

        var isCurrent: Bool {
            // The binding can publish a new slot before the queue hands off a
            // pending callback. Only read the thread-safe account snapshot here.
            if let account, AyuPluginTelegramBridge.shared.currentEnvironment()?.account(account.index) != account {
                self.revoke()
                return false
            }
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
    @MainActor private var deliveryEpoch = Epoch()
    private final class Tracked {
        weak var controller: UIViewController?
        let kind: Kind
        let account: AyuPluginTelegramAccount
        let accountKey: Int64
        let dialogID: Int64?
        let generations: [String: String]
        var phase: Phase = .appeared
        init(controller: UIViewController, kind: Kind, account: AyuPluginTelegramAccount, accountKey: Int64, dialogID: Int64?, generations: [String: String]) {
            self.controller = controller; self.kind = kind; self.account = account
            self.accountKey = accountKey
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
              kind.methods.contains(method),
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

    private func subscriptions(for kind: Kind) -> [Method: [String: Subscription]] {
        self.lock.lock(); defer { self.lock.unlock() }
        var result: [Method: [String: Subscription]] = [:]
        for method in Method.allCases { result[method] = self.observers[Key(kind: kind, method: method)] }
        return result
    }

    @MainActor private func snapshot(_ kind: Kind, resolve: () -> AyuPluginTelegramAccount?)
        -> (observers: [Method: [String: Subscription]], epoch: Epoch, account: AyuPluginTelegramAccount)? {
        let observers = self.subscriptions(for: kind)
        guard !observers.isEmpty else { return nil }
        if !self.deliveryEpoch.isCurrent { self.reset() }
        let epoch = self.deliveryEpoch
        guard let account = resolve(), account.index >= 0, epoch === self.deliveryEpoch,
              AyuPluginTelegramBridge.shared.currentEnvironment()?.account(account.index) == account else { return nil }
        // Only the primary account can emit. Never reuse a context across a
        // rebind, even when the same controller UUID is recaptured.
        if epoch.account != account {
            if epoch.account != nil { self.reset() }
            self.deliveryEpoch = Epoch(account: account)
        }
        return (observers, self.deliveryEpoch, account)
    }

    /// The resolver checks active/unlocked/primary-account state on every phase.
    /// Only appearance checks the current presenter: on exit it may be the next
    /// screen. A destruction carries only values and must match a lifetime pinned
    /// at verified appearance; it never retains or resurrects its dying controller.
    @MainActor func receive(_ notification: Notification, generations: [String: String],
                            resolve: (Int64, UIViewController?, Bool) -> AyuPluginTelegramAccount?) {
        guard notification.name == Notification.Name("AyuPluginScreenVisibility"),
              let info = notification.userInfo,
              let identity = info["identity"] as? UUID, let kindName = info["kind"] as? String, let kind = Kind(rawValue: kindName),
              let phaseName = info["phase"] as? String, let phase = Phase(rawValue: phaseName),
              let accountKey = info["account_key"] as? Int64 else { return }
        let controller = notification.object as? UIViewController
        guard phase == .destroyed ? kind.supportsDestruction && notification.object == nil : controller != nil else { return }
        // A weak reference can already be nil during deinit, or while a value-only
        // destruction is en route to main. Those lifetimes remain bounded by 64.
        self.tracked = self.tracked.filter { _, state in
            (state.kind.supportsDestruction || state.controller != nil)
                && state.generations.contains { generations[$0.key] == $0.value }
        }
        let dialogID = info["dialog_id"] as? Int64
        guard kind != .profile && info["dialog_id"] == nil || kind == .profile && dialogID != nil && dialogID != 0 && dialogID != Int64.min else { return }
        // A different emitter must neither replace a pinned lifetime nor consume
        // it with an unrelated exit or value-only destruction.
        let captured = self.tracked[identity]
        if let previous = captured {
            guard previous.accountKey == accountKey, previous.kind == kind, previous.dialogID == dialogID,
                  phase == .destroyed || previous.controller === controller else { return }
        }
        guard let snapshot = self.snapshot(kind, resolve: { resolve(accountKey, controller, phase == .appeared) }) else {
            // A synchronous reset and recapture inside the resolver owns its
            // new lifetime; the interrupted transition cannot discard it.
            if self.tracked[identity] === captured { self.tracked.removeValue(forKey: identity) }
            return
        }
        let subscriptions = snapshot.observers, account = snapshot.account
        let state: Tracked
        let methods: [Method]
        var alreadyVisible: [String: String] = [:]
        switch phase {
        case .appeared:
            guard let controller else { return }
            // An exit-only observer still needs to see a verified native appearance.
            let eligible = generations.filter { owner, generation in
                subscriptions.values.contains { $0[owner]?.callback.id.hasPrefix(generation + ":") == true }
            }
            if let previous = self.tracked[identity], previous.phase == .appeared {
                if previous.generations == eligible { return }
                // A newly eligible generation must not replay the appearance
                // to every plugin that already observed this controller.
                alreadyVisible = previous.generations
            }
            guard !eligible.isEmpty, self.tracked[identity] != nil || self.tracked.count < 64 else { return }
            state = Tracked(controller: controller, kind: kind, account: account, accountKey: accountKey, dialogID: dialogID, generations: eligible)
            self.tracked[identity] = state
            methods = [.onResume, .onBecomeFullyVisible]
        case .leaving, .disappeared:
            guard let previous = self.tracked[identity], previous.account == account else { return }
            if phase == .leaving && previous.phase != .appeared { return }
            if phase == .disappeared && previous.phase == .disappeared { return }
            state = previous
            state.phase = phase
            if phase == .disappeared && !kind.supportsDestruction { self.tracked.removeValue(forKey: identity) }
            methods = phase == .leaving ? [.onPause] : [.onBecomeFullyHidden]
        case .destroyed:
            guard let previous = self.tracked.removeValue(forKey: identity), previous.account == account else { return }
            state = previous
            methods = [.onFragmentDestroy]
        }
        var payload: [String: AyuBridgeValue] = ["account": .integer(account.index), "account_identity": .string(account.identity.uuidString)]
        if let dialogID { payload["dialog_id"] = .integer(dialogID) }
        let arguments: [AyuBridgeValue] = [.string(identity.uuidString), .object(payload)]
        for method in methods {
            for (owner, subscription) in subscriptions[method] ?? [:] {
                guard let generation = generations[owner], state.generations[owner] == generation, alreadyVisible[owner] != generation,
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
        self.deliveryEpoch.revoke()
        self.deliveryEpoch = Epoch()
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
