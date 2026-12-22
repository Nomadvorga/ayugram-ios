import Foundation
import UIKit

/// Public identity/profile values only. No access hashes, phone numbers, paths,
/// account objects, authentication state or credentials cross this boundary.
public struct AyuPluginAccountSnapshot: Sendable {
    public let index: Int64
    public let identity: UUID
    public let userID: Int64
    public let user: [String: AyuBridgeValue]?
    /// Whether the account's own user has Telegram Premium; false until the app knows the user.
    public let isPremium: Bool
    public init(index: Int64, identity: UUID, userID: Int64, firstName: String? = nil, lastName: String? = nil, username: String? = nil,
                isPremium: Bool = false) {
        self.index = index; self.identity = identity; self.userID = userID; self.isPremium = isPremium
        self.user = firstName.map { first in ["id": .integer(userID), "first_name": .string(String(first.prefix(256))),
            "last_name": .string(String((lastName ?? "").prefix(256))), "username": username.map { .string(String($0.prefix(256))) } ?? .null] }
    }
    var state: [String: AyuBridgeValue] { ["accountIndex": .integer(self.index), "accountIdentity": .string(self.identity.uuidString)] }
}

/// The app supplies the actual visible screen. A nil dialogID means this is not
/// a peer chat. Screen identities must change when the controller/account changes.
public struct AyuPluginScreenSnapshot: Sendable {
    public let identity: UUID
    public let accountIndex: Int64
    public let dialogID: Int64?
    public let isGroup: Bool
    public let isChannel: Bool
    /// Screen kind, topic and chat mode for `telegram.screen`; nil when the app does not describe them.
    public let telegram: AyuPluginTelegramScreen?
    public init(identity: UUID, accountIndex: Int64, dialogID: Int64? = nil, isGroup: Bool = false, isChannel: Bool = false,
                telegram: AyuPluginTelegramScreen? = nil) {
        self.identity = identity; self.accountIndex = accountIndex; self.dialogID = dialogID
        self.isGroup = isGroup; self.isChannel = isChannel; self.telegram = telegram
    }
    var state: [String: AyuBridgeValue] { ["screenIdentity": .string(self.identity.uuidString), "accountIndex": .integer(self.accountIndex)] }
}

/// The visible history is owned by TelegramUI. No view or controller leaves main.
@MainActor public protocol AyuPluginChatHistory: AnyObject {
    var pluginHistoryIdentity: UUID { get }
    func pluginCanScroll(_ direction: Int32) -> Bool
    func pluginScroll(_ dy: Int32, generation: UUID, isCurrent: @escaping @MainActor () -> Bool)
}

/// Compiled account/context/UI adapter. Native account snapshots are pushed by
/// TelegramUI; UI closures are used only on main and never run Python there.
/// The default service installs this provider, but absent bindings fail closed.
public struct AyuPluginSendHook: Sendable {
    public let pluginID: String
    public let callbackID: String
    public let priority: Int
}

public protocol AyuPluginSendHookSource: AnyObject, Sendable {
    func sendHooks() -> [AyuPluginSendHook]
}

public final class AyuPluginApplicationBridge: AyuPluginHostProvider, AyuPluginSendHookSource, AyuPluginDialogHost, AyuPluginOverlayHost, @unchecked Sendable {
    public static let shared = AyuPluginApplicationBridge()
    private let operations = ["client.call", "ui.present", "hooks.register", "hooks.unregister", "hooks.activity_context", "intents.launch"]
    public var capabilities: [String] {
        self.presentation.hasStrings ? self.operations + ["resources.strings"] : self.operations
    }
    /// Pickers, the share sheet and links started by plugin intents (`intents.launch`).
    let intents = AyuPluginIntentBridge()
    private let lock = NSLock()
    private var accounts: [Int64: AyuPluginAccountSnapshot] = [:]
    private let applicationIdentity = UUID()
    private var selected: Int64?
    private var ownerGenerations: [String: UUID] = [:]
    private struct SendHook { let owner: String; let callbackID: String; let priority: Int; let order: UInt64 }
    private var sendHooksByToken: [String: SendHook] = [:]
    private var pendingSendHooks: [String: Reservation] = [:]
    private var sendHookOrder: UInt64 = 0
    private struct Reservation { let owner: String; let generation: UUID; var bulletin = false }
    private var reservations: [String: Reservation] = [:]
    /// Dialogs a plugin may have on screen at once, over one another (Android stacks them: a game's board, a
    /// confirmation over it, the result and a spinner are four), and in all plugins together. Each is one view
    /// controller; the views inside are the plugin's and have their own bounds.
    static let maximumDialogsPerPlugin = 8
    static let maximumDialogs = 32
    /// Bulletins and toasts a plugin has asked for and the main thread has not drawn or expired yet. They are
    /// counted apart from dialogs: a bulletin over a full stack of dialogs is ordinary. On screen a plugin's new
    /// bulletin replaces its previous one, as Android's does, so only a burst main cannot keep up with reaches this.
    static let maximumBulletinsPerPlugin = 16
    static let maximumBulletins = 64
    private var clipboardReservations: [String: Reservation] = [:]
    private struct URLReservation {
        let owner: String
        let generation: UUID
        let account: AyuPluginAccountSnapshot
        let screen: AyuPluginScreenSnapshot
        let url: URL
    }
    private var urlReservations: [String: URLReservation] = [:]
    private var scrollReservations: [UUID: Reservation] = [:]
    private var historyBound = false
    @MainActor private var historySource: (() -> AyuPluginChatHistory?)?
    @MainActor private var historyEpoch = UUID()
    private let clipboardWriter: @MainActor @Sendable (String) -> Void
    /// The pasteboard's text; with `true` only whether there is text (any non-nil string).
    private let clipboardReader: @MainActor @Sendable (Bool) -> String?
    static let clipboardReadBytes = 262_144
    // Descriptor ids are stable host-owned state; every show gets a fresh token.
    private var feedbackTokens: [String: String] = [:]
    private struct Observation { let event: Int64; let sink: AyuBridgeNativeCallback }
    private var observations: [String: [String: Observation]] = [:]
    @MainActor private var screenSource: (() -> AyuPluginScreenSnapshot?)?
    @MainActor private var viewerSource: (() -> Bool?)?
    private var viewerBound = false
    @MainActor private var localeIdentifierSource: (() -> String)?
    @MainActor private var presenterSource: (() -> UIViewController?)?
    /// Stands for the application's window where none can exist (a test runner without a window scene).
    @MainActor var windowStandIn: UIView?
    /// The application's picture of its window for plugins (`window.snapshot`): nil until the app binds one, and
    /// the operation is declared only while it is bound. See `bindWindowSnapshot`.
    @MainActor private var windowSnapshotSource: ((UIView, CGRect?, CGSize) throws -> CGImage)?
    private var windowSnapshotBound = false
    /// The application's window as plugins measure it (`window.metrics`, `Configuration`, the bar heights) and
    /// draw over it: the window of the bound presenter. One definition, so those sizes cannot disagree.
    @MainActor private func applicationWindow() -> UIView? { self.windowStandIn ?? self.presenterSource?()?.viewIfLoaded?.window }
    @MainActor private var urlOpenerSource: ((AyuPluginScreenSnapshot, URL) -> Void)?
    @MainActor private var screenCloserSource: ((AyuPluginScreenSnapshot, Bool) -> Void)?
    // Read by worker-side preparation; written by bindScreen under `lock`.
    private var urlRouteBound = false
    private var closeRouteBound = false
    @MainActor private var alertPresenter: ((UIAlertController) -> Void)?
    @MainActor private var dialogs: [String: UIViewController] = [:]
    /// A dialog that was told to leave and is still in UIKit's presentation chain: on its way out, or a "ghost"
    /// closed under a dialog that stays (`AyuPluginModalStack`).
    private struct Departure { let controller: UIViewController; var ghost: Bool; var since: CFTimeInterval; var retries = 0; var keepUntil: CFTimeInterval }
    @MainActor private var departures: [ObjectIdentifier: Departure] = [:]
    /// A dialog accepted while the top of the chain was leaving or still appearing: presented once that settled.
    private struct WaitingDialog { let token: String; let controller: UIViewController; let deadline: CFTimeInterval }
    @MainActor private var waiting: [WaitingDialog] = []
    /// When each dialog's presentation was issued, to tell one UIKit has not started showing from one that is gone.
    @MainActor private var issuedAt: [ObjectIdentifier: CFTimeInterval] = [:]
    @MainActor private var reconcileScheduled = false
    @MainActor private var reconcileUntil: CFTimeInterval = 0
    /// How long a dialog waits for the one before it to leave or to finish appearing.
    static let stackPatience: CFTimeInterval = 3
    /// How long UIKit gets to perform a dismissal before it is issued again.
    static let dismissalGrace: CFTimeInterval = 0.45
    @MainActor private var bulletins: [String: UIView] = [:]
    @MainActor private var bulletinScreens: [String: AyuPluginScreenSnapshot] = [:]
    @MainActor private var appBulletin: UIView?
    @MainActor private var appBulletinGeneration: Int = 0

    /// The app's presentation theme and interface language, bound by the application binding.
    public let presentation = AyuPluginPresentation()

    public init() {
        self.clipboardWriter = { UIPasteboard.general.string = $0 }
        // `hasStrings` does not touch the content; reading `string` is what iOS notices or asks the user about.
        self.clipboardReader = { peek in peek ? (UIPasteboard.general.hasStrings ? "" : nil) : UIPasteboard.general.string }
    }

    // Synthetic tests exercise commit/revoke without touching the device pasteboard.
    init(clipboardWriter: @escaping @MainActor @Sendable (String) -> Void,
         clipboardReader: @escaping @MainActor @Sendable (Bool) -> String? = { _ in nil }) {
        self.clipboardWriter = clipboardWriter
        self.clipboardReader = clipboardReader
    }

