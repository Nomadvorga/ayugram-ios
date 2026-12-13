import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import AccountContext

// MARK: AyuGram
public var maximumSwiftgramNumberOfAccounts: Int {
    let defaults = UserDefaults.standard
    if defaults.bool(forKey: "ayu.plugin.runtime.unlim_accounts") { return 999 }
    if defaults.bool(forKey: "ayu.plugin.runtime.accounts_limit_16") { return 16 }
    return 500
}
public let maximumSafeNumberOfAccounts = 6
public var maximumNumberOfAccounts: Int { maximumSwiftgramNumberOfAccounts }
public var maximumPremiumNumberOfAccounts: Int { maximumSwiftgramNumberOfAccounts }

public func activeAccountsAndPeers(context: AccountContext, includePrimary: Bool = false, includeHidden: Bool = false) -> Signal<((AccountContext, EnginePeer)?, [(AccountContext, EnginePeer, Int32)]), NoError> {
    let sharedContext = context.sharedContext
    return context.sharedContext.activeAccountContexts
    |> mapToSignal { primary, activeAccounts, _ -> Signal<((AccountContext, EnginePeer)?, [(AccountContext, EnginePeer, Int32)]), NoError> in
        var accounts: [Signal<(AccountContext, EnginePeer, Int32)?, NoError>] = []
        func accountWithPeer(_ context: AccountContext) -> Signal<(AccountContext, EnginePeer, Int32)?, NoError> {
            let unreadMode = Signal<Bool, NoError> { subscriber in
                let refresh = { subscriber.putNext(UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.shareui_accountunread")) }
                let token = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { event in
                    if event.object as? String == "shareui_accountunread" { refresh() }
                }
                refresh()
                return ActionDisposable { NotificationCenter.default.removeObserver(token) }
            }
            let unread = unreadMode |> mapToSignal { enabled -> Signal<(Int32, RenderedTotalUnreadCountType), NoError> in
                if enabled {
                    return context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.TotalReadCounters())
                    |> map { counters in (counters.count(for: .filtered, in: .messages, with: .all), .filtered) }
                }
                return renderedTotalUnreadCount(accountManager: sharedContext.accountManager, engine: context.engine)
            }
            return combineLatest(context.account.postbox.peerView(id: context.account.peerId), unread)
            |> map { view, totalUnreadCount -> (EnginePeer?, Int32) in
                return (view.peers[view.peerId].flatMap(EnginePeer.init) ?? EnginePeer.init(TelegramUser(id: view.peerId, accessHash: nil, firstName: "RESTORED", lastName: "\(view.peerId.id._internalGetInt64Value())", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: UserInfoFlags(), emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)), totalUnreadCount.0)
            }
            |> distinctUntilChanged { lhs, rhs in
                if lhs.0 != rhs.0 {
                    return false
                }
                if lhs.1 != rhs.1 {
                    return false
                }
                return true
            }
            |> map { peer, totalUnreadCount -> (AccountContext, EnginePeer, Int32)? in
                if let peer = peer {
                    return (context, peer, totalUnreadCount)
                } else {
                    return nil
                }
            }
        }
        for (_, context, _) in activeAccounts {
            accounts.append(accountWithPeer(context))
        }
        
        let hiddenIDs = Signal<Set<Int64>, NoError> { subscriber in
            let refresh = {
                let key = "ayu.plugin.runtime.account_hider"
                let text = UserDefaults.standard.bool(forKey: key) ? UserDefaults.standard.string(forKey: key + ".hidden_ids") ?? "" : ""
                subscriber.putNext(Set(text.split { $0 == "," || $0.isWhitespace }.compactMap { Int64($0) }))
            }
            let token = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { event in
                if event.object as? String == "account_hider" { refresh() }
            }
            refresh()
            return ActionDisposable { NotificationCenter.default.removeObserver(token) }
        }
        return combineLatest(combineLatest(accounts), includeHidden ? .single(Set<Int64>()) : hiddenIDs)
        |> map { accounts, hidden -> ((AccountContext, EnginePeer)?, [(AccountContext, EnginePeer, Int32)]) in
            var primaryRecord: (AccountContext, EnginePeer)?
            if let first = accounts.filter({ $0?.0.account.id == primary?.account.id }).first, let (account, peer, _) = first {
                primaryRecord = (account, peer)
            }
            let accountRecords: [(AccountContext, EnginePeer, Int32)] = (includePrimary ? accounts : accounts.filter({ $0?.0.account.id != primary?.account.id })).compactMap({ $0 })
            return (primaryRecord, accountRecords.filter { row in
                row.0.account.id == primary?.account.id || !hidden.contains(row.0.account.peerId.id._internalGetInt64Value())
            })
        }
    }
}

// MARK: AyuGram
public func getContextForUserId(context: AccountContext, userId: Int64) -> Signal<AccountContext?, NoError> {
    if context.account.peerId.id._internalGetInt64Value() == userId {
        return .single(context)
    }
    return context.sharedContext.activeAccountContexts
    |> take(1)
    |> map { _, activeAccounts, _ -> AccountContext? in
        if let account = activeAccounts.first(where: { $0.1.account.peerId.id._internalGetInt64Value() == userId }) {
            return account.1
        }
        return nil
    }
}
