import Foundation
import SGSimpleSettings // MARK: AyuGram
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import TelegramStringFormatting
import TextFormat
import LocalizedPeerData
import AccountContext
import ChatMessageItemCommon

public enum MessageTimestampStatusFormat {
    case full
    case regular
    case minimal
}

private func dateStringForDay(strings: PresentationStrings, dateTimeFormat: PresentationDateTimeFormat, timestamp: Int32) -> String {
    var t: time_t = time_t(timestamp)
    var timeinfo: tm = tm()
    localtime_r(&t, &timeinfo)
    
    let timestampNow = Int32(CFAbsoluteTimeGetCurrent() + NSTimeIntervalSince1970)
    var now: time_t = time_t(timestampNow)
    var timeinfoNow: tm = tm()
    localtime_r(&now, &timeinfoNow)
    
    if timeinfo.tm_year != timeinfoNow.tm_year {
        return "\(stringForTimestamp(day: timeinfo.tm_mday, month: timeinfo.tm_mon + 1, year: timeinfo.tm_year, dateTimeFormat: dateTimeFormat))"
    } else {
        return "\(stringForTimestamp(day: timeinfo.tm_mday, month: timeinfo.tm_mon + 1, dateTimeFormat: dateTimeFormat))"
    }
}

private func monthAtIndex(_ index: Int, strings: PresentationStrings) -> String {
    switch index {
    case 0:
        return strings.Month_ShortJanuary
    case 1:
        return strings.Month_ShortFebruary
    case 2:
        return strings.Month_ShortMarch
    case 3:
        return strings.Month_ShortApril
    case 4:
        return strings.Month_ShortMay
    case 5:
        return strings.Month_ShortJune
    case 6:
        return strings.Month_ShortJuly
    case 7:
        return strings.Month_ShortAugust
    case 8:
        return strings.Month_ShortSeptember
    case 9:
        return strings.Month_ShortOctober
    case 10:
        return strings.Month_ShortNovember
    case 11:
        return strings.Month_ShortDecember
    default:
        return ""
    }
}

/// Who a message is signed by where its time is shown: a post's signature or author, a business bot's title. Without
/// bubbles the message's context menu shows it instead (spec 5.9).
public func messageTimestampStatusAuthorTitle(context: AccountContext, message: EngineMessage, strings: PresentationStrings, nameDisplayOrder: PresentationPersonNameOrder) -> String? {
    var authorTitle: String?
    if let author = message.author, case .user = author {
        if let peer = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = peer.info {
            if let channel = message.peers[message.id.peerId] as? TelegramChannel, case let .broadcast(info) = channel.info, message.author?.id != channel.id, info.flags.contains(.messagesShouldHaveProfiles) {
            } else {
                authorTitle = author.displayTitle(strings: strings, displayOrder: nameDisplayOrder)
            }
        } else if let forwardInfo = message.forwardInfo, forwardInfo.sourceMessageId?.peerId.namespace == Namespaces.Peer.CloudChannel {
            authorTitle = forwardInfo.authorSignature
        }
    } else {
        if let peer = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = peer.info {
            if let channel = message.peers[message.id.peerId] as? TelegramChannel, case let .broadcast(info) = channel.info, message.author?.id != channel.id, info.flags.contains(.messagesShouldHaveProfiles) {
            } else {
                for attribute in message.attributes {
                    if let attribute = attribute as? AuthorSignatureMessageAttribute {
                        authorTitle = attribute.signature
                        break
                    }
                }
            }
        }
        
        if message.id.peerId != context.account.peerId {
            for attribute in message.attributes {
                if let attribute = attribute as? SourceReferenceMessageAttribute {
                    if let forwardInfo = message.forwardInfo {
                        if forwardInfo.author?.id == attribute.messageId.peerId {
                            if authorTitle == nil {
                                authorTitle = forwardInfo.authorSignature
                            }
                        }
                    }
                    break
                }
            }
        }
    }
    
    if authorTitle == nil {
        for attribute in message.attributes {
            if let attribute = attribute as? InlineBusinessBotMessageAttribute {
                if let title = attribute.title {
                    authorTitle = title
                } else if let peerId = attribute.peerId, let peer = message.peers[peerId] {
                    authorTitle = peer.debugDisplayTitle
                }
            }
        }
    }
    return authorTitle
}

