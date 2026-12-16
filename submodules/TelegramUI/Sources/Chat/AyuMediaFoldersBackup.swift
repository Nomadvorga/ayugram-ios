import AccountContext
import Display
import Foundation
import ObjectiveC
import SwiftSignalKit
import TelegramCore
import UIKit
import UniformTypeIdentifiers

extension ChatControllerImpl {
    /// Called after the root folder manager has dismissed. The presented navigation controller
    /// owns this flow and its picker delegate; no global chat retention.
    func ayuManageMediaFolderBackup(_ store: AyuMediaFolders) {
        guard let window = self.viewIfLoaded?.window, let root = window.rootViewController,
              root.presentedViewController == nil else { return }
        let owner = AyuMediaFoldersBackupOwner(chat: self, window: window)
        guard owner.isCurrent() else { return }
        let controller = AyuMediaFoldersBackupController(store: store, owner: owner)
        let navigation = AyuMediaFoldersBackupNavigationController(rootViewController: controller)
        owner.navigation = navigation
        root.present(navigation, animated: true)
    }
}

/// UIKit checks stay on main. Main-thread lifecycle and scope observations permanently revoke
/// the lifetime gate. Utility workers and the store's publication guard read only locked flags.
private final class AyuMediaFoldersBackupOwner: @unchecked Sendable {
    weak var chat: ChatControllerImpl?
    weak var window: UIWindow?
    weak var navigation: UINavigationController?
    private let scope: String
    private let account: String
    private let generation: String
    private let lifetime = AyuMediaFoldersBackupCancellation()
    let userId: Int64
    let ru: Bool

    @MainActor init(chat: ChatControllerImpl, window: UIWindow) {
        self.chat = chat
        self.window = window
        self.scope = chat.ayuScope
        self.account = String(chat.context.account.id.int64)
        self.generation = AyuChatOption.text("media_folders.native_generation")
        self.userId = chat.context.account.peerId.id._internalGetInt64Value()
        self.ru = chat.presentationData.strings.baseLanguageCode.hasPrefix("ru")
    }

    @MainActor func isCurrent() -> Bool {
        let current = self.matchesOwner()
        if !current { self.lifetime.cancel() }
        return current
    }

    @MainActor private func matchesOwner() -> Bool {
        guard Thread.isMainThread, self.lifetime.isActive, let chat = self.chat, let window = self.window,
              !window.isHidden, UIApplication.shared.applicationState == .active,
              chat.ayuScope == self.scope, String(chat.context.account.id.int64) == self.account,
              chat.effectiveNavigationController?.topViewController === chat, !chat.context.isFrozen,
              !chat.presentationInterfaceState.isNotAccessible, !self.generation.isEmpty,
              AyuChatOption.enabled("media_folders"),
              AyuChatOption.text("media_folders.native_generation") == self.generation else { return false }
        let visible = chat.viewIfLoaded?.window === window
        if let navigation = self.navigation {
            guard !navigation.isBeingDismissed, navigation.presentingViewController != nil,
                  window.rootViewController?.presentedViewController === navigation else { return false }
            var presented: UIViewController = navigation
            while let next = presented.presentedViewController { presented = next }
            // An in-place picker can adapt full screen and detach the chat/manager views.
            return visible || navigation.viewIfLoaded?.window === window || presented.viewIfLoaded?.window === window
        }
        return visible && window.rootViewController?.presentedViewController == nil
    }

    func checkOnWorker(_ cancellation: AyuMediaFoldersBackupCancellation) throws {
        try Task.checkCancellation()
        guard self.isActive(cancellation) else { throw CancellationError() }
    }

    func isActive(_ cancellation: AyuMediaFoldersBackupCancellation) -> Bool {
        // Weak loads check lifetime only; no UIKit state or controller property is read here.
        self.chat != nil && self.window != nil && self.navigation != nil
            && self.lifetime.isActive && cancellation.isActive
    }

    func cancel() { self.lifetime.cancel() }
}

private final class AyuMediaFoldersBackupCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.active
    }
    func cancel() {
        self.lock.lock()
        self.active = false
        self.lock.unlock()
    }
}

private final class AyuMediaFoldersBackupNavigationController: UINavigationController {
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let controller = self.viewControllers.first as? AyuMediaFoldersBackupController {
            if self.presentingViewController == nil { controller.cancel() }
            else { controller.validateOwner() }
        }
    }
}

/// Retained by the selected UIAlertAction or associated picker until UIKit releases its modal.
/// The transition is the primary completion; deinit covers dismissal without a coordinator.
@MainActor private final class AyuMediaFoldersBackupSelection {
    private var selected: (@MainActor @Sendable () -> Void)?

