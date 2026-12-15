import Foundation
import UIKit
import AVFoundation
import SwiftSignalKit
import Display
import WallpaperBackgroundNode
import AccountContext
import Postbox
import TelegramCore
import ChatControllerInteraction
import ChatInterfaceState
import ChatPresentationInterfaceState

final class AyuNativeChatState: NSObject, UIGestureRecognizerDelegate {
    var filter = ""
    var timer: Foundation.Timer?
    var waiting: (() -> Bool)?
    var latest: MessageId?
    var read: MessageId?
    let request = MetaDisposable()
    let historySearch = MetaDisposable()
    var searchGeneration = UUID()

    func cancelHistorySearch() {
        searchGeneration = UUID()
        historySearch.set(nil)
    }
    var wallpaper: UIView?
    var pet: UIButton?
    weak var hiddenControl: UIView?
    var recognizer: UITapGestureRecognizer?
    var preview: UIDocumentInteractionController?
    weak var previewHost: UIViewController?
    var storageTransfer: AyuStorageTransfer?
    private var voice: AVSpeechSynthesizer?
    private var tone: AVAudioPlayer?
    private var previousLength: Int?
    private var notes: [Int: Data] = [:]
    static var recent: [Int64: [(PeerId, String)]] = [:]

    static func visiting(_ peer: PeerId, title: String, in previous: [(PeerId, String)]) -> [(PeerId, String)] {
        [(peer, title)] + Array(previous.filter { $0.0 != peer }.prefix(11))
    }

    static func nextRead(_ candidate: MessageId, after previous: MessageId?) -> Bool {
        guard candidate.namespace == Namespaces.Message.Cloud, candidate.id > 0 else { return false }
        guard let previous, previous.peerId == candidate.peerId else { return true }
        return candidate.id > previous.id
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        waiting = nil
        request.set(nil)
        cancelHistorySearch()
        storageTransfer?.cancel()
        storageTransfer = nil
        preview?.dismissPreview(animated: false)
        preview?.delegate = nil
        preview = nil
        previewHost = nil
        wallpaper?.removeFromSuperview()
        wallpaper = nil
        pet?.removeFromSuperview()
        pet = nil
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        recognizer = nil
        hiddenControl?.isHidden = false
        hiddenControl = nil
        previousLength = nil
        voice?.stopSpeaking(at: .immediate)
        latest = nil
        read = nil
        tone?.stop()
    }

    deinit { request.dispose(); historySearch.dispose() }

