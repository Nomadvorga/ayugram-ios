import Foundation
import UIKit
import UniformTypeIdentifiers
import SwiftSignalKit
import TelegramCore
import Postbox
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import Display

extension ChatControllerImpl {
    func ayuCanRepostFile(_ plugin: String) -> Bool {
        guard self.ayuCanSendFile else { return false }
        let peer = self.presentationInterfaceState.renderedPeer?.peer
        if plugin == "unlinked_stickers" {
            if let channel = peer as? TelegramChannel, channel.hasBannedPermission(.banSendStickers) != nil { return false }
            if let group = peer as? TelegramGroup, group.hasBannedPermission(.banSendStickers) { return false }
        } else if plugin == "gifs_unlocker" {
            if let channel = peer as? TelegramChannel, channel.hasBannedPermission(.banSendGifs) != nil { return false }
            if let group = peer as? TelegramGroup, group.hasBannedPermission(.banSendGifs) { return false }
        }
        return true
    }

    private var ayuCanSendFile: Bool {
        let state = self.presentationInterfaceState
        guard !self.context.isFrozen, canSendMessagesToChat(state), !state.isNotAccessible, !state.isPremiumRequiredForMessaging,
              state.interfaceState.editMessage == nil, state.slowmodeState == nil, let peer = state.renderedPeer?.peer else { return false }
        if let channel = peer as? TelegramChannel, channel.hasBannedPermission(.banSendFiles, ignoreDefault: canBypassRestrictions(chatPresentationInterfaceState: state)) != nil { return false }
        if let group = peer as? TelegramGroup, group.hasBannedPermission(.banSendFiles) { return false }
        return true
    }

    func ayuSendFile(_ data: Data, name: String, mime: String, plugin: String, confirm: Bool) {
        guard AyuChatOption.enabled(plugin), !data.isEmpty else { return }
        guard self.ayuCanSendFile else { self.ayuChoices("Отправка файлов сейчас недоступна"); return }
        let scope = self.ayuScope
        let send = { [weak self] in
            guard let self, self.ayuScope == scope, AyuChatOption.enabled(plugin) else { return }
            self.presentPaidMessageAlertIfNeeded(completion: { [weak self] postpone in
                guard let self, self.ayuScope == scope, self.ayuCanRepostFile(plugin), AyuChatOption.enabled(plugin) else { return }
                let id = Int64.random(in: Int64.min ... Int64.max)
                let resource = LocalFileMediaResource(fileId: id)
                self.context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
                let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: mime, size: Int64(data.count), attributes: [.FileName(fileName: name)], alternativeRepresentations: [])
                let message = EnqueueMessage.message(text: "", attributes: [], inlineStickers: [:], mediaReference: .standalone(media: file), threadId: self.chatLocation.threadId, replyToMessageId: self.presentationInterfaceState.interfaceState.replyMessageSubject?.subjectModel, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                self.sendMessages([message], media: true, postpone: postpone)
            })
        }
        if confirm {
            self.ayuChoices(name, message: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file), rows: [("Отправить", send)])
        } else { send() }
    }

    @available(iOS 14.0, *)
    private func ayuDropType(_ provider: NSItemProvider) -> UTType? {
        provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }

    func ayuCanDrop(_ session: UIDropSession) -> Bool {
        guard #available(iOS 14.0, *), session.items.count == 1, let provider = session.items.first?.itemProvider,
              AyuChatOption.enabled("direct_drop_send") || AyuChatOption.enabled("direct_drop_send_fork"), let type = self.ayuDropType(provider) else { return false }
        if type.conforms(to: .plainText), provider.suggestedName == nil {
            return AyuChatOption.enabled("direct_drop_send_fork") && AyuChatOption.flag("direct_drop_send_fork.enable_text_drag", true)
        }
        return self.ayuCanSendFile
    }

    func ayuPerformDrop(_ session: UIDropSession) {
        guard #available(iOS 14.0, *), let provider = session.items.first?.itemProvider, let type = self.ayuDropType(provider) else { return }
        let scope = self.ayuScope
        let generation = self.ayuChatTools.extras.generation
        let plugin = AyuChatOption.enabled("direct_drop_send_fork") ? "direct_drop_send_fork" : "direct_drop_send"
        if type.conforms(to: .plainText), provider.suggestedName == nil {
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
                guard let value = value as? String else { return }
                DispatchQueue.main.async {
                    guard let self, self.ayuScope == scope, self.ayuChatTools.extras.generation == generation, AyuChatOption.enabled(plugin),
                          AyuChatOption.flag("direct_drop_send_fork.enable_text_drag", true), self.presentationInterfaceState.interfaceState.editMessage == nil else { return }
                    let draft = self.presentationInterfaceState.interfaceState.composeInputState
                    self.updateTextInputState(draft.replacingFlatRange(NSRange(draft.selectionRange), with: value))
                }
            }
            return
        }
        let proposed = provider.suggestedName
        _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [weak self] url, _ in
            var data: Data?
            var name = (proposed as NSString?)?.lastPathComponent ?? url?.lastPathComponent ?? "file"
            if (name as NSString).pathExtension.isEmpty, let ext = type.preferredFilenameExtension { name += "." + ext }
            if let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024 {
                data = try? Data(contentsOf: url)
            }
            DispatchQueue.main.async { [data, name] in
                guard let self, self.ayuScope == scope, self.ayuChatTools.extras.generation == generation, AyuChatOption.enabled(plugin) else { return }
                guard let data, !data.isEmpty else { self.ayuChoices("Не удалось открыть файл", message: "Перетащите один файл размером до 32 МБ"); return }
                self.ayuSendFile(data, name: name, mime: type.preferredMIMEType ?? "application/octet-stream", plugin: plugin, confirm: plugin == "direct_drop_send_fork" && AyuChatOption.flag("direct_drop_send_fork.open_preview_before_send", true))
            }
        }
    }

    func ayuExportSticker(_ file: TelegramMediaFile, from message: Message, plugin: String) {
        let box = self.context.account.postbox.mediaBox
        let scope = self.ayuScope
        let ready = { [weak self] in
            guard let self, self.ayuScope == scope, self.ayuMayCopy(message), AyuChatOption.enabled(plugin), let root = self.viewIfLoaded?.window?.rootViewController else { return }
            let ext = file.mimeType == "video/webm" ? "webm" : (file.isAnimatedSticker ? "tgs" : "webp")
            guard let path = box.completedResourcePath(id: EngineMediaResource.Id(file.resource.id), pathExtension: ext) else { self.ayuChoices("Файл стикера недоступен"); return }
            let url = URL(fileURLWithPath: path)
            if plugin == "save_emoji" {
                root.present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
            } else {
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = self.view
                sheet.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                root.present(sheet, animated: true)
            }
        }
        if box.completedResourcePath(id: EngineMediaResource.Id(file.resource.id)) != nil { ready(); return }
        let reference: MediaResourceReference = .media(media: .message(message: MessageReference(message), media: file), resource: file.resource)
        self.ayuChatTools.extras.export.set((fetchedMediaResource(mediaBox: self.context.account.postbox.mediaBox, userLocation: .other, userContentType: .other, reference: reference)
        |> deliverOnMainQueue).start(error: { [weak self] _ in self?.ayuChoices("Ошибка загрузки стикера") }, completed: ready))
    }
}
