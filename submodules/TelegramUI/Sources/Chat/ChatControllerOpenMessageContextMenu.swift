import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AsyncDisplayKit
import Display
import TelegramNotices
import ContextUI
import AccountContext
import ChatMessageItemView
import ChatMessageItemCommon
import ReactionSelectionNode
import EntityKeyboard
import TextNodeWithEntities
import PremiumUI
import TooltipUI
import TopMessageReactions
import TelegramNotices
import PresentationDataUtils
import ChatPresentationInterfaceState

private func ayuRoundReport(filename: String?, path: String?, technical: Bool, ru: Bool) -> String {
    let name = filename?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    var reasons: [String] = []
    var details = [(ru ? "Имя файла: " : "Filename: ") + (name.isEmpty ? "—" : String((filename ?? name).prefix(160)))]
    var platform: String?
    if name == "video.mp4" {
        platform = "iOS"
        reasons.append(ru ? "Типичное имя файла iOS — video.mp4." : "video.mp4 is a typical iOS filename.")
    } else if name.hasPrefix("round") || name.contains("desktop") {
        platform = "Telegram Desktop"
        reasons.append(ru ? "Имя файла характерно для Telegram Desktop." : "The filename matches Telegram Desktop conventions.")
    }

    var header = Data()
    if let path, let handle = FileHandle(forReadingAtPath: path) {
        defer { handle.closeFile() }
        if #available(iOS 13.4, *) {
            header = (try? handle.read(upToCount: 4096)) ?? Data()
        } else {
            header = handle.readData(ofLength: 4096)
        }
    }
    if header.count >= 12, header[4 ..< 8] == Data("ftyp".utf8) {
        let brand = String(decoding: header[8 ..< 12], as: UTF8.self)
        details.append("MP4 ftyp: '\(brand)'")
        func contains(_ markers: [String]) -> Bool {
            return markers.contains { header.range(of: Data($0.utf8)) != nil }
        }
        if brand == "qt  " || brand == "CAEP" || contains(["Core Media", "Apple", "com.apple"]) {
            platform = "iOS"
            reasons.append("Apple CoreMedia / QuickTime")
        } else if contains(["libstagefright", "c2.android", "OMX.google", "Android"]) {
            platform = platform ?? "Android"
            reasons.append("Android MediaCodec / Stagefright")
        } else if contains(["Lavf", "Lavc"]) {
            platform = platform ?? "Telegram Desktop"
            reasons.append("FFmpeg (Lavf / Lavc)")
        }
    } else if header.isEmpty {
        details.append(ru ? "Локальный файл недоступен." : "Local file unavailable.")
    } else {
        details.append(ru ? "Метка MP4 ftyp не найдена." : "MP4 ftyp not found.")
    }
    if platform == nil {
        if name.isEmpty {
            platform = "Android"
            reasons.append(ru ? "В метаданных нет имени файла." : "No filename in the metadata.")
        } else {
            reasons.append(ru ? "Нестандартное имя файла." : "Unrecognized filename pattern.")
        }
    }
    let description: String
    switch platform {
    case "iOS": description = "iPhone / iPad"
    case "Android": description = ru ? "Телефон или планшет Android" : "Android phone or tablet"
    case "Telegram Desktop": description = "Windows / Linux / macOS"
    default: description = ru ? "Сторонний клиент или бот" : "Third-party client or bot"
    }
    let title = (ru ? "Вероятный клиент — " : "Likely client — ") + (platform ?? "custom")
    var sections = [title + "\n" + description, (ru ? "Признаки\n" : "Indicators\n") + reasons.joined(separator: "\n")]
    if technical {
        sections.append((ru ? "Метаданные\n" : "Metadata\n") + details.joined(separator: "\n"))
    }
    return sections.joined(separator: "\n\n")
}

