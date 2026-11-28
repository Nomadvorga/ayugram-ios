import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// A reaction the user is setting or removing on one message, as a plugin hook on Android's
/// `SendMessagesHelper.sendReaction` sees it: before it is stored and queued for sending.
public struct AyuPluginHookedReaction {
    /// The boxed `Message` the reaction goes to.
    public let message: Data
    /// The reactions the message will have chosen.
    public let reactions: [MessageReaction.Reaction]
    /// The reaction being set: the first of `reactions` the account has not chosen yet. Nil for a removal.
    public let added: MessageReaction.Reaction?
    public let isLarge: Bool
    public let storeAsRecentlyUsed: Bool
}

/// Where `updateMessageReactionsInteractively` asks before it applies a reaction. `isActive` is
/// read on the caller's thread and must be cheap; while it is false nothing else here runs.
/// `intercept` may be called on any queue and calls its completion exactly once, within a
/// bounded time, with the `isLarge` flag to apply the reaction with.
public final class AyuPluginReactionSendHook {
    let isActive: () -> Bool
    let intercept: (Account, AyuPluginHookedReaction, @escaping (Bool) -> Void) -> Void

    public init(isActive: @escaping () -> Bool, intercept: @escaping (Account, AyuPluginHookedReaction, @escaping (Bool) -> Void) -> Void) {
        self.isActive = isActive
        self.intercept = intercept
    }
}

private let ayuPluginReactionSendHook = Atomic<AyuPluginReactionSendHook?>(value: nil)

/// Replaces the hook; nil when the plugin bridge is not bound.
public func ayuPluginSetReactionSendHook(_ hook: AyuPluginReactionSendHook?) {
    let _ = ayuPluginReactionSendHook.swap(hook)
}

/// `apply(isLarge)`, after the plugins that hook reactions had their say on the flag. Without
/// such a plugin, and for a call that sets the reactions of several messages at once (Android
/// has no such call), this is `apply(isLarge)` itself.
func ayuPluginHookedReactionSend(account: Account, messageIds: [MessageId], reactions: [UpdateMessageReaction], isLarge: Bool, storeAsRecentlyUsed: Bool, add: Bool, apply: @escaping (Bool) -> Signal<Never, NoError>) -> Signal<Never, NoError> {
    guard messageIds.count == 1, let hook = ayuPluginReactionSendHook.with({ $0 }), hook.isActive() else {
        return apply(isLarge)
    }
    let messageId = messageIds[0]
    return account.postbox.transaction { transaction -> AyuPluginHookedReaction? in
        guard messageId.namespace == Namespaces.Message.Cloud, let message = transaction.getMessage(messageId), let value = try? ayuPluginTLMessage(message) else {
            return nil
        }
        let current = message.effectiveReactions(isTags: message.areReactionsTags(accountPeerId: account.peerId)) ?? []
        var chosen = reactions.map(\.reaction)
        if add {
            // As `updateMessageReactionsInteractively` merges them.
            for reaction in current where !chosen.contains(reaction.value) {
                chosen.append(reaction.value)
            }
        }
        let selected = Set(current.filter(\.isSelected).map(\.value))
        return AyuPluginHookedReaction(message: AyuPluginTL.serialize(value), reactions: chosen, added: chosen.first(where: { !selected.contains($0) }), isLarge: isLarge, storeAsRecentlyUsed: storeAsRecentlyUsed)
    }
    |> mapToSignal { described -> Signal<Bool, NoError> in
        guard let described else {
            return .single(isLarge)
        }
        return Signal { subscriber in
            hook.intercept(account, described, { value in
                subscriber.putNext(value)
                subscriber.putCompletion()
            })
            return EmptyDisposable
        }
    }
    |> mapToSignal { isLarge -> Signal<Never, NoError> in
        return apply(isLarge)
    }
}
