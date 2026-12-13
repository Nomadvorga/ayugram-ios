import Foundation
import UIKit

/// Only the application's menu provider has the underlying screen and account bindings.
/// The host worker commits each subscription. Main takes a snapshot before sending.
final class AyuPluginChatLifecycle: AyuPluginHostProvider, AyuPluginDialogHost, AyuPluginOverlayHost, AyuPluginWindowSnapshotHost, @unchecked Sendable {
    enum Method: String, CaseIterable { case onResume, onBecomeFullyVisible, onPause, onBecomeFullyHidden }
    private let operations = ["telegram.hooks.chat_lifecycle"]
    private let base: AyuPluginMenuHostProvider
    private let lock = NSLock()
    private var observers: [Method: [String: AyuBridgeNativeCallback]] = [:]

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
              let reference = arguments["callback"], reference == .null || reference["$callback"].string != nil else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid chat visibility subscription")
        }
        let callback = reference == .null ? nil : try context.callback(reference)
        return AyuBridgeProviderResult(.value(.null), rollback: { callback?.release() }, commit: { _ in
            self.replace(pluginID, method, callback)
        })
    }

    private func replace(_ owner: String, _ method: Method, _ callback: AyuBridgeNativeCallback?) {
        self.lock.lock()
        let previous = self.observers[method]?[owner]
        self.observers[method, default: [:]][owner] = callback
        if self.observers[method]?.isEmpty == true { self.observers.removeValue(forKey: method) }
        self.lock.unlock()
        if previous?.id != callback?.id { previous?.release() }
    }

    func detach(pluginID: String) {
        for method in Method.allCases { self.replace(pluginID, method, nil) }
        self.base.detach(pluginID: pluginID)
    }

    func snapshot() -> [Method: [String: AyuBridgeNativeCallback]] {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.observers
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
