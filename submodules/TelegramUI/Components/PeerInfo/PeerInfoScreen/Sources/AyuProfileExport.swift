import UIKit
import AccountContext
import TelegramCore
import SwiftSignalKit
import PeerInfoPaneNode

extension PeerInfoScreenNode {
    var ayuCanExport: Bool {
        guard AyuProfileTools.enabled("save_selected_files"), let data = self.data,
              self.sharedMediaChatLocation.peerId.namespace != Namespaces.Peer.SecretChat,
              !peerInfoIsCopyProtected(data: data, sharedMediaFromForumTopic: self.sharedMediaFromForumTopic) else { return false }
        switch self.paneContainerNode.currentPaneKey {
        case .media, .photos, .videos, .files, .music, .voice, .voiceMessages, .roundVideos, .gifs: return true
        default: return false
        }
    }
}

final class AyuProfileExport: NSObject, UIDocumentPickerDelegate {
    private struct File {
        let name: String
        let resource: EngineMediaResource
        let reference: MediaResourceReference
        let type: MediaResourceUserContentType
    }
    private weak var owner: PeerInfoScreenNode?
    private let request = MetaDisposable()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let progress = UIAlertController(title: "Подготовка файлов", message: nil, preferredStyle: .alert)
    private var files: [File] = []
    private var urls: [URL] = []
    private var skipped = 0
    private var stopped = false
    private weak var picker: UIDocumentPickerViewController?

    init(owner: PeerInfoScreenNode) { self.owner = owner; super.init() }
    deinit {
        self.request.dispose()
        try? FileManager.default.removeItem(at: self.directory)
    }
    func cancel() {
        self.stopped = true
        self.request.dispose()
        if self.progress.presentingViewController != nil { self.progress.dismiss(animated: true) }
        self.picker?.dismiss(animated: true)
        self.owner?.ayuExport = nil
    }
    func start(_ ids: Set<EngineMessage.Id>) {
        guard let owner = self.owner, let host = owner.controller, owner.ayuCanExport else { self.cancel(); return }
        do { try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true) }
        catch { AyuProfileTools.message(host, "Не удалось подготовить файлы", error.localizedDescription, copy: false); self.cancel(); return }
        self.progress.addAction(UIAlertAction(title: "Отмена", style: .cancel) { [weak self] _ in self?.cancel() })
        host.present(self.progress, animated: true) { [weak self, weak owner] in
            guard let self, let owner else { return }
            self.request.set((owner.context.engine.data.get(EngineDataMap(ids.map(TelegramEngine.EngineData.Item.Messages.Message.init))) |> deliverOnMainQueue).start(next: { [weak self, weak owner] messages in
                guard let self, let owner else { return }
                for id in ids.sorted() {
                    guard let message = messages[id] ?? nil, id.peerId == owner.sharedMediaChatLocation.peerId,
                          !message.containsSecretMedia, !message._asMessage().isCopyProtected() else { self.skipped += 1; continue }
                    let before = self.files.count
                    for media in message.media {
                        let reference = MessageReference(message._asMessage())
                        if let file = media as? TelegramMediaFile {
                            let name = file.fileName ?? (file.isVideo ? "video.mp4" : "file.bin")
                            self.files.append(File(name: name, resource: EngineMediaResource(file.resource), reference: .media(media: .message(message: reference, media: file), resource: file.resource), type: MediaResourceUserContentType(file: file)))
                        } else if let image = media as? TelegramMediaImage, let rep = image.representations.last {
                            self.files.append(File(name: "photo.jpg", resource: EngineMediaResource(rep.resource), reference: .media(media: .message(message: reference, media: image), resource: rep.resource), type: .image))
                        }
                    }
                    if self.files.count == before { self.skipped += 1 }
                }
                self.fetch(0)
            }))
        }
    }
    private func fetch(_ index: Int) {
        guard let owner = self.owner, !self.stopped, owner.ayuCanExport else { self.cancel(); return }
        guard index < self.files.count else { self.finish(); return }
        let file = self.files[index]
        let resources = owner.context.engine.resources
        self.progress.message = "\(index + 1) / \(self.files.count)"
        self.request.set((resources.fetch(reference: file.reference, userLocation: .peer(owner.sharedMediaChatLocation.peerId), userContentType: file.type) |> deliverOnMainQueue).start(error: { [weak self] _ in
            self?.skipped += 1
            self?.fetch(index + 1)
        }, completed: { [weak self] in
            guard let self else { return }
            guard let path = resources.completedResourcePath(id: file.resource.id) else { self.skipped += 1; self.fetch(index + 1); return }
            let name = (file.name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
            let target = self.directory.appendingPathComponent("\(index + 1)-" + name)
            DispatchQueue.global(qos: .userInitiated).async {
                let copied = (try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target)) != nil
                DispatchQueue.main.async {
                    if copied { self.urls.append(target) } else { self.skipped += 1 }
                    self.fetch(index + 1)
                }
            }
        }))
    }
    private func finish() {
        self.progress.dismiss(animated: true) { [weak self] in
            guard let self, let host = self.owner?.controller, !self.stopped else { return }
            guard !self.urls.isEmpty else {
                AyuProfileTools.message(host, "Нет доступных файлов", "Недоступно или защищено · \(self.skipped)", copy: false)
                self.cancel()
                return
            }
            if self.skipped > 0 {
                let confirm = UIAlertController(title: "Доступно · \(self.urls.count)", message: "Пропущено · \(self.skipped)", preferredStyle: .alert)
                confirm.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak self] _ in self?.presentPicker() })
                confirm.addAction(UIAlertAction(title: "Отмена", style: .cancel) { [weak self] _ in self?.cancel() })
                host.present(confirm, animated: true)
            } else { self.presentPicker() }
        }
    }
    private func presentPicker() {
        guard let owner = self.owner, owner.ayuCanExport, !self.stopped else { self.cancel(); return }
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) { picker = UIDocumentPickerViewController(forExporting: self.urls, asCopy: true) }
        else { picker = UIDocumentPickerViewController(urls: self.urls, in: .exportToService) }
        picker.delegate = self
        self.picker = picker
        owner.controller?.present(picker, animated: true)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { self.owner?.ayuExport = nil }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { self.owner?.ayuExport = nil }
}
