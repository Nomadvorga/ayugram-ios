import AyuPluginBridge
import TelegramPresentationData
import UIKit

extension AyuPluginThemePalette {
    /// Each slot from the element of the presentation theme its name describes.
    init(presentationData: PresentationData) {
        let theme = presentationData.theme
        let list = theme.list, sheet = theme.actionSheet, bar = theme.rootController.navigationBar
        let chats = theme.chatList, panel = theme.chat.inputPanel
        let incoming = theme.chat.message.incoming, outgoing = theme.chat.message.outgoing
        var colors: [Slot: UIColor] = [
            .dialogBackground: sheet.opaqueItemBackgroundColor,
            .dialogGroupedBackground: list.modalBlocksBackgroundColor,
            .dialogPrimaryText: sheet.primaryTextColor,
            .dialogSecondaryText: sheet.secondaryTextColor,
            .dialogPlaceholderText: sheet.inputPlaceholderColor,
            .dialogAccent: sheet.controlAccentColor,
            .dialogActionText: sheet.standardActionTextColor,
            .dialogSeparator: sheet.opaqueItemSeparatorColor,
            .dialogInputBackground: sheet.inputBackgroundColor,
            .dialogInputBorder: sheet.inputBorderColor,
            .listBackground: list.blocksBackgroundColor,
            .listItemBackground: list.itemBlocksBackgroundColor,
            .listPrimaryText: list.itemPrimaryTextColor,
            .listSecondaryText: list.itemSecondaryTextColor,
            .listFreeText: list.freeTextColor,
            .listPlaceholderText: list.itemPlaceholderTextColor,
            .listDisabledText: list.itemDisabledTextColor,
            .listAccent: list.itemAccentColor,
            .listDestructive: list.itemDestructiveColor,
            .listSeparator: list.itemBlocksSeparatorColor,
            .listHighlight: list.itemHighlightedBackgroundColor,
            .listSectionHeaderFill: chats.sectionHeaderFillColor,
            .listInputStroke: list.itemInputField.strokeColor,
            .listControlSecondary: list.controlSecondaryColor,
            .listMediaPlaceholder: list.mediaPlaceholderColor,
            .checkFill: list.itemCheckColors.fillColor,
            .checkStroke: list.itemCheckColors.strokeColor,
            .checkForeground: list.itemCheckColors.foregroundColor,
            .switchOff: list.itemSwitchColors.frameColor,
            .switchOn: list.itemSwitchColors.positiveColor,
            .navigationBackground: bar.opaqueBackgroundColor,
            .navigationPrimaryText: bar.primaryTextColor,
            .navigationSecondaryText: bar.secondaryTextColor,
            .navigationButton: bar.buttonColor,
            .navigationControl: bar.controlColor,
            .navigationAccent: bar.accentTextColor,
            .menuBackground: theme.contextMenu.backgroundColor,
            .menuPrimary: theme.contextMenu.primaryColor,
            .chatListTitle: chats.titleColor,
            .chatListSecretTitle: chats.secretTitleColor,
            .chatListMessageText: chats.messageTextColor,
            .chatListDate: chats.dateTextColor,
            .chatListUnreadBadge: chats.unreadBadgeActiveBackgroundColor,
            .chatListPinnedBackground: chats.pinnedItemBackgroundColor,
            .incomingText: incoming.primaryTextColor,
            .outgoingText: outgoing.primaryTextColor,
            .incomingLink: incoming.linkTextColor,
            .outgoingLink: outgoing.linkTextColor,
            .incomingMediaControl: incoming.mediaActiveControlColor,
            .incomingReactionBackground: incoming.bubble.withWallpaper.reactionActiveBackground,
            .inputPanelBackground: panel.panelBackgroundColorNoWallpaper,
            .inputPanelSeparator: panel.panelSeparatorColor,
            .inputPanelText: panel.primaryTextColor,
            .inputPanelPlaceholder: panel.inputPlaceholderColor,
            .inputPanelControl: panel.panelControlColor,
            .inputPanelAction: panel.actionControlFillColor,
            .mediaPanelBackground: theme.chat.inputMediaPanel.backgroundColor,
        ]
        // A gradient bubble is represented by its first colour, as Android's bubble key is.
        colors[.incomingBubble] = incoming.bubble.withWallpaper.fill.first
        colors[.outgoingBubble] = outgoing.bubble.withWallpaper.fill.first
        self.init(isDark: theme.overallDarkAppearance, isNight: presentationData.autoNightModeTriggered,
                  colors: colors.compactMapValues(Self.argb))
    }

    private static func argb(_ color: UIColor) -> UInt32? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
        return byte(alpha) << 24 | byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}

extension AyuPluginLanguage {
    init(strings: PresentationStrings) {
        self.init(code: strings.primaryComponent.languageCode, baseCode: strings.secondaryComponent?.languageCode)
    }