    init(_ selected: @escaping @MainActor @Sendable () -> Void) { self.selected = selected }

    deinit {
        if let selected = self.selected { DispatchQueue.main.async(execute: selected) }
    }

    func complete() {
        guard let selected = self.selected else { return }
        self.selected = nil
        // Let UIKit finish modal bookkeeping before the manager presents another controller.
        DispatchQueue.main.async(execute: selected)
    }

    func cancel() { self.selected = nil }

    func afterDismissal(of controller: UIViewController) {
        // UIKit owns the automatic dismissal. Leave its callback first so the transition
        // has started, then join it instead of issuing a second dismiss with a lost completion.
        DispatchQueue.main.async { [self, weak controller] in
            guard self.selected != nil else { return }
            guard let controller else { self.complete(); return }
            if controller.presentingViewController == nil {
                self.complete()
            } else if controller.isBeingDismissed,
                      let transition = controller.transitionCoordinator ?? controller.presentingViewController?.transitionCoordinator,
                      transition.animate(alongsideTransition: nil, completion: { [self] context in
                          if context.isCancelled { self.selected = nil }
                          else { self.complete() }
                      }) {
                return
            } else if !controller.isBeingDismissed {
                controller.dismiss(animated: true) { [self] in self.complete() }
            }
        }
    }
}

private final class AyuMediaFoldersBackupFile: @unchecked Sendable {
    private static let cleanupQueue = DispatchQueue(label: "AyuMediaFolders.backup.cleanup", qos: .utility)
    let directory: URL
    let url: URL

    init(data: Data, active: () throws -> Void) throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-media-folders-" + UUID().uuidString, isDirectory: true)
        self.url = self.directory.appendingPathComponent("media-folders.json")
        try active()
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: false)
        do {
            try data.write(to: self.url, options: .atomic)
            try active()
        } catch {
            try? FileManager.default.removeItem(at: self.directory)
            throw error
        }
    }

    deinit {
        let directory = self.directory
        Self.cleanupQueue.async { try? FileManager.default.removeItem(at: directory) }
    }
}

private final class AyuMediaFoldersBackupController: UITableViewController, UIDocumentPickerDelegate {
    private let store: AyuMediaFolders
    private let owner: AyuMediaFoldersBackupOwner
    private var task: Task<Void, Never>?
    private var cancellation = AyuMediaFoldersBackupCancellation()
    private var requestId = UUID()
    private var observers: [NSObjectProtocol] = []
    private let scopeRequest = MetaDisposable()
    private var picker: UIDocumentPickerViewController?
    private weak var pickerSelection: AyuMediaFoldersBackupSelection?
    private static var pickerSelectionKey: UInt8 = 0
    private weak var share: UIActivityViewController?
    private var exportFile: AyuMediaFoldersBackupFile?
    private var busy = false

