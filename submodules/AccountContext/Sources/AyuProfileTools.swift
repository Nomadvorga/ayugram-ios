import UIKit
import TelegramCore
import SwiftSignalKit

public enum AyuProfileTools {
    public enum ContactClock: String {
        case message = "contact_time_message_time_v1"
        case lastSeen = "contact_time_last_seen_time_v1"

        public func zone(_ account: EnginePeer.Id, _ peer: EnginePeer.Id) -> TimeZone? {
            self.zone(account, peer, defaults: .standard)
        }

        private func zone(_ account: EnginePeer.Id, _ peer: EnginePeer.Id, defaults: UserDefaults) -> TimeZone? {
            guard peer != account, peer.namespace == Namespaces.Peer.CloudUser,
                  defaults.bool(forKey: "ayu.plugin.runtime.contact_time"), defaults.bool(forKey: "ayu.plugin.runtime.contact_time." + self.rawValue),
                  let name = defaults.string(forKey: AyuProfileTools.key("contact_time", account, peer)) else { return nil }
            return TimeZone(identifier: name)
        }

        #if targetEnvironment(simulator)
        public static func behaviorProbe() -> Bool {
            let suite = "ayu.contact-clock.probe.\(UUID())"
            guard let defaults = UserDefaults(suiteName: suite) else { return false }
            defer { defaults.removePersistentDomain(forName: suite) }
            let account = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(17))
            let other = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(18))
            let peer = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(77))
            let group = EnginePeer.Id(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(77))
            let key = AyuProfileTools.key("contact_time", account, peer)
            let root = "ayu.plugin.runtime.contact_time"
            defaults.set("Asia/Kathmandu", forKey: key)
            defaults.set("UTC", forKey: AyuProfileTools.key("contact_time", account, account))
            defaults.set("UTC", forKey: AyuProfileTools.key("contact_time", account, group))
            defaults.set(true, forKey: root + "." + Self.message.rawValue)
            guard Self.message.zone(account, peer, defaults: defaults) == nil else { return false }
            defaults.set(true, forKey: root)
            guard Self.message.zone(account, peer, defaults: defaults)?.secondsFromGMT(for: Date(timeIntervalSince1970: 1704067200)) == 20700,
                  Self.lastSeen.zone(account, peer, defaults: defaults) == nil,
                  Self.message.zone(other, peer, defaults: defaults) == nil,
                  Self.message.zone(account, account, defaults: defaults) == nil,
                  Self.message.zone(account, group, defaults: defaults) == nil else { return false }
            defaults.set(false, forKey: root + "." + Self.message.rawValue)
            defaults.set(true, forKey: root + "." + Self.lastSeen.rawValue)
            defaults.set("America/New_York", forKey: key)
            guard let zone = Self.lastSeen.zone(account, peer, defaults: defaults), Self.message.zone(account, peer, defaults: defaults) == nil,
                  zone.secondsFromGMT(for: Date(timeIntervalSince1970: 1710053999)) == -18000,
                  zone.secondsFromGMT(for: Date(timeIntervalSince1970: 1710054000)) == -14400 else { return false }
            defaults.set("Invalid/Zone", forKey: key)
            return Self.lastSeen.zone(account, peer, defaults: defaults) == nil
        }
        #endif
    }

    public static func observeContactClock(_ update: @escaping () -> Void) -> Disposable {
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { event in
            if event.object as? String == "contact_time" { update() }
        }
        return ActionDisposable { NotificationCenter.default.removeObserver(observer) }
    }

    public struct ChatHeader: Equatable {
        public let avatarSize: CGFloat
        public let showsUnread: Bool
        public let adaptive: Bool
        public let bubble: Bool
        public let glass: Bool
        public let press: Bool

        public init() {
            let fork = AyuProfileTools.enabled("centered_header_fork")
            let adaptive = AyuProfileTools.enabled("ios_adaptive_header")
            self.adaptive = adaptive
            self.avatarSize = fork ? CGFloat(min(40, max(10, AyuProfileTools.integer("centered_header_fork", "avatar_size_dp", 30)))) : 38
            self.showsUnread = (!fork || AyuProfileTools.flag("centered_header_fork", "show_unread_badge")) && (!adaptive || AyuProfileTools.flag("ios_adaptive_header", "unread_badge"))
            self.bubble = !adaptive || AyuProfileTools.flag("ios_adaptive_header", "bubble_enabled")
            self.glass = !adaptive || AyuProfileTools.flag("ios_adaptive_header", "ios_liquid_glass")
            self.press = !adaptive || AyuProfileTools.flag("ios_adaptive_header", "ios_press")
        }
    }

    public static func messageAvatarFrame(side: CGFloat, size: Int, x: Int, y: Int) -> CGRect {
        let diameter = min(side, max(0, CGFloat(size)))
        let room = side - diameter
        let middle = floor(room * 0.5)
        return CGRect(x: min(room, max(0, middle + CGFloat(x))), y: min(room, max(0, middle + CGFloat(y))), width: diameter, height: diameter)
    }

    public static func onlineMarkerFrame(diameter: CGFloat) -> CGRect {
        let side = min(diameter, min(12, max(6, ceil(diameter * 0.35))))
        return CGRect(x: diameter - side, y: diameter - side, width: side, height: side)
    }

    public static func nicknameBadge(_ account: EnginePeer.Id, _ peer: EnginePeer.Id) -> PeerEmojiStatus? {
        guard let raw = value("custom_emoji_nick", account, peer), let file = Int64(raw), file > 0 else { return nil }
        return PeerEmojiStatus(content: .emoji(fileId: file), expirationDate: nil)
    }

    public static func enabled(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: "ayu.plugin.runtime." + id)
    }

    public static func text(_ id: String, _ key: String, _ fallback: String = "") -> String {
        UserDefaults.standard.string(forKey: "ayu.plugin.runtime.\(id).\(key)") ?? fallback
    }

    public static func integer(_ id: String, _ key: String, _ fallback: Int = 0) -> Int {
        Int(text(id, key)) ?? fallback
    }

    public static func flag(_ id: String, _ key: String, _ fallback: Bool = true) -> Bool {
        let name = "ayu.plugin.runtime.\(id).\(key)"
        return UserDefaults.standard.object(forKey: name) == nil ? fallback : UserDefaults.standard.bool(forKey: name)
    }

    public static func key(_ id: String, _ account: EnginePeer.Id, _ peer: EnginePeer.Id) -> String {
        "ayu.plugin.runtime.\(id).local.\(account.toInt64()).\(peer.toInt64())"
    }

    public static func value(_ id: String, _ account: EnginePeer.Id, _ peer: EnginePeer.Id) -> String? {
        guard enabled(id) else { return nil }
        return UserDefaults.standard.string(forKey: key(id, account, peer))
    }

    public static func save(_ value: String?, _ id: String, _ account: EnginePeer.Id, _ peer: EnginePeer.Id) {
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        UserDefaults.standard.set(clean.isEmpty ? nil : clean, forKey: key(id, account, peer))
        changed(id)
    }

    public static func changed(_ id: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("AyuPluginRuntimeChanged"), object: id)
        }
    }

    public static var changes: Signal<Int, NoError> {
        Signal { subscriber in
            var generation = 0
            let token = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { _ in
                generation &+= 1
                subscriber.putNext(generation)
            }
            subscriber.putNext(0)
            return ActionDisposable { NotificationCenter.default.removeObserver(token) }
        }
    }

    public static func alias(_ account: EnginePeer.Id, _ peer: EnginePeer.Id) -> String? {
        if let local = value("local_contact_override", account, peer) { return local }
        if flag("contact_self_name", "contact_self_name_local_mode_v1", false) { return value("contact_self_name", account, peer) }
        return nil
    }

    public static func message(_ controller: UIViewController, _ title: String, _ body: String, copy: Bool = true) {
        let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
        if copy { alert.addAction(UIAlertAction(title: "Копировать", style: .default) { _ in UIPasteboard.general.string = body }) }
        alert.addAction(UIAlertAction(title: "ОК", style: .cancel))
        controller.present(alert, animated: true)
    }

    public static func input(_ controller: UIViewController, title: String, hint: String, initial: String = "", submit: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = hint
            field.text = initial
            field.clearButtonMode = .always
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "ОК", style: .default) { [weak alert] _ in
            submit(alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        })
        controller.present(alert, animated: true)
    }
}