    /// Only plain labels have a one-to-one lookup. PresentationStrings handles pack fallback.
    static func string(named name: String, strings: PresentationStrings) -> String? {
        switch name {
        case "AppName", "AppNameBeta", "exteraAppName":
            return Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
        case "Cancel": return strings.Common_Cancel
        case "Delete": return strings.Common_Delete
        case "Done": return strings.Common_Done
        case "Back": return strings.Common_Back
        case "Next": return strings.Common_Next
        case "Send": return strings.ShareMenu_Send
        case "OK": return strings.Common_OK
        case "Search": return strings.Common_Search
        case "Save": return strings.Common_Save
        case "Details": return strings.Wallet_Transfer_DetailsHeader
        case "Settings": return strings.Settings_Title
        case "FilterAllChats": return strings.ChatList_FolderAllChats
        case "PinMessageAlertTitle": return strings.Conversation_PinOlderMessageAlertTitle
        case "PinMessage": return strings.Conversation_PinMessageAlertPin
        case "UnpinMessage": return strings.Conversation_Unpin
        case "PinOldMessageAlert": return strings.Conversation_PinOlderMessageAlertText
        case "TelegramPremium": return strings.Premium_Title
        case "TelegramBusiness": return strings.Business_Title
        case "TelegramStars": return strings.Stars_Intro_Title
        case "SendAGift": return strings.Profile_SendGift
        case "ChooseUser": return strings.RequestPeer_ChooseUserTitle
        case "LinkCopied": return strings.Conversation_LinkCopied
        case "Calls": return strings.Calls_TabTitle
        case "Default": return strings.RichText_ButtonStyleDefault
        case "PrivacyTitle": return strings.PrivacySettings_PrivacyTitle
        case "PrivacyProfilePhoto": return strings.Privacy_ProfilePhoto
        case "PrivacyInvites": return strings.PrivacySettings_InviteItem
        case "PrivacyLastSeen": return strings.PrivacySettings_LastSeen
        case "PrivacyVoiceMessages": return strings.Privacy_VoiceMessages
        case "PrivacyPhone": return strings.Privacy_PhoneNumber
        case "PrivacyP2PHeader": return strings.Privacy_Calls_P2P
        case "PrivacyForwards": return strings.Privacy_Forwards
        case "PrivacyBio": return strings.Privacy_Bio
        case "PrivacyGifts": return strings.Privacy_Gifts
        case "PrivacyBirthday": return strings.ContactInfo_BirthdayLabel
        case "PrivacyMusic": return strings.Privacy_SavedMusic
        case "PrivacyMessages": return strings.Privacy_Messages_Title
        case "DeleteContactTitle": return strings.UserInfo_DeleteContact
        case "Username": return strings.Settings_Username
        case "UsernameCopied": return strings.Conversation_UsernameCopied
        case "AutoDownloadCustom": return strings.AutoDownloadSettings_DataUsageCustom
        case "Proceed": return strings.OpenFile_Proceed
        case "PremiumPreviewPaidMessages": return strings.Premium_PaidMessages
        case "Generate": return strings.TextProcessing_ActionGenerate
        case "FwdMessageToSavedMessages": return strings.Conversation_ForwardTooltip_SavedMessages_One
        case "Add": return strings.VoiceOver_Common_Add
        case "Remove": return strings.ChatList_Remove
        case "Copy": return strings.Conversation_ContextMenuCopy
        case "Close": return strings.Common_Close
        case "Open": return strings.Conversation_LinkDialogOpen
        case "Clear": return strings.ClearCache_Clear
        case "Edit": return strings.Common_Edit
        case "SavedMessages": return strings.Conversation_SavedMessages
        case "Retry": return strings.ChatImportActivity_Retry
        case "BlockUser": return strings.Conversation_BlockUser
        case "CopyLink": return strings.Conversation_ContextMenuCopyLink
        case "AddContact": return strings.Contacts_AddContact
        case "Contacts": return strings.Contacts_Title
        case "Chats": return strings.DialogList_Title
        case "Notifications": return strings.Notifications_Title
        case "NewChannel": return strings.Compose_NewChannel
        case "NewGroup": return strings.Compose_NewGroup
        case "Online": return strings.Presence_online
        case "Message": return strings.Conversation_InputTextPlaceholder
        case "Forward": return strings.Conversation_ContextMenuForward
        case "Reply": return strings.Conversation_ContextMenuReply
        case "Select": return strings.Common_Select
        case "Mute": return strings.Conversation_Mute
        case "Unmute": return strings.Conversation_Unmute
        case "MarkAsRead": return strings.ChatList_Context_MarkAsRead
        case "MarkAsUnread": return strings.ChatList_Context_MarkAsUnread
        case "Archive": return strings.ChatList_Context_Archive
        case "Unarchive": return strings.ChatList_Context_Unarchive
        case "LeaveGroupTitle": return strings.PeerInfo_LeaveGroupTitle
        case "Report2": return strings.Conversation_ContextMenuReport
        case "Reset": return strings.Notifications_Reset
        case "Language": return strings.Settings_AppLanguage
        case "Hide": return strings.ChatList_HideAction
        case "AddPhoto": return strings.VoiceChat_AddPhoto
        case "SaveVideo": return strings.Gallery_SaveVideo
        case "ShortToday": return strings.Weekday_Today
        case "Yesterday": return strings.Weekday_Yesterday
        case "Info": return strings.Conversation_Info
        case "NewMessageTitle": return strings.Compose_NewMessage
        default: return nil
        }
    }
}
