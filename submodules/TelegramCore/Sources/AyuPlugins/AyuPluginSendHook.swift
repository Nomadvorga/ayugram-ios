import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

#if targetEnvironment(simulator)
public func ayuPluginProbeText(_ text: String) -> (PeerId, EnqueueMessage, AyuPluginHookedOutgoingMessage) {
    let peer = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(123))
    let original = EnqueueMessage.message(text: text, attributes: [], inlineStickers: [:], mediaReference: nil,
        threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: 42, bubbleUpEmojiOrStickersets: [])
    let described = AyuPluginHookedOutgoingMessage(dialogId: 123, text: text, isMedia: false, entities: [], replyTo: nil,
        replyToTop: nil, replyToMessageId: nil, path: nil, document: nil, photo: nil, silent: false, scheduleTime: 0,
        scheduleRepeatPeriod: 0, disablesLinkPreview: false, invertsMedia: false, effectId: 0, hasSpoiler: false, isComplete: true)
    return (peer, original, described)
}

public func ayuPluginProbeEntityRemapping() -> Bool {
    let link = MessageTextEntityType.TextUrl(url: "https://example.org/test")
    func moved(_ old: String, _ new: String, _ range: Range<Int>) -> [MessageTextEntity] {
        ayuPluginRemappedEntities([MessageTextEntity(range: range, type: link)], from: old, to: new)
    }
    let bold = MessageTextEntity(range: 0..<4, type: .Bold)
    return moved("Link", "Other", 0..<4).isEmpty
        && moved("Link", "👋Link", 0..<4).map(\.range) == [2..<6]
        && moved("Link", "Link👋", 0..<4).map(\.range) == [0..<4]
        && moved("a Link b", "👋 Link c", 2..<6).map(\.range) == [3..<7]
        && moved("a Link b", "x Link Link y", 2..<6).isEmpty
        && moved("a Link b", "a Lank b Link", 2..<6).isEmpty
        && moved("a Link b", "Link a Lank b", 2..<6).isEmpty
        && moved("a Link b", "a L👋ink b Link", 2..<6).isEmpty
        && ayuPluginRemappedEntities([bold], from: "Link", to: "Other").map(\.range) == [0..<5]
}
#endif

/// An outgoing message as the plugin send hook sees it, before it is queued. Built from an
/// `EnqueueMessage` by `ayuPluginDescribeOutgoingMessages` and written back by
/// `ayuPluginApplySendHook`.
public struct AyuPluginHookedOutgoingMessage: Equatable {
    public struct Reference: Equatable {
        public var dialogId: Int64
        public var messageId: Int32
        /// The boxed `Message`.
        public var message: Data
    }

    /// Android's dialog id of the chat the message goes to.
    public var dialogId: Int64
    /// The text of a text message, or the caption when `isMedia`.
    public var text: String
    public var isMedia: Bool
    /// Boxed `MessageEntity` values with UTF-16 offsets into `text`.
    public var entities: [Data]
    /// The replied message and the thread's top message, when they are stored and can be
    /// rebuilt as TL.
    public var replyTo: Reference?
    public var replyToTop: Reference?
    /// The id of the replied message, also when it could not be described.
    public var replyToMessageId: Int32?
    /// The file being sent when the media is a local file reference.
    public var path: String?
    /// The media when it already is a document or a photo of the server.
    public var document: Data?
    public var photo: Data?
    public var silent: Bool
    public var scheduleTime: Int32
    public var scheduleRepeatPeriod: Int32
    public var disablesLinkPreview: Bool
    public var invertsMedia: Bool
    public var effectId: Int64
    public var hasSpoiler: Bool
    /// True when the fields above are all there is to the message, so that sending them as a new
    /// message loses nothing: what lets a plugin send its hook's object again.
    public var isComplete: Bool = false
    /// The loaded link preview of a text message: the boxed `WebPage` (without its instant-view page and
    /// page attributes, which are not rebuilt), and the boxed `messageMediaWebPage` around it whose flags
    /// are the preview options of the composer. A hook reads both and may change the size flags of the
    /// second, or clear it to leave the size to the server.
    public var webPage: Data? = nil
    public var mediaWebPage: Data? = nil