/// Searchable native sheet used for peer lists, statistics and collectible offers.
public final class AyuProfileList: UITableViewController, UISearchResultsUpdating {
    public struct Row {
        public let title: String
        public let detail: String
        public let action: (() -> Void)?
        public let hold: (() -> Void)?
        public init(_ title: String, _ detail: String = "", hold: (() -> Void)? = nil, action: (() -> Void)? = nil) {
            self.title = title
            self.detail = detail
            self.hold = hold
            self.action = action
        }
    }
    private let search = UISearchController(searchResultsController: nil)
    private var filtered: [Row] = []
    public private(set) var filteredIndices: [Int] = []
    private var source: [Row] = []
    private var extra: (() -> Void)?
    public let request = MetaDisposable()
    public var retainedContext: AnyObject?
    // Keep pagination reachable even when the local filter matches no loaded rows.
    public var nextPage: (() -> Void)? {
        didSet {
            guard self.nextPage != nil else { self.tableView.tableFooterView = nil; return }
            let button = UIButton(type: .system)
            button.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: 50)
            button.setTitle("Загрузить ещё", for: .normal)
            button.addTarget(self, action: #selector(loadPage), for: .touchUpInside)
            self.tableView.tableFooterView = button
        }
    }
    public var rows: [Row] {
        get { self.source }
        set { self.source = newValue; self.updateSearchResults(for: self.search) }
    }

