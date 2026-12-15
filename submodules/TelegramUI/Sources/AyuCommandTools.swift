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

enum AyuCommandAdapter {
    static func backgroundRect(_ image: CGSize, target: CGSize) -> CGRect? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = max(target.width / image.width, target.height / image.height)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: (target.width - w) / 2, y: (target.height - h) / 2, width: w, height: h)
    }

    static func languageRows(_ entries: [String: String], query: String) -> [String] {
        entries.keys.sorted().compactMap { key in
            guard let value = entries[key], key.localizedCaseInsensitiveContains(query) || value.localizedCaseInsensitiveContains(query) else { return nil }
            return key + " · " + value
        }
    }

    static func mapLink(_ argument: String) -> String? {
        guard !argument.isEmpty, var url = URLComponents(string: "https://yandex.ru/maps/") else { return nil }
        let pair = argument.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if pair.count == 2, let lat = Double(pair[0]), let lon = Double(pair[1]), (-90...90).contains(lat), (-180...180).contains(lon) {
            url.queryItems = [URLQueryItem(name: "ll", value: "\(lon),\(lat)"), URLQueryItem(name: "pt", value: "\(lon),\(lat),pm2rdm"), URLQueryItem(name: "z", value: "16")]
        } else { url.queryItems = [URLQueryItem(name: "text", value: argument)] }
        return url.string
    }

    static func browserLink(_ input: String) -> String? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URLComponents(string: raw.contains("://") ? raw : "https://" + raw),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url.string
    }

    static func steamID(_ input: String) -> String? {
        let id = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.utf8.count == 17, id.utf8.allSatisfy({ (48...57).contains($0) }), let value = UInt64(id),
              (76561197960265729...76561202255233023).contains(value) else { return nil }
        return id
    }

    static func serverIndex(mode: String, active: Int?, count: Int) -> Int? {
        guard count > 0, mode == "on" || mode == "next" else { return nil }
        guard let active, (0..<count).contains(active) else { return 0 }
        return mode == "next" ? (active + 1) % count : active
    }

    static func inactiveDays(last: Int, now: Int, threshold: Int) -> Int? {
        let days = (now - last) / 86400
        return days >= threshold ? days : nil
    }

    static func pluginRows(_ plugins: [(Bool, String, String)], query: String) -> [String] {
        plugins.map { ($0.0 ? "✓ " : "– ") + $0.1 + " · " + $0.2 }
            .filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }.sorted()
    }

    static func draft(_ command: String, argument: String, proxy: Int, enabled: (String) -> Bool) -> Result<String, DraftError>? {
        switch command {
        case ".calc" where enabled("shareui_advcalc"):
            guard let answer = AyuTextTools.calculate(argument) else { return .failure(.expression) }
            return .success(String(format: "%.12g", answer))
        case ".barcode" where enabled("BarcodeLang"), ".unbarcode" where enabled("BarcodeLang"):
            guard !argument.isEmpty else { return .failure(.text) }
            return .success(AyuTextTools.barcode(argument, decode: command == ".unbarcode"))
        case ".latex" where enabled("latex_plugin"):
            guard !argument.isEmpty else { return .failure(.text) }
            let formula = argument.contains("$$") ? argument : "$$" + argument + "$$"
            return .success(AyuTextTools.formula(formula).trimmingCharacters(in: .newlines))
        case ".itt" where enabled("itt"):
            let result = AyuTextTools.previewLinks(argument, proxy: proxy)
            return result == argument ? .failure(.link) : .success(result)
        default: return nil
        }
    }

    enum DraftError: String, Error {
        case expression = "Проверьте выражение, например .calc sqrt(81) + 2^3"
        case text = "Введите текст после команды"
        case link = "Укажите ссылку TikTok после .itt"
    }
}

#if targetEnvironment(simulator)
@MainActor func ayuCommandBehaviorProbe() -> [String: Bool] {
    var results = ayuEditorBehaviorProbe()
    results.merge(ayuLocalCommandChecks()) { $0 && $1 }
    return results
}