    /// The part of the replied message a reply quotes, as the reply input carries it to the server.
    public struct Quote: Equatable {
        public var text: String
        /// Where `text` starts in the replied message, in UTF-16 units; nil when the composer did not record it.
        public var offset: Int32?
        /// Boxed `MessageEntity` values with UTF-16 offsets into `text`.
        public var entities: [Data]

        public init(text: String, offset: Int32?, entities: [Data]) {
            self.text = text
            self.offset = offset
            self.entities = entities
        }
    }

    /// The quote of a reply whose message `replyTo` describes. A hook may replace it, set one where the
    /// reply has none, or clear it. A quote of a rich message, and the to-do item or poll option a reply
    /// names instead of a text, are not described and cannot be replaced.
    public var replyQuote: Quote? = nil
}

/// The preview options a `messageMediaWebPage` carries in its flags.
private struct AyuPluginLinkPreviewOptions: Equatable {
    var forceLargeMedia: Bool?
    var isManuallyAdded: Bool
    var isSafe: Bool

    var flags: Int32 {
        var flags: Int32 = 0
        if let large = self.forceLargeMedia { flags |= large ? (1 << 0) : (1 << 1) }
        if self.isManuallyAdded { flags |= 1 << 3 }
        if self.isSafe { flags |= 1 << 4 }
        return flags
    }

    /// The options of a boxed `messageMediaWebPage` for the page `id` at `url`; nil for anything else,
    /// and for a page forced both large and small.
    init?(boxed: Data, id: Int64, url: String) {
        guard case let .messageMediaWebPage(media)? = Api.parse(Buffer(data: boxed)) as? Api.MessageMedia,
              case let .webPage(page) = media.webpage, page.id == id, page.url == url else {
            return nil
        }
        let large = media.flags & (1 << 0) != 0, small = media.flags & (1 << 1) != 0
        guard !(large && small) else {
            return nil
        }
        self.forceLargeMedia = large ? true : small ? false : nil
        self.isManuallyAdded = media.flags & (1 << 3) != 0
        self.isSafe = media.flags & (1 << 4) != 0
    }

    init(_ attribute: WebpagePreviewMessageAttribute?) {
        self.forceLargeMedia = attribute?.forceLargeMedia
        self.isManuallyAdded = attribute?.isManuallyAdded ?? false
        self.isSafe = attribute?.isSafe ?? false
    }
}

/// A loaded link preview as the server's `webPage`. The instant-view page and the page attributes
/// (theme, story, sticker set) are left out; a photo or document that is not the server's is too.
private func ayuPluginTLWebPage(_ webpage: TelegramMediaWebpage) -> Api.WebPage? {
    guard case let .Loaded(content) = webpage.content else {
        return nil
    }
    let photo = content.image.flatMap(ayuPluginTLPhoto)
    let document = content.file.flatMap(ayuPluginTLDocument)
    let embed = content.embedUrl != nil && content.embedType != nil
    let duration = content.duration.flatMap { Int32(exactly: $0) }
    var flags: Int32 = 0
    if content.type != nil { flags |= 1 << 0 }
    if content.websiteName != nil { flags |= 1 << 1 }
    if content.title != nil { flags |= 1 << 2 }
    if content.text != nil { flags |= 1 << 3 }
    if photo != nil { flags |= 1 << 4 }
    if embed { flags |= 1 << 5 }
    if content.embedSize != nil { flags |= 1 << 6 }
    if duration != nil { flags |= 1 << 7 }
    if content.author != nil { flags |= 1 << 8 }
    if document != nil { flags |= 1 << 9 }
    if content.isMediaLargeByDefault == true { flags |= 1 << 13 }
    if content.imageIsVideoCover && photo != nil { flags |= 1 << 14 }
    return .webPage(.init(flags: flags, id: webpage.webpageId.id, url: content.url, displayUrl: content.displayUrl, hash: content.hash,
                          type: content.type, siteName: content.websiteName, title: content.title, description: content.text, photo: photo,
                          embedUrl: embed ? content.embedUrl : nil, embedType: embed ? content.embedType : nil,
                          embedWidth: content.embedSize?.width, embedHeight: content.embedSize?.height, duration: duration,
                          author: content.author, document: document, cachedPage: nil, attributes: nil))
}

