import Foundation
import UIKit

/// Only the application's menu provider has the underlying screen and account bindings.
/// The host worker commits each subscription. Main takes a snapshot before sending.
final class AyuPluginChatLifecycle: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, AyuPluginWindowSnapshotHost, @unchecked Sendable {
    enum Method: String, CaseIterable, Sendable { case onResume, onBecomeFullyVisible, onPause, onBecomeFullyHidden }
    private final class Epoch: @unchecked Sendable {
        private let lock = NSLock()
        private var live = true
        var isCurrent: Bool {
            self.lock.lock(); defer { self.lock.unlock() }
            return self.live
        }
        func revoke() { self.lock.lock(); self.live = false; self.lock.unlock() }
    }
    private struct Subscription: Sendable {
        let callback: AyuBridgeNativeCallback
        let epoch = Epoch()
    }
    struct Snapshot: Sendable {
        let methods: Set<Method>
        fileprivate let deliver: @Sendable ([Method], [String: String], [AyuBridgeValue]) -> Void

        func send(methods: [Method], generations: [String: String], arguments: [AyuBridgeValue]) {
            self.deliver(methods, generations, arguments)
        }
    }
    private let operations = ["telegram.hooks.chat_lifecycle"]
    private let base: AyuPluginMenuHostProvider
    private let lock = NSLock()
    private var observers: [Method: [String: Subscription]] = [:]
    private var deliveryEpoch = Epoch()

    init(_ base: AyuPluginMenuHostProvider) { self.base = base }

    var capabilities: [String] {
        let available = self.base.capabilities
        let supportsChat = available.contains("telegram.screen") && available.contains("telegram.navigation.open") && available.contains("telegram.peer")
        return supportsChat ? available + self.operations : available
    }

    func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        try self.base.call(pluginID: pluginID, operation: operation, arguments: arguments)
    }

    func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard self.operations.contains(operation) else {
            return try self.base.prepareCall(pluginID: pluginID, operation: operation, arguments: arguments, context: context)
        }
        guard !Thread.isMainThread, context.pluginID == pluginID, arguments.count == 2,
              let name = arguments["method"]?.string, let method = Method(rawValue: name),
              let reference = arguments["callback"], reference == .null || (reference.object?.count == 1 && reference["$callback"].string?.isEmpty == false) else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid chat visibility subscription")
        }
        // Each Python callback closes over one method; the payload carries no method name.
        // The host releases by ID, so even rollback of a duplicate must leave the live ID alone.
        if let id = reference["$callback"].string {
            self.lock.lock()
            let existing = self.observers.first { $0.value[pluginID]?.callback.id == id }?.key
            self.lock.unlock()
            if let existing {
                guard existing == method else {
                    throw AyuBridgeFailure("invalid_arguments", "Chat callback already belongs to another method")
                }
                return AyuBridgeProviderResult(.value(.null))
            }
        }
        let callback = reference == .null ? nil : try context.callback(reference)
        return AyuBridgeProviderResult(.value(.null), rollback: { callback?.release() }, commit: { _ in
            self.replace(pluginID, method, callback)
        })
    }

    private func replace(_ owner: String, _ method: Method, _ callback: AyuBridgeNativeCallback?) {
        self.lock.lock()
        let previous = self.observers[method]?[owner]
        guard previous?.callback.id != callback?.id else { self.lock.unlock(); return }
        previous?.epoch.revoke()
        self.observers[method, default: [:]][owner] = callback.map { Subscription(callback: $0) }
        if self.observers[method]?.isEmpty == true { self.observers.removeValue(forKey: method) }
        self.lock.unlock()
        previous?.callback.release()
    }

    func detach(pluginID: String) {
        for method in Method.allCases { self.replace(pluginID, method, nil) }
        self.base.detach(pluginID: pluginID)
    }

    func snapshot() -> Snapshot {
        self.lock.lock()
        let observers = self.observers, epoch = self.deliveryEpoch
        self.lock.unlock()
        return Snapshot(methods: Set(observers.keys), deliver: { methods, generations, arguments in
            for method in methods {
                for (owner, subscription) in observers[method] ?? [:] {
                    guard let generation = generations[owner], subscription.callback.id.hasPrefix(generation + ":") else { continue }
                    let subscriptionEpoch = subscription.epoch
                    subscription.callback.send(arguments, ifCurrent: { epoch.isCurrent && subscriptionEpoch.isCurrent })
                }
            }
        })
    }

    /// Account, lock and application changes expire unsent snapshots while
    /// preserving observer registrations for later native events.
    func reset() {
        self.lock.lock()
        self.deliveryEpoch.revoke()
        self.deliveryEpoch = Epoch()
        self.lock.unlock()
    }

    func reserveDialogToken(_ token: String, pluginID: String) throws { try self.base.reserveDialogToken(token, pluginID: pluginID) }
    @MainActor func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
        try self.base.presentBridgeDialog(controller, token: token, pluginID: pluginID)
    }
    func dismissBridgeDialog(token: String, pluginID: String) { self.base.dismissBridgeDialog(token: token, pluginID: pluginID) }
    @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { self.base.bridgeOverlayParent(pluginID: pluginID) }
    var bridgeWindowSnapshotAvailable: Bool { self.base.bridgeWindowSnapshotAvailable }
    @MainActor func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage {
        try self.base.bridgeWindowSnapshot(pluginID: pluginID, source: source, size: size)
    }
}
