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

enum AyuDropRoute: Equatable {
    case draft
    case file(confirm: Bool)

    static func resolve(plainText: Bool, named: Bool, fork: Bool, textEnabled: Bool, preview: Bool, canSendFile: Bool) -> AyuDropRoute? {
        if plainText && !named { return fork && textEnabled ? .draft : nil }
        return canSendFile ? .file(confirm: fork && preview) : nil
    }

    static func filename(_ proposed: String?, fallback: String, ext: String?) -> String {
        let leaf = ((proposed ?? fallback) as NSString).lastPathComponent
        var name = leaf.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if ["", "/", ".", ".."].contains(name) { name = "file" }
        if (name as NSString).pathExtension.isEmpty, let ext { name += "." + ext }
        return name
    }
}

struct AyuTextFileOptions: Equatable {
    let generation: String
    let ext: String
    let pattern: String
    let signature: String

    static var current: Self {
        Self(generation: AyuChatOption.text("send_file_text.native_generation"),
             ext: AyuChatOption.text("send_file_text.file_extension", "txt"),
             pattern: AyuChatOption.text("send_file_text.file_name_format", "message-{date}-{time}-{chars}-{lines}"),
             signature: AyuChatOption.text("send_file_text.file_signature"))
    }

    func render(text: String, title: String, now: Date = Date(), zone: TimeZone = .current) -> (name: String, caption: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let dateParts = [String(format: "%04d", parts.year ?? 0), String(format: "%02d", parts.month ?? 0), String(format: "%02d", parts.day ?? 0)]
        let timeParts = [parts.hour, parts.minute, parts.second].map { String(format: "%02d", $0 ?? 0) }
        var variables = ["{year}": dateParts[0], "{month}": dateParts[1], "{day}": dateParts[2],
                         "{hour}": timeParts[0], "{minute}": timeParts[1], "{second}": timeParts[2],
                         "{date}": dateParts.joined(), "{time}": timeParts.joined(), "{dialog_name}": title,
                         "{chars}": String(text.utf16.count), "{lines}": String(1 + text.utf8.filter { $0 == 10 }.count)]
        let proposed = AyuShortcuts.expand(pattern, variables: variables)
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let cleaned = proposed.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let suffix = ext.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "." })
        let valid = !suffix.isEmpty && suffix.utf8.count <= 16 && suffix.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        var stem = ""
        for character in cleaned {
            guard stem.utf8.count + character.utf8.count <= 230 else { break }
            stem.append(character)
        }
        variables["{date}"] = dateParts.joined(separator: "-")
        variables["{time}"] = timeParts.joined(separator: ":")
        var caption = ""
        for character in AyuShortcuts.expand(signature, variables: variables) {
            guard caption.utf16.count + character.utf16.count <= 1024 else { break }
            caption.append(character)
        }
        return ((stem.isEmpty ? "message" : stem) + "." + (valid ? String(suffix) : "txt"), caption)
    }
}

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

    func ayuSendFile(_ data: Data, name: String, mime: String, plugin: String, confirm: Bool, caption: String = "", isCurrent: @escaping (ChatControllerImpl) -> Bool = { _ in true }) {
        guard AyuChatOption.enabled(plugin), !data.isEmpty, isCurrent(self) else { return }
        guard self.ayuCanSendFile else { self.ayuChoices("Отправка файлов сейчас недоступна"); return }
        let scope = self.ayuScope
        let send = { [weak self] in
            guard let self, self.ayuScope == scope, AyuChatOption.enabled(plugin), isCurrent(self) else { return }
            self.presentPaidMessageAlertIfNeeded(completion: { [weak self] postpone in
                guard let self, self.ayuScope == scope, self.ayuCanRepostFile(plugin), AyuChatOption.enabled(plugin), isCurrent(self) else { return }
                let id = Int64.random(in: Int64.min ... Int64.max)
                let resource = LocalFileMediaResource(fileId: id)
                self.context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data)
                let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: mime, size: Int64(data.count), attributes: [.FileName(fileName: name)], alternativeRepresentations: [])
                let message = EnqueueMessage.message(text: caption, attributes: [], inlineStickers: [:], mediaReference: .standalone(media: file), threadId: self.chatLocation.threadId, replyToMessageId: self.presentationInterfaceState.interfaceState.replyMessageSubject?.subjectModel, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                self.sendMessages([message], media: true, postpone: postpone)
            })
        }
        if confirm {
            let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            self.ayuChoices(name, message: caption.isEmpty ? size : size + "\n\n" + caption, rows: [("Отправить", send)])
        } else { send() }
    }

    @available(iOS 14.0, *)
    private func ayuDropType(_ provider: NSItemProvider) -> UTType? {
        provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }

    @available(iOS 14.0, *)
    private func ayuDropRoute(_ session: UIDropSession) -> (NSItemProvider, UTType, String, AyuDropRoute)? {
        let fork = AyuChatOption.enabled("direct_drop_send_fork")
        guard fork || AyuChatOption.enabled("direct_drop_send"), session.items.count == 1, let provider = session.items.first?.itemProvider,
              let type = self.ayuDropType(provider), self.presentationInterfaceState.interfaceState.editMessage == nil,
              let route = AyuDropRoute.resolve(plainText: type.conforms(to: .plainText), named: provider.suggestedName != nil, fork: fork,
                  textEnabled: AyuChatOption.flag("direct_drop_send_fork.enable_text_drag", true), preview: AyuChatOption.flag("direct_drop_send_fork.open_preview_before_send", true), canSendFile: self.ayuCanSendFile) else { return nil }
        return (provider, type, fork ? "direct_drop_send_fork" : "direct_drop_send", route)
    }

    func ayuCanDrop(_ session: UIDropSession) -> Bool {
        guard #available(iOS 14.0, *) else { return false }
        return self.ayuDropRoute(session) != nil
    }

    func ayuPerformDrop(_ session: UIDropSession) {
        guard #available(iOS 14.0, *), let (provider, type, plugin, route) = self.ayuDropRoute(session) else { return }
        let scope = self.ayuScope
        let generation = self.ayuChatTools.extras.generation
        if route == .draft {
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
            let name = AyuDropRoute.filename(proposed, fallback: url?.lastPathComponent ?? "file", ext: type.preferredFilenameExtension)
            if let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024 {
                data = try? Data(contentsOf: url)
            }
            DispatchQueue.main.async { [data, name] in
                guard let self, self.ayuScope == scope, self.ayuChatTools.extras.generation == generation, AyuChatOption.enabled(plugin) else { return }
                guard let data, !data.isEmpty else { self.ayuChoices("Не удалось открыть файл", message: "Перетащите один файл размером до 32 МБ"); return }
                self.ayuSendFile(data, name: name, mime: type.preferredMIMEType ?? "application/octet-stream", plugin: plugin, confirm: route == .file(confirm: true) || (plugin == "direct_drop_send_fork" && AyuChatOption.flag("direct_drop_send_fork.open_preview_before_send", true)))
            }
        }
    }

    func ayuExportSticker(_ file: TelegramMediaFile, from message: Message, plugin: String) {
        let box = self.context.account.postbox.mediaBox
        let scope = self.ayuScope
        let ready = { [weak self] in
            guard let self, self.ayuScope == scope, self.ayuMayCopy(message), AyuChatOption.enabled(plugin), let root = self.viewIfLoaded?.window?.rootViewController else { return }
            let ext = file.mimeType == "video/webm" ? "webm" : (file.isAnimatedSticker ? "tgs" : "webp")
            guard let path = box.completedResourcePath(file.resource, pathExtension: ext) else { self.ayuChoices("Файл стикера недоступен"); return }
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
        if box.completedResourcePath(file.resource) != nil { ready(); return }
        let reference: MediaResourceReference = .media(media: .message(message: MessageReference(message), media: file), resource: file.resource)
        self.ayuChatTools.extras.export.set((fetchedMediaResource(mediaBox: box, userLocation: .other, userContentType: .other, reference: reference)
        |> deliverOnMainQueue).start(error: { [weak self] _ in self?.ayuChoices("Ошибка загрузки стикера") }, completed: ready))
    }
}