/// The fields `ayuPluginApplySendHook` writes back, by their `SendMessageParams` names.
public let ayuPluginSendHookMutableFields: Set<String> = [
    "message", "caption", "entities", "replyToMsg", "notify", "scheduleDate", "scheduleRepeatPeriod", "searchLinks",
    "invert_media", "effect_id", "hasMediaSpoilers", "mediaWebPage", "replyQuote", "path",
]

/// `file`, a document sent from a local file, with the file at `path` in place of its own: what a hook
/// that processed the file (stripped its metadata, re-encoded it) asks for. Name, type, attributes and
/// thumbnails stay. Nil when `path` is not a readable, nonempty regular file.
private func ayuPluginFileReplacingLocalFile(_ file: TelegramMediaFile, path: String) -> TelegramMediaFile? {
    var isDirectory: ObjCBool = false
    guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
          FileManager.default.isReadableFile(atPath: path),
          let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.int64Value > 0 else {
        return nil
    }
    var randomId: Int64 = 0
    arc4random_buf(&randomId, 8)
    // The plugin's copy is the plugin's to keep or delete: it is not removed after the upload.
    let resource = LocalFileReferenceMediaResource(localFilePath: path, randomId: randomId, isUniquelyReferencedTemporaryFile: false, size: size.int64Value)
    return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: randomId), partialReference: nil, resource: resource, previewRepresentations: file.previewRepresentations, videoThumbnails: file.videoThumbnails, immediateThumbnailData: file.immediateThumbnailData, mimeType: file.mimeType, size: size.int64Value, attributes: file.attributes, alternativeRepresentations: file.alternativeRepresentations)
}

/// True when the hooks put another file in place of the one `described` sends. Such a message is queued with
/// that file or not at all: when `ayuPluginApplySendHook` answers nil for it, the caller drops the message
/// instead of sending the original file.
public func ayuPluginSendHookReplacesFile(described: AyuPluginHookedOutgoingMessage, result: AyuPluginHookedOutgoingMessage) -> Bool {
    return result.path != described.path
}

private func ayuPluginReference(transaction: Transaction, id: MessageId) -> AyuPluginHookedOutgoingMessage.Reference? {
    guard id.namespace == Namespaces.Message.Cloud, let dialogId = ayuPluginDialogId(peerId: id.peerId), let message = transaction.getMessage(id), let value = try? ayuPluginTLMessage(message) else {
        return nil
    }
    return AyuPluginHookedOutgoingMessage.Reference(dialogId: dialogId, messageId: id.id, message: AyuPluginTL.serialize(value))
}

