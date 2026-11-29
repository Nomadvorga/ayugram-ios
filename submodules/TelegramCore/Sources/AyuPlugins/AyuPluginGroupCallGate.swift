import Foundation
import SwiftSignalKit

/// How the person starts a chat's voice chat, as Android's `VoIPHelper` is entered: `join` is
/// `startCall(chat, …)` for a voice chat that exists, `create` is `showGroupCallAlert` from the
/// profile and `recreate` the same from the chat's service message; both go on to `startCall`
/// with `createCall` set.
public enum AyuPluginGroupCallStart: String {
    case join, create, recreate
}

/// Where the app asks before it joins or creates a voice chat. `isActive` is read on the caller's
/// thread and must be cheap; while it is false nothing else here runs. `intercept` may be called on
/// any queue and calls its completion exactly once, within a bounded time, with false when a plugin
/// skipped the call.
public final class AyuPluginGroupCallStartHook {
    let isActive: () -> Bool
    let intercept: (Account, EnginePeer.Id, AyuPluginGroupCallStart, String?, @escaping (Bool) -> Void) -> Void

    public init(isActive: @escaping () -> Bool, intercept: @escaping (Account, EnginePeer.Id, AyuPluginGroupCallStart, String?, @escaping (Bool) -> Void) -> Void) {
        self.isActive = isActive
        self.intercept = intercept
    }
}

private let ayuPluginGroupCallStartHook = Atomic<AyuPluginGroupCallStartHook?>(value: nil)

/// Replaces the hook; nil when the plugin bridge is not bound.
public func ayuPluginSetGroupCallStartHook(_ hook: AyuPluginGroupCallStartHook?) {
    let _ = ayuPluginGroupCallStartHook.swap(hook)
}

/// Runs `start` unless a plugin that hooks Android's `VoIPHelper.startCall` or `showGroupCallAlert`
/// skips the call: at once while no plugin hooks calls, on the main queue otherwise. Called before
/// anything of the call is shown, so a skipped call leaves no progress or connecting screen behind.
public func ayuPluginGateGroupCallStart(account: Account, peerId: EnginePeer.Id, start kind: AyuPluginGroupCallStart, invite: String? = nil, _ start: @escaping () -> Void) {
    guard let hook = ayuPluginGroupCallStartHook.with({ $0 }), hook.isActive() else {
        start()
        return
    }
    hook.intercept(account, peerId, kind, invite, { proceed in
        Queue.mainQueue().async {
            if proceed {
                start()
            }
        }
    })
}
