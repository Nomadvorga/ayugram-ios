import UIKit

private final class AyuSteamXML: NSObject, XMLParserDelegate {
    var values = [String: String]()
    var games = [String]()
    private var buffer = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { buffer = "" }
    func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { buffer += String(decoding: data, as: UTF8.self) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "name", !text.isEmpty { games.append(text) }
        if ["steamID", "onlineState", "gameName", "stateMessage"].contains(elementName), values[elementName] == nil { values[elementName] = text }
        buffer = ""
    }
}

enum AyuSteam {
    static func load(id: String, command: String, argument: String, parent: UIViewController, insert: @escaping (String) -> Void) {
        let profile = "https://steamcommunity.com/profiles/" + id
        let library = command == ".slibrary" || command == ".sflibrary"
        let inventory = command == ".sinv"
        let game = ["tf2": 440, "dota": 570, "dota2": 570, "dota 2": 570, "cs2": 730][argument.lowercased()] ?? 730
        let endpoint = inventory ? "https://steamcommunity.com/inventory/\(id)/\(game)/2?l=english&count=5000" : profile + (library ? "/games?tab=all&xml=1" : "?xml=1")
        guard let url = URL(string: endpoint) else { return }
        let request = URLRequest(url: url, timeoutInterval: 15)
        URLSession.shared.dataTask(with: request) { [weak parent] data, response, _ in
            var result: String?
            var rows = [String]()
            if let data, data.count <= 16_777_216, (response as? HTTPURLResponse)?.statusCode == 200 {
                if inventory, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = object["descriptions"] as? [[String: Any]] {
                    rows = items.compactMap { $0["market_name"] as? String ?? $0["name"] as? String }.sorted()
                } else {
                    let delegate = AyuSteamXML()
                    let parser = XMLParser(data: data)
                    parser.delegate = delegate
                    parser.shouldResolveExternalEntities = false
                    if parser.parse() {
                        if library {
                            rows = delegate.games.sorted()
                            if command == ".slibrary" { rows = Array(rows.prefix(10)) }
                        } else if let name = delegate.values["steamID"] {
                            let state = delegate.values["gameName"] ?? delegate.values["onlineState"] ?? "—"
                            result = "🎮 \(name) · \(state)" + ([".sp", ".sprofile"].contains(command) ? "\n" + profile : "")
                        }
                    }
                }
            }
            let output = result, entries = rows
            DispatchQueue.main.async {
                guard let parent, parent.viewIfLoaded?.window != nil, AyuCommandTools.enabled("steam") else { return }
                if let output { insert(output); return }
                guard parent.presentedViewController == nil else { return }
                if !entries.isEmpty {
                    insert("")
                    let list = AyuToolList(title: "Steam · \(entries.count)", rows: entries)
                    parent.present(UINavigationController(rootViewController: list), animated: true)
                } else {
                    let alert = UIAlertController(title: "Steam", message: "Нет публичных данных или сервис недоступен.", preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "Открыть в Steam", style: .default) { _ in
                        let path = inventory ? "/inventory/#\(game)" : library ? "/games/?tab=all" : ""
                        if let page = URL(string: profile + path) { UIApplication.shared.open(page) }
                    })
                    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                    parent.present(alert, animated: true)
                }
            }
        }.resume()
    }
}
