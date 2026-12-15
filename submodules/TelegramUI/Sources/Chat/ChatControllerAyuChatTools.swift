import Foundation
import UIKit
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import AyuPluginBridge
import ChatPresentationInterfaceState
import ChatInterfaceState
import ChatControllerInteraction
import ContextUI
import PresentationDataUtils

final class AyuChatTools {
    let extras = AyuChatExtras()
    var normalBack: ((UIView, ContextGesture) -> Void)?
    lazy var callButton = UIBarButtonItem(image: UIImage(bundleImageName: "Chat/Context Menu/Call")?.withRenderingMode(.alwaysTemplate), style: .plain, target: nil, action: nil)
    var observer: NSObjectProtocol?
    var scrolling: ConstantDisplayLinkAnimator?
    var speed = 3
    let wallpaper = MetaDisposable()

    static func distance(elapsed: Double, speed: Int) -> CGFloat {
        CGFloat(max(0, min(0.05, elapsed)) * Double(min(30, max(1, speed))) * 30.0)
    }

    static func backIndex(mode: Int, depth: Int) -> Int {
        mode == 1 && depth > 3 ? 1 : 0
    }

    func stopScrolling() {
        self.scrolling?.invalidate()
        self.scrolling = nil
    }

    func stop() {
        self.extras.stop()
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        self.stopScrolling()
        self.wallpaper.set(nil)
    }

    deinit {
        self.stop()
        self.wallpaper.dispose()
    }
}