public func stringForMessageTimestampStatus(
    context: AccountContext,
    message: EngineMessage,
    dateTimeFormat: PresentationDateTimeFormat,
    nameDisplayOrder: PresentationPersonNameOrder,
    strings: PresentationStrings,
    format: MessageTimestampStatusFormat = .regular,
    associatedData: ChatMessageItemAssociatedData,
    ignoreAuthor: Bool = false
) -> String {
    if let adAttribute = message.adAttribute {
        switch adAttribute.messageType {
        case .sponsored:
            return strings.Message_SponsoredLabel
        case .recommended:
            return strings.Message_RecommendedLabel
        }
    }
    
    var format = format
    var timestamp: Int32
    var isFullEditedDate = false
    if let scheduleTime = message.scheduleTime {
        timestamp = scheduleTime
    } else {
        if let useEditedTimestamp = context.getAppConfigValue("message_primary_edited_date") as? Bool, useEditedTimestamp, let editedTimestamp = message.editedTime {
            timestamp = editedTimestamp
            format = .full
            isFullEditedDate = true
        } else {
            timestamp = message.timestamp
        }
    }
    
    var displayFullDate = false
    if case .full = format, timestamp > 100000 {
        displayFullDate = true
    } else if let forwardInfo = message.forwardInfo, message.id.peerId == context.account.peerId, !associatedData.isForwardOptionsPreview {
        displayFullDate = true
        timestamp = forwardInfo.date
    }
    
    if let sourceAuthorInfo = message.sourceAuthorInfo, let orignalDate = sourceAuthorInfo.orignalDate {
        timestamp = orignalDate
    }
    
    let useContactClock = !displayFullDate && message.id.namespace == Namespaces.Message.Cloud && timestamp > 0
        && timestamp != scheduleWhenOnlineTimestamp && message.scheduleTime == nil && message.scheduleRepeatPeriod == nil
        && message.sourceAuthorInfo?.orignalDate == nil && message.forwardInfo?.flags.contains(.isImported) != true
        && !associatedData.isForwardOptionsPreview
    let timeZone = useContactClock ? AyuProfileTools.ContactClock.message.zone(context.account.peerId, message.id.peerId) : nil
    var dateText = stringForMessageTimestamp(timestamp: timestamp, dateTimeFormat: dateTimeFormat, timeZone: timeZone)
    if timestamp == scheduleWhenOnlineTimestamp {
        dateText = "         "
    }
    
    if let repeatPeriod = message.scheduleRepeatPeriod {
        let repeatString: String
        switch repeatPeriod {
        case 60:
            repeatString = "1 min"
        case 300:
            repeatString = "5 min"
        case 86400:
            repeatString = strings.Message_RepeatPeriod_Daily
        case 7 * 86400:
            repeatString = strings.Message_RepeatPeriod_Weekly
        case 14 * 86400:
            repeatString = strings.Message_RepeatPeriod_Biweekly
        case 30 * 86400:
            repeatString = strings.Message_RepeatPeriod_Monthly
        case 91 * 86400:
            repeatString = strings.Message_RepeatPeriod_3Months
        case 182 * 86400:
            repeatString = strings.Message_RepeatPeriod_6Months
        case 365 * 86400:
            repeatString = strings.Message_RepeatPeriod_Yearly
        default:
            repeatString = "\(repeatPeriod)s"
        }
        dateText = strings.Message_RepeatAt(repeatString, dateText).string
    }
    
    if message.id.namespace == Namespaces.Message.ScheduledCloud, let _ = message.pendingProcessingAttribute {
        return strings.Message_Approximate(dateText).string
    }
    
    if displayFullDate {
        let dayText: String
        
        let nowTimestamp = Int32(CFAbsoluteTimeGetCurrent() + NSTimeIntervalSince1970)
        
        var t: time_t = time_t(timestamp)
        var timeinfo: tm = tm()
        localtime_r(&t, &timeinfo)
        
        var now: time_t = time_t(nowTimestamp)
        var timeinfoNow: tm = tm()
        localtime_r(&now, &timeinfoNow)
        
        if timeinfo.tm_year == timeinfoNow.tm_year {
            if format != .full || isFullEditedDate, timeinfo.tm_yday == timeinfoNow.tm_yday {
                if isFullEditedDate {
                    dayText = ""
                } else {
                    dayText = strings.Weekday_Today
                }
            } else {
                dayText = strings.Date_ChatDateHeader(monthAtIndex(Int(timeinfo.tm_mon), strings: strings), "\(timeinfo.tm_mday)").string
            }
        } else {
            dayText = strings.Date_ChatDateHeaderYear(monthAtIndex(Int(timeinfo.tm_mon), strings: strings), "\(timeinfo.tm_mday)", "\(1900 + timeinfo.tm_year)").string
        }
        if isFullEditedDate {
            if dayText.isEmpty {
                dateText = strings.Message_EditTodayFullDateFormat(stringForMessageTimestamp(timestamp: timestamp, dateTimeFormat: dateTimeFormat)).string
            } else {
                dateText = strings.Message_EditFullDateFormat(dayText, stringForMessageTimestamp(timestamp: timestamp, dateTimeFormat: dateTimeFormat)).string
            }
        } else {
            dateText = strings.Message_FullDateFormat(dayText, stringForMessageTimestamp(timestamp: timestamp, dateTimeFormat: dateTimeFormat)).string
        }
    } else if let forwardInfo = message.forwardInfo, forwardInfo.flags.contains(.isImported) {
        dateText = strings.Message_ImportedDateFormat(dateStringForDay(strings: strings, dateTimeFormat: dateTimeFormat, timestamp: forwardInfo.date), stringForMessageTimestamp(timestamp: forwardInfo.date, dateTimeFormat: dateTimeFormat), dateText).string
    }
    
    var authorTitle = messageTimestampStatusAuthorTitle(context: context, message: message, strings: strings, nameDisplayOrder: nameDisplayOrder)
    if (Namespaces.Message.allEphemeral.contains(message.id.namespace) || Namespaces.Message.allWelcomeMessages.contains(message.id.namespace)), let channel = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = channel.info {
        authorTitle = nil
    }
    
    if let subject = associatedData.subject, case let .messageOptions(_, _, info) = subject, case .forward = info {
        authorTitle = nil
    }
    if ignoreAuthor {
        authorTitle = nil
    }
    
    if case .minimal = format {
        
    } else {
        if let authorTitle = authorTitle, !authorTitle.isEmpty {
            dateText = "\(authorTitle), \(dateText)"
        }
    }
    
    // MARK: AyuGram
    if ExteraMessageSettings.shared.showForwardsCount || UserDefaults.standard.bool(forKey: "ayu.plugin.runtime.forwards"),
       let forwards = message.attributes.first(where: { $0 is ForwardCountMessageAttribute }) as? ForwardCountMessageAttribute,
       forwards.count > 0 {
        let count = ExteraSettings.shared.disableNumberRounding ? "\(forwards.count)" : compactNumericCountString(forwards.count, decimalSeparator: dateTimeFormat.decimalSeparator)
        dateText = "↗\u{FE0E} \(count)  \(dateText)"
    }
    let defaults = UserDefaults.standard
    if defaults.bool(forKey: "ayu.plugin.runtime.round_client_detector"),
       defaults.object(forKey: "ayu.plugin.runtime.round_client_detector.time_badge_enabled") as? Bool ?? true,
       let video = message.media.first(where: { ($0 as? TelegramMediaFile)?.isInstantVideo == true }) as? TelegramMediaFile {
        // Telegram doesn't transmit the recording platform. Filename conventions are only hints.
        let name = video.fileName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let platform: String
        if name == "video.mp4" {
            platform = "iOS?"
        } else if name.hasPrefix("round_") || name.contains("desktop") {
            platform = "Desktop?"
        } else {
            platform = name.isEmpty ? "Android?" : "custom?"
        }
        dateText = "\(platform)  \(dateText)"
    }
    if defaults.bool(forKey: "ayu.plugin.runtime.reactions_total"),
       let tag = ayuReactionTotal(message: message, accountId: context.account.peerId, dateTimeFormat: dateTimeFormat) {
        dateText = defaults.integer(forKey: "ayu.plugin.runtime.reactions_total.position") == 1 ? "\(dateText)  \(tag)" : "\(tag)  \(dateText)"
    }
    if message.attributes.contains(where: { $0 is AyuDeletedMessageAttribute }), let mark = AyuCustomizationSettings.shared.deletedMarkPrefix(lang: strings.baseLanguageCode) {
        dateText = "\(mark) \(dateText)"
    }
    
    return dateText
}