extension ChatControllerImpl {
    func openMessageContextMenu(message: EngineMessage, selectAll: Bool, node: ASDisplayNode, frame: CGRect, anyRecognizer: UIGestureRecognizer?, location: CGPoint?) -> Void {
        if self.presentationInterfaceState.interfaceState.selectionState != nil {
            return
        }
        let presentationData = self.presentationData
        
        self.dismissAllTooltips()
        
        let recognizer: TapLongTapOrDoubleTapGestureRecognizer? = anyRecognizer as? TapLongTapOrDoubleTapGestureRecognizer
        let gesture: ContextGesture? = anyRecognizer as? ContextGesture
        if let messages = self.chatDisplayNode.historyNode.messageGroupInCurrentHistoryView(message.id) {
            (self.view.window as? WindowHost)?.cancelInteractiveKeyboardGestures()
            self.chatDisplayNode.cancelInteractiveKeyboardGestures()
            var updatedMessages = messages
            for i in 0 ..< updatedMessages.count {
                if updatedMessages[i].id == message.id {
                    let message = updatedMessages.remove(at: i)
                    updatedMessages.insert(message, at: 0)
                    break
                }
            }
            
            guard let topMessage = updatedMessages.first else {
                return
            }

            let canBypassReactionRestrictions = canBypassRestrictions(chatPresentationInterfaceState: self.presentationInterfaceState)

            let _ = combineLatest(queue: .mainQueue(),
                self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId)),
                contextMenuForChatPresentationInterfaceState(chatPresentationInterfaceState: self.presentationInterfaceState, context: self.context, messages: updatedMessages, controllerInteraction: self.controllerInteraction, selectAll: selectAll, interfaceInteraction: self.interfaceInteraction, messageNode: node as? ChatMessageItemView),
                peerMessageAllowedReactions(context: self.context, message: topMessage, ignoreDefault: canBypassReactionRestrictions),
                peerMessageSelectedReactions(context: self.context, message: EngineMessage(topMessage)),
                topMessageReactions(context: self.context, message: topMessage, subPeerId: self.chatLocation.threadId.flatMap(EnginePeer.Id.init), ignoreDefault: canBypassReactionRestrictions),
                ApplicationSpecificNotice.getChatTextSelectionTips(accountManager: self.context.sharedContext.accountManager)
            ).startStandalone(next: { [weak self] peer, actions, allowedReactionsAndStars, selectedReactions, topReactions, chatTextSelectionTips in
                guard let self else {
                    return
                }
                
                var (allowedReactions, _) = allowedReactionsAndStars
                
                var actions = actions
                switch actions.content {
                case let .list(itemList):
                    if itemList.isEmpty {
                        return
                    }
                case .custom, .twoLists:
                    break
                }
                
                if allowedReactions != nil, case let .customChatContents(customChatContents) = self.presentationInterfaceState.subject {
                    if case let .hashTagSearch(publicPosts) = customChatContents.kind, publicPosts {
                        allowedReactions = nil
                    }
                }
                // MARK: AyuGram
                // exteraGram hide-reactions toggles: no reaction picker above the menu either (Saved Messages tags stay)
                if allowedReactions != nil, !topMessage.areReactionsTags(accountPeerId: self.context.account.peerId), ayuHidesReactions(inChatWith: topMessage.peers[topMessage.id.peerId] ?? self.presentationInterfaceState.renderedPeer?.peer) {
                    allowedReactions = nil
                }

                var tip: ContextController.Tip?
                
                if tip == nil {
                    let isAd = message.adAttribute != nil
                        
                    var isAction = false
                    for media in message.media {
                        if media is TelegramMediaAction {
                            isAction = true
                            break
                        }
                    }
                    if self.presentationInterfaceState.myCopyProtectionEnabled && !isAction && !isAd {
                        tip = .messageCopyProtection(text: self.presentationData.strings.Conversation_CopyProtectionInfoPrivateYou)
                    } else if self.presentationInterfaceState.copyProtectionEnabled && !isAction && !isAd {
                        if case .scheduledMessages = self.subject {
                        } else {
                            if let peer = self.presentationInterfaceState.renderedPeer?.peer {
                                if peer is TelegramUser {
                                    tip = .messageCopyProtection(text: self.presentationData.strings.Conversation_CopyProtectionInfoPrivate(EnginePeer(peer).compactDisplayTitle).string)
                                } else {
                                    var isChannel = false
                                    if let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, case .broadcast = channel.info {
                                        isChannel = true
                                    }
                                    tip = .messageCopyProtection(text: isChannel ? self.presentationData.strings.Conversation_CopyProtectionInfoChannel : self.presentationData.strings.Conversation_CopyProtectionInfoGroup)
                                }
                            }
                        }
                    } else {
                        let numberOfComponents = message.text.components(separatedBy: CharacterSet.whitespacesAndNewlines).count
                        let displayTextSelectionTip = numberOfComponents >= 3 && !message.text.isEmpty && chatTextSelectionTips < 3 && !isAd
                        if displayTextSelectionTip {
                            let _ = ApplicationSpecificNotice.incrementChatTextSelectionTips(accountManager: self.context.sharedContext.accountManager).startStandalone()
                            tip = .textSelection
                        }
                    }
                }
                
                if messages.contains(where: { $0.pendingProcessingAttribute != nil }) {
                    tip = .videoProcessing
                }

                if actions.tip == nil {
                    actions.tip = tip
                }
                
                actions.context = self.context
                actions.animationCache = self.controllerInteraction?.presentationContext.animationCache
                                                         
                if canAddMessageReactions(message: EngineMessage(topMessage)), let allowedReactions = allowedReactions, !topReactions.isEmpty {
                    var displayed = topReactions
                    if AyuChatOption.enabled("custom_recent_reactions"), !message.areReactionsTags(accountPeerId: self.context.account.peerId) {
                        let ordered = AyuChatOption.text("custom_recent_reactions.reactions", "❤ 👍 🔥 😁 🎉").split(whereSeparator: { $0.isWhitespace }).map { String($0).replacingOccurrences(of: "\u{fe0f}", with: "") }
                        var preferred: [ReactionItem] = []
                        for value in ordered {
                            if let index = displayed.firstIndex(where: { ayuReactionName($0.reaction.rawValue).replacingOccurrences(of: "\u{fe0f}", with: "") == value }) {
                                preferred.append(displayed.remove(at: index))
                            }
                        }
                        if !preferred.isEmpty { displayed = preferred + (AyuChatOption.flag("custom_recent_reactions.show_standard", true) ? displayed : []) }
                    }
                    actions.reactionItems = displayed.map { ReactionContextItem.reaction(item: $0, icon: .none) }
                    actions.selectedReactionItems = selectedReactions.reactions
                    if message.areReactionsTags(accountPeerId: self.context.account.peerId) {
                        if self.presentationInterfaceState.isPremium {
                            actions.reactionsTitle = presentationData.strings.Chat_ContextMenuTagsTitle
                        } else {
                            actions.reactionsTitle = presentationData.strings.Chat_MessageContextMenu_NonPremiumTagsTitle
                            actions.reactionsLocked = true
                            actions.selectedReactionItems = Set()
                        }
                        actions.allPresetReactionsAreAvailable = true
                    }
                    
                    if let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, case .broadcast = channel.info {
                        actions.alwaysAllowPremiumReactions = true
                    }
                    
                    if !actions.reactionItems.isEmpty {
                        let reactionItems: [EmojiComponentReactionItem] = actions.reactionItems.compactMap { item -> EmojiComponentReactionItem? in
                            switch item {
                            case let .reaction(reaction, _):
                                return EmojiComponentReactionItem(reaction: reaction.reaction.rawValue, file: reaction.stillAnimation)
                            default:
                                return nil
                            }
                        }
                        
                        var allReactionsAreAvailable = false
                        switch allowedReactions {
                        case .set:
                            allReactionsAreAvailable = false
                        case .all:
                            allReactionsAreAvailable = true
                        }
                        
                        if let channel = self.presentationInterfaceState.renderedPeer?.chatMainPeer as? TelegramChannel, case .broadcast = channel.info {
                            allReactionsAreAvailable = false
                        }
                        
                        if allReactionsAreAvailable {
                            let premiumConfiguration = PremiumConfiguration.with(appConfiguration: context.currentAppConfiguration.with { $0 })
                            actions.getEmojiContent = { [weak self] animationCache, animationRenderer in
                                guard let self else {
                                    preconditionFailure()
                                }
                                
                                return EmojiPagerContentComponent.emojiInputData(
                                    context: self.context,
                                    animationCache: animationCache,
                                    animationRenderer: animationRenderer,
                                    isStandalone: false,
                                    subject: message.areReactionsTags(accountPeerId: self.context.account.peerId) ? .messageTag : .reaction(onlyTop: false),
                                    hasTrending: false,
                                    topReactionItems: reactionItems,
                                    areUnicodeEmojiEnabled: false,
                                    areCustomEmojiEnabled: !premiumConfiguration.isPremiumDisabled,
                                    chatPeerId: self.chatLocation.peerId,
                                    selectedItems: selectedReactions.files
                                )
                            }
                        } else if reactionItems.count > 16 {
                            actions.getEmojiContent = { [weak self] animationCache, animationRenderer in
                                guard let self else {
                                    preconditionFailure()
                                }
                                
                                return EmojiPagerContentComponent.emojiInputData(
                                    context: self.context,
                                    animationCache: animationCache,
                                    animationRenderer: animationRenderer,
                                    isStandalone: false,
                                    subject: .reaction(onlyTop: true),
                                    hasTrending: false,
                                    topReactionItems: reactionItems,
                                    areUnicodeEmojiEnabled: false,
                                    areCustomEmojiEnabled: false,
                                    chatPeerId: self.chatLocation.peerId,
                                    selectedItems: selectedReactions.files
                                )
                            }
                        }
                    }
                }
                
                self.chatDisplayNode.messageTransitionNode.dismissMessageReactionContexts()
                
                let presentationContext = self.controllerInteraction?.presentationContext
                
                var disableTransitionAnimations = false
                if UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.round_client_detector"),
                   let video = message.media.first(where: { ($0 as? TelegramMediaFile)?.isInstantVideo == true }) as? TelegramMediaFile {
                    let ru = presentationData.strings.baseLanguageCode.hasPrefix("ru")
                    let action = ContextMenuItem.action(ContextMenuActionItem(id: "ayu.round_client_detector", text: ru ? "Устройство записи" : "Recording device", icon: { theme in
                        return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Info"), color: theme.contextMenu.primaryColor)
                    }, action: { [weak self] _, dismiss in
                        dismiss(.default)
                        guard let self, UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.round_client_detector") else { return }
                        let resources = self.context.engine.resources
                        let technical = UserDefaults.standard.object(forKey: "ayu.plugin.runtime.round_client_detector.show_technical_details") as? Bool ?? true
                        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                            let path = resources.completedResourcePath(id: EngineMediaResource.Id(video.resource.id)) ?? (video.resource as? LocalFileReferenceMediaResource)?.localFilePath
                            let report = ayuRoundReport(filename: video.fileName, path: path, technical: technical, ru: ru)
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.viewIfLoaded?.window != nil else { return }
                                let alert = UIAlertController(title: ru ? "Информация об устройстве" : "Device information", message: report, preferredStyle: .alert)
                                alert.addAction(UIAlertAction(title: ru ? "Понятно" : "OK", style: .default))
                                self.present(alert, animated: true)
                            }
                        }
                    }))
                    switch actions.content {
                    case let .list(rows): actions.content = .list(rows + [action])
                    case let .twoLists(rows, extra): actions.content = .twoLists(rows + [action], extra)
                    case .custom: break
                    }
                }
                let chatItems = self.ayuExtraMessageItems(topMessage)
                switch actions.content {
                case let .list(rows): actions.content = .list(rows + chatItems)
                case let .twoLists(rows, extra): actions.content = .twoLists(rows + chatItems, extra)
                case .custom: break
                }
                var actionsSignal: Signal<ContextController.Items, NoError> = .single(actions)
                var ayuMenuInvocation: AyuPluginMessageMenuInvocation?
                if let peerID = self.chatLocation.peerId,
                   peerID == message.id.peerId,
                   let dialogID = AyuPluginMessageMenuInvocation.dialogID(for: peerID) {
                    let messageID = Int64(message.id.id)
                    if messageID > 0, message.id.namespace == Namespaces.Message.Cloud,
                       let pluginContext = AyuTelegramPluginApplicationBinding.current?.pluginMenuContext(accountID: self.context.account.id, peerID: peerID, messageID: messageID),
                       pluginContext.dialogID == dialogID {
                        let invocation = AyuPluginMessageMenuInvocation(chatController: self, context: pluginContext, peerID: peerID, accountID: self.context.account.id)
                        ayuMenuInvocation = invocation
                    }
                }
                var emojiFileIds: [Int64] = []
                if let entitiesAttribute = message.textEntitiesAttribute {
                    for entity in entitiesAttribute.entities {
                        if case let .CustomEmoji(_, fileId) = entity.type {
                            emojiFileIds.append(fileId)
                        }
                    }
                }
                // A rich message carries its custom emoji inside the page rather than as entities.
                // The full page when one is cached, so emoji behind "Show More" count too.
                if let richText = message.richText {
                    emojiFileIds.append(contentsOf: (richText.fullInstantPage ?? richText.instantPage).customEmojiFileIds)
                }
                let premiumConfiguration = PremiumConfiguration.with(appConfiguration: context.currentAppConfiguration.with { $0 })
                