private func ayuLocalCommandChecks() -> [String: Bool] {
    var results: [String: Bool] = [:]
    let target = CGSize(width: 600, height: 150)
    results["ndb"] = AyuCommandAdapter.backgroundRect(CGSize(width: 300, height: 300), target: target) == CGRect(x: 0, y: -225, width: 600, height: 600) && AyuCommandAdapter.backgroundRect(.zero, target: target) == nil
    results["lang_maker"] = AyuCommandAdapter.languageRows(["one": "Да", "two": "Нет"], query: "ДА") == ["one · Да"]
    results["mikoto_nikki"] = AyuDiary.scene(0)?.1.first?.1 == 1 && AyuDiary.scene(4)?.1.isEmpty == true && AyuDiary.scene(5)?.1.first?.1 == 0 && AyuDiary.scene(-1) == nil
    func draft(_ name: String, _ argument: String, _ plugin: String) -> String? {
        guard AyuCommandAdapter.draft(name, argument: argument, proxy: 1, enabled: { _ in false }) == nil,
              case let .success(value)? = AyuCommandAdapter.draft(name, argument: argument, proxy: 1, enabled: { $0 == plugin }) else { return nil }
        return value
    }
    let barcode = draft(".barcode", "ёж|cat\n@name  🐾", "BarcodeLang")
    results["BarcodeLang"] = barcode?.hasPrefix("IIl|lIl|") == true && draft(".unbarcode", barcode ?? "", "BarcodeLang") == "ёж|cat\n@name  🐾"
    results["latex_plugin"] = draft(".latex", #"\sqrt{x_{12}} + y^{-2}"#, "latex_plugin") == "√(x₁₂) + y⁻²" && AyuTextTools.formula("a $$x^2") == "a $$x^2"
    results["shareui_advcalc"] = draft(".calc", "sqrt(81)+2^3^2-50%", "shareui_advcalc") == "520.5" && AyuTextTools.calculate("1/0") == nil && AyuTextTools.calculate("sqrt(-1)") == nil
    results["itt"] = draft(".itt", "https://vm.tiktok.com/A?a=1 https://not.tiktok.com/b", "itt") == "https://tnktok.com/A?a=1 https://not.tiktok.com/b"
    let translation = AyuTextTools.translation(":EN Привет 👋", language: "ru")
    results["translatica"] = translation?.language == "en" && translation?.text == "Привет 👋" && AyuTextTools.translation(":es", language: "ru") == nil
    let coordinates = AyuCommandAdapter.mapLink("55.75, 37.61").flatMap { URLComponents(string: $0) }
    let address = AyuCommandAdapter.mapLink("А & Б").flatMap { URLComponents(string: $0) }
    results["ayu_yandex_maps"] = coordinates?.queryItems?.first == URLQueryItem(name: "ll", value: "37.61,55.75") && address?.queryItems == [URLQueryItem(name: "text", value: "А & Б")]
    results["browser_shortcut"] = AyuCommandAdapter.browserLink(" example.org/a ") == "https://example.org/a" && AyuCommandAdapter.browserLink("https://user@example.org") == nil && AyuCommandAdapter.browserLink("file:///tmp") == nil
    results["exitfy"] = AyuCommandAdapter.serverIndex(mode: "on", active: 1, count: 2) == 1 && AyuCommandAdapter.serverIndex(mode: "next", active: nil, count: 0) == nil
    results["exitFy_v2"] = AyuCommandAdapter.serverIndex(mode: "next", active: 2, count: 3) == 0 && AyuCommandAdapter.serverIndex(mode: "next", active: nil, count: 2) == 0
    results["extera_clean"] = AyuCommandAdapter.inactiveDays(last: 1, now: 86401, threshold: 1) == 1 && AyuCommandAdapter.inactiveDays(last: 2, now: 86401, threshold: 1) == nil
    results["quantahut"] = AyuCommandAdapter.pluginRows([(true, "Ayu", "1"), (false, "Other", "2")], query: "AYU") == ["✓ Ayu · 1"]
    results["steam"] = AyuCommandAdapter.steamID(" 76561198000000000 ") == "76561198000000000" && AyuCommandAdapter.steamID("00000000000000000") == nil
    results["shikimori_search"] = AyuShikimori.behaviorProbe()
    let values = ["itt.proxy": 1, "unknown": 42]
    let exported = AyuComposerAdapter.settingsJSON { values[$0] }.flatMap { try? JSONDecoder().decode([String: Int].self, from: Data($0.utf8)) }
    results["cactus_export"] = exported == ["itt.proxy": 1] && AyuComposerAdapter.settingsJSON(read: { _ in nil }) == nil
    results["AI_TG_PLUS"] = AyuComposerAdapter.proofreadText(" a ", plain: true, protected: false) == " a " && AyuComposerAdapter.proofreadText("a", plain: true, protected: true) == nil && AyuComposerAdapter.proofreadText("a", plain: false, protected: false) == nil
    results["mention_avatars"] = AyuTextTools.mention("👋 @User", range: NSRange(location: 3, length: 5)) == "user" && AyuTextTools.mention("👋 @User", range: NSRange(location: 1, length: 4)) == nil
    results["scam_base_writer"] = AyuTextTools.matchesID("123", in: "ID:123!") && !AyuTextTools.matchesID("123", in: "id 1234")
    results["svg_inline"] = AyuTextTools.svg("a <svg><g/></svg> b") == "<svg><g/></svg>" && AyuTextTools.svg("<svg><use href='x'/></svg>") == nil
    results["ayu_rofls"] = AyuTextTools.effect("тест /KOMARU") == "komaru" && AyuTextTools.effect("https://example.org/komaru /pipes") == nil
    let entries = ["пр", "Привет", "Привет", "Я приду"]
    results["fast_answers"] = AyuInputSuggestions.answers(entries, text: "пр", contains: false, minimum: 2) == ["Привет"] && AyuInputSuggestions.answers(entries, text: "пр", contains: true, minimum: 2) == ["Привет", "Я приду"]
    results["sticker_hints_ecubz"] = AyuInputSuggestions.matchesSticker("Кот", text: "кот", sensitive: false) && !AyuInputSuggestions.matchesSticker("Кот", text: "кот", sensitive: true)
    results["quick_stickers"] = AyuInputSuggestions.stickerFrame(5, columns: 4, height: 112) == CGRect(x: 56, y: 0, width: 56, height: 56)
    results["sticker_bar"] = AyuInputSuggestions.savedStickers([3, 3, 2, 1, 4, 5, 6], id: { $0 }) == [3, 2, 1, 4, 5]
    results["floating_attach_button"] = AyuInputSuggestions.canAttach(draftEmpty: false, forwarding: false, editing: false, recording: false) && !AyuInputSuggestions.canAttach(draftEmpty: false, forwarding: false, editing: false, recording: true) && !AyuInputSuggestions.canAttach(draftEmpty: true, forwarding: false, editing: false, recording: false)
    let fileOptions = AyuTextFileOptions(generation: "probe", ext: ".md", pattern: "{dialog_name}-{date}-{time}-{chars}-{lines}", signature: "{date} {time} {dialog_name}")
    let document = fileOptions.render(text: "Я👋\r\n", title: "A/B {time}", now: Date(timeIntervalSince1970: 3723), zone: TimeZone(secondsFromGMT: 0)!)
    let longFile = AyuTextFileOptions(generation: "probe", ext: "../bad", pattern: "{dialog_name}", signature: "{dialog_name}").render(text: "a", title: String(repeating: "👋", count: 600))
    results["send_file_text"] = AyuInputSuggestions.fileData("Я\n") == Data([0xd0, 0xaf, 10]) && AyuInputSuggestions.fileData("") == nil &&
        document.name == "A_B {time}-19700101-010203-5-2.md" && document.caption == "1970-01-01 01:02:03 A/B {time}" &&
        longFile.name == String(repeating: "👋", count: 57) + ".txt" && longFile.caption == String(repeating: "👋", count: 512)
    return results
}
#endif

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
        if let result = AyuCommandAdapter.draft(command, argument: argument, proxy: command == ".itt" ? AyuChatOption.int("itt.proxy", 0, 0...2) : 0, enabled: enabled) {
            switch result {
            case let .success(output): insert(output)
            case let .failure(error): show(command, error.rawValue)
            }
            return true
        }
        switch command {
        case ".localdb" where enabled("local_db_analysis"):
            parent.ayuLocalDB(argument, insert: insert)
            return true
        case ".gs" where enabled("voice_collector") && (argument.isEmpty || argument == "add"):
            let reply = parent.presentationInterfaceState.interfaceState.replyMessageSubject
            let scope = parent.ayuScope
            let library = AyuVoiceLibrary(context: parent.context)
            insert("")
            DispatchQueue.main.async { [weak parent] in
                guard let parent, library.current, parent.ayuScope == scope, parent.viewIfLoaded?.window != nil,
                      parent.presentationInterfaceState.interfaceState.replyMessageSubject == reply else { return }
                if argument.isEmpty { parent.ayuShowAudioLibrary() }
                else if let id = reply?.messageId { parent.ayuSaveAudio(id) }
                else { parent.ayuChoices("Ответьте на аудио командой .gs add") }
            }
            return true
        case ".anime" where enabled("shikimori_search"):
            parent.ayuAnime(argument, insert: insert)
            return true
        case ".tr" where enabled("translatica"):
            parent.ayuTranslateDraft(argument, insert: insert)
            return true
        case ".altushka" where enabled("altushka_clicker_pg"):
            parent.present(AyuTapGame(), animated: true)
        case ".stella" where enabled("stella"):
            AyuStella.show(in: parent.view)
        case ".lang" where enabled("lang_maker"):
            if argument.isEmpty {
                parent.present(UINavigationController(rootViewController: AyuLanguageEditor()), animated: true)
            } else {
                let entries = defaults.dictionary(forKey: prefix + "lang_maker.strings") as? [String: String] ?? [:]
                let rows = AyuCommandAdapter.languageRows(entries, query: argument)
                parent.present(UINavigationController(rootViewController: AyuToolList(title: "Строки · \(rows.count)", rows: rows)), animated: true)
            }
        case ".ndb" where enabled("ndb"):
            let size = CGSize(width: 600, height: 150)
            guard let image = UIPasteboard.general.image, let rect = AyuCommandAdapter.backgroundRect(image.size, target: size) else {
                show("Фон аккаунтов", "Скопируйте фотографию и повторите .ndb")
                return true
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: rect)
            }
            defaults.set(data, forKey: prefix + "ndb.image")
            show("Фон сохранён", "Откройте меню переключения аккаунтов.")
        case ".ymap" where enabled("ayu_yandex_maps"):
            guard let link = AyuCommandAdapter.mapLink(argument) else { show("Яндекс Карты", ".ymap адрес или широта, долгота"); return true }
            parent.openUrl(link, concealed: false)
        case ".browser" where enabled("browser_shortcut"):
            guard let link = AyuCommandAdapter.browserLink(value("browser_shortcut.url")) else {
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
                    guard let next = AyuCommandAdapter.serverIndex(mode: mode, active: index, count: current.servers.count) else { return current }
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
                    if let age = AyuCommandAdapter.inactiveDays(last: Int(last), now: now, threshold: days) { rows.append((age, peer)) }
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
                let rows = AyuCommandAdapter.pluginRows(AyuPluginService.shared.plugins.map { ($0.isEnabled, $0.id, $0.version) }, query: argument)
                parent.present(UINavigationController(rootViewController: AyuToolList(title: "Quanta · \(rows.count)", rows: rows)), animated: true)
            }
        case ".nowsteam", ".snp", ".sprofile", ".sp", ".slibrary", ".sflibrary", ".sinv":
            guard enabled("steam") else { return false }
            guard let id = AyuCommandAdapter.steamID(value("steam.steam_id")) else { show("Steam", "Укажите SteamID64 в настройках."); return true }
            AyuSteam.load(id: id, command: command, argument: argument, parent: parent, insert: insert)
            return true
        default:
            if enabled("shikimori_search"), let mode = AyuShikimori.mode(command, read: value) {
                if mode == .profile && !argument.isEmpty { show("Shikimori", "Используйте \(command) без аргументов"); return true }
                if mode != .schedule || argument.isEmpty {
                    parent.ayuAnime(argument, mode: mode, insert: insert)
                    return true
                }
            }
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