extension ChatControllerImpl {
    func observeAyuChatTools() {
        if self.ayuChatTools.observer == nil {
            self.ayuChatTools.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
                self?.ayuChatTools.extras.native.cancelHistorySearch()
                if (event.object as? String) == "chat_storage" || event.object == nil {
                    self?.ayuChatTools.extras.native.storageTransfer?.cancel()
                    self?.ayuChatTools.extras.native.storageTransfer = nil
                }
                self?.refreshAyuChatTools()
                self?.refreshAyuExtras(event.object as? String)
            }
        }
        self.refreshAyuChatTools()
        self.refreshAyuExtras(nil)
    }

    private func refreshAyuChatTools() {
        let defaults = UserDefaults.standard
        self.updateRightNavigationButtons(presentationInterfaceState: self.presentationInterfaceState, transition: .immediate)
        self.chatDisplayNode.historyNode.refreshQuickSelect()
        if !defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll") {
            self.ayuChatTools.stopScrolling()
        }
        if !defaults.bool(forKey: "ayu.plugin.runtime.download_chat_wallpaper") {
            self.ayuChatTools.wallpaper.set(nil)
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.quick_back"), case .standard(.default) = self.mode {
            self.chatDisplayNode.navigationBar?.backButtonContextAction = { [weak self] source, gesture in
                guard let self, let navigation = self.effectiveNavigationController, navigation.viewControllers.last === self, navigation.viewControllers.count > 2 else {
                    if let fallback = self?.ayuChatTools.normalBack { fallback(source, gesture) } else { gesture.cancel() }
                    return
                }
                gesture.cancel()
                let goBack = { [weak self, weak navigation] in
                    guard let self, let navigation, navigation.viewControllers.last === self, defaults.bool(forKey: "ayu.plugin.runtime.quick_back") else { return }
                    let level = defaults.object(forKey: "ayu.plugin.runtime.quick_back.vibration") == nil ? 2 : defaults.integer(forKey: "ayu.plugin.runtime.quick_back.vibration")
                    if level > 0 {
                        UIImpactFeedbackGenerator(style: level == 1 ? .light : (level == 2 ? .medium : .heavy)).impactOccurred()
                    }
                    let index = AyuChatTools.backIndex(mode: defaults.integer(forKey: "ayu.plugin.runtime.quick_back.target_mode"), depth: navigation.viewControllers.count)
                    if index > 0 {
                        let _ = navigation.popToViewController(navigation.viewControllers[index], animated: true)
                    } else {
                        navigation.popToRoot(animated: true)
                    }
                }
                if self.attemptNavigation(goBack) { goBack() }
            }
        } else {
            self.chatDisplayNode.navigationBar?.backButtonContextAction = self.ayuChatTools.normalBack
        }
    }

    func ayuCanCall(_ state: ChatPresentationInterfaceState) -> Bool {
        guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.header_call_button"),
              case .standard(.default) = self.mode, case let .peer(id) = state.chatLocation,
              let user = state.renderedPeer?.chatMainPeer as? TelegramUser, user.id == id,
              id != self.context.account.peerId, user.botInfo == nil, !user.isDeleted,
              state.callsAvailable, !state.callsPrivate, !state.peerIsBlocked, !state.isNotAccessible,
              state.interfaceState.selectionState == nil, state.search == nil, state.subject == nil else { return false }
        return true
    }

    @objc func ayuCallPressed() {
        guard self.ayuCanCall(self.presentationInterfaceState), let peer = self.presentationInterfaceState.renderedPeer?.chatMainPeer else { return }
        let call = { [weak self] in
            guard let self, self.ayuCanCall(self.presentationInterfaceState), self.chatLocation.peerId == peer.id else { return }
            self.controllerInteraction?.callPeer(peer.id, false)
        }
        if UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.header_call_button.skip_call_confirm") {
            call()
        } else {
            let strings = self.presentationData.strings
            let alert = textAlertController(context: self.context, updatedPresentationData: self.updatedPresentationData, title: strings.Chat_Context_Phone_TelegramVoiceCall, text: peer.debugDisplayTitle, actions: [
                TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
                TextAlertAction(type: .defaultAction, title: strings.Chat_Context_Phone_TelegramVoiceCall, action: call)
            ])
            self.present(alert, in: .window(.root))
        }
    }

    func ayuChatToolItems() -> [ContextMenuItem] {
        let ru = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let defaults = UserDefaults.standard
        var items = self.ayuExtraHeaderItems()
        if AyuChatOption.enabled("mini_avatar"), AyuChatOption.flag("mini_avatar.submenu", true) {
            let scope = self.ayuScope
            let generation = AyuChatOption.text("mini_avatar.native_generation")
            items.append(.action(ContextMenuActionItem(text: ru ? "Настройки мини-аватара" : "Mini Avatar Settings", icon: { theme in
                UIImage(systemName: "person.crop.circle")?.withTintColor(theme.contextMenu.primaryColor, renderingMode: .alwaysOriginal)
            }, action: { [weak self] controller, finish in
                let open: () -> Void = { [weak self] in
                    guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil,
                          !generation.isEmpty, generation == AyuChatOption.text("mini_avatar.native_generation"),
                          AyuChatOption.enabled("mini_avatar"), AyuChatOption.flag("mini_avatar.submenu", true) else { return }
                    AyuPluginService.shared.openSettings(pluginID: "mini_avatar", from: self)
                }
                if let controller { controller.dismiss(completion: open) } else { finish(.default); open() }
            })))
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll") {
            let running = self.ayuChatTools.scrolling != nil
            let title = running ? (ru ? "Остановить прокрутку" : "Stop scrolling") : (ru ? "Автопрокрутка" : "Auto Scroll")
            items.append(.action(ContextMenuActionItem(text: title, icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: running ? "Chat/Context Menu/Pause" : "Chat/Context Menu/Play"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] controller, finish in
                let perform: () -> Void = { [weak self] in
                    if running { self?.ayuChatTools.stopScrolling() } else { self?.chooseAyuAutoScroll() }
                }
                if let controller { controller.dismiss(completion: perform) } else { finish(.default); perform() }
            })))
        }
        if defaults.bool(forKey: "ayu.plugin.runtime.download_chat_wallpaper"), let peerId = self.chatLocation.peerId {
            items.append(.action(ContextMenuActionItem(text: ru ? "Скачать фон чата" : "Download Chat Wallpaper", icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Save"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] controller, finish in
                let perform: () -> Void = { [weak self] in self?.downloadAyuWallpaper(peerId: peerId) }
                if let controller { controller.dismiss(completion: perform) } else { finish(.default); perform() }
            })))
        }
        return items
    }

    private func downloadAyuWallpaper(peerId: PeerId) {
        guard UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.download_chat_wallpaper"), self.chatLocation.peerId == peerId else { return }
        let work = DisposableSet()
        self.ayuChatTools.wallpaper.set(work)
        let ru = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let fail: (Bool) -> Void = { [weak self] missing in
            guard let self, self.view.window != nil, self.chatLocation.peerId == peerId else { return }
            let message = missing ? (ru ? "Для этого чата нет файла обоев" : "This chat has no wallpaper file") : (ru ? "Не удалось скачать фон" : "Could not download wallpaper")
            self.present(textAlertController(context: self.context, updatedPresentationData: self.updatedPresentationData, title: nil, text: message, actions: [TextAlertAction(type: .defaultAction, title: self.presentationData.strings.Common_OK, action: {})]), in: .window(.root))
        }
        work.add((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Wallpaper(id: peerId))
        |> deliverOnMainQueue).start(next: { [weak self, weak work] wallpaper in
            guard let self, let work, self.chatLocation.peerId == peerId else { return }
            let reference: MediaResourceReference
            let ext: String
            switch wallpaper {
            case let .file(file)?:
                reference = .wallpaper(wallpaper: .slug(file.slug), resource: file.file.resource)
                switch file.file.mimeType {
                case "image/png": ext = "png"
                case "image/webp": ext = "webp"
                case "image/svg+xml": ext = "svg"
                case "application/x-tgwallpattern": ext = "tgv"
                default: ext = "jpg"
                }
            case let .image(representations, _)?:
                guard let image = largestImageRepresentation(representations) else { fail(true); return }
                reference = .wallpaper(wallpaper: nil, resource: image.resource)
                ext = "jpg"
            default:
                fail(true)
                return
            }
            let box = self.context.account.postbox.mediaBox
            let share = { [weak self] in
                guard let self, self.chatLocation.peerId == peerId, let window = self.view.window, let root = window.rootViewController,
                      UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.download_chat_wallpaper") else { return }
                guard let path = box.completedResourcePath(reference.resource, pathExtension: ext), FileManager.default.fileExists(atPath: path) else { fail(false); return }
                let sheet = UIActivityViewController(activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = window
                sheet.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 1, height: 1)
                root.present(sheet, animated: true)
            }
            if box.completedResourcePath(reference.resource) != nil {
                share()
            } else {
                work.add((fetchedMediaResource(mediaBox: box, userLocation: .other, userContentType: .other, reference: reference)
                |> deliverOnMainQueue).start(error: { _ in fail(false) }, completed: share))
            }
        }))
    }

    private func chooseAyuAutoScroll() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll"), let root = self.view.window?.rootViewController else { return }
        let ru = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let alert = UIAlertController(title: ru ? "Автопрокрутка" : "Auto Scroll", message: ru ? "Скорость (1–30)" : "Speed (1–30)", preferredStyle: .alert)
        let saved = defaults.integer(forKey: "ayu.plugin.runtime.auto_scroll.last_speed")
        if defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll.remember_speed"), (1 ... 30).contains(saved) { self.ayuChatTools.speed = saved }
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.text = String(self.ayuChatTools.speed)
        }
        for direction: Int32 in [-1, 1] {
            let title = direction == -1 ? (ru ? "Вверх" : "Up") : (ru ? "Вниз" : "Down")
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                guard let self, defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll"), self.view.window != nil else { return }
                let speed = min(30, max(1, Int(alert?.textFields?.first?.text ?? "") ?? self.ayuChatTools.speed))
                self.ayuChatTools.speed = speed
                if defaults.bool(forKey: "ayu.plugin.runtime.auto_scroll.remember_speed") {
                    NotificationCenter.default.post(name: Notification.Name("AyuAutoScrollSpeedSelected"), object: speed)
                }
                self.startAyuAutoScroll(direction: direction, speed: speed)
            })
        }
        alert.addAction(UIAlertAction(title: self.presentationData.strings.Common_Cancel, style: .cancel))
        root.present(alert, animated: true)
    }

    private func startAyuAutoScroll(direction: Int32, speed: Int) {
        self.ayuChatTools.stopScrolling()
        let identity = self.chatDisplayNode.historyNode.pluginHistoryIdentity
        var last = CACurrentMediaTime()
        self.ayuChatTools.scrolling = ConstantDisplayLinkAnimator(update: { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let distance = AyuChatTools.distance(elapsed: now - last, speed: speed)
            last = now
            guard self.view.window != nil, UIApplication.shared.applicationState == .active,
                  self.presentationInterfaceState.interfaceState.selectionState == nil,
                  self.chatDisplayNode.historyNode.pluginHistoryIdentity == identity,
                  self.chatDisplayNode.historyNode.ayuAutoScrollStep(direction, distance: distance) else {
                self.ayuChatTools.stopScrolling()
                return
            }
        })
        self.ayuChatTools.scrolling?.isPaused = false
    }
}
