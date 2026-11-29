import Foundation
import UserNotifications

/// One notification of a plugin, as the notification center gets it.
public struct AyuPluginNotification: Sendable, Equatable {
    public let identifier: String
    public let pluginID: String
    public let title: String
    public let text: String
    public let subtitle: String?
    public let group: String?
    public let sound: Bool
}

/// `notifications.*` (`Python/protocol.md`, "Notifications"): the notifications of `android.app.NotificationManager`
/// as local notifications delivered at once. A notification is named by the plugin, its tag and its id, so a plugin
/// replaces and cancels only its own. As on Android a posted notification outlives the plugin that posted it:
/// unloading removes nothing. A plugin shows at most `maximumActive` at a time, the number Android gives a package:
/// a new one beyond it is dropped and logged, while one that replaces a shown notification always goes through.
public final class AyuPluginNotificationsBridge: @unchecked Sendable {
    public static let shared = AyuPluginNotificationsBridge()
    public static let operations = ["notifications.enabled", "notifications.post", "notifications.cancel", "notifications.cancel_all"]
    /// Marks a plugin's notification in `userInfo` (the value is the plugin id), for the application's delegate.
    public static let userInfoKey = "ayuPluginNotification"
    static let identifierPrefix = "ayu-plugin."
    static let maximumTextLength = 1024
    static let maximumNameLength = 256
    /// `NotificationManagerService.MAX_PACKAGE_NOTIFICATIONS`.
    static let maximumActive = 50

    public struct Environment: Sendable {
        /// Whether the user lets the application show notifications.
        public let enabled: @Sendable () -> Bool
        /// Shows the notification now, in place of one with the same identifier. Dropped when not allowed.
        public let post: @Sendable (AyuPluginNotification) -> Void
        public let remove: @Sendable ([String]) -> Void
        /// Removes every notification whose identifier starts with the prefix.
        public let removeAll: @Sendable (String) -> Void
        /// The identifiers, among those that start with the prefix, of the notifications the user still has.
        public let active: @Sendable (String) -> [String]

        public init(enabled: @escaping @Sendable () -> Bool, post: @escaping @Sendable (AyuPluginNotification) -> Void,
                    remove: @escaping @Sendable ([String]) -> Void, removeAll: @escaping @Sendable (String) -> Void,
                    active: @escaping @Sendable (String) -> [String]) {
            self.enabled = enabled; self.post = post; self.remove = remove; self.removeAll = removeAll; self.active = active
        }