                if !emojiFileIds.isEmpty && !premiumConfiguration.isPremiumDisabled {
                    tip = .animatedEmoji(text: nil, arguments: nil, file: nil, action: nil)
                    actions.tip = tip
                    disableTransitionAnimations = true
                    
                    let context = self.context
                    actionsSignal = .single(actions)
                    |> then(
                        context.engine.stickers.resolveInlineStickers(fileIds: emojiFileIds)
                        |> mapToSignal { [weak self] files -> Signal<ContextController.Items, NoError> in
                            var packReferences: [StickerPackReference] = []
                            var existingIds = Set<Int64>()
                            for (_, file) in files {
                                loop: for attribute in file.attributes {
                                    if case let .CustomEmoji(_, _, _, packReference) = attribute, let packReference = packReference {
                                        if case let .id(id, _) = packReference, !existingIds.contains(id) {
                                            packReferences.append(packReference)
                                            existingIds.insert(id)
                                        }
                                        break loop
                                    }
                                }
                            }
                            
                            let action = { [weak self] in
                                guard let self else {
                                    return
                                }
                                self.presentEmojiList(references: packReferences)
                            }
                            
                            if packReferences.count > 1 {
                                actions.tip = .animatedEmoji(text: presentationData.strings.ChatContextMenu_EmojiSet(Int32(packReferences.count)), arguments: nil, file: nil, action: action)
                                return .single(actions)
                            } else if let reference = packReferences.first {
                                return context.engine.stickers.loadedStickerPack(reference: reference, forceActualized: false)
                                |> filter { result in
                                    if case .result = result {
                                        return true
                                    } else {
                                        return false
                                    }
                                }
                                |> mapToSignal { result in
                                    if case let .result(info, items, _) = result, let presentationContext = presentationContext {
                                        actions.tip = .animatedEmoji(
                                            text: presentationData.strings.ChatContextMenu_EmojiSetSingle(info.title).string,
                                            arguments: TextNodeWithEntities.Arguments(
                                                context: context,
                                                cache: presentationContext.animationCache,
                                                renderer: presentationContext.animationRenderer,
                                                placeholderColor: .clear,
                                                attemptSynchronous: true
                                            ),
                                            file: items.first?.file._parse(),
                                            action: action)
                                        return .single(actions)
                                    } else {
                                        return .complete()
                                    }
                                }
                            } else {
                                actions.tip = nil
                                return .single(actions)
                            }
                        }
                    )
                }
                
