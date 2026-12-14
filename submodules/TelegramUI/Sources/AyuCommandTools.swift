import UIKit
import UIKit.UIGestureRecognizerSubclass
import Postbox
import AccountContext
import Display
import ChatControllerInteraction
import TelegramPresentationData
import TelegramCore
import SwiftSignalKit
import AyuPluginBridge

final class AyuPencilGesture: UILongPressGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard AyuCommandTools.enabled("spen_support") else { state = .failed; return }
        super.touchesBegan(touches, with: event)
    }
}

enum AyuShortcuts {
    static func rules(_ source: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in source.split(whereSeparator: { $0.isNewline || $0 == ";" }) {
            let rule = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if rule.count == 2, !rule[0].isEmpty, !rule[1].isEmpty { result[rule[0]] = rule[1] }
        }
        return result
    }

    static func variables(title: String, id: String, now: Date = Date()) -> [String: String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: now)
        formatter.dateFormat = "dd.MM.yyyy"
        return ["{chat}": title, "{ct}": title, "{cid}": id, "{peer}": id, "{chatid}": id, "{time}": time, "{date}": formatter.string(from: now)]
    }

    // Look up only placeholders present in the original template. A chat title
    // can contain braces and must never be interpreted as another placeholder.
    static func expand(_ template: String, variables: [String: String]) -> String {
        var result = ""
        var rest = template[...]
        while let brace = rest.firstIndex(of: "{") {
            result += rest[..<brace]
            rest = rest[brace...]
            if let key = variables.keys.first(where: { rest.hasPrefix($0) }) {
                result += variables[key] ?? ""
                rest = rest.dropFirst(key.count)
            } else {
                result.append("{")
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }
}

enum AyuCommandTools {
    static let prefix = "ayu.plugin.runtime."

    static func enabled(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: prefix + id)
    }

    static func handle(_ text: String, parent: ChatControllerImpl, peer: EnginePeer?, insert: @escaping (String) -> Void) -> Bool {
        let defaults = UserDefaults.standard
        if !text.hasPrefix(".") && !enabled("EasyShortcuts") { return false }
        let parts = text.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard let first = parts.first else { return false }
        let command = first.lowercased()
        let argument = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        func value(_ key: String) -> String { defaults.string(forKey: prefix + key) ?? "" }
        func show(_ title: String, _ message: String) {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            parent.present(alert, animated: true)
        }
        if AyuQuotifyPlus.handle(command, argument: argument, parent: parent) { return true }
        switch command {
        case ".altushka" where enabled("altushka_clicker_pg"):
            parent.present(AyuTapGame(), animated: true)
        case ".stella" where enabled("stella"):
            AyuStella.show(in: parent.view)
        case ".lang" where enabled("lang_maker"):
            parent.present(UINavigationController(rootViewController: AyuLanguageEditor()), animated: true)
        case ".ndb" where enabled("ndb"):
            guard let image = UIPasteboard.general.image, image.size.width > 0, image.size.height > 0 else {
                show("Фон аккаунтов", "Скопируйте фотографию и повторите .ndb")
                return true
            }
            let size = CGSize(width: 600, height: 150)
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                let w = image.size.width * scale, h = image.size.height * scale
                image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
            }
            defaults.set(data, forKey: prefix + "ndb.image")
            show("Фон сохранён", "Откройте меню переключения аккаунтов.")
        case ".ymap" where enabled("ayu_yandex_maps"):
            guard !argument.isEmpty else { show("Яндекс Карты", ".ymap адрес или широта, долгота"); return true }
            var url = URLComponents(string: "https://yandex.ru/maps/")!
            let pair = argument.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, let lat = Double(pair[0]), let lon = Double(pair[1]), (-90...90).contains(lat), (-180...180).contains(lon) {
                url.queryItems = [URLQueryItem(name: "ll", value: "\(lon),\(lat)"), URLQueryItem(name: "pt", value: "\(lon),\(lat),pm2rdm"), URLQueryItem(name: "z", value: "16")]
            } else { url.queryItems = [URLQueryItem(name: "text", value: argument)] }
            if let link = url.string { parent.openUrl(link, concealed: false) }
        case ".browser" where enabled("browser_shortcut"):
            let raw = value("browser_shortcut.url").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, let url = URLComponents(string: raw.contains("://") ? raw : "https://" + raw), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false, url.user == nil, url.password == nil, let link = url.string else {
                show("Ярлык", "Задайте адрес сайта в настройках browser_shortcut."); return true
            }
            let alert = UIAlertController(title: value("browser_shortcut.name"), message: link, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Открыть", style: .default) { [weak parent] _ in parent?.openUrl(link, concealed: false) })
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            parent.present(alert, animated: true)
        case ".exitfy" where enabled("exitfy"), ".exitfy2" where enabled("exitFy_v2"):
            let context = parent.context
            let plugin = command == ".exitfy" ? "exitfy" : "exitFy_v2"
            if ["on", "off", "next"].contains(argument.lowercased()) {
                let mode = argument.lowercased()
                let _ = (updateProxySettingsInteractively(accountManager: context.sharedContext.accountManager) { current in
                    var updated = current
                    if mode == "off" { updated.enabled = false; return updated }
                    guard !current.servers.isEmpty else { return current }
                    let index = current.activeServer.flatMap { current.servers.firstIndex(of: $0) }
                    let next = mode == "next" ? ((index ?? -1) + 1) % current.servers.count : (index ?? 0)
                    updated.activeServer = current.servers[next]
                    updated.enabled = true
                    return updated
                } |> deliverOnMainQueue).startStandalone(next: { [weak parent] _ in
                    guard let parent, enabled(plugin) else { return }
                    parent.push(context.sharedContext.makeProxySettingsController(context: context))
                })
            } else if command == ".exitfy" {
                parent.push(context.sharedContext.makeProxySettingsController(context: context))
            } else {
                let _ = (context.account.networkState |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak parent] state in
                    guard let parent, enabled("exitFy_v2") else { return }
                    let status: String
                    switch state {
                    case let .online(proxy): status = "В сети · " + (proxy?.address ?? "напрямую")
                    case let .connecting(proxy): status = "Подключение · " + (proxy?.address ?? "напрямую")
                    case let .updating(proxy): status = "Обновление · " + (proxy?.address ?? "напрямую")
                    case .waitingForNetwork: status = "Ожидание сети"
                    }
                    let panel = UIAlertController(title: "ExitFy · Telegram", message: status, preferredStyle: .alert)
                    panel.addAction(UIAlertAction(title: "Прокси и задержка", style: .default) { [weak parent] _ in parent?.push(context.sharedContext.makeProxySettingsController(context: context)) })
                    panel.addAction(UIAlertAction(title: "Закрыть", style: .cancel))
                    parent.present(panel, animated: true)
                })
            }
        case ".clean" where enabled("extera_clean"):
            let days = min(3650, max(1, defaults.object(forKey: prefix + "extera_clean.days") as? Int ?? 90))
            let context = parent.context
            let signal = combineLatest(context.engine.messages.chatList(group: .root, count: 500), context.engine.messages.chatList(group: .archive, count: 500))
            let _ = (signal |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak parent] root, archive in
                guard let parent, enabled("extera_clean") else { return }
                let now = Int(Date().timeIntervalSince1970)
                var rows: [(Int, EnginePeer)] = []
                for item in root.items + archive.items {
                    guard let peer = item.renderedPeer.peers[item.renderedPeer.peerId], peer.id != context.account.peerId, peer.id.namespace != Namespaces.Peer.SecretChat,
                          let last = item.messages.map({ $0.timestamp }).max() else { continue }
                    let age = (now - Int(last)) / 86400
                    if age >= days { rows.append((age, peer)) }
                }
                rows.sort { $0.0 > $1.0 }
                let list = AyuToolList(title: "Без сообщений ≥ \(days) дн. · \(rows.count)", rows: rows.map { "\($0.0) дн. · \($0.1.compactDisplayTitle)" }) { [weak parent] index in
                    parent?.openPeer(peer: rows[index].1, navigation: .chat(textInputState: nil, subject: nil, peekData: nil), fromMessage: nil)
                }
                parent.present(UINavigationController(rootViewController: list), animated: true)
            })
        case ".qh" where enabled("quantahut"):
            Task { @MainActor [weak parent] in
                guard let parent, enabled("quantahut") else { return }
                let rows = AyuPluginService.shared.plugins.map { ($0.isEnabled ? "✓ " : "– ") + $0.id + " · " + $0.version }.filter { argument.isEmpty || $0.localizedCaseInsensitiveContains(argument) }.sorted()
                parent.present(UINavigationController(rootViewController: AyuToolList(title: "Quanta · \(rows.count)", rows: rows)), animated: true)
            }
        case ".nowsteam", ".snp", ".sprofile", ".sp", ".slibrary", ".sflibrary", ".sinv":
            guard enabled("steam") else { return false }
            let id = value("steam.steam_id")
            guard id.count == 17, UInt64(id) != nil else { show("Steam", "Укажите SteamID64 в настройках."); return true }
            AyuSteam.load(id: id, command: command, argument: argument, parent: parent, insert: insert)
            return true
        default:
            guard enabled("EasyShortcuts") else { return false }
            let rules = AyuShortcuts.rules(value("EasyShortcuts.rules"))
            guard !rules.isEmpty else { return false }
            let chat = peer?.compactDisplayTitle ?? ""
            let cid = peer.map { String($0.id.id._internalGetInt64Value()) } ?? ""
            var expansions: [String: String] = [:]
            lazy var variables = AyuShortcuts.variables(title: chat, id: cid)
            var output = "", token = ""
            func flush() {
                if let template = rules[token] {
                    let expanded = expansions[token] ?? AyuShortcuts.expand(template, variables: variables)
                    expansions[token] = expanded
                    output += expanded
                } else { output += token }
                token = ""
            }
            for char in text {
                if char.isWhitespace { flush(); output.append(char) } else { token.append(char) }
            }
            flush()
            guard output != text else { return false }
            insert(output)
            return true
        }
        insert("")
        return true
    }
}

final class AyuToolList: UITableViewController {
    private let rows: [String]
    private let select: ((Int) -> Void)?

    init(title: String, rows: [String], select: ((Int) -> Void)? = nil) {
        self.rows = rows
        self.select = select
        super.init(style: .plain)
        self.title = title
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
    }
    required init?(coder: NSCoder) { nil }
    @objc private func close() { dismiss(animated: true) }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "line") ?? UITableViewCell(style: .default, reuseIdentifier: "line")
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.text = rows[indexPath.row]
        cell.selectionStyle = select == nil ? .none : .default
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let select { dismiss(animated: true) { select(indexPath.row) } }
    }
}