    init(store: AyuMediaFolders, owner: AyuMediaFoldersBackupOwner) {
        self.store = store
        self.owner = owner
        super.init(style: .grouped)
        self.title = self.text("Резервные копии папок", "Folder Backups")
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        self.observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let sharing = self.share != nil
                self.cancel(keepingShare: sharing)
                // An external share may itself deactivate the app. Its completion retains the
                // file until the activity ends; returning to this revoked manager closes it.
                if !sharing { self.navigationController?.dismiss(animated: false) }
            }
        })
        self.observers.append(NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.validateOwner()
            }
        })
        self.observers.append(NotificationCenter.default.addObserver(forName: UIWindow.didBecomeHiddenNotification, object: owner.window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.validateOwner() }
        })
        self.scopeRequest.set(owner.chat?.presentationInterfaceStatePromise.get().start(next: { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.validateOwner() }
            } else {
                DispatchQueue.main.async { self?.validateOwner() }
            }
        }))
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        self.cancellation.cancel()
        self.task?.cancel()
        self.scopeRequest.dispose()
        for observer in self.observers { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !self.owner.isCurrent() { self.cancel(); self.dismiss(animated: true) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if self.isBeingDismissed || self.navigationController?.isBeingDismissed == true { self.cancel() }
    }

    @objc private func close() {
        self.cancel()
        self.dismiss(animated: true)
    }

    func cancel(keepingShare: Bool = false) {
        self.owner.cancel()
        self.scopeRequest.dispose()
        self.requestId = UUID()
        self.cancellation.cancel()
        self.task?.cancel()
        self.task = nil
        self.pickerSelection?.cancel()
        self.pickerSelection = nil
        self.picker?.delegate = nil
        self.picker?.dismiss(animated: false)
        self.picker = nil
        // The activity completion handler owns its own lease until the share has actually ended.
        if !keepingShare {
            self.share?.dismiss(animated: false)
            self.share = nil
        }
        self.exportFile = nil
        self.busy = false
    }

    func validateOwner() {
        if !self.owner.isCurrent() {
            self.cancel()
            self.navigationController?.dismiss(animated: false)
        }
    }

    private func beginWork() -> (UUID, AyuMediaFoldersBackupCancellation) {
        self.cancellation.cancel()
        self.task?.cancel()
        self.cancellation = AyuMediaFoldersBackupCancellation()
        self.requestId = UUID()
        self.busy = true
        self.tableView.reloadData()
        return (self.requestId, self.cancellation)
    }

    private func finishWork(_ id: UUID) -> Bool {
        guard self.requestId == id else { return false }
        self.task = nil
        self.busy = false
        self.tableView.reloadData()
        return !Task.isCancelled && self.cancellation.isActive && self.owner.isCurrent()
    }

    private func text(_ ru: String, _ en: String) -> String { self.owner.ru ? ru : en }

    private func kindName(_ kind: AyuMediaFolders.Kind) -> String {
        switch kind {
        case .gif: return "GIF"
        case .sticker: return self.text("Стикеры", "Stickers")
        case .emoji: return self.text("Эмодзи", "Emoji")
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 3 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        self.busy ? self.text("Обработка…", "Working…") : self.text("Копия содержит папки текущего аккаунта, состав и порядок вкладок. Медиафайлы и настройки оформления не включаются.", "A backup contains this account’s folders, membership and tab order. Media files and appearance settings are excluded.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "backup") ?? UITableViewCell(style: .default, reuseIdentifier: "backup")
        cell.textLabel?.text = [self.text("Экспорт JSON…", "Export JSON…"), self.text("Импорт JSON…", "Import JSON…"), self.text("Сбросить папки…", "Reset Folders…")][indexPath.row]
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.textColor = indexPath.row == 2 ? .systemRed : .label
        cell.isUserInteractionEnabled = !self.busy
        cell.contentView.alpha = self.busy ? 0.5 : 1
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !self.busy, self.owner.isCurrent() else { return }
        switch indexPath.row {
        case 0: self.chooseKinds(title: self.text("Экспорт папок", "Export Folders"), kinds: AyuMediaFolders.Kind.allCases) { [weak self] kind in self?.export(kind) }
        case 1: self.openPicker()
        case 2: self.chooseKinds(title: self.text("Сброс папок", "Reset Folders"), kinds: AyuMediaFolders.Kind.allCases) { [weak self] kind in self?.confirmReset(kind) }
        default: break
        }
    }

    private func presentAlert(_ alert: UIAlertController) {
        guard self.owner.isCurrent(), self.presentedViewController == nil else { return }
        alert.popoverPresentationController?.sourceView = self.view
        alert.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
        self.present(alert, animated: true)
    }

    private func chooseKinds(title: String, kinds: [AyuMediaFolders.Kind], apply: @escaping @MainActor @Sendable (AyuMediaFolders.Kind?) -> Void) {
        guard self.owner.isCurrent() else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        self.addSelection(to: alert, title: self.text("Все разделы", "All Included Kinds"), style: .default) { apply(nil) }
        for kind in kinds {
            self.addSelection(to: alert, title: self.kindName(kind), style: .default) { apply(kind) }
        }
        alert.addAction(UIAlertAction(title: self.text("Отмена", "Cancel"), style: .cancel))
        self.presentAlert(alert)
    }

    private func addSelection(to alert: UIAlertController, title: String, style: UIAlertAction.Style, apply: @escaping @MainActor @Sendable () -> Void) {
        // Capture this token in the action, not the alert itself; the manager is always weak.
        // No callback is installed until an actual tap, so cancel/outside taps cannot commit.
        var selection: AyuMediaFoldersBackupSelection?
        alert.addAction(UIAlertAction(title: title, style: style) { [weak self, weak alert] _ in
            guard selection == nil, let self, self.owner.isCurrent() else { return }
            let chosen = AyuMediaFoldersBackupSelection { [weak self] in
                guard let self, self.owner.isCurrent(), self.presentedViewController == nil else { return }
                apply()
            }
            selection = chosen
            if let alert { chosen.afterDismissal(of: alert) }
            else { chosen.complete() }
        })
    }

    private func export(_ kind: AyuMediaFolders.Kind?) {
        guard self.owner.isCurrent() else { return }
        let (id, cancellation) = self.beginWork()
        let owner = self.owner
        let store = self.store
        self.task = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) { () throws -> AyuMediaFoldersBackupFile in
                try owner.checkOnWorker(cancellation)
                let data = try store.backupData(kind: kind, whileActive: { owner.isActive(cancellation) })
                try owner.checkOnWorker(cancellation)
                return try AyuMediaFoldersBackupFile(data: data, active: { try owner.checkOnWorker(cancellation) })
            }
            do {
                let file = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { cancellation.cancel(); worker.cancel() })
                guard let self, self.finishWork(id) else { return }
                self.exportFile = file
                let share = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
                self.share = share
                share.popoverPresentationController?.sourceView = self.view
                share.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                share.completionWithItemsHandler = { [weak self, file] _, _, _, _ in
                    withExtendedLifetime(file) {}
                    if self?.exportFile === file { self?.exportFile = nil }
                    self?.share = nil
                }
                self.present(share, animated: true)
            } catch {
                guard let self, self.finishWork(id) else { return }
                self.showError(error)
            }
        }
    }

    private func openPicker() {
        guard self.owner.isCurrent(), self.presentedViewController == nil else { return }
        self.pickerSelection?.cancel()
        self.pickerSelection = nil
        self.cancellation.cancel()
        self.cancellation = AyuMediaFoldersBackupCancellation()
        self.requestId = UUID()
        // Open in place: hold the security scope only during coordinated worker IO. Parsing and
        // confirmation never retain the picked URL or access the provider after that scope ends.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        self.picker = picker
        self.present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let pending = objc_getAssociatedObject(controller, &Self.pickerSelectionKey) as? AyuMediaFoldersBackupSelection
        guard self.picker === controller || (pending != nil && self.pickerSelection === pending) else { return }
        controller.delegate = nil
        self.picker = nil
        self.pickerSelection?.cancel()
        self.pickerSelection = nil
        self.cancellation.cancel()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard self.picker === controller else { return }
        controller.delegate = nil
        self.picker = nil
        guard self.owner.isCurrent(), urls.count == 1, let url = urls.first, url.isFileURL else { return }
        let id = self.requestId
        let cancellation = self.cancellation
        let selection = AyuMediaFoldersBackupSelection { [weak self] in
            guard cancellation.isActive, let self, self.requestId == id,
                  self.owner.isCurrent(), self.presentedViewController == nil else { return }
            self.pickerSelection = nil
            self.readBackup(url)
        }
        // The picker owns only the token; the token never owns the picker or manager. A pending
        // selection without a coordinator completes on picker release, and cancel drops its URL.
        self.pickerSelection = selection
        objc_setAssociatedObject(controller, &Self.pickerSelectionKey, selection, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        selection.afterDismissal(of: controller)
    }

    private func readBackup(_ url: URL) {
        guard self.owner.isCurrent() else { return }
        let (id, cancellation) = self.beginWork()
        let owner = self.owner
        self.task = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) { () throws -> AyuMediaFolders.Backup in
                try owner.checkOnWorker(cancellation)
                let data: Data
                do {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    var contents: Data?
                    var readError: Error?
                    var coordinationError: NSError?
                    let coordinator = NSFileCoordinator(filePresenter: nil)
                    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
                        do {
                            try owner.checkOnWorker(cancellation)
                            contents = try Data(contentsOf: coordinatedURL)
                            try owner.checkOnWorker(cancellation)
                        } catch { readError = error }
                    }
                    if let coordinationError { throw coordinationError }
                    if let readError { throw readError }
                    guard let contents else { throw AyuMediaFolders.BackupError.invalidFormat }
                    data = contents
                }
                try owner.checkOnWorker(cancellation)
                let backup = try AyuMediaFolders.decodeBackup(data)
                try owner.checkOnWorker(cancellation)
                return backup
            }
            do {
                let backup = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { cancellation.cancel(); worker.cancel() })
                guard let self, self.finishWork(id) else { return }
                guard backup.originalUserId == nil || backup.originalUserId == owner.userId else {
                    self.showMessage(self.text("Копия другого аккаунта", "Different Account"), self.text("Оригинальная копия предназначена для другого аккаунта Telegram.", "This original backup belongs to a different Telegram account."))
                    return
                }
                self.chooseKinds(title: self.text("Восстановить из копии", "Restore Backup"), kinds: backup.kinds) { [weak self] kind in
                    self?.confirmImport(backup, kind: kind)
                }
            } catch {
                guard let self, self.finishWork(id) else { return }
                self.showError(error)
            }
        }
    }

    private func confirmImport(_ backup: AyuMediaFolders.Backup, kind: AyuMediaFolders.Kind?) {
        guard self.owner.isCurrent() else { return }
        let kinds = kind.map { [$0] } ?? backup.kinds
        let counts = kinds.map { self.kindName($0) + ": " + String(backup.folderCounts[$0] ?? 0) }.joined(separator: "\n")
        var message = self.text("Будут заменены папки выбранных разделов текущего аккаунта, включая состав, порядок и вкладку «Все».", "This replaces the selected kinds in the current account, including membership, order and the All tab.") + "\n\n" + counts
        if backup.isOriginal {
            message += "\n\n" + self.text("Оригинальная копия не содержит названия и видимости «Все» или ссылок на исходные сообщения. Для них будут использованы значения по умолчанию. Настройки плагина не импортируются.", "The original backup has no All name/visibility or source-message references. These use native defaults. Plugin preferences are not imported.")
        }
        let alert = UIAlertController(title: self.text("Заменить папки?", "Replace Folders?"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("Отмена", "Cancel"), style: .cancel))
        self.addSelection(to: alert, title: self.text("Заменить", "Replace"), style: .destructive) { [weak self] in
            self?.apply(backup: backup, kind: kind)
        }
        self.presentAlert(alert)
    }

    private func confirmReset(_ kind: AyuMediaFolders.Kind?) {
        guard self.owner.isCurrent() else { return }
        let target = kind.map(self.kindName) ?? self.text("Все разделы", "All Kinds")
        let alert = UIAlertController(title: self.text("Сбросить папки?", "Reset Folders?"), message: target + "\n\n" + self.text("Папки и их состав будут удалены из текущего аккаунта. Название, видимость и порядок «Все» будут сброшены. Сообщения и медиафайлы сохранятся.", "This removes folder membership from the current account and resets the All tab’s name, visibility and order. Messages and media files are preserved."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("Отмена", "Cancel"), style: .cancel))
        self.addSelection(to: alert, title: self.text("Сбросить", "Reset"), style: .destructive) { [weak self] in
            self?.apply(backup: nil, kind: kind)
        }
        self.presentAlert(alert)
    }

    private func apply(backup: AyuMediaFolders.Backup?, kind: AyuMediaFolders.Kind?) {
        guard self.owner.isCurrent() else { return }
        let (id, cancellation) = self.beginWork()
        let owner = self.owner
        let store = self.store
        self.task = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) {
                try owner.checkOnWorker(cancellation)
                if let backup {
                    try store.restoreBackup(backup, kind: kind, whileActive: { owner.isActive(cancellation) })
                } else {
                    try store.resetBackup(kind: kind, whileActive: { owner.isActive(cancellation) })
                }
                try owner.checkOnWorker(cancellation)
            }
            do {
                try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { cancellation.cancel(); worker.cancel() })
                guard let self, self.finishWork(id) else { return }
                self.showMessage(self.text("Готово", "Done"), self.text("Папки текущего аккаунта обновлены.", "The current account’s folders have been updated."))
            } catch {
                guard let self, self.finishWork(id) else { return }
                self.showError(error)
            }
        }
    }

    private func showMessage(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        self.presentAlert(alert)
    }

    private func showError(_ error: Error) {
        guard !(error is CancellationError) else { return }
        let message: String
        switch error as? AyuMediaFolders.BackupError {
        case .unsupportedVersion?: message = self.text("Эта версия копии не поддерживается.", "This backup version is not supported.")
        case .unsupportedFormat?: message = self.text("Формат копии не поддерживается. Выберите нативную копию, Media Folders v1 или GIF Folders.", "Unsupported format. Choose a native, Media Folders v1 or GIF Folders backup.")
        case .invalidFormat?: message = self.text("Копия повреждена или имеет неверную структуру.", "The backup is damaged or has an invalid structure.")
        case .changedDuringExport?: message = self.text("Папки изменились во время экспорта. Повторите попытку.", "Folders changed during export. Please try again.")
        case .inactive?: message = self.text("Сессия папок изменилась. Откройте управление папками заново.", "The folder session changed. Please reopen folder management.")
        case .missingKind?: message = self.text("В копии нет выбранного раздела.", "The selected kind is absent from the backup.")
        case nil: message = self.text("Не удалось прочитать или записать копию. Повторите попытку.", "The backup could not be read or written. Please try again.")
        }
        self.showMessage(self.text("Не удалось обработать копию", "Backup Failed"), message)
    }
}