                var keepDefaultContentTouches = false
                for media in message.media {
                    if media is TelegramMediaImage {
                        keepDefaultContentTouches = true
                    } else if let file = media as? TelegramMediaFile, file.isVideo {
                        keepDefaultContentTouches = true
                    }
                }
                
                let source: ContextContentSource
                if let location = location {
                    source = .location(ChatMessageContextLocationContentSource(controller: self, location: node.view.convert(node.bounds, to: nil).origin.offsetBy(dx: location.x, dy: location.y)))
                } else {
                    source = .extracted(ChatMessageContextExtractedContentSource(chatController: self, chatNode: self.chatDisplayNode, engine: self.context.engine, message: message, selectAll: selectAll, keepDefaultContentTouches: keepDefaultContentTouches))
                }
                
                self.canReadHistory.set(false)
                
                var hideReactionPanelTail = false
                for media in message.media {
                    if let action = media as? TelegramMediaAction {
                        switch action.action {
                        case .phoneCall:
                            break
                        case .conferenceCall:
                            break
                        default:
                            hideReactionPanelTail = true
                        }
                    }
                }
                
                let isSecret = self.presentationInterfaceState.copyProtectionEnabled || self.presentationInterfaceState.myCopyProtectionEnabled || self.chatLocation.peerId?.namespace == Namespaces.Peer.SecretChat
                if let ayuMenuInvocation {
                    actionsSignal = AyuPluginMessageContextMenu.appending(to: actionsSignal, invocation: ayuMenuInvocation)
                }
                if AyuChatOption.enabled("zwyAdminTools"), let author = topMessage.author, topMessage.id.peerId == self.chatLocation.peerId {
                    actionsSignal = combineLatest(actionsSignal, self.exteraAdminShortcutItems(authorId: author.id)) |> map { base, shortcuts in
                        var updated = base
                        switch base.content {
                        case let .list(rows): updated.content = .list(rows + shortcuts)
                        case let .twoLists(rows, extra): updated.content = .twoLists(rows + shortcuts, extra)
                        case .custom: break
                        }
                        return updated
                    }
                }
                let styledActions = actionsSignal |> map { items -> ContextController.Items in
                    var items = items
                    items.exteraStyleIsMessageMenu = true
                    return items
                }
                let controller = makeContextController(presentationData: self.presentationData, source: source, items: styledActions, recognizer: recognizer, gesture: gesture, disableScreenshots: isSecret, hideReactionPanelTail: hideReactionPanelTail)
                ayuMenuInvocation?.contextController = controller
                controller.dismissed = { [weak self] in
                    self?.canReadHistory.set(true)
                }
                controller.immediateItemsTransitionAnimation = disableTransitionAnimations
                if AyuChatOption.enabled("ios_like_selection"), !UIAccessibility.isReduceMotionEnabled {
                    let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
                    pulse.values = [1.0, 0.96, 1.025, 1.0]
                    pulse.duration = 0.54 - 0.065 * Double(AyuChatOption.int("ios_like_selection.animations_speed", 3, 1...5))
                    node.view.layer.add(pulse, forKey: "ayu.selection")
                }
                self.currentContextController = controller
                