/// Describes the messages the chat screen is about to queue for `peerId`. An entry is nil for a
/// message the hook does not see: a forward, or a chat without an Android dialog id.
public func ayuPluginDescribeOutgoingMessages(account: Account, peerId: PeerId, messages: [EnqueueMessage]) -> Signal<[AyuPluginHookedOutgoingMessage?], NoError> {
    guard let dialogId = ayuPluginDialogId(peerId: peerId) else {
        return .single(messages.map { _ in nil })
    }
    return account.postbox.transaction { transaction -> [AyuPluginHookedOutgoingMessage?] in
        return messages.map { message -> AyuPluginHookedOutgoingMessage? in
            guard case let .message(text, attributes, inlineStickers, mediaReference, threadId, replyToMessageId, replyToStoryId, localGroupingKey, _, _) = message else {
                return nil
            }
            // A link preview rides as the message's media; the message is still a text message.
            let isLinkPreview = mediaReference?.media is TelegramMediaWebpage
            var isComplete = (mediaReference == nil || isLinkPreview) && inlineStickers.isEmpty && replyToStoryId == nil && localGroupingKey == nil
            var result = AyuPluginHookedOutgoingMessage(dialogId: dialogId, text: text, isMedia: mediaReference != nil && !isLinkPreview, entities: [], replyTo: nil, replyToTop: nil, replyToMessageId: nil, path: nil, document: nil, photo: nil, silent: false, scheduleTime: 0, scheduleRepeatPeriod: 0, disablesLinkPreview: false, invertsMedia: false, effectId: 0, hasSpoiler: false)
            for attribute in attributes {
                if let attribute = attribute as? TextEntitiesMessageAttribute {
                    var peers = SimpleDictionary<PeerId, Peer>()
                    for peerId in attribute.associatedPeerIds {
                        if let peer = transaction.getPeer(peerId) {
                            peers[peerId] = peer
                        }
                    }
                    result.entities = apiEntitiesFromMessageTextEntities(attribute.entities, associatedPeers: peers).map { AyuPluginTL.serialize($0) }
                } else if let attribute = attribute as? NotificationInfoMessageAttribute {
                    result.silent = attribute.flags.contains(.muted)
                    if !attribute.flags.subtracting(.muted).isEmpty { isComplete = false }
                } else if let attribute = attribute as? OutgoingScheduleInfoMessageAttribute {
                    result.scheduleTime = attribute.scheduleTime
                    result.scheduleRepeatPeriod = attribute.repeatPeriod ?? 0
                } else if let attribute = attribute as? OutgoingContentInfoMessageAttribute {
                    result.disablesLinkPreview = attribute.flags.contains(.disableLinkPreviews)
                    if !attribute.flags.subtracting(.disableLinkPreviews).isEmpty { isComplete = false }
                } else if attribute is InvertMediaMessageAttribute {
                    result.invertsMedia = true
                } else if let attribute = attribute as? EffectMessageAttribute {
                    result.effectId = attribute.id
                } else if attribute is MediaSpoilerMessageAttribute {
                    result.hasSpoiler = true
                } else if let attribute = attribute as? WebpagePreviewMessageAttribute {
                    // The server builds the default preview of a re-sent text by itself; a chosen size or link it cannot know.
                    if attribute.forceLargeMedia != nil || attribute.isManuallyAdded { isComplete = false }
                    if attribute.leadingPreview && !attributes.contains(where: { $0 is InvertMediaMessageAttribute }) { isComplete = false }
                } else {
                    isComplete = false
                }
            }
            if let reply = replyToMessageId {
                if reply.quote != nil || reply.innerSubject != nil { isComplete = false }
            }
            if let replyId = replyToMessageId?.messageId, replyId.namespace == Namespaces.Message.Cloud {
                result.replyToMessageId = replyId.id
                result.replyTo = ayuPluginReference(transaction: transaction, id: replyId)
            }
            if let quote = replyToMessageId?.quote, quote.richText == nil, replyToMessageId?.innerSubject == nil, result.replyTo != nil, !quote.text.isEmpty {
                let entities = apiEntitiesFromMessageTextEntities(quote.entities, associatedPeers: SimpleDictionary()).map { AyuPluginTL.serialize($0) }
                result.replyQuote = AyuPluginHookedOutgoingMessage.Quote(text: quote.text, offset: quote.offset.flatMap { Int32(exactly: $0) }, entities: entities)
            }
            // A reply or a thread the hook cannot be shown would be dropped by a new message.
            if replyToMessageId != nil && result.replyTo == nil { isComplete = false }
            if let threadId, let topId = Int32(exactly: threadId), topId > 0, peerId.namespace == Namespaces.Peer.CloudChannel {
                result.replyToTop = ayuPluginReference(transaction: transaction, id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: topId))
            }
            if let media = mediaReference?.media {
                if let file = media as? TelegramMediaFile {
                    if let resource = file.resource as? LocalFileReferenceMediaResource {
                        result.path = resource.localFilePath
                    } else if let document = ayuPluginTLDocument(file) {
                        result.document = AyuPluginTL.serialize(document)
                    }
                } else if let image = media as? TelegramMediaImage, let photo = ayuPluginTLPhoto(image) {
                    result.photo = AyuPluginTL.serialize(photo)
                } else if let webpage = media as? TelegramMediaWebpage, let page = ayuPluginTLWebPage(webpage) {
                    // Android hands the hook the composer's loaded preview both bare and wrapped with its options.
                    let options = AyuPluginLinkPreviewOptions(attributes.first(where: { $0 is WebpagePreviewMessageAttribute }) as? WebpagePreviewMessageAttribute)
                    result.webPage = AyuPluginTL.serialize(page)
                    result.mediaWebPage = AyuPluginTL.serialize(Api.MessageMedia.messageMediaWebPage(.init(flags: options.flags, webpage: page)))
                }
            }
            result.isComplete = isComplete && (threadId == nil || result.replyToTop != nil)
            return result
        }
    }
}