private func ayuReactionTotal(message: EngineMessage, accountId: EnginePeer.Id, dateTimeFormat: PresentationDateTimeFormat) -> String? {
    let defaults = UserDefaults.standard
    let prefix = "ayu.plugin.runtime.reactions_total."
    guard defaults.object(forKey: prefix + "enabled") as? Bool ?? true else { return nil }
    if defaults.bool(forKey: prefix + "only_channels") {
        guard let channel = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = channel.info else { return nil }
    }
    guard let merged = ayuVisibleMessageReactions(message: message._asMessage(), accountPeerId: accountId), !merged.isTags else { return nil }
    let skipPaid = defaults.bool(forKey: prefix + "skip_paid")
    let total = merged.reactions.reduce(0) { sum, reaction in
        return skipPaid && reaction.value == .stars ? sum : sum + Int(reaction.count)
    }
    guard total >= max(1, defaults.integer(forKey: prefix + "min_count")) else { return nil }
    let style = min(2, max(0, defaults.integer(forKey: prefix + "style")))
    let count = defaults.bool(forKey: prefix + "compact") ? compactNumericCountString(total, decimalSeparator: dateTimeFormat.decimalSeparator) : String(total)
    return ["♥", "Σ", ""][style] + count
}

// MARK: AyuGram: exteraGram's "Show Forward Count"
// The count rides inside the date text as "<marker><count><terminator>", so none of the callers has to pass it along.
// ChatMessageDateAndStatusNode takes it out again and puts it right after the view count; anything else that shows
// the date text as is (the header used when bubbles are off) shows it in front of the time.
private let ayuForwardsCountMarker = "↪\u{FE0E}"
private let ayuForwardsCountTerminator = "\u{00A0}"