        public static let system = Environment(
            enabled: {
                let answer = AyuPluginNotificationAnswer()
                let done = DispatchSemaphore(value: 0)
                UNUserNotificationCenter.current().getNotificationSettings { settings in
                    answer.set([.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus))
                    done.signal()
                }
                // The center answers on a queue of its own; the caller is the host worker, never main.
                guard done.wait(timeout: .now() + 2) == .success else { return false }
                return answer.value
            },
            post: { notification in
                let content = UNMutableNotificationContent()
                content.title = notification.title
                content.body = notification.text
                if let subtitle = notification.subtitle { content.subtitle = subtitle }
                content.threadIdentifier = notification.group ?? AyuPluginNotificationsBridge.prefix(notification.pluginID)
                if notification.sound { content.sound = .default }
                content.userInfo = [AyuPluginNotificationsBridge.userInfoKey: notification.pluginID]
                // Android's notify answers nothing either: a notification the user does not allow is dropped.
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)) { _ in }
            },
            remove: { identifiers in
                let center = UNUserNotificationCenter.current()
                center.removePendingNotificationRequests(withIdentifiers: identifiers)
                center.removeDeliveredNotifications(withIdentifiers: identifiers)
            },
            removeAll: { prefix in
                UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                    let center = UNUserNotificationCenter.current()
                    let identifiers = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
                    center.removePendingNotificationRequests(withIdentifiers: identifiers)
                    center.removeDeliveredNotifications(withIdentifiers: identifiers)
                }
            },
            active: { prefix in
                let found = AyuPluginNotificationAnswer()
                let done = DispatchSemaphore(value: 0)
                UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                    found.set(delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
                    done.signal()
                }
                // Without an answer nothing is known to be shown, and the post goes through.
                guard done.wait(timeout: .now() + 2) == .success else { return [] }
                return found.identifiers
            })
    }

    private let environment: Environment

    public init(environment: Environment = .system) { self.environment = environment }

    public var capabilities: [String] { Self.operations }

    /// The start of every identifier of the plugin's notifications.
    static func prefix(_ pluginID: String) -> String { Self.identifierPrefix + Self.encoded(pluginID) + "." }

    /// A null tag and an empty one are different notifications, as on Android.
    static func identifier(pluginID: String, tag: String?, id: Int64) -> String {
        Self.prefix(pluginID) + (tag.map { "t" + Self.encoded($0) } ?? "n") + ".\(id)"
    }

    private static func encoded(_ text: String) -> String {
        Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    // MARK: Worker

    func prepareCall(pluginID owner: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        guard !Thread.isMainThread else { throw AyuBridgeFailure("wrong_thread", "Bridge dispatch cannot run on main") }
        let environment = self.environment
        switch operation {
        case "notifications.enabled":
            guard arguments.isEmpty else { throw Self.invalid("Invalid notifications.enabled arguments") }
            return AyuBridgeProviderResult(.value(.bool(environment.enabled())))
        case "notifications.post":
            guard Set(arguments.keys) == ["id", "tag", "title", "text", "subtitle", "group", "sound"],
                  let title = arguments["title"]?.string, let text = arguments["text"]?.string, let sound = arguments["sound"]?.bool,
                  let subtitle = Self.optional(arguments["subtitle"], limit: Self.maximumTextLength), let group = Self.optional(arguments["group"], limit: Self.maximumNameLength),
                  title.unicodeScalars.count <= Self.maximumTextLength, text.unicodeScalars.count <= Self.maximumTextLength else {
                throw Self.invalid("Invalid notifications.post arguments")
            }
            let notification = AyuPluginNotification(identifier: try Self.identifier(owner, arguments), pluginID: owner, title: title, text: text,
                                                     subtitle: subtitle, group: group, sound: sound)
            let active = environment.active(Self.prefix(owner))
            guard active.count < Self.maximumActive || active.contains(notification.identifier) else {
                NSLog("AyuPluginBridge [%@] has already posted %d notifications. Not showing more.", owner, Self.maximumActive)
                return AyuBridgeProviderResult(.value(.null))
            }
            return AyuBridgeProviderResult(.value(.null), commit: { _ in environment.post(notification) })
        case "notifications.cancel":
            guard Set(arguments.keys) == ["id", "tag"] else { throw Self.invalid("Invalid notifications.cancel arguments") }
            let identifier = try Self.identifier(owner, arguments)
            return AyuBridgeProviderResult(.value(.null), commit: { _ in environment.remove([identifier]) })
        case "notifications.cancel_all":
            guard arguments.isEmpty else { throw Self.invalid("Invalid notifications.cancel_all arguments") }
            let prefix = Self.prefix(owner)
            return AyuBridgeProviderResult(.value(.null), commit: { _ in environment.removeAll(prefix) })
        default:
            throw AyuBridgeFailure.unsupported(operation)
        }
    }

    private static func identifier(_ owner: String, _ arguments: [String: AyuBridgeValue]) throws -> String {
        guard let id = arguments["id"]?.integer, Int64(Int32.min)...Int64(Int32.max) ~= id, let tag = Self.optional(arguments["tag"], limit: Self.maximumNameLength) else {
            throw Self.invalid("A notification is named by an int id and a tag")
        }
        return Self.identifier(pluginID: owner, tag: tag, id: id)
    }

    /// A string within the limit or null; nil for anything else.
    private static func optional(_ value: AyuBridgeValue?, limit: Int) -> String?? {
        if value == .null { return .some(nil) }
        guard let text = value?.string, text.unicodeScalars.count <= limit else { return nil }
        return text
    }

    private static func invalid(_ message: String) -> AyuBridgeFailure { AyuBridgeFailure("invalid_arguments", message) }
}

private final class AyuPluginNotificationAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    private var listed: [String] = []
    var value: Bool { self.lock.lock(); defer { self.lock.unlock() }; return self.stored }
    var identifiers: [String] { self.lock.lock(); defer { self.lock.unlock() }; return self.listed }
    func set(_ value: Bool) { self.lock.lock(); self.stored = value; self.lock.unlock() }
    func set(_ identifiers: [String]) { self.lock.lock(); self.listed = identifiers; self.lock.unlock() }
}