    /// Called from the app's real active-account signals, on main. Indices are
    /// process-stable slots, not Android account storage or AccountRecordId bits.
    @MainActor public func updateAccounts(_ accounts: [AyuPluginAccountSnapshot], selected: Int64?) {
        guard accounts.count <= 64, Set(accounts.map(\.index)).count == accounts.count,
              accounts.allSatisfy({ $0.index >= 0 && $0.userID > 0 }) else { return }
        self.lock.lock()
        let previousIdentity = self.selected.flatMap { self.accounts[$0]?.identity }
        self.accounts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.index, $0) })
        self.selected = selected.flatMap { self.accounts[$0] == nil ? nil : $0 }
        let changedAccount = previousIdentity != self.selected.flatMap { self.accounts[$0]?.identity }
        let selectedIndex = self.selected
        self.lock.unlock()
        if changedAccount {
            self.invalidatePresentations()
            if let selectedIndex { self.accountChanged(selectedIndex) }
        }
    }

    /// Explicit app-owned root only. No key-window discovery or private APIs.
    @MainActor public func bindScreen(screen: @escaping () -> AyuPluginScreenSnapshot?, presenter: @escaping () -> UIViewController?, presentAlert: ((UIAlertController) -> Void)? = nil,
                                      openURL: ((AyuPluginScreenSnapshot, URL) -> Void)? = nil,
                                      closeScreen: ((AyuPluginScreenSnapshot, Bool) -> Void)? = nil,
                                      localeIdentifier: (() -> String)? = nil, photoViewerVisible: (() -> Bool?)? = nil,
                                      chatHistory: (() -> AyuPluginChatHistory?)? = nil) {
        self.invalidatePresentations()
        self.screenSource = screen; self.presenterSource = presenter; self.alertPresenter = presentAlert; self.urlOpenerSource = openURL
        self.screenCloserSource = closeScreen
        self.localeIdentifierSource = localeIdentifier
        self.viewerSource = photoViewerVisible
        self.historySource = chatHistory
        self.lock.lock()
        self.historyBound = chatHistory != nil
        self.urlRouteBound = openURL != nil
        self.closeRouteBound = closeScreen != nil
        self.viewerBound = photoViewerVisible != nil
        self.lock.unlock()
    }

    /// Lets plugins copy the window that shows the bound screen (`PixelCopy`, `getDecorView().draw`). `source` gets
    /// that window, the part asked for in points (nil: all) and the size of the picture in pixels. It must throw
    /// `screen_unavailable` while a secret chat or copy-protected content is on screen, send no screenshot notice,
    /// and take the picture with `AyuBridgeWindowSnapshot.capture` only. Bind before any plugin loads: the SDK
    /// refuses to load a plugin while the host's operations differ from what running plugins were given.
    @MainActor public func bindWindowSnapshot(_ source: ((UIView, CGRect?, CGSize) throws -> CGImage)?) {
        self.windowSnapshotSource = source
        self.lock.lock(); self.windowSnapshotBound = source != nil; self.lock.unlock()
    }

    /// Lock/background/account transitions remove only bridge-owned UI. No
    /// dismissal callbacks are fabricated for revoked presentations.
    @MainActor public func invalidatePresentations() {
        self.historyEpoch = UUID()
        self.lock.lock(); let tokens = Array(self.reservations.keys); self.reservations.removeAll(); self.feedbackTokens.removeAll(); self.clipboardReservations.removeAll(); self.urlReservations.removeAll()
        self.scrollReservations.removeAll()
        self.lock.unlock()
        self.removePresentations(tokens)
        self.intents.invalidate()
    }

    /// App-owned feedback for native adapters. It uses the same explicit
    /// presenter as plugin bulletins but has no plugin reservation or callback.
    @MainActor public func showBulletin(_ text: String, style: String = "simple", in hostView: UIView? = nil) {
        // Over the plugin's topmost dialog: a notice drawn on the screen below would be covered by it.
        let view = hostView ?? self.feedbackSurface()
        guard text.utf8.count <= 4096, !text.isEmpty, let view, view.window != nil else { return }
        self.appBulletin?.removeFromSuperview()
        self.appBulletinGeneration += 1
        let generation = self.appBulletinGeneration
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textAlignment = .center
        label.isAccessibilityElement = true
        let container = UIView()
        container.backgroundColor = style == "error" ? .systemRed : style == "success" ? .systemGreen : .darkGray
        container.layer.cornerRadius = 12
        container.addSubview(label)
        view.addSubview(container)
        container.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            container.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        ])
        self.appBulletin = container
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak container] in
            guard let self, let container, self.appBulletinGeneration == generation, self.appBulletin === container else { return }
            container.removeFromSuperview()
            self.appBulletin = nil
        }
    }

    public func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
        // This provider needs the host-owned context, including result wrapping.
        throw AyuBridgeFailure.unsupported(operation)
    }

    public func prepareCall(pluginID: String, operation: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread, context.pluginID == pluginID else { throw AyuBridgeFailure("wrong_thread", "Application adapter is worker-only") }
        if operation == "hooks.activity_context" {
            // PAUSE and STOP arrive after the screen has gone away. Window-dependent
            // members resolve the visible screen when used, just as for applicationContext.
            guard arguments.isEmpty else { throw Self.invalid() }
            return AyuBridgeProviderResult(.instance(className: Self.context, state: try self.applicationState()))
        }
        if operation == "resources.strings" {
            guard arguments.count == 1, let key = arguments["name"]?.string, (1...128).contains(key.utf8.count),
                  key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { throw Self.invalid() }
            return AyuBridgeProviderResult(.value(.string(try self.presentation.string(named: key))))
        }
        if operation == "ui.present" { return try self.preparePresentation(arguments, context: context) }
        if operation == AyuPluginIntentBridge.operation { return try self.intents.prepareLaunch(arguments, context: context, environment: self.intentEnvironment()) }
        if operation == "hooks.register" { return try self.prepareSendHook(arguments, context: context) }
        if operation == "hooks.unregister" {
            guard Set(arguments.keys) == ["token"], let token = arguments["token"]?.string, UUID(uuidString: token) != nil else { throw Self.invalid() }
            self.lock.lock()
            let owner = self.sendHooksByToken[token]?.owner ?? self.pendingSendHooks[token]?.owner
            self.lock.unlock()
            guard owner == nil || owner == pluginID else { throw AyuBridgeFailure("invalid_handle", "Send hook token belongs to another plugin") }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in self.removeSendHook(token: token, owner: pluginID) })
        }
        guard operation == "client.call", Set(arguments.keys) == ["name", "args", "kwargs"],
              let name = arguments["name"]?.string, let args = arguments["args"]?.array,
              let kwargs = arguments["kwargs"]?.object else { throw AyuBridgeFailure("invalid_arguments", "Invalid client helper arguments") }
        if name == "get_chat_list_view" {
            guard args.count == 1, Set(kwargs.keys).subtracting(["thread_id"]) == ["account", "dialog_id", "topic_id", "chat_mode"],
                  kwargs.values.allSatisfy({ if case .integer = $0 { return true }; return false }) else { throw Self.invalid() }
            let fragment = try context.snapshot(of: args[0])
            guard fragment.className == Self.fragment else { throw Self.invalid() }
            let state = fragment.state
            guard state["accountIndex"] == kwargs["account"], state["chat"]?.object == kwargs else { throw Self.historyUnavailable() }
            try DispatchQueue.main.sync { _ = try self.visibleHistory(state) }
            return AyuBridgeProviderResult(.instance(className: Self.chatList, state: state))
        }
        if name == "copy_to_clipboard" {
            guard kwargs.isEmpty, args.count == 1, let text = args[0].string, text.utf8.count <= 65_536 else { throw Self.invalid() }
            return try self.prepareClipboard(text, owner: pluginID)
        }
        if name == "read_clipboard" {
            // `{peek: true}` answers whether the pasteboard holds text; `{peek: false}` its text or null.
            guard args.isEmpty, Set(kwargs.keys) == ["peek"], let peek = kwargs["peek"]?.bool else { throw Self.invalid() }
            guard let screen = self.currentScreen() else { throw AyuBridgeFailure("screen_unavailable", "Clipboard requires a visible screen") }
            _ = try self.account(.integer(screen.accountIndex))
            let text = DispatchQueue.main.sync { self.clipboardReader(peek) }
            if peek { return AyuBridgeProviderResult(.value(.object(["text": .bool(text != nil)]))) }
            guard (text?.utf8.count ?? 0) <= Self.clipboardReadBytes else { throw AyuBridgeFailure("resource_limit", "Clipboard text is too large") }
            return AyuBridgeProviderResult(.value(.object(["text": text.map { .string($0) } ?? .null])))
        }
        guard args.isEmpty else { throw Self.invalid() }
        switch name {
        case "get_selected_account":
            guard kwargs.isEmpty else { throw Self.invalid() }
            return AyuBridgeProviderResult(.value(.integer(try self.account(nil).index)))
        case "get_user_config":
            guard Set(kwargs.keys).isSubset(of: ["account"]) else { throw Self.invalid() }
            return AyuBridgeProviderResult(.instance(className: Self.userConfig, state: try self.account(kwargs["account"]).state))
        case "get_messages_controller":
            guard Set(kwargs.keys).isSubset(of: ["account"]) else { throw Self.invalid() }
            return AyuBridgeProviderResult(.instance(className: Self.messagesController, state: try self.account(kwargs["account"]).state))
        case "get_account_instance":
            guard Set(kwargs.keys).isSubset(of: ["account"]) else { throw Self.invalid() }
            return AyuBridgeProviderResult(.instance(className: Self.accountInstance, state: try self.account(kwargs["account"]).state))
        case "get_last_fragment":
            guard kwargs.isEmpty else { throw Self.invalid() }
            return try DispatchQueue.main.sync {
                guard let screen = self.screenSource?() else { return AyuBridgeProviderResult(.value(.null)) }
                let account = try self.account(.integer(screen.accountIndex))
                var state = screen.state
                if let chat = Self.chatDetails(screen), let history = self.historySource?() {
                    state["chat"] = .object(chat)
                    state["accountIdentity"] = .string(account.identity.uuidString)
                    state["historyIdentity"] = .string(history.pluginHistoryIdentity.uuidString)
                    state["historyEpoch"] = .string(self.historyEpoch.uuidString)
                }
                return AyuBridgeProviderResult(.instance(className: Self.fragment, state: state))
            }
        case "get_notification_center":
            guard Set(kwargs.keys).isSubset(of: ["account"]) else { throw Self.invalid() }
            guard kwargs["account"] == nil || kwargs["account"] == .null else { throw AyuBridgeFailure.unsupported("account-scoped NotificationCenter") }
            return AyuBridgeProviderResult(.instance(className: Self.notificationCenter, state: Self.notificationCenterState))
        default: throw AyuBridgeFailure.unsupported("client_utils." + name)
        }
    }

    public func detach(pluginID: String) {
        self.lock.lock()
        self.ownerGenerations.removeValue(forKey: pluginID)
        self.clipboardReservations = self.clipboardReservations.filter { $0.value.owner != pluginID }
        self.urlReservations = self.urlReservations.filter { $0.value.owner != pluginID }
        self.scrollReservations = self.scrollReservations.filter { $0.value.owner != pluginID }
        self.observations.removeValue(forKey: pluginID)
        self.intents.detach(pluginID: pluginID)
        let hookTokens = self.sendHooksByToken.filter { $0.value.owner == pluginID }.map(\.key)
        for token in hookTokens { self.sendHooksByToken.removeValue(forKey: token) }
        let pendingTokens = self.pendingSendHooks.filter { $0.value.owner == pluginID }.map(\.key)
        for token in pendingTokens { self.pendingSendHooks.removeValue(forKey: token) }
        let tokens = self.reservations.filter { $0.value.owner == pluginID }.map(\.key)
        for token in tokens { self.reservations.removeValue(forKey: token) }
        let revoked = Set(tokens)
        self.feedbackTokens = self.feedbackTokens.filter { !revoked.contains($0.value) }
        self.lock.unlock()
        DispatchQueue.main.async { self.removePresentations(tokens) }
    }

    private static let chatList = "org.telegram.ui.Components.RecyclerListView"
    private static func historyUnavailable() -> AyuBridgeFailure {
        AyuBridgeFailure("screen_unavailable", "The chat history is no longer visible")
    }

    private static func chatDetails(_ screen: AyuPluginScreenSnapshot) -> [String: AyuBridgeValue]? {
        guard let detail = screen.telegram, detail.kind == .chat, let id = screen.dialogID,
              id != 0, id != Int64.min, detail.dialogID == id else { return nil }
        var chat: [String: AyuBridgeValue] = ["account": .integer(screen.accountIndex), "dialog_id": .integer(id),
                "topic_id": .integer(Int64(detail.topicID ?? 0)), "chat_mode": .integer(Int64(detail.chatMode ?? 0))]
        if let thread = detail.discussionThreadID {
            guard thread > 0, detail.topicID == nil else { return nil }
            chat["thread_id"] = .integer(thread)
        }
        return chat
    }

    private static func validateHistory(_ state: [String: AyuBridgeValue]) throws {
        try Self.validateIdentityState(Self.feedbackScreenState(state), identity: "screenIdentity")
        guard state.count == 6, let chat = state["chat"]?.object, chat.count == (chat["thread_id"] == nil ? 4 : 5),
              chat["account"] == state["accountIndex"], case let .integer(id)? = chat["dialog_id"], id != 0, id != Int64.min,
               case let .integer(topic)? = chat["topic_id"], Int32(exactly: topic) != nil,
              chat["thread_id"] == nil || (topic == 0 && (chat["thread_id"]?.integer ?? 0) > 0),
              case let .integer(mode)? = chat["chat_mode"], Int32(exactly: mode) != nil,
              ["accountIdentity", "historyIdentity", "historyEpoch"].allSatisfy({ UUID(uuidString: state[$0]?.string ?? "") != nil }) else { throw Self.invalid() }
    }

    @MainActor private func visibleHistory(_ state: [String: AyuBridgeValue]) throws -> AyuPluginChatHistory {
        guard state["historyEpoch"]?.string == self.historyEpoch.uuidString,
              let screen = self.screenSource?(), screen.state == Self.feedbackScreenState(state),
              let details = Self.chatDetails(screen), details == state["chat"]?.object,
              let account = try? self.account(nil), account.index == screen.accountIndex,
              account.identity.uuidString == state["accountIdentity"]?.string,
              let history = self.historySource?(), history.pluginHistoryIdentity.uuidString == state["historyIdentity"]?.string else {
            throw Self.historyUnavailable()
        }
        return history
    }

    private func scrollIsCurrent(_ owner: String, _ generation: UUID) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.ownerGenerations[owner] == generation
    }

    private func prepareScroll(_ state: [String: AyuBridgeValue], args: [AyuBridgeValue], owner: String) throws -> AyuBridgeAdapterResult {
        guard !Thread.isMainThread, args.count == 2 || (args.count == 3 && args[2] == .null),
              args[0] == .integer(0), case let .integer(dy) = args[1], (-8192...8192).contains(dy) else { throw Self.invalid() }
        let account = try self.account(state: state)
        let token = UUID()
        self.lock.lock()
        guard self.historyBound, self.selected == account.index, self.accounts[account.index]?.identity == account.identity else {
            self.lock.unlock(); throw Self.historyUnavailable()
        }
        guard self.scrollReservations.count < 32, self.scrollReservations.values.filter({ $0.owner == owner }).count < 8 else {
            self.lock.unlock(); throw AyuBridgeFailure("resource_limit", "Chat scroll queue is full")
        }
        let generation = self.ownerGenerations[owner] ?? UUID()
        self.ownerGenerations[owner] = generation
        self.scrollReservations[token] = Reservation(owner: owner, generation: generation)
        self.lock.unlock()
        return .prepared(AyuBridgeProviderResult(.value(.null), rollback: {
            self.lock.lock(); self.scrollReservations.removeValue(forKey: token); self.lock.unlock()
        }, commit: { [self] _ in
            DispatchQueue.main.async { [self] in
                self.lock.lock()
                let pending = self.scrollReservations.removeValue(forKey: token)
                self.lock.unlock()
                guard pending?.generation == generation, self.scrollIsCurrent(owner, generation),
                      let history = try? self.visibleHistory(state), dy != 0 else { return }
                history.pluginScroll(Int32(dy), generation: generation) { [weak self, weak history] in
                    guard let self, let history, self.scrollIsCurrent(owner, generation) else { return false }
                    return (try? self.visibleHistory(state)) === history
                }
            }
        }))
    }

    private func prepareClipboard(_ text: String, owner: String) throws -> AyuBridgeProviderResult {
        guard let screen = self.currentScreen() else { throw AyuBridgeFailure("screen_unavailable", "Clipboard requires a visible screen") }
        let account = try self.account(.integer(screen.accountIndex))
        let token = UUID().uuidString
        self.lock.lock()
        guard self.clipboardReservations.count < 16,
              self.clipboardReservations.values.filter({ $0.owner == owner }).count < 4 else {
            self.lock.unlock(); throw AyuBridgeFailure("resource_limit", "Clipboard quota exceeded")
        }
        let generation = self.ownerGenerations[owner] ?? UUID()
        self.ownerGenerations[owner] = generation
        self.clipboardReservations[token] = Reservation(owner: owner, generation: generation)
        self.lock.unlock()
        return AyuBridgeProviderResult(.value(.null), rollback: {
            self.lock.lock(); self.clipboardReservations.removeValue(forKey: token); self.lock.unlock()
        }, commit: { _ in
            DispatchQueue.main.async {
                // Consume once even if the caller accidentally commits twice.
                self.lock.lock()
                let reservation = self.clipboardReservations.removeValue(forKey: token)
                let valid = reservation?.owner == owner && reservation?.generation == generation
                    && self.ownerGenerations[owner] == generation
                    && self.accounts[account.index]?.identity == account.identity
                self.lock.unlock()
                guard valid, let current = self.screenSource?(), current.identity == screen.identity,
                      current.accountIndex == screen.accountIndex else { return }
                self.clipboardWriter(text)
                self.showBulletin("Copied to clipboard")
            }
        })
    }

    /// `BaseFragment.finishFragment([animated])`: closes the screen the fragment handle stands for
    /// and answers true, or false for a handle whose screen is no longer the visible one (Android:
    /// a fragment that already finished). The screen is checked again when the queued effect runs.
    private func prepareFinishFragment(state: [String: AyuBridgeValue], arguments: [AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard arguments.isEmpty || (arguments.count == 1 && arguments[0].bool != nil) else { throw Self.invalid() }
        let animated = arguments.first?.bool ?? true
        self.lock.lock(); let bound = self.closeRouteBound; self.lock.unlock()
        guard bound else { throw AyuBridgeFailure("screen_unavailable", "The application's close route is not bound") }
        guard let screen = try? self.screen(state: state) else { return AyuBridgeProviderResult(.value(.bool(false))) }
        return AyuBridgeProviderResult(.value(.bool(true)), commit: { _ in
            DispatchQueue.main.async {
                guard let current = self.screenSource?(), current.identity == screen.identity,
                      current.accountIndex == screen.accountIndex else { return }
                // From a plugin's settings the fragment that finishes is the settings screen, as on Android.
                if AyuPluginScreenNavigationController.closeAll(animated: animated) { return }
                self.screenCloserSource?(screen, animated)
            }
        })
    }

    private func prepareBrowserOpenURL(_ contextValue: AyuBridgeValue, urlValue: AyuBridgeValue, owner: String,
                                       context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        let contextSnapshot = try context.snapshot(of: contextValue)
        guard [Self.fragment, Self.context].contains(contextSnapshot.className) else { throw Self.invalid() }
        guard self.isURLRouteBound() else { throw AyuBridgeFailure("screen_unavailable", "Telegram URL route is not bound") }
        // Resolve the owned immutable handle on the worker. Visibility is checked
        // by the queued effect so preparation never waits for the main thread.
        guard let identityString = contextSnapshot.state["screenIdentity"]?.string,
              let identity = UUID(uuidString: identityString),
              let accountIndex = contextSnapshot.state["accountIndex"]?.integer else { throw Self.invalid() }
        let screen = AyuPluginScreenSnapshot(identity: identity, accountIndex: accountIndex)
        let account = try self.account(.integer(screen.accountIndex))
        let url = try Self.browserURL(urlValue, context: context)
        let token = UUID().uuidString
        self.lock.lock()
        let generation = self.ownerGenerations[owner] ?? UUID()
        self.ownerGenerations[owner] = generation
        guard self.urlReservations.count < 16,
              self.urlReservations.values.filter({ $0.owner == owner }).count < 4 else {
            self.lock.unlock(); throw AyuBridgeFailure("resource_limit", "Browser URL dispatch quota exceeded")
        }
        self.urlReservations[token] = URLReservation(owner: owner, generation: generation, account: account, screen: screen, url: url)
        self.lock.unlock()
        return AyuBridgeProviderResult(.value(.null), rollback: {
            self.lock.lock(); self.urlReservations.removeValue(forKey: token); self.lock.unlock()
        }, commit: { _ in
            DispatchQueue.main.async {
                self.lock.lock()
                let reservation = self.urlReservations.removeValue(forKey: token)
                let valid: Bool
                if let reservation {
                    valid = reservation.owner == owner && reservation.generation == generation
                        && self.ownerGenerations[owner] == generation
                        && self.accounts[reservation.account.index]?.identity == reservation.account.identity
                } else {
                    valid = false
                }
                self.lock.unlock()
                guard valid, let reservation,
                      let current = self.screenSource?(),
                      // The application context names no screen: the link opens from the one that is visible now.
                      current.identity == reservation.screen.identity || reservation.screen.identity == self.applicationIdentity,
                      current.accountIndex == reservation.screen.accountIndex else { return }
                // Telegram opens a link in its own navigation, below the manager's modal screens: a chat or a page
                // opened from a plugin's settings would not be seen. Android pushes it over the settings; here they close.
                AyuPluginScreenNavigationController.closeAll(animated: true)
                self.urlOpenerSource?(current, reservation.url)
            }
        })
    }

    private func isURLRouteBound() -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.urlRouteBound
    }

    private static func browserURL(_ value: AyuBridgeValue, context: AyuBridgeAdapterContext) throws -> URL {
        let string: String
        if let supplied = value.string {
            string = supplied
        } else {
            guard value.object?["$handle"]?.string != nil else { throw Self.invalid() }
            let uri = try context.snapshot(of: value)
            guard uri.className == "android.net.Uri", let supplied = uri.state["value"]?.string else { throw Self.invalid() }
            string = supplied
        }
        guard string.utf8.count <= 8_192,
              string == string.trimmingCharacters(in: .whitespacesAndNewlines),
              let components = URLComponents(string: string),
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url, url.baseURL == nil else { throw Self.invalid() }
        guard scheme == "http" || scheme == "https" else { throw AyuBridgeFailure.unsupported("Browser.openUrl URL scheme") }
        if let port = components.port, !(1...65_535).contains(port) { throw Self.invalid() }
        return url
    }

    private func prepareSendHook(_ arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        guard let kind = arguments["kind"]?.string else { throw Self.invalid() }
        guard kind == "send_message" else { throw AyuBridgeFailure.unsupported("hook kind") }
        guard Set(arguments.keys) == ["kind", "priority", "callback"],
              let priority = arguments["priority"]?.integer, priority >= Int64(Int32.min), priority <= Int64(Int32.max),
              let callback = arguments["callback"] else { throw Self.invalid() }
        _ = try context.callback(callback)
        guard let callbackID = callback.object?["$callback"]?.string, !callbackID.isEmpty else { throw Self.invalid() }
        let owner = context.pluginID
        let token = UUID().uuidString
        self.lock.lock()
        let ownedCount = self.sendHooksByToken.values.filter { $0.owner == owner }.count
            + self.pendingSendHooks.values.filter { $0.owner == owner }.count
        guard ownedCount < 16, self.sendHooksByToken.count + self.pendingSendHooks.count < 256 else {
            self.lock.unlock(); throw AyuBridgeFailure("resource_limit", "Send hook quota exceeded")
        }
        let generation = self.ownerGenerations[owner] ?? UUID()
        self.ownerGenerations[owner] = generation
        self.pendingSendHooks[token] = Reservation(owner: owner, generation: generation)
        self.lock.unlock()
        return AyuBridgeProviderResult(.value(.string(token)), rollback: {
            self.lock.lock(); self.pendingSendHooks.removeValue(forKey: token); self.lock.unlock()
        }, commit: { _ in
            self.lock.lock()
            guard let reservation = self.pendingSendHooks.removeValue(forKey: token),
                  self.ownerGenerations[owner] == reservation.generation else { self.lock.unlock(); return }
            self.sendHookOrder &+= 1
            self.sendHooksByToken[token] = SendHook(owner: owner, callbackID: callbackID, priority: Int(priority), order: self.sendHookOrder)
            self.lock.unlock()
        })
    }

    private func removeSendHook(token: String, owner: String) {
        self.lock.lock()
        if self.sendHooksByToken[token]?.owner == owner { self.sendHooksByToken.removeValue(forKey: token) }
        if self.pendingSendHooks[token]?.owner == owner { self.pendingSendHooks.removeValue(forKey: token) }
        self.lock.unlock()
    }

    /// Snapshot used by the app's send path. Higher priority first, then
    /// registration order, matching the Android hook dispatcher.
    public func sendHooks() -> [AyuPluginSendHook] {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.sendHooksByToken.values.sorted { left, right in
            left.priority == right.priority ? left.order < right.order : left.priority > right.priority
        }.map { AyuPluginSendHook(pluginID: $0.owner, callbackID: $0.callbackID, priority: $0.priority) }
    }

    /// Account slots, the visible screen and the three-field send hooks as the Telegram plane reads them.
    func telegramEnvironment() -> AyuPluginTelegramBridge.Environment {
        AyuPluginTelegramBridge.Environment(account: { [weak self] index in
            guard let account = try? self?.account(.integer(index)) else { return nil }
            return AyuPluginTelegramAccount(index: account.index, identity: account.identity, userID: account.userID)
        }, screen: { [weak self] in self?.currentScreen() }, legacySendHooks: { [weak self] in self?.sendHooks() ?? [] })
    }

    private func account(_ value: AyuBridgeValue?) throws -> AyuPluginAccountSnapshot {
        self.lock.lock(); defer { self.lock.unlock() }
        let index: Int64?
        if value == nil || value == .null { index = self.selected }
        else { guard let supplied = value?.integer, supplied >= 0 else { throw Self.invalid() }; index = supplied }
        guard let index, let account = self.accounts[index] else { throw AyuBridgeFailure("account_unavailable", "Requested account is not active") }
        return account
    }

    private func account(state: [String: AyuBridgeValue]) throws -> AyuPluginAccountSnapshot {
        let account = try self.account(state["accountIndex"])
        guard state["accountIdentity"]?.string == account.identity.uuidString else { throw AyuBridgeFailure("invalid_handle", "Account identity expired") }
        return account
    }

    private var hasPhotoViewer: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.viewerBound
    }

    private func currentScreen() -> AyuPluginScreenSnapshot? {
        precondition(!Thread.isMainThread)
        return DispatchQueue.main.sync { self.screenSource?() }
    }

    /// The state of `ApplicationLoader.applicationContext` taken while no screen was visible. Android's application
    /// context exists for as long as the process: this one names no screen and stands for the visible one at each use.
    private func applicationState() throws -> [String: AyuBridgeValue] {
        ["screenIdentity": .string(self.applicationIdentity.uuidString), "accountIndex": .integer(try self.account(nil).index)]
    }

    private func screen(state: [String: AyuBridgeValue]) throws -> AyuPluginScreenSnapshot {
        if state["screenIdentity"]?.string == self.applicationIdentity.uuidString {
            guard let screen = self.currentScreen() else { throw AyuBridgeFailure("screen_unavailable", "No screen is visible") }
            _ = try self.account(.integer(screen.accountIndex))
            return screen
        }
        guard let screen = self.currentScreen(), state["screenIdentity"]?.string == screen.identity.uuidString,
              state["accountIndex"]?.integer == screen.accountIndex else { throw AyuBridgeFailure("screen_unavailable", "Screen context expired or is not visible") }
        _ = try self.account(.integer(screen.accountIndex))
        return screen
    }

    /// The bound screen, presenter and link route as `intents.launch` reads them.
    private func intentEnvironment() -> AyuPluginIntentBridge.Environment {
        AyuPluginIntentBridge.Environment(screen: { [unowned self] state in try self.screen(state: state) },
            // A picker or a share sheet goes over the plugin's topmost dialog, as an Android chooser does.
            visible: { [unowned self] in (self.screenSource?(), self.topPresenter()) },
            hasURLRoute: { [unowned self] in self.isURLRouteBound() },
            openURL: { [unowned self] screen, url in
                // As `Browser.openUrl`: the link opens below the manager's modal screens, so they close first.
                AyuPluginScreenNavigationController.closeAll(animated: true)
                self.urlOpenerSource?(screen, url)
            },
            notify: { [unowned self] text in self.showBulletin(text, style: "error") })
    }

    private func profile(_ account: AyuPluginAccountSnapshot) throws -> AyuBridgeAdapterResult {
        guard let user = account.user else { throw AyuBridgeFailure("data_unavailable", "Own profile snapshot is not ready") }
        return .instance(className: Self.user, state: user)
    }

    private func visibleChat(account: AyuPluginAccountSnapshot, id: Int64) -> AyuBridgeAdapterResult {
        guard let screen = self.currentScreen(), screen.accountIndex == account.index,
              let dialogID = screen.dialogID, dialogID < 0, dialogID != Int64.min,
              dialogID == -id else { return .value(.null) }
        return .instance(className: Self.chat, state: [
            "id": .integer(-dialogID), "broadcast": .bool(screen.isChannel), "megagroup": .bool(screen.isGroup)
        ])
    }

    public func classRegistry() throws -> AyuBridgeClassRegistry {
        let localeControllerAdapter = AyuBridgeClassAdapter(name: Self.localeController,
            staticMethods: ["getInstance": { args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                return .instance(className: Self.localeController, state: self.localeControllerState())
            }, "getLocaleStringIso639": { args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                // The active language pack wins, including unofficial packs. Without one,
                // Android formats the locale as language-COUNTRY_variant.
                if self.presentation.hasLanguage {
                    let language = try self.presentation.language()
                    return .value(.string(language.code.replacingOccurrences(of: "_", with: "-").lowercased()))
                }
                let state = self.localeControllerState()
                let locale = Locale(identifier: state["identifier"]?.string ?? "") as NSLocale
                let language = state["language"]?.string ?? ""
                let country = locale.object(forKey: .countryCode) as? String ?? ""
                let variant = locale.object(forKey: .variantCode) as? String ?? ""
                if language.isEmpty && country.isEmpty { return .value(.string("en")) }
                var code = language
                if !country.isEmpty || !variant.isEmpty { code += "-" + country }
                if !variant.isEmpty { code += "_" + variant }
                return .value(.string(code))
            }], staticFields: [
                // Android's static flag of the current interface language.
                "isRTL": { _ in
                    let language = self.localeControllerState()["language"]?.string ?? ""
                    return .value(.bool(NSLocale.characterDirection(forLanguage: language) == .rightToLeft))
                },
            ], methods: [
                "isRTL": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    try Self.validateLocaleControllerState(state)
                    let language = state["language"]?.string ?? ""
                    return .value(.bool(NSLocale.characterDirection(forLanguage: language) == .rightToLeft))
                },
                "getCurrentLocale": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    try Self.validateLocaleControllerState(state)
                    let identifier = state["identifier"]?.string ?? ""
                    return .instance(className: "java.util.Locale", state: AyuBridgeJavaRuntime.localeSnapshot(Locale(identifier: identifier), identifier: identifier))
                },
                "getCurrentLocaleInfo": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    try Self.validateLocaleControllerState(state)
                    var info: [String: AyuBridgeValue] = [
                        "pluralLangCode": .string(Self.pluralLanguageCode(forLanguage: state["language"]?.string ?? "")),
                    ]
                    if self.presentation.hasLanguage {
                        // Android stores language pack codes with underscores; an official pack has an empty base.
                        let language = try self.presentation.language()
                        info["shortName"] = .string(language.code.replacingOccurrences(of: "-", with: "_").lowercased())
                        info["baseLangCode"] = .string((language.baseCode ?? "").replacingOccurrences(of: "-", with: "_"))
                    }
                    return .instance(className: Self.localeInfo, state: info)
                },
            ], results: ["getInstance": Self.localeController, "getCurrentLocale": "java.util.Locale", "getCurrentLocaleInfo": Self.localeInfo], validateState: { try AyuPluginApplicationBridge.validateLocaleControllerState($0) })
        let localeInfoAdapter = AyuBridgeClassAdapter(name: Self.localeInfo,
            methods: [
                "getLangCode": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    guard let shortName = state["shortName"]?.string else { throw AyuBridgeFailure.unsupported("LocaleInfo.getLangCode without a bound interface language") }
                    return .value(.string(shortName.replacingOccurrences(of: "_", with: "-")))
                },
                "getBaseLangCode": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    guard let base = state["baseLangCode"]?.string else { throw AyuBridgeFailure.unsupported("LocaleInfo.getBaseLangCode without a bound interface language") }
                    return .value(.string(base.replacingOccurrences(of: "_", with: "-")))
                },
                "hasBaseLang": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    guard let base = state["baseLangCode"]?.string, let code = state["shortName"]?.string else {
                        throw AyuBridgeFailure.unsupported("LocaleInfo.hasBaseLang without a bound interface language")
                    }
                    return .value(.bool(!base.isEmpty && base.lowercased() != code))
                },
            ],
            readableFields: ["pluralLangCode", "shortName", "baseLangCode"],
            hiddenMembers: { self.presentation.hasLanguage ? [] : ["shortName", "baseLangCode", "getLangCode", "getBaseLangCode", "hasBaseLang"] },
            validateState: { state in
                guard Set(state.keys) == ["pluralLangCode"] || Set(state.keys) == ["pluralLangCode", "shortName", "baseLangCode"],
                      (state["shortName"] == nil || (state["shortName"]?.string?.utf8.count ?? 0) <= 64),
                      (state["baseLangCode"] == nil || (state["baseLangCode"]?.string?.utf8.count ?? 65) <= 64),
                      let code = state["pluralLangCode"]?.string,
                      (1...32).contains(code.utf8.count),
                      code.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else {
                    throw Self.invalid()
                }
            })
        let accountAdapter = AyuBridgeClassAdapter(name: Self.userConfig,
            staticMethods: ["getInstance": { args, _ in
                guard args.count == 1 else { throw Self.invalid() }
                return .instance(className: Self.userConfig, state: try self.account(args[0]).state)
            }], staticFields: ["selectedAccount": { _ in .value(.integer(try self.account(nil).index)) }], methods: [
                "getClientUserId": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.integer(try self.account(state: state).userID)) },
                "isClientActivated": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; _ = try self.account(state: state); return .value(.bool(true)) },
                "isPremium": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.bool(try self.account(state: state).isPremium)) },
                "getCurrentUser": { state, args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    return try self.profile(self.account(state: state))
                }
            ], results: ["getInstance": Self.userConfig, "getCurrentUser": Self.user], validateState: { state in try Self.validateIdentityState(state, identity: "accountIdentity") })
        let accountInstanceAdapter = AyuBridgeClassAdapter(name: Self.accountInstance,
            staticMethods: ["getInstance": { args, _ in
                guard args.count == 1 else { throw Self.invalid() }
                return .instance(className: Self.accountInstance, state: try self.account(args[0]).state)
            }], methods: [
                "getCurrentAccount": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.integer(try self.account(state: state).index)) },
                "getUserConfig": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .instance(className: Self.userConfig, state: try self.account(state: state).state) },
                "getMessagesController": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .instance(className: Self.messagesController, state: try self.account(state: state).state) }
            ], results: ["getInstance": Self.accountInstance, "getUserConfig": Self.userConfig, "getMessagesController": Self.messagesController], validateState: { state in try Self.validateIdentityState(state, identity: "accountIdentity") })
        let userAdapter = AyuBridgeClassAdapter(name: Self.user, readableFields: ["id", "first_name", "last_name", "username"], validateState: { state in
            guard Set(state.keys) == ["id", "first_name", "last_name", "username"], let id = state["id"]?.integer, id > 0,
                  state["first_name"]?.string != nil, state["last_name"]?.string != nil,
                  state["username"] == .null || state["username"]?.string != nil,
                  state.values.allSatisfy({ ($0.string?.utf8.count ?? 0) <= 1024 }) else { throw Self.invalid() }
        })
        let fragmentAdapter = AyuBridgeClassAdapter(name: Self.fragment, methods: [
            "getCurrentAccount": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.integer(try self.screen(state: state).accountIndex)) },
            "getAccountInstance": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                return .instance(className: Self.accountInstance, state: try self.account(.integer(self.screen(state: state).accountIndex)).state)
            },
            "getUserConfig": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                return .instance(className: Self.userConfig, state: try self.account(.integer(self.screen(state: state).accountIndex)).state)
            },
            "getMessagesController": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                return .instance(className: Self.messagesController, state: try self.account(.integer(self.screen(state: state).accountIndex)).state)
            },
            "getDialogId": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                guard let id = try self.screen(state: state).dialogID, id != 0, id != Int64.min else { throw AyuBridgeFailure.unsupported("getDialogId on a non-chat screen") }
                return .value(.integer(id))
            },
            "getParentActivity": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .instance(className: Self.context, state: try self.screen(state: state).state) },
            "finishFragment": { state, args, _ in .prepared(try self.prepareFinishFragment(state: state, arguments: args)) },
            "getContext": { state, args, _ in guard args.isEmpty else { throw Self.invalid() }; return .instance(className: Self.context, state: try self.screen(state: state).state) }
        ], results: ["getAccountInstance": Self.accountInstance, "getUserConfig": Self.userConfig, "getMessagesController": Self.messagesController, "getParentActivity": Self.context, "getContext": Self.context], validateState: { state in
            if state["chat"] != nil { try Self.validateHistory(state) }
            else { try Self.validateIdentityState(state, identity: "screenIdentity") }
        })
        let chatListAdapter = AyuBridgeClassAdapter(name: Self.chatList, methods: [
            "smoothScrollBy": { state, args, context in try self.prepareScroll(state, args: args, owner: context.pluginID) },
            "canScrollVertically": { state, args, _ in
                guard !Thread.isMainThread, args.count == 1, case let .integer(value) = args[0],
                      let direction = Int32(exactly: value), direction != 0 else { throw Self.invalid() }
                let snapshot = state
                return .value(.bool(try DispatchQueue.main.sync { try self.visibleHistory(snapshot).pluginCanScroll(direction) }))
            }
        ], hiddenMembers: {
            self.lock.lock(); defer { self.lock.unlock() }
            return self.historyBound ? [] : ["smoothScrollBy", "canScrollVertically"]
        }, validateState: { try Self.validateHistory($0) })
        let contextAdapter = AyuBridgeClassAdapter(name: Self.context, methods: [
            "getResources": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                // Resources are the application's: only the configuration, read from the window, needs a screen.
                return .instance(className: Self.resourceManager, state: state)
            }
        ], results: ["getResources": Self.resourceManager], validateState: { state in try Self.validateIdentityState(state, identity: "screenIdentity") })
        let resourcesAdapter = AyuBridgeClassAdapter(name: Self.resourceManager, staticMethods: [
            "getSystem": { args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                // System resources outlive a particular screen. Resolve the current window when it is read.
                return .instance(className: Self.resourceManager, state: try self.applicationState())
            }
        ], methods: [
            "getConfiguration": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                let screen = try self.screen(state: state)
                return .instance(className: Self.configuration, state: try self.configurationState(screen))
            }
            // `getDisplayMetrics()` is the SDK's: the Python-local `DisplayMetrics` filled from `window.metrics`,
            // as `Display.getMetrics` and `AndroidUtilities.displayMetrics` are, so they cannot disagree.
        ], results: ["getSystem": Self.resourceManager, "getConfiguration": Self.configuration], validateState: { state in try Self.validateIdentityState(state, identity: "screenIdentity") })
        let localeListAdapter = AyuBridgeClassAdapter(name: Self.localeList, methods: [
            "size": { state, args, _ in
                guard args.isEmpty, let items = state["tags"]?.array else { throw Self.invalid() }
                return .value(.integer(Int64(items.count)))
            },
            "isEmpty": { state, args, _ in
                guard args.isEmpty, let items = state["tags"]?.array else { throw Self.invalid() }
                return .value(.bool(items.isEmpty))
            },
            "get": { state, args, _ in
                guard args.count == 1, let index = args[0].integer, Int32(exactly: index) != nil,
                      let items = state["tags"]?.array else { throw Self.invalid() }
                guard items.indices.contains(Int(index)), let identifier = items[Int(index)].string else { return .value(.null) }
                return .instance(className: "java.util.Locale", state: AyuBridgeJavaRuntime.localeSnapshot(Locale(identifier: identifier)))
            },
            "toLanguageTags": { state, args, _ in
                guard args.isEmpty, let items = state["tags"]?.array else { throw Self.invalid() }
                return .value(.string(items.compactMap(\.string).joined(separator: ",")))
            }
        ], results: ["get": "java.util.Locale"], validateState: { state in
            guard state.count == 1, Self.validLocaleTags(state["tags"]) else { throw Self.invalid() }
        })
        let configurationAdapter = AyuBridgeClassAdapter(name: Self.configuration,
            constants: ["ORIENTATION_UNDEFINED": .integer(0), "ORIENTATION_PORTRAIT": .integer(1), "ORIENTATION_LANDSCAPE": .integer(2)],
            methods: ["getLocales": { state, args, _ in
                guard args.isEmpty, let tags = state["tags"] else { throw Self.invalid() }
                return .instance(className: Self.localeList, state: ["tags": tags])
            }], readableFields: ["orientation", "screenWidthDp", "screenHeightDp", "smallestScreenWidthDp", "densityDpi", "fontScale"],
            results: ["getLocales": Self.localeList], validateState: { state in
                try Self.validateIdentityState(state.filter { !Self.configurationFields.contains($0.key) }, identity: "screenIdentity")
                guard Set(state.keys) == Self.configurationFields.union(["accountIndex", "screenIdentity"]),
                      Self.validLocaleTags(state["tags"]), let orientation = state["orientation"]?.integer, (0...2).contains(orientation),
                      let fontScale = state["fontScale"]?.number, fontScale.isFinite, fontScale > 0,
                      ["screenWidthDp", "screenHeightDp", "smallestScreenWidthDp", "densityDpi"].allSatisfy({
                          (state[$0]?.integer).map { (0...1_000_000).contains($0) } ?? false
                      }) else { throw Self.invalid() }
                _ = try self.screen(state: ["accountIndex": state["accountIndex"] ?? .null,
                                            "screenIdentity": state["screenIdentity"] ?? .null])
            })
        let messagesControllerAdapter = AyuBridgeClassAdapter(name: Self.messagesController,
            staticMethods: ["getInstance": { args, _ in
                guard args.count == 1 else { throw Self.invalid() }
                return .instance(className: Self.messagesController, state: try self.account(args[0]).state)
            }], methods: [
            "getUser": { state, args, _ in
                guard args.count == 1, let userID = args[0].integer, userID > 0 else { throw Self.invalid() }
                let account = try self.account(state: state)
                guard userID == account.userID else { return .value(.null) }
                return try self.profile(account)
            },
            "getChat": { state, args, _ in
                guard args.count == 1, let chatID = args[0].integer, chatID > 0 else { throw Self.invalid() }
                return try self.visibleChat(account: self.account(state: state), id: chatID)
            }
        ], results: ["getInstance": Self.messagesController, "getUser": Self.user, "getChat": Self.chat], validateState: { state in try Self.validateIdentityState(state, identity: "accountIdentity") })
        let chatAdapter = AyuBridgeClassAdapter(name: Self.chat, readableFields: ["id", "broadcast", "megagroup"], validateState: { state in
            guard Set(state.keys) == ["id", "broadcast", "megagroup"], let id = state["id"]?.integer, id > 0,
                  state["broadcast"]?.bool != nil, state["megagroup"]?.bool != nil else { throw Self.invalid() }
        })
        let bulletinFactoryAdapter = AyuBridgeClassAdapter(name: Self.bulletinFactory,
            staticMethods: [
                "of": { args, context in
                    guard args.count == 1 else { throw Self.invalid() }
                    let snapshot = try context.snapshot(of: args[0])
                    guard [Self.fragment, Self.context].contains(snapshot.className) else { throw Self.invalid() }
                    return .instance(className: Self.bulletinFactory, state: try self.screen(state: snapshot.state).state)
                },
                "global": { args, _ in
                    guard args.isEmpty else { throw Self.invalid() }
                    guard let screen = self.currentScreen() else { throw AyuBridgeFailure("screen_unavailable", "No visible bulletin context") }
                    _ = try self.account(.integer(screen.accountIndex))
                    return .instance(className: Self.bulletinFactory, state: screen.state)
                }
            ], methods: [
                "createErrorBulletin": { state, args, _ in
                    return try self.feedbackDescriptor(className: Self.bulletin, screenState: state, args: args, style: "error", duration: 3000)
                },
                "createSuccessBulletin": { state, args, _ in
                    return try self.feedbackDescriptor(className: Self.bulletin, screenState: state, args: args, style: "success", duration: 3000)
                },
                // `createSimpleBulletin(int icon, CharSequence text[, CharSequence subtext])`; Android's durations.
                "createSimpleBulletin": { state, args, _ in
                    guard (2...3).contains(args.count), let title = args[1].string, args.count == 2 || args[2].string != nil else { throw Self.invalid() }
                    let subtitle = args.count == 3 ? args[2].string ?? "" : ""
                    var icon: AyuBridgeValue?
                    if args[0] != .integer(0) {
                        // A resource id the host has no icon for is refused, not shown blank.
                        _ = try AyuPluginResources.icon(resource: args[0])
                        icon = args[0]
                    }
                    let text = args.count == 3 ? title + "\n" + subtitle : title
                    return try self.feedbackDescriptor(className: Self.bulletin, screenState: state, args: [.string(text)], style: "simple",
                                                       duration: title.utf16.count + subtitle.utf16.count < 20 ? 1500 : 2750, icon: icon)
                }
            ], results: ["of": Self.bulletinFactory, "global": Self.bulletinFactory, "createSimpleBulletin": Self.bulletin,
                         "createErrorBulletin": Self.bulletin, "createSuccessBulletin": Self.bulletin], validateState: { state in try Self.validateIdentityState(state, identity: "screenIdentity") })
        let bulletinAdapter = AyuBridgeClassAdapter(name: Self.bulletin, methods: [
            "setDuration": { state, args, context in
                guard args.count == 1, let duration = args[0].integer, (1...10_000).contains(duration) else { throw Self.invalid() }
                if let descriptor = state["token"]?.string, let token = self.feedbackToken(descriptor), self.isCurrent(token, owner: context.pluginID) {
                    throw AyuBridgeFailure("invalid_state", "Cannot change the duration of a pending or visible bulletin")
                }
                state["duration_ms"] = .integer(duration)
                return .value(.null)
            },
            "show": { state, args, context in
                guard args.isEmpty else { throw Self.invalid() }
                return .prepared(try self.prepareFeedback(&state, context: context))
            },
            "isShowing": { state, args, context in
                guard args.isEmpty else { throw Self.invalid() }
                guard let descriptor = state["token"]?.string, let token = self.feedbackToken(descriptor) else { return .value(.bool(false)) }
                return .value(.bool(self.isShowing(token, owner: context.pluginID)))
            }
        ], validateState: { try AyuPluginApplicationBridge.validateFeedbackState($0) })
        let photoViewerAdapter = AyuBridgeClassAdapter(name: Self.photoViewer, staticMethods: [
            "getInstance": { args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                guard self.hasPhotoViewer else { throw AyuBridgeFailure.unsupported("PhotoViewer.getInstance") }
                return .instance(className: Self.photoViewer, state: try self.account(nil).state)
            }
        ], methods: [
            "isVisible": { state, args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                let account = try self.account(state: state)
                guard let visible = DispatchQueue.main.sync(execute: { () -> Bool? in
                    guard (try? self.account(nil).identity) == account.identity else { return nil }
                    return self.viewerSource?()
                }) else { throw AyuBridgeFailure("screen_unavailable", "Gallery visibility is unavailable") }
                return .value(.bool(visible))
            }
        ], results: ["getInstance": Self.photoViewer], hiddenMembers: {
            self.hasPhotoViewer ? [] : ["getInstance", "isVisible"]
        }, validateState: { try Self.validateIdentityState($0, identity: "accountIdentity") })
        let toastAdapter = AyuBridgeClassAdapter(name: Self.toast,
            constants: ["LENGTH_SHORT": .integer(0), "LENGTH_LONG": .integer(1)],
            staticMethods: ["makeText": { args, context in
                guard (2...3).contains(args.count), let text = args[1].string,
                      text.utf8.count <= 4096 else { throw Self.invalid() }
                let snapshot = try context.snapshot(of: args[0])
                guard [Self.context, Self.fragment].contains(snapshot.className) else { throw Self.invalid() }
                var duration: Int64 = 2000
                if args.count == 3 {
                    guard let supplied = args[2].integer, supplied == 0 || supplied == 1 else { throw Self.invalid() }
                    duration = supplied == 0 ? 2000 : 3500
                }
                return try self.feedbackDescriptor(className: Self.toast, screenState: snapshot.state, args: [.string(text)], style: "simple", duration: duration)
            }], methods: [
                "show": { state, args, context in
                    guard args.isEmpty else { throw Self.invalid() }
                    return .prepared(try self.prepareFeedback(&state, context: context))
                }
            ], validateState: { try AyuPluginApplicationBridge.validateFeedbackState($0) })
        let androidUtilitiesAdapter = AyuBridgeClassAdapter(name: Self.androidUtilities, staticMethods: [
            "bold": AyuBridgeJavaRuntime.androidUtilitiesBold,
            "getTypeface": AyuBridgeJavaRuntime.androidUtilitiesGetTypeface,
            "dp": { args, _ in
                guard args.count == 1, let value = args[0].number, value.isFinite, abs(value) <= 100_000 else { throw Self.invalid() }
                // Android dp(float) rounds density-scaled dimensions upward. The density is the unit
                // model's (`AyuBridgeDisplayUnits`: 1, UIKit points), never the physical screen scale.
                return .value(.integer(AyuBridgeDisplayUnits.dp(value)))
            },
            "dpf2": { args, _ in
                guard args.count == 1, let value = args[0].number, value.isFinite, abs(value) <= 100_000 else { throw Self.invalid() }
                // Fractional dp, at the same density.
                return .value(.number(AyuBridgeDisplayUnits.dpf2(value)))
            },
            // Android: the density, for bitmaps drawn per dp. The model's density, not the screen scale.
            "dpRatio": { args, _ in guard args.isEmpty else { throw Self.invalid() }; return .value(.number(AyuBridgeDisplayUnits.density)) },
            "addToClipboard": { args, context in
                guard args.count == 1, let text = args[0].string, text.utf8.count <= 65_536 else { throw Self.invalid() }
                return .prepared(try self.prepareClipboard(text, owner: context.pluginID))
            },
            "runOnUIThread": { args, context in
                guard args.count == 1 || args.count == 2 else { throw Self.invalid() }
                // A Runnable proxy, or a plain callable (a callback reference): Chaquopy takes a callable for a single-method interface.
                if args[0]["$callback"].string == nil {
                    let runnable = try context.snapshot(of: args[0])
                    guard runnable.className == "java.lang.Runnable" else {
                        throw AyuBridgeFailure.unsupported("AndroidUtilities.runOnUIThread callback")
                    }
                }
                let delay: Int64
                if args.count == 2 {
                    guard let value = args[1].integer, (0...60_000).contains(value) else {
                        throw AyuBridgeFailure("invalid_arguments", "AndroidUtilities delay is out of range")
                    }
                    delay = value
                } else {
                    delay = 0
                }
                let callback = try context.callback(args[0])
                let reservation = try context.schedule(callback, delayMilliseconds: delay)
                return .prepared(AyuBridgeProviderResult(.value(.null), rollback: reservation.rollback, commit: reservation.commit))
            }
        ], staticFields: [
            "statusBarHeight": { _ in .value(.integer(try self.windowInset(1))) },
            "navigationBarHeight": { _ in .value(.integer(try self.windowInset(3))) },
        ], results: ["bold": "android.graphics.Typeface", "getTypeface": "android.graphics.Typeface"])
        let applicationLoaderAdapter = AyuBridgeClassAdapter(name: Self.applicationLoader,
            staticFields: ["applicationContext": { _ in
                guard let screen = self.currentScreen() else {
                    return .instance(className: Self.context, state: try self.applicationState())
                }
                _ = try self.account(.integer(screen.accountIndex))
                return .instance(className: Self.context, state: screen.state)
            }], results: ["applicationContext": Self.context])
        let browserAdapter = AyuBridgeClassAdapter(name: Self.browser, staticMethods: [
            "openUrl": { args, context in
                guard args.count == 2 else { throw Self.invalid() }
                return .prepared(try self.prepareBrowserOpenURL(args[0], urlValue: args[1], owner: context.pluginID, context: context))
            }
        ])
        let dialogAdapter = AyuBridgeClassAdapter(name: Self.dialog, methods: [
            "dismiss": { state, args, context in
                guard args.isEmpty, let token = state["token"]?.string else { throw Self.invalid() }
                let owner = context.pluginID
                return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in self.dismiss(token, owner: owner) }))
            },
            "isShowing": { state, args, context in
                guard args.isEmpty, let token = state["token"]?.string else { throw Self.invalid() }
                return .value(.bool(self.isShowing(token, owner: context.pluginID)))
            },
            // Progress dialogs only; an alert has no progress line or live cancel switch.
            "setProgress": { state, args, context in
                guard args.count == 1, let value = args[0].integer, let token = state["token"]?.string else { throw Self.invalid() }
                let owner = context.pluginID
                return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                    DispatchQueue.main.async {
                        guard self.isCurrent(token, owner: owner) else { return }
                        (self.dialogs[token] as? AyuPluginProgressDialogController)?.setProgress(Int(clamping: value))
                    }
                }))
            },
            // Progress dialogs that draw their texts: the loading dialog and `android.app.ProgressDialog`.
            "setMessage": { state, args, context in
                guard args.count == 1, args[0] == .null || args[0].string != nil, let token = state["token"]?.string else { throw Self.invalid() }
                let owner = context.pluginID, text = args[0].string
                return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                    DispatchQueue.main.async {
                        guard self.isCurrent(token, owner: owner),
                              let dialog = self.dialogs[token] as? AyuPluginProgressDialogController, !dialog.isSpinner else { return }
                        dialog.setMessage(text)
                    }
                }))
            },
            "setTitle": { state, args, context in
                guard args.count == 1, args[0] == .null || args[0].string != nil, let token = state["token"]?.string else { throw Self.invalid() }
                let owner = context.pluginID, text = args[0].string
                return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                    DispatchQueue.main.async {
                        guard self.isCurrent(token, owner: owner),
                              let dialog = self.dialogs[token] as? AyuPluginProgressDialogController, !dialog.isSpinner else { return }
                        dialog.setTitle(text)
                    }
                }))
            },
            "setCancelable": { state, args, context in
                guard args.count == 1, case let .bool(flag) = args[0], let token = state["token"]?.string else { throw Self.invalid() }
                let owner = context.pluginID
                return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                    DispatchQueue.main.async {
                        guard self.isCurrent(token, owner: owner) else { return }
                        (self.dialogs[token] as? AyuPluginProgressDialogController)?.cancelable = flag
                    }
                }))
            }
        ], validateState: { state in guard Set(state.keys) == ["token"], UUID(uuidString: state["token"]?.string ?? "") != nil else { throw Self.invalid() } })
        let notificationCenter = AyuBridgeClassAdapter(name: Self.notificationCenter,
            constants: ["activeAccountChanged": .integer(Self.activeAccountChanged)],
            staticMethods: ["getGlobalInstance": { args, _ in
                guard args.isEmpty else { throw Self.invalid() }
                return .instance(className: Self.notificationCenter, state: Self.notificationCenterState)
            }], methods: [
                "addObserver": { state, args, context in
                    let (callbackID, event, sink) = try Self.notificationObserver(state: state, args: args, context: context)
                    try self.checkObservationQuota(owner: context.pluginID)
                    return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                        self.commitObservation(owner: context.pluginID, callbackID: callbackID, event: event, sink: sink)
                    }))
                },
                "removeObserver": { state, args, context in
                    let (callbackID, _, _) = try Self.notificationObserver(state: state, args: args, context: context)
                    return .prepared(AyuBridgeProviderResult(.value(.null), commit: { _ in
                        self.removeObservation(owner: context.pluginID, callbackID: callbackID)
                    }))
                }
            ], results: ["getGlobalInstance": Self.notificationCenter], validateState: { state in guard state == Self.notificationCenterState else { throw Self.invalid() } })
        let notificationDelegate = AyuBridgeClassAdapter(name: Self.notificationDelegate,
            validateState: { state in guard state.isEmpty else { throw Self.invalid() } })
        return try .standard.adding([localeControllerAdapter, localeInfoAdapter, localeListAdapter, accountAdapter, accountInstanceAdapter, userAdapter, fragmentAdapter, chatListAdapter, contextAdapter, resourcesAdapter, configurationAdapter, messagesControllerAdapter, chatAdapter, bulletinFactoryAdapter, bulletinAdapter, photoViewerAdapter, toastAdapter, applicationLoaderAdapter, browserAdapter, androidUtilitiesAdapter, dialogAdapter, notificationCenter, notificationDelegate] + AyuPluginTheme.adapters(presentation: self.presentation))
    }

    private static let notificationCenter = "org.telegram.messenger.NotificationCenter"
    private static let notificationDelegate = "org.telegram.messenger.NotificationCenter$NotificationCenterDelegate"
    private static let resourceManager = "android.content.res.Resources"
    private static let configuration = "android.content.res.Configuration"
    private static let localeList = "android.os.LocaleList"
    private static func validLocaleTags(_ value: AyuBridgeValue?) -> Bool {
        guard let tags = value?.array, (1...64).contains(tags.count) else { return false }
        return tags.allSatisfy { (1...128).contains($0.string?.utf8.count ?? 0) }
    }
    /// `Configuration` fields: the orientation and the numbers of the unit model (`AyuBridgeDisplayUnits`).
    private static let configurationFields: Set<String> = ["orientation", "screenWidthDp", "screenHeightDp", "smallestScreenWidthDp",
                                                           "densityDpi", "fontScale", "tags"]
    private static let messagesController = "org.telegram.messenger.MessagesController"
    private static let accountInstance = "org.telegram.messenger.AccountInstance"
    private static let chat = "org.telegram.tgnet.TLRPC$Chat"
    private func configurationState(_ screen: AyuPluginScreenSnapshot) throws -> [String: AyuBridgeValue] {
        let languages = Locale.preferredLanguages.prefix(64)
        let tags = languages.isEmpty ? [Locale.current.identifier.replacingOccurrences(of: "_", with: "-")] : Array(languages)
        return try DispatchQueue.main.sync {
            guard self.screenSource?()?.identity == screen.identity, let window = self.applicationWindow() else {
                throw AyuBridgeFailure("screen_unavailable", "No visible configuration context")
            }
            let orientation: Int64
            switch ((window as? UIWindow) ?? window.window)?.windowScene?.interfaceOrientation ?? .unknown {
            case .portrait, .portraitUpsideDown: orientation = 1
            case .landscapeLeft, .landscapeRight: orientation = 2
            case .unknown: orientation = 0
            @unknown default: orientation = 0
            }
            // The same numbers as `window.metrics`, in dp: the display size every `DisplayMetrics` states.
            let metrics = AyuBridgeDisplayUnits.Window(of: window)
            var state = screen.state
            state["tags"] = .array(tags.map(AyuBridgeValue.string))
            state["orientation"] = .integer(orientation)
            state["screenWidthDp"] = .integer(metrics.screenWidthDp)
            state["screenHeightDp"] = .integer(metrics.screenHeightDp)
            state["smallestScreenWidthDp"] = .integer(min(metrics.screenWidthDp, metrics.screenHeightDp))
            state["densityDpi"] = .integer(metrics.densityDpi)
            state["fontScale"] = .number(metrics.fontScale)
            return state
        }
    }
    /// The safe-area insets of the window that shows the bound screen: the Android status bar and
    /// navigation bar heights, the `insets` of `window.metrics` (left, top, right, bottom).
    private func windowInset(_ edge: Int) throws -> Int64 {
        try DispatchQueue.main.sync {
            guard self.screenSource?() != nil, let window = self.applicationWindow() else {
                throw AyuBridgeFailure("screen_unavailable", "No visible window")
            }
            return AyuBridgeDisplayUnits.Window(of: window).insets[edge]
        }
    }
    private static let bulletinFactory = "org.telegram.ui.Components.BulletinFactory"
    private static let bulletin = "org.telegram.ui.Components.Bulletin"
    private static let photoViewer = "org.telegram.ui.PhotoViewer"
    private static let toast = "android.widget.Toast"
    private static let applicationLoader = "org.telegram.messenger.ApplicationLoader"
    private static let browser = "org.telegram.messenger.browser.Browser"
    private static let localeController = "org.telegram.messenger.LocaleController"
    private static let localeInfo = "org.telegram.messenger.LocaleController$LocaleInfo"
    private static let activeAccountChanged: Int64 = 1
    private static let notificationCenterState: [String: AyuBridgeValue] = ["token": .string("global")]
    private static func notificationObserver(state: [String: AyuBridgeValue], args: [AyuBridgeValue],
                                              context: AyuBridgeAdapterContext) throws -> (String, Int64, AyuBridgeNativeCallback) {
        guard state == notificationCenterState, args.count == 2, let event = args[1].integer,
              event == activeAccountChanged else { throw invalid() }
        let snapshot = try context.snapshot(of: args[0])
        guard snapshot.className == notificationDelegate,
              let callback = snapshot.state["didReceivedNotification"],
              let callbackID = callback.object?["$callback"]?.string, !callbackID.isEmpty,
              callbackID.utf8.count <= 128 else { throw invalid() }
        return (callbackID, event, try context.callback(callback))
    }
    private func checkObservationQuota(owner: String) throws {
        self.lock.lock(); defer { self.lock.unlock() }
        guard self.observations[owner]?.count ?? 0 < 8 else { throw AyuBridgeFailure("resource_limit", "Notification observer quota exceeded") }
    }
    private func commitObservation(owner: String, callbackID: String, event: Int64, sink: AyuBridgeNativeCallback) {
        self.lock.lock()
        var values = self.observations[owner] ?? [:]
        guard values.count < 8 || values[callbackID] != nil else { self.lock.unlock(); return }
        values[callbackID] = Observation(event: event, sink: sink)
        self.observations[owner] = values
        self.lock.unlock()
    }
    private func removeObservation(owner: String, callbackID: String) {
        self.lock.lock(); self.observations[owner]?.removeValue(forKey: callbackID); self.lock.unlock()
    }
    private func accountChanged(_ index: Int64) {
        self.lock.lock(); let values = self.observations.values.flatMap { $0.values }; self.lock.unlock()
        for observation in values {
            observation.sink.send([.integer(observation.event), .integer(-1), .array([.integer(index)])])
        }
    }

    private static let userConfig = "org.telegram.messenger.UserConfig"
    private static let androidUtilities = "org.telegram.messenger.AndroidUtilities"
    private static let user = "org.telegram.tgnet.TLRPC$User"
    private static let fragment = "org.telegram.ui.ActionBar.BaseFragment"
    private static let context = "android.content.Context"
    private static let dialog = "org.telegram.ui.ActionBar.AlertDialog"
    private static func invalid() -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", "Unsupported application adapter arguments") }

    private func localeControllerState() -> [String: AyuBridgeValue] {
        let requestedIdentifier = DispatchQueue.main.sync { self.localeIdentifierSource?() }
        let identifier = requestedIdentifier.flatMap { $0.utf8.count <= 128 ? $0 : nil } ?? Locale.current.identifier
        let locale = Locale(identifier: identifier)
        let nativeLocale = locale as NSLocale
        return [
            "identifier": .string(identifier),
            "language": .string(nativeLocale.object(forKey: .languageCode) as? String ?? ""),
        ]
    }

    private static func validateLocaleControllerState(_ state: [String: AyuBridgeValue]) throws {
        guard Set(state.keys) == ["identifier", "language"],
              let identifier = state["identifier"]?.string, identifier.utf8.count <= 128,
              let language = state["language"]?.string, language.utf8.count <= 32 else { throw Self.invalid() }
    }

    private static func pluralLanguageCode(forLanguage language: String) -> String {
        let language = language.lowercased()
        guard !language.isEmpty, language.utf8.count <= 32,
              language.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else {
            return "en"
        }
        // LocaleController's snapshot already extracts the language subtag from
        // regional identifiers such as ru_RU, uk-UA and en_GB.
        switch language {
        case "ru": return "ru"
        case "uk": return "uk"
        case "be": return "be"
        case "en": return "en"
        default: return language
        }
    }
    private static func validateIdentityState(_ state: [String: AyuBridgeValue], identity: String) throws {
        guard Set(state.keys) == ["accountIndex", identity], let index = state["accountIndex"]?.integer, index >= 0,
              UUID(uuidString: state[identity]?.string ?? "") != nil else { throw Self.invalid() }
    }

    private struct AlertAction: Sendable {
        let title: String
        let which: Int64
        let callback: AyuBridgeNativeCallback?
        let isCancel: Bool
    }
    private static func validateFeedbackState(_ state: [String: AyuBridgeValue]) throws {
        guard Set(state.keys).subtracting(["icon"]) == ["accountIndex", "screenIdentity", "text", "style", "duration_ms", "token"],
              try state["icon"].map({ _ = try AyuPluginResources.icon(resource: $0); return true }) ?? true,
              let text = state["text"]?.string, !text.isEmpty, text.utf8.count <= 4096,
              ["simple", "success", "error"].contains(state["style"]?.string ?? ""),
              let duration = state["duration_ms"]?.integer, (1...10_000).contains(duration),
              UUID(uuidString: state["token"]?.string ?? "") != nil else { throw Self.invalid() }
        try Self.validateIdentityState(self.feedbackScreenState(state), identity: "screenIdentity")
    }

    private static func feedbackScreenState(_ state: [String: AyuBridgeValue]) -> [String: AyuBridgeValue] {
        ["accountIndex": state["accountIndex"] ?? .null, "screenIdentity": state["screenIdentity"] ?? .null]
    }

    private func feedbackDescriptor(className: String, screenState: [String: AyuBridgeValue], args: [AyuBridgeValue], style: String, duration: Int64,
                                    icon: AyuBridgeValue? = nil) throws -> AyuBridgeAdapterResult {
        guard args.count == 1, let text = args[0].string, !text.isEmpty, text.utf8.count <= 4096 else { throw Self.invalid() }
        var state = try self.screen(state: screenState).state
        state["icon"] = icon
        state["text"] = .string(text); state["style"] = .string(style)
        state["duration_ms"] = .integer(duration); state["token"] = .string(UUID().uuidString)
        return .instance(className: className, state: state)
    }

    private func prepareFeedback(_ state: inout [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        let screen = try self.screen(state: Self.feedbackScreenState(state))
        guard let descriptor = state["token"]?.string else { throw Self.invalid() }
        if let token = self.feedbackToken(descriptor), self.isCurrent(token, owner: context.pluginID) {
            throw AyuBridgeFailure("invalid_state", "Feedback is already pending or visible")
        }
        let token = UUID().uuidString
        var config: [String: AyuBridgeValue] = ["style": state["style"] ?? .null, "text": state["text"] ?? .null, "duration_ms": state["duration_ms"] ?? .null]
        config["icon"] = state["icon"]
        let arguments: [String: AyuBridgeValue] = ["kind": .string("bulletin"), "config": .object(config)]
        let prepared = try self.preparePresentation(arguments, context: context, expectedScreen: screen.identity, token: token)
        // Showing must not grow adapter state before the host validates it.
        // This mapping is removed by reservation rollback, expiry or unload.
        self.lock.lock()
        if self.reservations[token]?.owner == context.pluginID { self.feedbackTokens[descriptor] = token }
        self.lock.unlock()
        return prepared
    }

    private func feedbackToken(_ descriptor: String) -> String? {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.feedbackTokens[descriptor]
    }

    private struct Presentation: Sendable {
        let token: String
        let owner: String
        let generation: UUID
        let screen: AyuPluginScreenSnapshot
        let kind: String
        let title: String?
        let text: String?
        let style: String
        let actions: [AlertAction]
        let durationMilliseconds: Int64
        let button: AlertAction?
        /// The still iOS icon of the Android resource a bulletin names.
        var icon: AyuPluginIcon? = nil
        /// `spinner` or `loading`: Android's button-less progress dialog instead of a system alert.
        var progress: String? = nil
        var progressValue: Int64 = 0
        var cancelable = true
        var canCancel = true
        var cancel: AyuBridgeNativeCallback? = nil
        /// A bulletin with a spinner in the icon's place.
        var spinner = false
    }

    /// The most rows `AlertDialog.Builder.setItems` shows (`MAX_ITEMS` in `Python/ui/alert.py`). Android has no
    /// limit; the rows of the system alert scroll, and the bound keeps one request and one alert finite.
    static let maximumAlertItems = 256
    /// The longest message of an alert, in UTF-8 bytes. Android has no limit: the message scrolls, and so does the
    /// system alert's. Plugins put whole texts there (a log, a summary a service wrote), and in Cyrillic 8,192 bytes
    /// were about 4,500 characters. The bound stays well inside one dispatch request and is the clipboard's.
    static let maximumAlertMessageBytes = 65_536

    /// The longest a bulletin the plugin named (`id`) stays: Android's `Bulletin.make` takes any duration, and a
    /// progress bulletin is shown "until hidden". One hour; the screen, an unload or the plugin's next bulletin end it sooner.
    static let maximumNamedBulletinMilliseconds: Int64 = 3_600_000
    private static let bulletinTextTag = 0x41595554

    /// The two forms on a bulletin the plugin named when it showed it: `{id, hide: true}` removes it, `{id, text}`
    /// replaces its text in place (the timer keeps running). Both do nothing once the bulletin is gone, as Android's
    /// `Bulletin.hide()` and a `setText` on a layout that is no longer shown; neither needs a visible screen.
    private func bulletinChange(_ arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult? {
        guard arguments["kind"]?.string == "bulletin", let config = arguments["config"]?.object, let identifier = config["id"] else { return nil }
        let keys = Set(config.keys)
        guard keys == ["id", "hide"] || keys == ["id", "text"] else { return nil }
        guard let token = identifier.string, UUID(uuidString: token) != nil else { throw Self.invalid() }
        let owner = context.pluginID
        if keys.contains("hide") {
            guard config["hide"] == .bool(true) else { throw Self.invalid() }
            return AyuBridgeProviderResult(.value(.null), rollback: {}, commit: { _ in
                // After the `present` of an accepted `show`, which is queued on main as well.
                DispatchQueue.main.async {
                    guard self.isBulletin(token, owner: owner) else { return }
                    self.cancelReservation(token); self.removePresentation(token)
                }
            })
        }
        guard let text = try Self.optionalText(config["text"], limit: 4096), !text.isEmpty else { throw Self.invalid() }
        return AyuBridgeProviderResult(.value(.null), rollback: {}, commit: { _ in
            DispatchQueue.main.async {
                guard self.isBulletin(token, owner: owner), let label = self.bulletins[token]?.viewWithTag(Self.bulletinTextTag) as? UILabel else { return }
                if let current = label.attributedText, current.length > 0, let attachment = current.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment {
                    let value = NSMutableAttributedString(attachment: attachment)
                    value.append(NSAttributedString(string: "  " + text))
                    label.attributedText = value
                } else {
                    label.text = text
                }
                label.accessibilityLabel = text
            }
        })
    }

    /// Whether the token is a bulletin reservation of this plugin's current generation (never a dialog's).
    private func isBulletin(_ token: String, owner: String) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        guard let reservation = self.reservations[token], reservation.owner == owner, reservation.bulletin,
              self.ownerGenerations[owner] == reservation.generation else { return false }
        return true
    }

    private func preparePresentation(_ arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext, expectedScreen: UUID? = nil, token suppliedToken: String? = nil) throws -> AyuBridgeProviderResult {
        if suppliedToken == nil, let change = try self.bulletinChange(arguments, context: context) { return change }
        guard Set(arguments.keys) == ["kind", "config"], let kind = arguments["kind"]?.string,
               let config = arguments["config"]?.object, let screen = self.currentScreen() else { throw AyuBridgeFailure("screen_unavailable", "No explicit visible presentation context") }
        guard expectedScreen == nil || expectedScreen == screen.identity else { throw AyuBridgeFailure("screen_unavailable", "Original feedback screen expired") }
        _ = try self.account(.integer(screen.accountIndex))
        // 0: not visible; 1: something that is not the bridge's covers the screen; 2: presentable.
        let ready: Int = DispatchQueue.main.sync {
            guard let base = self.presenterSource?(), base.viewIfLoaded?.window != nil else { return 0 }
            if kind == "alert", case .refuse = self.stackDecision(base) { return 1 }
            return 2
        }
        guard ready != 0 else { throw AyuBridgeFailure("screen_unavailable", "Presentation root is not visible") }
        // Never accepted and then dropped: an alert that cannot be stacked over what is on screen is refused here.
        guard ready == 2 else { throw AyuBridgeFailure("screen_unavailable", "Another screen covers the plugin's screen") }
        let title: String?, text: String?, style: String
        var actions: [AlertAction] = []
        var durationMilliseconds: Int64 = 3000
        var bulletinButton: AlertAction?
        var bulletinIcon: AyuPluginIcon?
        var bulletinToken: String?, bulletinSpinner = false
        var progress: String?, progressValue: Int64 = 0, alertCancelable = true, canCancel = true
        var cancelSink: AyuBridgeNativeCallback?
        if kind == "alert" {
            guard Set(config.keys).isSubset(of: ["context", "title", "message", "items", "positive_button", "negative_button", "neutral_button", "cancelable",
                                                 "progress", "value", "can_cancel", "on_cancel"]) else { throw AyuBridgeFailure.unsupported("alert configuration or custom view") }
            if let supplied = config["progress"] {
                guard let name = supplied.string, ["spinner", "loading", "indeterminate"].contains(name), config["items"] == nil else { throw Self.invalid() }
                // Android's spinner dialog draws nothing but the spinner.
                guard name != "spinner" || Set(config.keys).isSubset(of: ["context", "progress", "can_cancel", "on_cancel"]) else { throw Self.invalid() }
                progress = name
                if let value = config["value"] { guard let number = value.integer else { throw Self.invalid() }; progressValue = number }
                if let value = config["can_cancel"] { guard case let .bool(flag) = value else { throw Self.invalid() }; canCancel = flag }
                if let callback = config["on_cancel"], callback != .null { cancelSink = try context.callback(callback) }
            } else {
                guard config["value"] == nil, config["can_cancel"] == nil else { throw Self.invalid() }
                // Reported by the Cancel button the host adds to a cancelable alert.
                if let callback = config["on_cancel"], callback != .null { cancelSink = try context.callback(callback) }
            }
            if let reference = config["context"], reference != .null {
                let snapshot = try context.snapshot(of: reference)
                guard [Self.context, Self.fragment].contains(snapshot.className), try self.screen(state: snapshot.state).identity == screen.identity else { throw Self.invalid() }
            }
            title = try Self.optionalText(config["title"], limit: 1024)
            text = try Self.optionalText(config["message"], limit: Self.maximumAlertMessageBytes)
            style = "simple"
            if let items = config["items"] {
                guard let values = items.object, Set(values.keys) == ["labels", "on_click"], let labels = values["labels"]?.array,
                      (1...Self.maximumAlertItems).contains(labels.count), let callback = values["on_click"] else { throw Self.invalid() }
                let sink = callback == .null ? nil : try context.callback(callback)
                for (index, label) in labels.enumerated() {
                    guard let title = try Self.optionalText(label, limit: 1024), !title.isEmpty else { throw Self.invalid() }
                    actions.append(AlertAction(title: title, which: Int64(index), callback: sink, isCancel: false))
                }
            }
            for (key, which) in [("positive_button", Int64(-1)), ("negative_button", -2), ("neutral_button", -3)] {
                if let button = config[key] {
                    guard let values = button.object, Set(values.keys) == ["text", "on_click"], let title = try Self.optionalText(values["text"], limit: 1024), !title.isEmpty else { throw Self.invalid() }
                    let callback = values["on_click"] ?? .null
                    actions.append(AlertAction(title: title, which: which, callback: callback == .null ? nil : try context.callback(callback), isCancel: key == "negative_button"))
                }
            }
            let cancelable: Bool
            if let value = config["cancelable"] { guard case let .bool(flag) = value else { throw Self.invalid() }; cancelable = flag }
            else { cancelable = true }
            alertCancelable = cancelable
            if progress == nil {
                if !actions.contains(where: \.isCancel), cancelable { actions.append(AlertAction(title: "Отмена", which: -2, callback: cancelSink, isCancel: true)) }
                guard !actions.isEmpty, title != nil || text != nil || config["items"] != nil else { throw Self.invalid() }
            }
        } else if kind == "bulletin" {
            guard Set(config.keys).isSubset(of: ["style", "text", "fragment", "duration_ms", "button", "icon", "id", "progress"]), let supplied = config["style"]?.string, ["simple", "success", "error"].contains(supplied),
                   let value = try Self.optionalText(config["text"], limit: 4096), !value.isEmpty else { throw Self.invalid() }
            // A bulletin the plugin names can be hidden and retitled later (`bulletinChange`); the name is its token.
            if let identifier = config["id"] {
                guard suppliedToken == nil, let name = identifier.string, UUID(uuidString: name) != nil else { throw Self.invalid() }
                guard !self.isCurrent(name, owner: context.pluginID) else { throw AyuBridgeFailure("invalid_state", "The bulletin is already pending or visible") }
                bulletinToken = name
            }
            // Android's `RadialProgressView` in the icon's place: a spinner instead of an icon.
            if let spinner = config["progress"] {
                guard spinner == .bool(true), config["icon"] == nil else { throw Self.invalid() }
                bulletinSpinner = true
            }
            // A resource id the host has no icon for is refused, not shown blank.
            if let icon = config["icon"] { bulletinIcon = try AyuPluginResources.icon(resource: icon) }
            if let duration = config["duration_ms"] {
                guard let milliseconds = duration.integer, (1...(bulletinToken == nil ? 10_000 : Self.maximumNamedBulletinMilliseconds)).contains(milliseconds) else { throw Self.invalid() }
                durationMilliseconds = milliseconds
            }
            if let button = config["button"] {
                guard let values = button.object, Set(values.keys) == ["text", "on_click"],
                      let title = try Self.optionalText(values["text"], limit: 1024), !title.isEmpty,
                      let callback = values["on_click"] else { throw Self.invalid() }
                bulletinButton = AlertAction(title: title, which: 0, callback: callback == .null ? nil : try context.callback(callback), isCancel: false)
            }
            if let reference = config["fragment"], reference != .null {
                let snapshot = try context.snapshot(of: reference)
                guard snapshot.className == Self.fragment, try self.screen(state: snapshot.state).identity == screen.identity else { throw Self.invalid() }
            }
            title = nil; text = value; style = supplied
        } else { throw AyuBridgeFailure.unsupported("presentation kind") }
        let token = suppliedToken ?? bulletinToken ?? UUID().uuidString
        let generation = try self.reserve(token, owner: context.pluginID, bulletin: kind == "bulletin")
        let presentation = Presentation(token: token, owner: context.pluginID, generation: generation, screen: screen, kind: kind, title: title, text: text, style: style, actions: actions, durationMilliseconds: durationMilliseconds, button: bulletinButton, icon: bulletinIcon,
                                        progress: progress, progressValue: progressValue, cancelable: alertCancelable, canCancel: canCancel, cancel: cancelSink, spinner: bulletinSpinner)
        let result: AyuBridgeAdapterResult = kind == "alert" ? .instance(className: Self.dialog, state: ["token": .string(token)]) : .value(.null)
        return AyuBridgeProviderResult(result, rollback: { self.cancelReservation(token) }, commit: { reference in
            DispatchQueue.main.async { self.present(presentation, reference: reference) }
        })
    }

    private static func optionalText(_ value: AyuBridgeValue?, limit: Int) throws -> String? {
        if value == nil || value == .null { return nil }
        guard let text = value?.string, text.utf8.count <= limit else { throw Self.invalid() }
        return text
    }

    /// Reserves a dialog or a bulletin of a plugin and answers the plugin's presentation generation.
    private func reserve(_ token: String, owner: String, bulletin: Bool) throws -> UUID {
        self.lock.lock(); defer { self.lock.unlock() }
        let same = self.reservations.values.filter { $0.bulletin == bulletin }
        let total = bulletin ? Self.maximumBulletins : Self.maximumDialogs
        let perPlugin = bulletin ? Self.maximumBulletinsPerPlugin : Self.maximumDialogsPerPlugin
        guard self.reservations[token] == nil, same.count < total, same.filter({ $0.owner == owner }).count < perPlugin else {
            throw AyuBridgeFailure("resource_limit", "Presentation quota exceeded")
        }
        let generation = self.ownerGenerations[owner] ?? UUID()
        self.ownerGenerations[owner] = generation
        self.reservations[token] = Reservation(owner: owner, generation: generation, bulletin: bulletin)
        return generation
    }

    private func cancelReservation(_ token: String) {
        self.lock.lock()
        self.reservations.removeValue(forKey: token)
        self.feedbackTokens = self.feedbackTokens.filter { $0.value != token }
        self.lock.unlock()
    }
    private func isCurrent(_ token: String, owner: String, generation: UUID? = nil) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        guard let reservation = self.reservations[token], reservation.owner == owner,
              self.ownerGenerations[owner] == reservation.generation else { return false }
        return generation == nil || generation == reservation.generation
    }
    private func dismiss(_ token: String, owner: String) {
        // A button may have already closed this owned dialog before Python runs.
        // Immutable token ownership is checked by the host's dialog handle.
        guard self.isCurrent(token, owner: owner) else { return }
        self.cancelReservation(token)
        DispatchQueue.main.async { self.removePresentation(token) }
    }
    private func isShowing(_ token: String, owner: String) -> Bool {
        guard self.isCurrent(token, owner: owner) else { return false }
        return DispatchQueue.main.sync {
            guard self.isCurrent(token, owner: owner) else { return false }
            if let expected = self.bulletinScreens[token] {
                guard let screen = self.screenSource?(), screen.identity == expected.identity, screen.accountIndex == expected.accountIndex else {
                    self.cancelReservation(token); self.removePresentation(token); return false
                }
            }
            // A dialog waiting for the one before it to settle is showing to its plugin, as on Android after `show()`.
            return self.dialogs[token]?.presentingViewController != nil || self.waiting.contains(where: { $0.token == token })
                || self.bulletins[token]?.window != nil
        }
    }

    public func reserveDialogToken(_ token: String, pluginID: String) throws {
        guard UUID(uuidString: token) != nil else { throw Self.invalid() }
        _ = try self.reserve(token, owner: pluginID, bulletin: false)
    }

    @MainActor public func presentBridgeDialog(_ controller: UIViewController, token: String, pluginID: String) throws {
        guard self.isCurrent(token, owner: pluginID), let presenter = self.presenterSource?(),
              presenter.viewIfLoaded?.window != nil else {
            throw AyuBridgeFailure("screen_unavailable", "Presentation root is not visible")
        }
        // Android stacks dialogs: this one goes over whatever dialog, sheet or settings screen is on top.
        try self.stack(controller, token: token, base: presenter)
    }

    // MARK: Stacked dialogs (`AyuPluginModalStack`)

    /// What a controller in the presentation chain is to this bridge.
    @MainActor private func standing(of node: any AyuPluginPresentationNode) -> AyuPluginModalStack.Standing {
        guard let controller = node as? UIViewController else { return .foreign }
        let id = ObjectIdentifier(controller)
        if let departure = self.departures[id] { return departure.ghost ? .ghost : .leaving }
        if controller.isBeingDismissed || (controller as? (any AyuBridgeModal))?.isLeaving == true { return .leaving }
        if self.dialogs.values.contains(where: { $0 === controller }) {
            return controller.isBeingPresented ? .arriving : .modal
        }
        if controller is AyuPluginScreenNavigationController { return controller.isBeingPresented ? .arriving : .hostScreen }
        return .foreign
    }

    @MainActor private func stackDecision(_ base: UIViewController) -> AyuPluginModalStack.Decision {
        AyuPluginModalStack.decide(base: base, windowRoot: base.viewIfLoaded?.window?.rootViewController, standing: { self.standing(of: $0) })
    }

    /// The controller a picker or a share sheet is presented from: the top of the plugin dialogs on screen,
    /// or the bound screen. Nil while something foreign covers the screen or its top dialog is in transition.
    @MainActor private func topPresenter() -> UIViewController? {
        guard let base = self.presenterSource?() else { return nil }
        guard base.viewIfLoaded?.window != nil else { return base }
        guard case let .present(from) = self.stackDecision(base) else { return nil }
        return (from as? UIViewController) ?? base
    }

    /// The view bulletins and toasts are drawn in: the topmost dialog the bridge shows (or the plugin settings
    /// screen), otherwise the bound screen. Android's toast is above every dialog.
    @MainActor private func feedbackSurface() -> UIView? {
        guard let base = self.presenterSource?(), let view = base.viewIfLoaded, let window = view.window else { return nil }
        let top = AyuPluginModalStack.top(base: base, windowRoot: window.rootViewController, standing: { self.standing(of: $0) })
        guard let top = top as? UIViewController else { return view }
        // A system alert's own view is its card: its bulletin goes into the window, over the alert, and stays
        // there when the alert's button closes it.
        if top is UIAlertController { return window }
        return top.viewIfLoaded ?? view
    }

    /// Puts a reserved dialog on screen over whatever the bridge shows. Throws when something that is not the
    /// bridge's covers the screen; behind a dialog that is still leaving or appearing it waits for that to end.
    @MainActor private func stack(_ controller: UIViewController, token: String, base: UIViewController) throws {
        switch self.stackDecision(base) {
        case .refuse:
            throw AyuBridgeFailure("screen_unavailable", "Another screen covers the plugin's screen")
        case let .present(from):
            self.dialogs[token] = controller
            self.show(controller, from: (from as? UIViewController) ?? base, base: base)
        case .wait:
            self.dialogs[token] = controller
            self.waiting.append(WaitingDialog(token: token, controller: controller, deadline: CACurrentMediaTime() + Self.stackPatience))
            self.reconcileSoon()
        }
    }

    @MainActor private func show(_ controller: UIViewController, from presenter: UIViewController, base: UIViewController) {
        self.issuedAt[ObjectIdentifier(controller)] = CACurrentMediaTime()
        if presenter === base, let alert = controller as? UIAlertController, let alertPresenter = self.alertPresenter { alertPresenter(alert) }
        else { presenter.present(controller, animated: true) }
    }

    /// Takes a dialog that is no longer in `dialogs` off the screen.
    @MainActor private func take(_ dialog: UIViewController) {
        let id = ObjectIdentifier(dialog), now = CACurrentMediaTime()
        let issued = self.issuedAt.removeValue(forKey: id)
        if let index = self.waiting.firstIndex(where: { $0.controller === dialog }) {
            // Closed before its turn came: it was never on screen, and its listeners still hear that it is gone.
            self.waiting.remove(at: index)
            dialog.dismiss(animated: false)
            return
        }
        // UIKit may not have started a presentation issued a moment ago: watch for it to appear after all.
        let keepUntil = (issued ?? now - 1) + 1
        if AyuPluginModalStack.closesAsGhost(dialog, standing: { self.standing(of: $0) }) {
            // Android closes a dialog under another one and leaves the upper one. UIKit would take the upper one
            // along, so this one only disappears and is removed when nothing hangs on it any more.
            self.departures[id] = Departure(controller: dialog, ghost: true, since: now, keepUntil: keepUntil)
            self.rehomeBulletins(leaving: dialog)
            if let modal = dialog as? (any AyuBridgeModal) { modal.closeUnderModal() } else { dialog.viewIfLoaded?.isHidden = true }
        } else {
            self.departures[id] = Departure(controller: dialog, ghost: false, since: now, keepUntil: keepUntil)
            self.rehomeBulletins(leaving: dialog)
            self.dismissFromScreen(dialog)
        }
        self.reconcileSoon()
    }

    @MainActor private func dismissFromScreen(_ dialog: UIViewController) {
        if dialog.presentedViewController != nil, !(dialog is AyuBridgeSheetViewController), let presenting = dialog.presentingViewController {
            // `dismiss` of a controller that presents something removes only what it presents (the spinner's
            // "stop loading?" prompt, a picker): dismissing from below removes both.
            presenting.dismiss(animated: false)
        } else {
            dialog.dismiss(animated: false)
        }
    }

    /// A dialog left or is about to: ghosts with nothing above them go, waiting dialogs get their turn.
    @MainActor private func reconcileSoon() {
        self.reconcileUntil = max(self.reconcileUntil, CACurrentMediaTime() + 1)
        self.scheduleReconcile()
    }

    @MainActor private func scheduleReconcile() {
        guard !self.reconcileScheduled else { return }
        self.reconcileScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            guard let self else { return }
            self.reconcileScheduled = false
            self.reconcile()
        }
    }

    @MainActor private func reconcile() {
        let now = CACurrentMediaTime()
        for (id, departure) in Array(self.departures) {
            let dialog = departure.controller
            guard dialog.presentingViewController != nil else {
                if now >= departure.keepUntil { self.departures.removeValue(forKey: id) }
                continue
            }
            if departure.ghost {
                guard !AyuPluginModalStack.closesAsGhost(dialog, standing: { self.standing(of: $0) }) else { continue }
                // What was shown over it is leaving: let that finish, then the ghost goes.
                if let upper = dialog.presentedViewController, self.standing(of: upper) == .leaving { continue }
                self.departures[id] = Departure(controller: dialog, ghost: false, since: now, keepUntil: departure.keepUntil)
                self.dismissFromScreen(dialog)
            } else if !dialog.isBeingDismissed, !dialog.isBeingPresented, now - departure.since >= Self.dismissalGrace {
                // UIKit does not carry out every dismissal issued while the controller's own presentation or
                // another transition is in flight. A dialog its plugin closed must not stay on screen.
                guard departure.retries < 8 else { self.departures.removeValue(forKey: id); continue }
                self.departures[id]?.retries += 1
                self.departures[id]?.since = now
                self.dismissFromScreen(dialog)
            }
        }
        if !self.waiting.isEmpty {
            let base = self.presenterSource?().flatMap { $0.viewIfLoaded?.window != nil ? $0 : nil }
            var still: [WaitingDialog] = []
            for entry in self.waiting {
                guard self.dialogs[entry.token] === entry.controller else { continue }
                var decision = AyuPluginModalStack.Decision.refuse
                if let base, still.isEmpty { decision = self.stackDecision(base) }
                else if !still.isEmpty { decision = .wait }
                switch decision {
                case let .present(from):
                    self.show(entry.controller, from: (from as? UIViewController) ?? base!, base: base!)
                case .wait where now < entry.deadline:
                    still.append(entry)
                case .wait, .refuse:
                    // The screen went away or stayed covered: the dialog is gone before it was seen. Its plugin
                    // learns it as it learns any dismissal (the dialog's listeners, `isShowing`).
                    NSLog("AyuPluginBridge: a dialog could not be presented over the screen and was dismissed")
                    self.dialogs.removeValue(forKey: entry.token)
                    self.cancelReservation(entry.token)
                    entry.controller.dismiss(animated: false)
                }
            }
            self.waiting = still
        }
        let cutoff = now - 2
        self.issuedAt = self.issuedAt.filter { $0.value >= cutoff }
        if !self.waiting.isEmpty || self.departures.values.contains(where: { !$0.ghost }) || now < self.reconcileUntil { self.scheduleReconcile() }
    }

    /// Bulletins drawn in a dialog that is leaving move to what is shown below it: Android's bulletin belongs
    /// to the screen and outlives the dialog.
    @MainActor private func rehomeBulletins(leaving dialog: UIViewController) {
        guard let view = dialog.viewIfLoaded else { return }
        let own = self.bulletins.values.filter { $0.isDescendant(of: view) }
        guard !own.isEmpty else { return }
        // The dialog is a departure by now: the surface is what stays on screen.
        let surface = self.feedbackSurface()
        for bulletin in own {
            guard let surface, surface !== bulletin.superview else { bulletin.removeFromSuperview(); continue }
            bulletin.removeFromSuperview()
            Self.attach(bulletin: bulletin, to: surface)
        }
    }

    private static func attach(bulletin: UIView, to surface: UIView) {
        surface.addSubview(bulletin)
        bulletin.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bulletin.leadingAnchor.constraint(equalTo: surface.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            bulletin.trailingAnchor.constraint(equalTo: surface.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            bulletin.bottomAnchor.constraint(equalTo: surface.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    /// The window that shows the bound screen: plugin overlays go over the application there
    /// (`window.decor`, `window.overlay.*`). Nil while no screen is visible, so a locked or inactive
    /// application takes no new overlay.
    @MainActor public func bridgeOverlayParent(pluginID: String) -> UIView? {
        guard self.screenSource?() != nil else { return nil }
        return self.applicationWindow()
    }

    /// Whether a presented controller is a dialog of the bridge (a `Dialog`, a custom-view alert or a sheet).
    /// The application's binding keeps the screen below such a dialog visible to plugins: the plugin that
    /// shows a dialog still has its activity, as on Android.
    ///
    /// A screen of the plugin manager (a plugin's settings, `AyuPluginScreenNavigationController`) counts too. It is
    /// a UIKit modal over the manager's screen, and Android shows plugin settings as a fragment of the same activity:
    /// a settings row that shows a bulletin, opens a dialog or asks for `get_last_fragment()` has its screen, and
    /// what it presents appears over the settings.
    @MainActor public static func isBridgeDialog(_ controller: UIViewController?) -> Bool {
        controller is (any AyuBridgeModal) || controller is AyuPluginScreenNavigationController
    }

    public func dismissBridgeDialog(token: String, pluginID: String) {
        guard self.isCurrent(token, owner: pluginID) else { return }
        self.cancelReservation(token)
        DispatchQueue.main.async { self.removePresentation(token) }
    }

    @MainActor private func present(_ presentation: Presentation, reference: AyuBridgeValue) {
        guard self.isCurrent(presentation.token, owner: presentation.owner, generation: presentation.generation),
              let screen = self.screenSource?(), screen.identity == presentation.screen.identity, screen.accountIndex == presentation.screen.accountIndex,
              let presenter = self.presenterSource?(), presenter.viewIfLoaded?.window != nil else { self.cancelReservation(presentation.token); return }
        if presentation.kind == "alert" {
            // Over whatever dialog of the bridge is on screen (Android stacks dialogs). The request was accepted
            // only while that was possible; a foreign screen that appeared since is logged, not ignored.
            let stack: @MainActor (UIViewController) -> Void = { [weak self] controller in
                guard let self else { return }
                do { try self.stack(controller, token: presentation.token, base: presenter) } catch {
                    NSLog("AyuPluginBridge: an accepted alert could not be presented: the screen was covered meanwhile")
                    self.cancelReservation(presentation.token)
                }
            }
            if let progress = presentation.progress {
                // Closes the dialog once and reports afterwards, so the callback can present again.
                let close: @MainActor (@escaping @MainActor () -> Void) -> Void = { [weak self] report in
                    guard let self, self.isCurrent(presentation.token, owner: presentation.owner, generation: presentation.generation) else { return }
                    self.cancelReservation(presentation.token)
                    guard let dialog = self.dialogs.removeValue(forKey: presentation.token) else { report(); return }
                    self.waiting.removeAll { $0.controller === dialog }
                    self.reconcileSoon()
                    guard let presenting = dialog.presentingViewController else { report(); return }
                    presenting.dismiss(animated: true) { report() }
                }
                let dialog = AyuPluginProgressDialogController(
                    spinner: progress == "spinner", indeterminate: progress == "indeterminate", title: presentation.title, message: presentation.text,
                    progress: Int(clamping: presentation.progressValue), cancelable: presentation.cancelable,
                    buttons: presentation.actions.map { action in
                        .init(title: action.title) { close { action.callback?.send([reference, .integer(action.which)]) } }
                    })
                dialog.onTouch = { [weak dialog] in
                    guard let dialog else { return }
                    guard dialog.isSpinner else { close { presentation.cancel?.send([reference]) }; return }
                    // Android: AlertDialog.showCancelAlert(), unless setCanCancel(false).
                    guard presentation.canCancel, dialog.presentedViewController == nil else { return }
                    let prompt = UIAlertController(title: "Остановить загрузку?", message: "Вы хотите отменить загрузку?", preferredStyle: .alert)
                    prompt.addAction(UIAlertAction(title: "Подождать", style: .default))
                    prompt.addAction(UIAlertAction(title: "Остановить", style: .cancel) { _ in close { presentation.cancel?.send([reference]) } })
                    dialog.present(prompt, animated: true)
                }
                stack(dialog)
                return
            }
            let alert = UIAlertController(title: presentation.title, message: presentation.text, preferredStyle: .alert)
            for action in presentation.actions {
                alert.addAction(UIAlertAction(title: action.title, style: action.isCancel ? .cancel : .default) { [weak self, weak alert] _ in
                    guard let self, self.isCurrent(presentation.token, owner: presentation.owner, generation: presentation.generation) else { return }
                    self.cancelReservation(presentation.token)
                    self.dialogs.removeValue(forKey: presentation.token)
                    // A dialog closed under this alert goes now, and one that waited for it gets its turn.
                    self.reconcileSoon()
                    // Deliver after native dismissal, so a callback can safely
                    // present another alert/bulletin without racing this modal.
                    alert?.dismiss(animated: true) { action.callback?.send([reference, .integer(action.which)]) }
                })
            }
            stack(alert)
        } else {
            // Android shows one bulletin at a time: the plugin's new one replaces its previous one.
            self.lock.lock()
            let replaced = self.bulletins.keys.filter { $0 != presentation.token && self.reservations[$0]?.owner == presentation.owner }
            for token in replaced { self.reservations.removeValue(forKey: token) }
            self.feedbackTokens = self.feedbackTokens.filter { !replaced.contains($0.value) }
            self.lock.unlock()
            for token in replaced { self.removePresentation(token) }
            let label = UILabel()
            label.text = presentation.text; label.numberOfLines = 0
            label.textColor = .white; label.font = .preferredFont(forTextStyle: .subheadline)
            label.textAlignment = presentation.spinner ? .natural : .center; label.isAccessibilityElement = true
            label.tag = Self.bulletinTextTag
            if let image = presentation.icon?.image(color: .white) {
                let attachment = NSTextAttachment()
                attachment.image = image
                let text = NSMutableAttributedString(attachment: attachment)
                text.append(NSAttributedString(string: "  " + (presentation.text ?? "")))
                label.attributedText = text
                label.accessibilityLabel = presentation.text
            }
            let container = UIView()
            container.backgroundColor = presentation.style == "error" ? .systemRed : presentation.style == "success" ? .systemGreen : .darkGray
            container.layer.cornerRadius = 12
            // The dialogs of the bridge cover the screen: a bulletin and a toast go over the topmost one, as Android's toast goes over every Dialog.
            let surface: UIView = self.feedbackSurface() ?? presenter.view
            container.addSubview(label); Self.attach(bulletin: container, to: surface)
            label.translatesAutoresizingMaskIntoConstraints = false
            if presentation.spinner {
                let indicator = UIActivityIndicatorView(style: .medium)
                indicator.color = .white
                indicator.startAnimating()
                container.addSubview(indicator)
                indicator.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    indicator.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                    indicator.centerYAnchor.constraint(equalTo: label.centerYAnchor)
                ])
            }
            let button: UIButton?
            if let action = presentation.button {
                let control = UIButton(type: .system)
                control.setTitle(action.title, for: .normal)
                control.setTitleColor(.white, for: .normal)
                control.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
                control.titleLabel?.numberOfLines = 0
                control.addAction(UIAction { [weak self] _ in
                    guard let self, self.isCurrent(presentation.token, owner: presentation.owner, generation: presentation.generation) else { return }
                    // Revoke before delivery so subsequent touch releases cannot
                    // enqueue a second callback. The sender checks load generation.
                    self.cancelReservation(presentation.token)
                    self.removePresentation(presentation.token)
                    guard let screen = self.screenSource?(), screen.identity == presentation.screen.identity,
                          screen.accountIndex == presentation.screen.accountIndex else { return }
                    action.callback?.send([])
                }, for: .touchUpInside)
                container.addSubview(control)
                control.translatesAutoresizingMaskIntoConstraints = false
                button = control
            } else { button = nil }
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: presentation.spinner ? 46 : 12), label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                label.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
                label.bottomAnchor.constraint(equalTo: button?.topAnchor ?? container.bottomAnchor, constant: -12)
            ])
            if let button {
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
                    button.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                    button.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
                    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
                ])
            }
            self.bulletins[presentation.token] = container
            self.bulletinScreens[presentation.token] = presentation.screen
            UIAccessibility.post(notification: .announcement, argument: presentation.text)
            // Expiry retains only scalar identity, never the button's callback
            // or its UI tree after a tap, unload or screen invalidation.
            let token = presentation.token, owner = presentation.owner, generation = presentation.generation
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(presentation.durationMilliseconds))) { [weak self] in
                guard let self, self.isCurrent(token, owner: owner, generation: generation) else { return }
                self.cancelReservation(token); self.removePresentation(token)
            }
        }
    }

    @MainActor private func removePresentation(_ token: String) {
        if let dialog = self.dialogs.removeValue(forKey: token) { self.take(dialog) }
        self.bulletins.removeValue(forKey: token)?.removeFromSuperview()
        self.bulletinScreens.removeValue(forKey: token)
    }

    /// Several at once (unload, lock, account change): none of them is a dialog that stays, so none becomes a ghost.
    @MainActor private func removePresentations(_ tokens: [String]) {
        let dialogs = tokens.compactMap { self.dialogs.removeValue(forKey: $0) }
        for dialog in dialogs { self.take(dialog) }
        for token in tokens { self.removePresentation(token) }
    }
}

extension AyuPluginApplicationBridge: AyuPluginWindowSnapshotHost {
    public var bridgeWindowSnapshotAvailable: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.windowSnapshotBound
    }

    @MainActor public func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage {
        guard let take = self.windowSnapshotSource, let window = self.bridgeOverlayParent(pluginID: pluginID) else {
            throw AyuBridgeFailure("screen_unavailable", "No visible application window")
        }
        return try take(window, source, size)
    }
}