                controller.premiumReactionsSelected = { [weak self, weak controller] in
                    guard let self else {
                        return
                    }
                    
                    controller?.dismissWithoutContent()
                    guard !self.presentAccountFrozenInfoIfNeeded(delay: true) else {
                        return
                    }
                    self.presentTagPremiumPaywall()
                }
                
                controller.reactionSelected = { [weak self, weak controller] chosenUpdatedReaction, requestedLarge in
                    guard let self else {
                        return
                    }
                    let isLarge = requestedLarge && self.ayuReactionOption("big")
                    
                    guard !self.presentAccountFrozenInfoIfNeeded(delay: true) else {
                        controller?.dismiss(completion: {})
                        return
                    }
                    
                    guard let message = messages.first else {
                        return
                    }
                    
                    controller?.view.endEditing(true)
                    
                    if case .stars = chosenUpdatedReaction.reaction {
                        if !canSendReactionsToChat(self.presentationInterfaceState) {
                            if let controller {
                                controller.dismiss(completion: { [weak self] in
                                    self?.displaySendReactionRestrictedToast()
                                })
                            } else {
                                self.displaySendReactionRestrictedToast()
                            }
                            return
                        }

                        if isLarge {
                            if let controller {
                                controller.dismiss(completion: { [weak self] in
                                    guard let self else {
                                        return
                                    }
                                    self.openMessageSendStarsScreen(message: EngineMessage(message))
                                })
                            }
                            return
                        }
                        
                        let isFirst = !"".isEmpty
                        
                        self.chatDisplayNode.historyNode.forEachItemNode { itemNode in
                            if let itemNode = itemNode as? ChatMessageItemView, let item = itemNode.item {
                                if item.message.id == message.id {
                                    let chosenReaction: MessageReaction.Reaction = .stars
                                    itemNode.awaitingAppliedReaction = (chosenReaction, { [weak self, weak itemNode] in
                                        guard let self, let controller = controller else {
                                            return
                                        }
                                        if let itemNode = itemNode, let targetView = itemNode.targetReactionView(value: chosenReaction) {
                                            self.chatDisplayNode.messageTransitionNode.addMessageContextController(messageId: item.message.id, contextController: controller)
                                            
                                            var hideTargetButton: UIView?
                                            if isFirst {
                                                hideTargetButton = targetView.superview
                                            }
                                            
                                            controller.dismissWithReaction(value: chosenReaction, targetView: targetView, hideNode: true, animateTargetContainer: hideTargetButton, addStandaloneReactionAnimation: { [weak self] standaloneReactionAnimation in
                                                guard let self else {
                                                    return
                                                }
                                                self.chatDisplayNode.messageTransitionNode.addMessageStandaloneReactionAnimation(messageId: item.message.id, standaloneReactionAnimation: standaloneReactionAnimation)
                                                standaloneReactionAnimation.frame = self.chatDisplayNode.bounds
                                                self.chatDisplayNode.addSubnode(standaloneReactionAnimation)
                                            }, onHit: { [weak self, weak itemNode] in
                                                guard let self else {
                                                    return
                                                }
                                                if let itemNode = itemNode, let targetView = itemNode.targetReactionView(value: chosenReaction) {
                                                    if !"".isEmpty {
                                                        if self.context.sharedContext.energyUsageSettings.fullTranslucency {
                                                            self.chatDisplayNode.wrappingNode.triggerRipple(at: targetView.convert(targetView.bounds.center, to: self.chatDisplayNode.view))
                                                        }
                                                    }
                                                }
                                            }, completion: {})
                                        } else {
                                            controller.dismiss()
                                        }
                                    })
                                }
                            }
                        }
                        
                        guard let starsContext = self.context.starsContext else {
                            return
                        }
                        let _ = (combineLatest(
                            starsContext.state,
                            self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.ReactionSettings(id: message.id.peerId))
                        )
                        |> take(1)
                        |> deliverOnMainQueue).start(next: { [weak self] state, reactionSettings in
                            guard let strongSelf = self, let balance = state?.balance else {
                                return
                            }
                            
                            if case let .known(reactionSettings) = reactionSettings, let starsAllowed = reactionSettings.starsAllowed, !starsAllowed {
                                if let peer = strongSelf.presentationInterfaceState.renderedPeer?.chatMainPeer {
                                    let alertController = textAlertController(
                                        context: strongSelf.context,
                                        title: nil,
                                        text: strongSelf.presentationData.strings.Chat_ToastStarsReactionsDisabled(peer.debugDisplayTitle).string,
                                        actions: [
                                            TextAlertAction(type: .genericAction, title: strongSelf.presentationData.strings.Common_OK, action: {})
                                        ]
                                    )
                                    strongSelf.present(alertController, in: .window(.root))
                                }
                                return
                            }
                            
                            if balance < StarsAmount(value: 1, nanos: 0) {
                                controller?.dismiss(completion: {
                                    guard let strongSelf = self else {
                                        return
                                    }
                                    
                                    let _ = (strongSelf.context.engine.payments.starsTopUpOptions()
                                    |> take(1)
                                    |> deliverOnMainQueue).startStandalone(next: { [weak strongSelf] options in
                                        guard let strongSelf else {
                                            return
                                        }
                                        guard let starsContext = strongSelf.context.starsContext else {
                                            return
                                        }
                                        
                                        let purchaseScreen = strongSelf.context.sharedContext.makeStarsPurchaseScreen(context: strongSelf.context, starsContext: starsContext, options: options, purpose: .reactions(peerId: message.id.peerId, requiredStars: 1), targetPeerId: nil, customTheme: nil, completion: { result in
                                            let _ = result
                                        })
                                        strongSelf.push(purchaseScreen)
                                    })
                                })
                                
                                return
                            }
                            
                            let _ = (strongSelf.context.engine.messages.sendStarsReaction(id: message.id, count: 1, privacy: nil)
                            |> deliverOnMainQueue).startStandalone(next: { privacy in
                                guard let strongSelf = self else {
                                    return
                                }
                                strongSelf.displayOrUpdateSendStarsUndo(messageId: message.id, count: 1, privacy: privacy)
                            })
                        })
                    } else {
                        let chosenReaction: MessageReaction.Reaction = chosenUpdatedReaction.reaction
                        
                        let currentReactions = mergedMessageReactions(attributes: message.attributes, isTags: message.areReactionsTags(accountPeerId: self.context.account.peerId))?.reactions ?? []
                        var updatedReactions: [MessageReaction.Reaction] = currentReactions.filter(\.isSelected).map(\.value)
                        var removedReaction: MessageReaction.Reaction?
                        var isFirst = false
                        
                        if let index = updatedReactions.firstIndex(where: { $0 == chosenReaction }) {
                            removedReaction = chosenReaction
                            updatedReactions.remove(at: index)
                        } else {
                            updatedReactions.append(chosenReaction)
                            isFirst = !currentReactions.contains(where: { $0.value == chosenReaction })
                        }
                        
                        if removedReaction == nil && !canSendReactionsToChat(self.presentationInterfaceState) {
                            if let controller {
                                controller.dismiss(completion: { [weak self] in
                                    self?.displaySendReactionRestrictedToast()
                                })
                            } else {
                                self.displaySendReactionRestrictedToast()
                            }
                            return
                        }

                        if message.areReactionsTags(accountPeerId: self.context.account.peerId) {
                            if removedReaction == nil, !topReactions.contains(where: { $0.reaction.rawValue == chosenReaction }) {
                                if !self.presentationInterfaceState.isPremium {
                                    controller?.premiumReactionsSelected?()
                                    return
                                }
                            }
                        } else {
                            if removedReaction == nil, case .custom = chosenReaction {
                                if let peer = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, case .broadcast = peer.info {
                                } else {
                                    if !self.presentationInterfaceState.isPremium {
                                        controller?.premiumReactionsSelected?()
                                        return
                                    }
                                }
                            }
                        }
                        
                        self.chatDisplayNode.historyNode.forEachItemNode { itemNode in
                            if let itemNode = itemNode as? ChatMessageItemView, let item = itemNode.item {
                                if item.message.id == message.id {
                                    if removedReaction == nil && !updatedReactions.isEmpty && self.ayuReactionOption("effects") {
                                        itemNode.awaitingAppliedReaction = (chosenReaction, { [weak self, weak itemNode] in
                                            guard let self, let controller = controller else {
                                                return
                                            }
                                            if let itemNode = itemNode, let targetView = itemNode.targetReactionView(value: chosenReaction) {
                                                self.chatDisplayNode.messageTransitionNode.addMessageContextController(messageId: item.message.id, contextController: controller)
                                                
                                                var hideTargetButton: UIView?
                                                if isFirst {
                                                    hideTargetButton = targetView.superview
                                                }
                                                
                                                controller.dismissWithReaction(value: chosenReaction, targetView: targetView, hideNode: true, animateTargetContainer: hideTargetButton, addStandaloneReactionAnimation: { [weak self] standaloneReactionAnimation in
                                                    guard let self else {
                                                        return
                                                    }
                                                    self.chatDisplayNode.messageTransitionNode.addMessageStandaloneReactionAnimation(messageId: item.message.id, standaloneReactionAnimation: standaloneReactionAnimation)
                                                    standaloneReactionAnimation.frame = self.chatDisplayNode.bounds
                                                    self.chatDisplayNode.addSubnode(standaloneReactionAnimation)
                                                }, onHit: nil, completion: { [weak self, weak itemNode, weak targetView] in
                                                    guard let self, let itemNode, let targetView else {
                                                        return
                                                    }
                                                    
                                                    if self.chatLocation.peerId == self.context.account.peerId {
                                                        let _ = (ApplicationSpecificNotice.getSavedMessageTagLabelSuggestion(accountManager: self.context.sharedContext.accountManager)
                                                                 |> take(1)
                                                                 |> deliverOnMainQueue).startStandalone(next: { [weak self, weak targetView, weak itemNode] value in
                                                            guard let self, let targetView, let itemNode else {
                                                                return
                                                            }
                                                            if value >= 3 {
                                                                return
                                                            }
                                                            
                                                            let _ = itemNode
                                                            
                                                            let rect = self.chatDisplayNode.view.convert(targetView.bounds, from: targetView).insetBy(dx: -8.0, dy: -8.0)
                                                            let tooltipScreen = TooltipScreen(account: self.context.account, sharedContext: self.context.sharedContext, text: .plain(text: self.presentationData.strings.Chat_TooltipAddTagLabel), location: .point(rect, .bottom), displayDuration: .manual, shouldDismissOnTouch: { _, _ in
                                                                return .dismiss(consume: false)
                                                            })
                                                            self.present(tooltipScreen, in: .current)
                                                            
                                                            let _ = ApplicationSpecificNotice.incrementSavedMessageTagLabelSuggestion(accountManager: self.context.sharedContext.accountManager).startStandalone()
                                                        })
                                                    }
                                                })
                                            } else {
                                                controller.dismiss()
                                            }
                                        })
                                    } else {
                                        itemNode.awaitingAppliedReaction = (nil, {
                                            controller?.dismiss()
                                        })
                                    }
                                }
                            }
                        }
                        
                        let mappedUpdatedReactions = updatedReactions.map { reaction -> UpdateMessageReaction in
                            switch reaction {
                            case let .builtin(value):
                                return .builtin(value)
                            case let .custom(fileId):
                                var customFile: TelegramMediaFile?
                                if case let .custom(customFileId, file) = chosenUpdatedReaction, fileId == customFileId {
                                    customFile = file
                                }
                                return .custom(fileId: fileId, file: customFile)
                            case .stars:
                                return .stars
                            }
                        }
                        
                        let _ = updateMessageReactionsInteractively(account: self.context.account, messageIds: [message.id], reactions: mappedUpdatedReactions, isLarge: isLarge, storeAsRecentlyUsed: true).startStandalone()
                    }
                }

                self.forEachController({ controller in
                    if let controller = controller as? TooltipScreen {
                        controller.dismiss()
                    }
                    return true
                })
                self.window?.presentInGlobalOverlay(controller)
            })
        }
    }
}

