import Foundation
import UIKit
import TelegramCore
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import TextFormat

struct AyuTodoOptions: Equatable {
    let russian: Bool
    let done: String
    let pending: String
    let generation: String

    init(russian: Bool, done: String, pending: String, generation: String) {
        func marker(_ value: String, fallback: String) -> String {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count == 1, clean.utf16.count <= 32, clean != "[", clean != "]",
                  clean.unicodeScalars.contains(where: { $0.properties.isEmoji }) else { return fallback }
            return clean
        }
        self.russian = russian
        self.generation = generation
        self.done = marker(done, fallback: "✅")
        let other = marker(pending, fallback: "⏳")
        self.pending = other == self.done || other == "✅" ? (self.done == "⏳" ? "🔄" : "⏳") : other
    }

    static var current: Self {
        Self(russian: AyuChatOption.int("todo_list.lang", 0, 0...1) == 1, done: AyuChatOption.text("todo_list.emoji_done"), pending: AyuChatOption.text("todo_list.emoji_pending"), generation: AyuChatOption.text("todo_list.native_generation"))
    }

    var title: String { russian ? "Списки задач" : "Task lists" }
    var create: String { russian ? "Новый текстовый список" : "New text checklist" }
    var edit: String { russian ? "Редактировать задачи" : "Edit tasks" }
    func label(_ title: String, completed: Int, total: Int) -> String {
        let name = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return "\(completed == total ? done : pending) \(completed)/\(total) · \(name)"
    }
}

struct AyuTodoText: Equatable {
    static let separator = String(repeating: "━", count: 14)
    var title: String
    var subtitle = ""
    var tasks: [String] = []
    var completed = Set<Int>()

    static func parse(_ raw: String, options: AyuTodoOptions) -> Self? {
        guard raw.utf8.count <= 16384 else { return nil }
        let lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        guard lines.count >= 3, lines[0].hasPrefix("📋"), let divider = lines[1...].prefix(2).firstIndex(of: Substring(separator)) else { return nil }
        var list = Self(title: lines[0].dropFirst().trimmingCharacters(in: .whitespaces))
        if divider == 2 { list.subtitle = String(lines[1]) }
        guard !list.title.isEmpty, list.title.count <= 128 else { return nil }
        let markers = [options.done, "✅", options.pending, "⏳", "🔄", "⠀"]
        for line in lines.dropFirst(divider + 1) {
            var task = line.trimmingCharacters(in: .whitespaces)
            if task.isEmpty { continue }
            var marker = ""
            if task.first == "[", let end = task.firstIndex(of: "]") {
                marker = String(task[..<end].dropFirst())
                task = task[task.index(after: end)...].trimmingCharacters(in: .whitespaces)
            } else if let prefix = markers.first(where: { task.hasPrefix($0) }) {
                marker = prefix
                task = task.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
            let struck = task.hasPrefix("<s>") && task.hasSuffix("</s>")
            if struck { task = String(task.dropFirst(3).dropLast(4)) }
            guard !task.isEmpty, task.count <= 256, list.tasks.count < 28 else { return nil }
            if struck || marker == options.done || marker == "✅" { list.completed.insert(list.tasks.count) }
            list.tasks.append(task)
        }
        return list.tasks.isEmpty ? nil : list
    }

    func draft(_ options: AyuTodoOptions) -> String? {
        guard !title.isEmpty, title.count <= 128, (1...28).contains(tasks.count) else { return nil }
        var lines = ["📋 " + title]
        if !subtitle.isEmpty { lines.append(subtitle) }
        lines.append(Self.separator)
        for (index, task) in tasks.enumerated() {
            guard !task.isEmpty, task.count <= 256 else { return nil }
            lines.append("[\(completed.contains(index) ? options.done : options.pending)] \(task)")
        }
        let result = lines.joined(separator: "\n")
        return result.utf16.count <= 4096 ? result : nil
    }
}

private final class AyuTodoEditor: UITableViewController {
    private let options: AyuTodoOptions
    private var list: AyuTodoText
    private let apply: (String) -> Bool

    init(options: AyuTodoOptions, list: AyuTodoText, apply: @escaping (String) -> Bool) {
        self.options = options
        self.list = list
        self.apply = apply
        super.init(style: .insetGrouped)
        self.title = options.russian ? "Задачи" : "Tasks"
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: options.russian ? "В черновик" : "To draft", style: .done, target: self, action: #selector(save))
        self.updateSave()
    }