/// Moves entity ranges across one replaced UTF-16 span, the span between the common prefix and
/// the common suffix of the two texts: what a text-only hook leaves the app to do.
private func ayuPluginRemappedEntities(_ entities: [MessageTextEntity], from old: String, to new: String) -> [MessageTextEntity] {
    let a = old as NSString
    let b = new as NSString
    let maximum = min(a.length, b.length)
    var prefix = 0
    while prefix < maximum && a.character(at: prefix) == b.character(at: prefix) {
        prefix += 1
    }
    // Two different emoji may share just the first or last UTF-16 unit.
    if prefix < maximum, (0xdc00 ... 0xdfff).contains(a.character(at: prefix)) {
        prefix -= 1
    }
    var suffix = 0
    while suffix < maximum - prefix && a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) {
        suffix += 1
    }
    if suffix > 0, (0xdc00 ... 0xdfff).contains(a.character(at: a.length - suffix)) {
        suffix -= 1
    }
    let oldEnd = a.length - suffix
    let delta = b.length - a.length
    func isBoundary(_ offset: Int) -> Bool {
        offset >= 0 && offset <= a.length && (offset == a.length || !(0xdc00 ... 0xdfff).contains(a.character(at: offset)))
    }
    func uniqueRange(_ label: String, in text: NSString) -> NSRange? {
        let first = text.range(of: label, options: .literal)
        guard first.location != NSNotFound, first == text.range(of: label, options: [.literal, .backwards]) else { return nil }
        return first
    }
    return entities.compactMap { entity -> MessageTextEntity? in
        let start = entity.range.lowerBound
        let end = entity.range.upperBound
        guard start < end, isBoundary(start), isBoundary(end) else { return nil }
        if end <= prefix { return entity }
        if start >= oldEnd { return MessageTextEntity(range: (start + delta)..<(end + delta), type: entity.type) }
        // Edits on both sides can leave a label intact. Match exact UTF-16 text only.
        let original = NSRange(location: start, length: end - start)
        let label = a.substring(with: original)
        // Any part of the label in the unchanged prefix or suffix anchors its position.
        if let match = uniqueRange(label, in: b), start >= prefix || match.location == start,
           end <= oldEnd || match.location == start + delta, uniqueRange(label, in: a) == original {
            return MessageTextEntity(range: match.location..<NSMaxRange(match), type: entity.type)
        }
        // Only formatting that covered the whole edit can follow a replacement.
        guard start <= prefix, end >= oldEnd, end + delta > start else { return nil }
        switch entity.type {
        case .Bold, .Italic, .Underline, .Strikethrough, .Spoiler, .Code, .Pre, .BlockQuote:
            return MessageTextEntity(range: start..<(end + delta), type: entity.type)
        default:
            return nil
        }
    }
}