    public init(_ title: String) {
        super.init(style: .plain)
        self.title = title
        self.search.obscuresBackgroundDuringPresentation = false
        self.search.searchResultsUpdater = self
        self.navigationItem.searchController = self.search
        self.navigationItem.hidesSearchBarWhenScrolling = false
        self.definesPresentationContext = true
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { self.request.dispose() }

    public override func viewDidLoad() {
        super.viewDidLoad()
        self.tableView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held(_:))))
        self.tableView.keyboardDismissMode = .onDrag
    }

    public func show(_ controller: UIViewController) {
        controller.present(UINavigationController(rootViewController: self), animated: true)
    }
    public func button(_ title: String, action: @escaping () -> Void) {
        self.search.hidesNavigationBarDuringPresentation = false
        self.extra = action
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: title, style: .plain, target: self, action: #selector(performExtra))
    }
    public func clearButton() {
        self.extra = nil
        self.navigationItem.rightBarButtonItem = nil
    }
    public func presentOverSearch(_ alert: UIAlertController) {
        let presenter: UIViewController = self.search.isActive ? self.search : self
        guard presenter.presentedViewController == nil else { return }
        presenter.present(alert, animated: true)
    }
    public func finishSearch() {
        self.search.searchBar.text = nil
        self.search.isActive = false
        self.navigationItem.searchController = nil
    }
    @objc private func performExtra() { self.extra?() }
    @objc private func close() { self.navigationController?.dismiss(animated: true) }
    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let index = self.tableView.indexPathForRow(at: gesture.location(in: self.tableView)) else { return }
        let row = self.filtered[index.row]
        if let hold = row.hold { hold() } else { UIPasteboard.general.string = row.title + "\n" + row.detail }
    }
    public static func matchingIndices(_ rows: [Row], query: String) -> [Int] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return rows.indices.filter { i in
            let text = rows[i].title + " " + rows[i].detail
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }
    public func updateSearchResults(for searchController: UISearchController) {
        self.filteredIndices = Self.matchingIndices(self.source, query: searchController.searchBar.text ?? "")
        self.filtered = self.filteredIndices.map { self.source[$0] }
        self.tableView.reloadData()
        let label = UILabel()
        label.textAlignment = .center
        label.text = "Нет результатов"
        self.tableView.backgroundView = self.filtered.isEmpty ? label : nil
    }
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { self.filtered.count }
    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "row")
        let row = self.filtered[indexPath.row]
        cell.textLabel?.text = row.title
        cell.textLabel?.numberOfLines = 2
        cell.detailTextLabel?.text = row.detail
        cell.detailTextLabel?.numberOfLines = 4
        cell.accessoryType = row.action == nil ? .none : .disclosureIndicator
        return cell
    }
    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = self.filtered[indexPath.row]
        if let action = row.action { action() } else { AyuProfileTools.message(self, row.title, row.detail) }
    }
    @objc private func loadPage() {
        let next = self.nextPage
        self.nextPage = nil
        next?()
    }
}
