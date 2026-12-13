import UIKit

private final class AyuLanguageXML: NSObject, XMLParserDelegate {
    var strings = [String: String]()
    private var key: String?
    private var text = ""
    private var depth = 0
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        if depth == 1 && elementName == "resources" { return }
        guard depth == 2, elementName == "string", let name = attributes["name"], !name.isEmpty, strings[name] == nil else { parser.abortParsing(); return }
        key = name
        text = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if let key { strings[key] = text }
        key = nil
        depth -= 1
    }
}

final class AyuLanguageEditor: UITableViewController, UISearchResultsUpdating {
    private let storage = "ayu.plugin.runtime.lang_maker.strings"
    private var entries = [String: String]()
    private var keys = [String]()
    private let search = UISearchController(searchResultsController: nil)

    override func viewDidLoad() {
        super.viewDidLoad()
        entries = UserDefaults.standard.dictionary(forKey: storage) as? [String: String] ?? [:]
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        navigationItem.searchController = search
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItems = [UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(add)), UIBarButtonItem(title: "XML", style: .plain, target: self, action: #selector(xml))]
        updateSearchResults(for: search)
    }
    @objc private func close() { dismiss(animated: true) }
    @objc private func add() { edit(nil) }
    func updateSearchResults(for searchController: UISearchController) {
        let q = searchController.searchBar.text ?? ""
        keys = entries.keys.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) || entries[$0]?.localizedCaseInsensitiveContains(q) == true }.sorted()
        title = "Строки · \(keys.count)"
        tableView.reloadData()
    }
    private func save(_ updated: [String: String]) {
        UserDefaults.standard.set(updated, forKey: storage)
        entries = updated
        updateSearchResults(for: search)
    }
    private func message(_ text: String) {
        let alert = UIAlertController(title: "Lang Maker", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(alert, animated: true)
    }
    private func tokens(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+0-9.]*[a-zA-Z@%]+"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }.sorted()
    }
    private func edit(_ key: String?) {
        let alert = UIAlertController(title: key ?? "Новая строка", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Ключ"; $0.text = key; $0.isEnabled = key == nil }
        alert.addTextField { $0.placeholder = "Перевод"; $0.text = key.flatMap { self.entries[$0] } }
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields, let name = fields[0].text?.trimmingCharacters(in: .whitespaces), !name.isEmpty, let value = fields[1].text else { return }
            if let original = self.entries[name], key == nil || self.tokens(original) != self.tokens(value) { self.message("Ключ занят или изменены подстановки."); return }
            self.save(self.entries.merging([name: value]) { _, new in new })
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        present(alert, animated: true)
    }
    @objc private func xml() {
        let alert = UIAlertController(title: "XML · Буфер обмена", message: "Импорт добавляет только новые ключи из <resources>.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Импорт", style: .default) { [weak self] _ in
            guard let self else { return }
            let source = UIPasteboard.general.string ?? ""
            guard source.utf8.count <= 1_000_000, !source.contains("<!DOCTYPE") else { self.message("Нужен XML до 1 МБ без DTD."); return }
            let reader = AyuLanguageXML()
            let parser = XMLParser(data: Data(source.utf8))
            parser.delegate = reader
            parser.shouldResolveExternalEntities = false
            guard parser.parse(), !reader.strings.isEmpty else { self.message("Ожидаются элементы <string name=\"ключ\">текст</string> без повторов."); return }
            let count = self.entries.count
            self.save(self.entries.merging(reader.strings) { old, _ in old })
            self.message("Добавлено строк · \(self.entries.count - count)")
        })
        alert.addAction(UIAlertAction(title: "Скопировать XML", style: .default) { [weak self] _ in
            guard let self else { return }
            func escape(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            }
            let lines = self.entries.keys.sorted().map { "  <string name=\"\(escape($0))\">\(escape(self.entries[$0] ?? ""))</string>" }
            UIPasteboard.general.string = "<resources>\n" + lines.joined(separator: "\n") + "\n</resources>"
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        present(alert, animated: true)
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { keys.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "string") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "string")
        cell.textLabel?.text = keys[indexPath.row]
        cell.detailTextLabel?.text = entries[keys[indexPath.row]]
        cell.detailTextLabel?.numberOfLines = 0
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        edit(keys[indexPath.row])
    }
}