final class ChatContextControllerContentSourceImpl: ContextControllerContentSource {
    let controller: ViewController
    weak var sourceNode: ASDisplayNode?
    weak var sourceView: UIView?
    let sourceRect: CGRect?
    
    let navigationController: NavigationController? = nil

    let passthroughTouches: Bool
    
    init(controller: ViewController, sourceNode: ASDisplayNode?, sourceRect: CGRect? = nil, passthroughTouches: Bool) {
        self.controller = controller
        self.sourceNode = sourceNode
        self.sourceRect = sourceRect
        self.passthroughTouches = passthroughTouches
    }
    
    init(controller: ViewController, sourceView: UIView?, sourceRect: CGRect? = nil, passthroughTouches: Bool) {
        self.controller = controller
        self.sourceView = sourceView
        self.sourceRect = sourceRect
        self.passthroughTouches = passthroughTouches
    }
    
    func transitionInfo() -> ContextControllerTakeControllerInfo? {
        let sourceView = self.sourceView
        let sourceNode = self.sourceNode
        let sourceRect = self.sourceRect
        return ContextControllerTakeControllerInfo(contentAreaInScreenSpace: CGRect(origin: CGPoint(), size: CGSize(width: 10.0, height: 10.0)), sourceNode: { [weak sourceNode] in
            if let sourceView = sourceView {
                return (sourceView, sourceRect ?? sourceView.bounds)
            } else if let sourceNode = sourceNode {
                return (sourceNode.view, sourceRect ?? sourceNode.bounds)
            } else {
                return nil
            }
        })
    }
    
    func animatedIn() {
    }
}

final class ChatControllerContextReferenceContentSource: ContextReferenceContentSource {
    let controller: ViewController
    let sourceView: UIView
    let insets: UIEdgeInsets
    let contentInsets: UIEdgeInsets
    let actionsOnTop: Bool
    
    init(controller: ViewController, sourceView: UIView, insets: UIEdgeInsets, contentInsets: UIEdgeInsets = UIEdgeInsets(), actionsOnTop: Bool = false) {
        self.controller = controller
        self.sourceView = sourceView
        self.insets = insets
        self.contentInsets = contentInsets
        self.actionsOnTop = actionsOnTop
    }
    
    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceView, contentAreaInScreenSpace: mainWindowScreenBounds.inset(by: self.insets), insets: self.contentInsets, actionsPosition: self.actionsOnTop ? .top : .bottom)
    }
}