    required init?(coder: NSCoder) { nil }
    private func updateSave() { self.navigationItem.rightBarButtonItem?.isEnabled = self.list.draft(self.options) != nil }
    @objc private func cancel() { self.dismiss(animated: true) }
    @objc private func save() {
        guard let draft = self.list.draft(self.options) else { return }
        if self.apply(draft) { self.dismiss(animated: true) }
        else {
            let alert = UIAlertController(title: self.options.russian ? "Чат, черновик или настройки изменились" : "Chat, draft or settings changed", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : min(28, self.list.tasks.count + 1)
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if !self.list.tasks.isEmpty, !self.list.title.isEmpty, self.list.draft(self.options) == nil {
            return self.options.russian ? "Сократите список до 4096 символов" : "Shorten the list to 4096 characters"
        }
        return self.options.russian ? "Нажмите на задачу, чтобы изменить её статус. Смахните влево для удаления." : "Tap a task to change its status. Swipe left to delete."
    }
    private func label(_ index: IndexPath) -> String {
        if index.section == 0 { return index.row == 0 ? (options.russian ? "Заголовок" : "Title") : (options.russian ? "Описание" : "Description") }
        return index.row == list.tasks.count ? (options.russian ? "Добавить задачу" : "Add task") : (options.russian ? "Задача" : "Task")
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "task") ?? UITableViewCell(style: .default, reuseIdentifier: "task")
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.accessoryType = .none
        cell.accessibilityValue = nil
        if indexPath.section == 1, indexPath.row < list.tasks.count {
            let done = list.completed.contains(indexPath.row)
            cell.textLabel?.text = (done ? options.done : options.pending) + "  " + list.tasks[indexPath.row]
            cell.textLabel?.textColor = done ? .secondaryLabel : .label
            cell.accessoryType = .detailButton
            cell.accessibilityValue = done ? (options.russian ? "Выполнено" : "Done") : (options.russian ? "Осталось сделать" : "Pending")
        } else {
            let value = indexPath.section == 0 ? (indexPath.row == 0 ? list.title : list.subtitle) : ""
            cell.textLabel?.text = value.isEmpty ? label(indexPath) : value
            cell.textLabel?.textColor = value.isEmpty ? self.view.tintColor : .label
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        if indexPath.section == 1, indexPath.row < list.tasks.count {
            if !list.completed.insert(indexPath.row).inserted { list.completed.remove(indexPath.row) }
            tableView.reloadData()
            self.updateSave()
        } else { self.edit(indexPath) }
    }
    override func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) { self.edit(indexPath) }
    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { indexPath.section == 1 && indexPath.row < list.tasks.count }
    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        list.tasks.remove(at: indexPath.row)
        list.completed = Set(list.completed.filter { $0 != indexPath.row }.map { $0 > indexPath.row ? $0 - 1 : $0 })
        self.updateSave()
        tableView.reloadData()
    }
    private func edit(_ index: IndexPath) {
        let limit = index.section == 0 && index.row == 0 ? 128 : 256
        let alert = UIAlertController(title: label(index), message: nil, preferredStyle: .alert)
        let initial = index.section == 0 ? (index.row == 0 ? list.title : list.subtitle) : (index.row < list.tasks.count ? list.tasks[index.row] : "")
        alert.addTextField { $0.text = initial }
        alert.addAction(UIAlertAction(title: options.russian ? "Отмена" : "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            let value = String(text.split(whereSeparator: { $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(limit))
            if index.section == 0 {
                if index.row == 0 { self.list.title = value } else { self.list.subtitle = value }
            } else if !value.isEmpty {
                if index.row == self.list.tasks.count { self.list.tasks.append(value) } else { self.list.tasks[index.row] = value }
            }
            self.updateSave()
            self.tableView.reloadData()
        })
        self.present(alert, animated: true)
    }
}

#if targetEnvironment(simulator)
extension AyuTodoText {
    static func behaviorProbe() -> Bool {
        let options = AyuTodoOptions(russian: true, done: "☑️", pending: "👩‍💻", generation: "probe")
        let plain = AyuTodoOptions(russian: false, done: "   ", pending: "bad\ntext", generation: "probe")
        let value = Self(title: "Заказы", subtitle: "Пятница", tasks: ["Чай ☕", "Кофе"], completed: [1])
        guard let draft = value.draft(options), draft.contains("[👩‍💻] Чай ☕"), draft.contains("[☑️] Кофе"),
              Self.parse(draft, options: options) == value,
              Self.parse("📋 Заказы\r\nПятница\r\n\(separator)\r\n⏳ Чай ☕\r\n\r\n[✅] Кофе", options: options) == value,
              Self.parse("📋 Заказы\nПятница\n\(separator)\n[🔄] Чай ☕\n[?] <s>Кофе</s>", options: options) == value else { return false }
        return plain.title == "Task lists" && plain.pending == "⏳" && plain.done == "✅"
            && options.label(value.title, completed: 1, total: 2) == "👩‍💻 1/2 · Заказы"
            && options.label(value.title, completed: 2, total: 2) == "☑️ 2/2 · Заказы"
            && Self.parse("📋 Заказы\nЧай\nКофе", options: options) == nil
            && Self(title: "A", tasks: Array(repeating: "B", count: 29)).draft(options) == nil
            && Self(title: "A", tasks: Array(repeating: String(repeating: "🙂", count: 100), count: 28)).draft(options) == nil
    }
}

@MainActor func ayuTodoPreview(_ window: UIWindow) async throws -> Bool {
    let options = AyuTodoOptions(russian: true, done: "✅", pending: "⏳", generation: "probe")
    let sample = AyuTodoText(title: "Планы на пятницу", subtitle: "Команда", tasks: ["Подготовить фотографии для обсуждения на утренней встрече и отправить их коллегам", "Собрать отзывы"])
    let editor = AyuTodoEditor(options: options, list: sample, apply: { _ in false })
    window.rootViewController = UINavigationController(rootViewController: editor)
    let path = IndexPath(row: 0, section: 1)
    let table = editor.tableView!
    func frame(_ marker: String) -> CGRect? {
        guard let row = table.cellForRow(at: path), let label = row.textLabel, row.accessoryType == .detailButton,
              label.text == marker + "  " + sample.tasks[0], label.bounds.height > label.font.lineHeight * 1.5,
              label.frame.maxX <= row.contentView.bounds.width + 0.5, row.contentView.frame.maxX < row.bounds.width,
              label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 1 else { return nil }
        return row.convert(row.bounds, to: window)
    }
    try await Task.sleep(nanoseconds: 550_000_000)
    guard let initial = frame(options.pending) else { return false }
    editor.tableView(table, didSelectRowAt: path)
    try await Task.sleep(nanoseconds: 550_000_000)
    return frame(options.done) == initial
}
#endif

extension ChatControllerImpl {
    func ayuEditTodo(_ list: AyuTodoText, source: EngineMessage.Id? = nil) {
        let options = AyuTodoOptions.current
        let scope = self.ayuScope
        let input = self.presentationInterfaceState.interfaceState
        guard let root = self.viewIfLoaded?.window?.rootViewController, input.composeInputState.isEmpty, input.editMessage == nil, input.forwardMessageIds == nil, input.mediaDraftState == nil else {
            self.ayuChoices(options.russian ? "Сначала завершите текущий черновик" : "Finish the current draft first")
            return
        }
        let editor = AyuTodoEditor(options: options, list: list) { [weak self] text in
            guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil, self.presentationInterfaceState.subject == nil,
                  AyuChatOption.enabled("todo_list"), !options.generation.isEmpty, options == .current,
                  !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible, canSendMessagesToChat(self.presentationInterfaceState) else { return false }
            let state = self.presentationInterfaceState.interfaceState
            guard state.composeInputState.isEmpty, state.replyMessageSubject == input.replyMessageSubject, state.editMessage == nil, state.forwardMessageIds == nil, state.mediaDraftState == nil else { return false }
            if let source {
                guard let message = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(source)?._asMessage(), self.ayuReusable(message), AyuTodoText.parse(message.text, options: options) == list else { return false }
            }
            self.ayuInsert(text)
            return true
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .pageSheet
        root.present(navigation, animated: true)
    }
}