private func ayuForwardsCountPrefix(message: EngineMessage, dateTimeFormat: PresentationDateTimeFormat) -> String? {
    guard ExteraSettings.shared.showForwardsCount else {
        return nil
    }
    let namespace = message.id.namespace
    if Namespaces.Message.allScheduled.contains(namespace) || Namespaces.Message.allQuickReply.contains(namespace) || Namespaces.Message.allWelcomeMessages.contains(namespace) {
        return nil
    }
    var hasViewCount = false
    var forwardCount = 0
    for attribute in message.attributes {
        if attribute is ViewCountMessageAttribute {
            hasViewCount = true
        } else if let attribute = attribute as? ForwardCountMessageAttribute {
            forwardCount = attribute.count
        }
    }
    guard hasViewCount, forwardCount > 0 else {
        return nil
    }
    // Same formatting as the view count, so "Disable Number Rounding" applies to both.
    return ayuForwardsCountMarker + compactNumericCountString(forwardCount, decimalSeparator: dateTimeFormat.decimalSeparator) + ayuForwardsCountTerminator
}

/// Removes the forwards count that `stringForMessageTimestampStatus` put into `dateText` and returns it ("↪12"), if there is one.
func ayuExtractForwardsCount(from dateText: inout String) -> String? {
    guard let markerRange = dateText.range(of: ayuForwardsCountMarker), let terminatorRange = dateText.range(of: ayuForwardsCountTerminator, range: markerRange.upperBound ..< dateText.endIndex) else {
        return nil
    }
    let result = String(dateText[markerRange.lowerBound ..< terminatorRange.lowerBound])
    dateText.removeSubrange(markerRange.lowerBound ..< terminatorRange.upperBound)
    return result
}