/// The message to queue for `peerId` after the hooks ran: `original` with every field in which `result`
/// differs from `described` (what `ayuPluginDescribeOutgoingMessages` returned for it) written
/// back. With `remapEntities` the text was changed by a hook that returns text only, and the
/// existing entities are moved instead of replaced.
///
/// Returns nil when the result cannot be applied (entities that are not `MessageEntity` values of
/// the layer, or that lie outside the text); the caller then sends `original`.
public func ayuPluginApplySendHook(peerId: PeerId, original: EnqueueMessage, described: AyuPluginHookedOutgoingMessage, result: AyuPluginHookedOutgoingMessage, remapEntities: Bool) -> EnqueueMessage? {
    guard case let .message(text, originalAttributes, inlineStickers, mediaReference, threadId, replyToMessageId, replyToStoryId, localGroupingKey, correlationId, bubbleUpEmojiOrStickersets) = original else {
        return original
    }
    let textChanged = !result.text.utf8.elementsEqual(text.utf8)
    if !textChanged && result == described {
        return original
    }
    var attributes = originalAttributes
    func replace<T: MessageAttribute>(_ type: T.Type, with attribute: T?) {
        attributes.removeAll(where: { $0 is T })
        if let attribute {
            attributes.append(attribute)
        }
    }
    func moveEntities() {
        if let current = attributes.first(where: { $0 is TextEntitiesMessageAttribute }) as? TextEntitiesMessageAttribute {
            let entities = ayuPluginRemappedEntities(current.entities, from: text, to: result.text)
            replace(TextEntitiesMessageAttribute.self, with: entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: entities))
        }
    }
    if remapEntities && textChanged {
        moveEntities()
    } else if result.entities != described.entities {
        // The plugin's entities belong to the text it returned.
        guard let entities = try? ayuPluginMessageEntities(result.entities, text: result.text) else {
            return nil
        }
        replace(TextEntitiesMessageAttribute.self, with: entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: entities))
    } else if textChanged, (try? ayuPluginMessageEntities(result.entities, text: result.text)) == nil {
        // The hook returned the entities it was given with a text they no longer fit. They are
        // kept as given while they fit; here they are moved instead of sending ranges past the text.
        moveEntities()
    }
    if result.silent != described.silent {
        var flags = (attributes.first(where: { $0 is NotificationInfoMessageAttribute }) as? NotificationInfoMessageAttribute)?.flags ?? []
        if result.silent {
            flags.insert(.muted)
        } else {
            flags.remove(.muted)
        }
        replace(NotificationInfoMessageAttribute.self, with: flags.isEmpty ? nil : NotificationInfoMessageAttribute(flags: flags))
    }
    if result.scheduleTime != described.scheduleTime || result.scheduleRepeatPeriod != described.scheduleRepeatPeriod {
        replace(OutgoingScheduleInfoMessageAttribute.self, with: result.scheduleTime > 0 ? OutgoingScheduleInfoMessageAttribute(scheduleTime: result.scheduleTime, repeatPeriod: result.scheduleRepeatPeriod > 0 ? result.scheduleRepeatPeriod : nil) : nil)
    }
    if result.disablesLinkPreview != described.disablesLinkPreview {
        var flags = (attributes.first(where: { $0 is OutgoingContentInfoMessageAttribute }) as? OutgoingContentInfoMessageAttribute)?.flags ?? []
        if result.disablesLinkPreview {
            flags.insert(.disableLinkPreviews)
        } else {
            flags.remove(.disableLinkPreviews)
        }
        replace(OutgoingContentInfoMessageAttribute.self, with: flags.isEmpty ? nil : OutgoingContentInfoMessageAttribute(flags: flags))
    }
    if result.invertsMedia != described.invertsMedia {
        replace(InvertMediaMessageAttribute.self, with: result.invertsMedia ? InvertMediaMessageAttribute() : nil)
    }
    if result.effectId != described.effectId {
        replace(EffectMessageAttribute.self, with: result.effectId != 0 ? EffectMessageAttribute(id: result.effectId) : nil)
    }
    if result.hasSpoiler != described.hasSpoiler {
        replace(MediaSpoilerMessageAttribute.self, with: result.hasSpoiler ? MediaSpoilerMessageAttribute() : nil)
    }
    if result.webPage != described.webPage {
        // The preview is the page the composer loaded; a hook cannot swap it.
        return nil
    }
    if result.mediaWebPage != described.mediaWebPage {
        guard let webpage = mediaReference?.media as? TelegramMediaWebpage, case let .Loaded(content) = webpage.content else {
            return nil
        }
        let current = attributes.first(where: { $0 is WebpagePreviewMessageAttribute }) as? WebpagePreviewMessageAttribute
        var options = AyuPluginLinkPreviewOptions(current)
        if let boxed = result.mediaWebPage {
            // Another size for the same page; the other options are the composer's.
            guard let chosen = AyuPluginLinkPreviewOptions(boxed: boxed, id: webpage.webpageId.id, url: content.url),
                  chosen.isManuallyAdded == options.isManuallyAdded, chosen.isSafe == options.isSafe else {
                return nil
            }
            options = chosen
        } else {
            // No wrapped preview: the page is still sent, and the server chooses its size.
            options.forceLargeMedia = nil
        }
        if options != AyuPluginLinkPreviewOptions(current) {
            replace(WebpagePreviewMessageAttribute.self, with: WebpagePreviewMessageAttribute(leadingPreview: current?.leadingPreview ?? false, forceLargeMedia: options.forceLargeMedia, isManuallyAdded: options.isManuallyAdded, isSafe: options.isSafe))
        }
    }
    var media = mediaReference
    if result.path != described.path {
        // Only a document sent from a local file has a file to replace (Android uploads what `path` names).
        guard let path = result.path, described.path != nil, let file = mediaReference?.media as? TelegramMediaFile,
              file.resource is LocalFileReferenceMediaResource, let replaced = ayuPluginFileReplacingLocalFile(file, path: path) else {
            return nil
        }
        media = .standalone(media: replaced)
    }
    var replySubject = replyToMessageId
    if result.replyToMessageId != described.replyToMessageId {
        if let id = result.replyToMessageId {
            guard id > 0 else {
                return nil
            }
            // A hook names a message of the chat the message goes to.
            replySubject = EngineMessageReplySubject(messageId: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id), quote: nil, innerSubject: nil)
        } else {
            replySubject = nil
        }
    }
    if result.replyQuote != described.replyQuote {
        // A quote is a part of the replied message; a reply that names a to-do item, a poll option or a
        // part of a rich message keeps what it names.
        guard var subject = replySubject, subject.innerSubject == nil, subject.quote?.richText == nil else {
            return nil
        }
        if let quote = result.replyQuote {
            guard !quote.text.isEmpty, let entities = try? ayuPluginMessageEntities(quote.entities, text: quote.text) else {
                return nil
            }
            subject.quote = EngineMessageReplyQuote(text: quote.text, offset: quote.offset.map { Int($0) }, entities: entities, media: nil)
        } else {
            subject.quote = nil
        }
        replySubject = subject
    }
    return .message(text: result.text, attributes: attributes, inlineStickers: inlineStickers, mediaReference: media, threadId: threadId, replyToMessageId: replySubject, replyToStoryId: replyToStoryId, localGroupingKey: localGroupingKey, correlationId: correlationId, bubbleUpEmojiOrStickersets: bubbleUpEmojiOrStickersets)
}