    func typing(_ length: Int) {
        defer { previousLength = length }
        guard let previousLength, length == previousLength + 1 else { return }
        let step = [0, 4, 7, 12, 9, 7, 4, 2][previousLength % 8]
        if notes[step] == nil {
            var wav = Data("RIFF".utf8)
            func append<T: FixedWidthInteger>(_ value: T) {
                var v = value.littleEndian
                withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) }
            }
            append(UInt32(8036))
            wav.append(Data("WAVEfmt ".utf8))
            append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
            append(UInt32(22050)); append(UInt32(44100)); append(UInt16(2)); append(UInt16(16))
            wav.append(Data("data".utf8)); append(UInt32(8000))
            let frequency = 261.63 * pow(2.0, Double(step) / 12.0)
            for i in 0..<4000 {
                let time = Double(i) / 22050
                let phase = 2 * Double.pi * frequency * time
                append(Int16((sin(phase) + 0.25 * sin(phase * 2)) * exp(-26 * time) * 5000))
            }
            notes[step] = wav
        }
        if let data = notes[step] { tone = try? AVAudioPlayer(data: data); tone?.play() }
    }

    @objc func meow() {
        let sound = AVSpeechUtterance(string: "Мяу!")
        sound.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        sound.pitchMultiplier = 1.8
        if voice == nil { voice = AVSpeechSynthesizer() }
        if voice?.isSpeaking == false { voice?.speak(sound) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    @objc func ripple(_ tap: UITapGestureRecognizer) {
        guard let view = tap.view, !UIAccessibility.isReduceMotionEnabled else { return }
        let ring = UIView(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
        ring.center = tap.location(in: view)
        ring.layer.cornerRadius = 15
        ring.layer.borderWidth = 1
        ring.layer.borderColor = UIColor.systemBlue.cgColor
        ring.isUserInteractionEnabled = false
        view.addSubview(ring)
        UIView.animate(withDuration: 0.38, animations: {
            ring.transform = CGAffineTransform(scaleX: 3.5, y: 3.5)
            ring.alpha = 0
        }, completion: { _ in ring.removeFromSuperview() })
    }
}

extension ChatControllerImpl {
    func refreshNativeChat() {
        let native = self.ayuChatTools.extras.native
        let filter = (AyuHistoryRules.plugins.filter(AyuChatOption.enabled) + AyuSystemNoticeFilter.selected).joined(separator: ",") + AyuChatOption.text("protect_filter.keywords") + AyuChatOption.text("antispam.count")
        if native.filter != filter {
            native.filter = filter
            self.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
        }
        let defaults = UserDefaults.standard
        if !AyuChatOption.enabled("smart_sender") { native.waiting = nil }
        native.timer?.invalidate()
        native.timer = nil
        if let peer = self.chatLocation.peerId, peer.namespace != Namespaces.Peer.SecretChat, self.presentationInterfaceState.subject == nil {
            if AyuChatOption.enabled("chat_glide"), let title = self.presentationInterfaceState.renderedPeer?.peer?.debugDisplayTitle {
                let account = self.context.account.id.int64
                let old = AyuNativeChatState.recent[account] ?? []
                AyuNativeChatState.recent[account] = AyuNativeChatState.visiting(peer, title: title, in: old)
            }
            let autoRead = AyuChatOption.enabled("channel_autoread") && defaults.bool(forKey: "ayu.chat.autoread." + self.ayuScope)
            let reply = AyuChatOption.enabled("meow_reply") && peer.namespace == Namespaces.Peer.CloudUser
            if autoRead || reply || native.waiting != nil {
                let scope = self.ayuScope
                native.timer = Foundation.Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak native] timer in
                    guard let self, let native, self.ayuScope == scope else { timer.invalidate(); return }
                    guard self.canReadHistoryValue, self.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active, !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible else { return }
                    if native.waiting?() == true { native.waiting = nil }
                    if !autoRead && !reply && native.waiting == nil { timer.invalidate(); return }
                    guard let newest = self.ayuCloudWindow.first else { return }
                    if autoRead, AyuChatOption.enabled("channel_autoread"), defaults.bool(forKey: "ayu.chat.autoread." + scope), AyuNativeChatState.nextRead(newest.id, after: native.read), let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, case .broadcast = channel.info {
                        native.read = newest.id
                        let _ = self.context.engine.messages.applyMaxReadIndexInteractively(index: newest.index).startStandalone()
                    }
                    defer { native.latest = newest.id }
                    if reply, let latest = native.latest, newest.id.id > latest.id, abs(Date().timeIntervalSince1970 - Double(newest.timestamp)) < 10, newest.flags.contains(.Incoming), newest.author?.id == peer,
                       newest.text.lowercased() == AyuChatOption.text("meow_reply.trigger", "мяу").lowercased(), self.presentationInterfaceState.interfaceState.composeInputState.isEmpty {
                        self.ayuInsert(AyuChatOption.text("meow_reply.answer", "Мяу!"))
                    }
                }
            }
        }
        native.wallpaper?.removeFromSuperview()
        native.wallpaper = nil
        if AyuChatOption.enabled("live_wallpaper") || AyuChatOption.enabled("chat_colors") {
            let host = self.chatDisplayNode.backgroundNode.view
            let tint = UIView(frame: host.bounds)
            tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            tint.isUserInteractionEnabled = false
            let hue = CGFloat(defaults.integer(forKey: "ayu.chat.hue." + self.ayuScope)) / 360
            tint.backgroundColor = UIColor(hue: hue, saturation: 0.8, brightness: 0.96, alpha: AyuChatOption.enabled("chat_colors") ? 0.21 : 0)
            host.addSubview(tint)
            native.wallpaper = tint
            if AyuChatOption.enabled("live_wallpaper") {
                let glow = CAGradientLayer()
                glow.frame = CGRect(x: -300, y: -300, width: 950, height: 1400)
                glow.colors = [UIColor.systemTeal.withAlphaComponent(0.32).cgColor, UIColor.clear.cgColor, UIColor.systemPurple.withAlphaComponent(0.3).cgColor]
                tint.layer.addSublayer(glow)
                if !UIAccessibility.isReduceMotionEnabled {
                    let drift = CABasicAnimation(keyPath: "transform.translation.y")
                    drift.fromValue = -240; drift.toValue = 220; drift.autoreverses = true
                    drift.duration = 9; drift.repeatCount = .infinity
                    glow.add(drift, forKey: "drift")
                }
            }
        }
        native.pet?.removeFromSuperview()
        native.pet = nil
        if AyuChatOption.enabled("boykisser_meow") {
            let button = UIButton(type: .system)
            button.frame = CGRect(x: 8, y: self.view.safeAreaInsets.top + 100, width: 46, height: 46)
            button.setTitle("😺", for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 30)
            button.accessibilityLabel = "Мяу"
            button.addTarget(native, action: #selector(AyuNativeChatState.meow), for: .touchUpInside)
            self.view.addSubview(button)
            native.pet = button
        }
        if let tap = native.recognizer { tap.view?.removeGestureRecognizer(tap) }
        if AyuChatOption.enabled("animtou") {
            let tap = UITapGestureRecognizer(target: native, action: #selector(AyuNativeChatState.ripple(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = native
            self.view.addGestureRecognizer(tap)
            native.recognizer = tap
        }
        if AyuChatOption.enabled("edit_mode"), defaults.bool(forKey: "ayu.chat.hideScroll." + self.ayuScope) {
            native.hiddenControl = self.chatDisplayNode.navigateButtons.view
            native.hiddenControl?.isHidden = true
        } else {
            native.hiddenControl?.isHidden = false
            native.hiddenControl = nil
        }
    }

    func ayuVisualActions() -> [AyuChatAction] {
        let native = self.ayuChatTools.extras.native
        return [
            ("chat_colors", "Оттенок этого чата", "paintpalette", { chat in
                chat.ayuChoices("Цвет фона", rows: ["Коралловый", "Лайм", "Мята", "Лазурь", "Индиго", "Сирень"].enumerated().map { i, name in
                    (name, { [weak chat] in
                        guard let chat else { return }
                        UserDefaults.standard.set(10 + 60 * i, forKey: "ayu.chat.hue." + chat.ayuScope)
                        chat.refreshNativeChat()
                    })
                })
            }),
            ("edit_mode", native.hiddenControl == nil ? "Скрыть кнопки прокрутки" : "Вернуть кнопки прокрутки", "slider.horizontal.3", { chat in
                UserDefaults.standard.set(native.hiddenControl == nil, forKey: "ayu.chat.hideScroll." + chat.ayuScope)
                chat.refreshNativeChat()
            }),
            ("chat_glide", "Недавние чаты", "rectangle.stack", { chat in
                let recent = AyuNativeChatState.recent[chat.context.account.id.int64] ?? []
                chat.ayuChoices("Открывались в этом сеансе", rows: recent.filter { $0.0 != chat.chatLocation.peerId }.map { id, name in
                    (name, { [weak chat] in chat?.interfaceInteraction?.navigateToChat(id) })
                })
            }),
            ("smart_sender", native.waiting == nil ? "Отправить после прочтения" : "Отменить ожидание", "clock", { chat in
                if native.waiting != nil { native.waiting = nil; return }
                let current = chat.presentationInterfaceState.interfaceState
                let draft = current.composeInputState
                guard chat.chatLocation.peerId?.namespace == Namespaces.Peer.CloudUser, !draft.isEmpty,
                      let previous = chat.ayuCloudWindow.first, !previous.flags.contains(.Incoming), !chat.chatDisplayNode.historyNode.ayuOutgoingRead(previous.id) else {
                    chat.ayuChoices("Нужны черновик и непрочитанное исходящее в ЛС"); return
                }
                let scope = chat.ayuScope
                chat.ayuChoices("Отправить при прочтении #\(previous.id.id)?", message: "Ожидание до 5 минут в открытом чате", rows: [("Ждать", { [weak chat] in
                    guard let chat, chat.ayuScope == scope else { return }
                    let deadline = Date().addingTimeInterval(300)
                    native.waiting = { [weak chat] in
                        guard let chat, Date() < deadline, chat.ayuScope == scope, AyuChatOption.enabled("smart_sender") else { return true }
                        let state = chat.presentationInterfaceState
                        let input = state.interfaceState
                        guard input.composeInputState == draft, input.editMessage == nil, input.forwardMessageIds == nil, input.mediaDraftState == nil, state.inputTextPanelState.mediaRecordingState == nil,
                              input.replyMessageSubject == current.replyMessageSubject, canSendMessagesToChat(state), !state.isPremiumRequiredForMessaging, state.slowmodeState == nil else { return true }
                        guard chat.chatDisplayNode.historyNode.ayuOutgoingRead(previous.id) else { return false }
                        chat.controllerInteraction?.sendCurrentMessage(false, nil)
                        return true
                    }
                    chat.refreshNativeChat()
                })])
            })
        ]
    }
}
