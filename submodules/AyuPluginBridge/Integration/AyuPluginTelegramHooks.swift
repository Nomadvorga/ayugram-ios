import Foundation

/// Hook registration and the hook chains of `Python/protocol-telegram.md`.
/// The backend calls the `intercept…` methods for objects whose constructor
/// `hookFilter` lists; each plugin is asked in descending priority (ties in
/// ascending plugin id), at most once per event, and has
/// `Limits.hookAnswerTimeout` (`sendHookAnswerTimeout` for an outgoing
/// message) to answer before the chain continues as if it had returned
/// strategy 0. Completions run on the bridge's queue, or on the caller's
/// thread when no plugin is interested.
extension AyuPluginTelegramBridge {
    struct Participant: Sendable {
        let owner: String
        /// Nil for a three-field `hooks.register` send hook owned by the application bridge.
        let epoch: UUID?
        let priority: Int32
        let callbackID: String
        /// Recheck the original selection under the lock when this participant's turn arrives.
        let subscribed: @Sendable (Owner) -> Bool
    }

    enum Step<State: Sendable>: Sendable {
        case next(State)
        case final(State)
        case cancel
    }

    struct SendState: Sendable {
        var message: AyuPluginTelegramHookedMessage
        var remapEntities = false
    }

    // MARK: Registration

    private func hookEpoch(for owner: String) -> UUID {
        self.lock.lock(); defer { self.lock.unlock() }
        if let state = self.owners[owner] { return state.epoch }
        let state = Owner()
        self.owners[owner] = state
        return state.epoch
    }

    func prepareHookSet(owner: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        try Self.closed(arguments, required: ["requests", "updates", "containers", "on_request", "on_response", "on_update", "on_updates"])
        let total = ["requests", "updates", "containers"].reduce(0) { $0 + (arguments[$1]?.array?.count ?? 0) }
        guard total <= self.limits.hookConstructors else { throw AyuBridgeFailure("resource_limit", "Too many hook constructors") }
        let set = HookSet(
            requests: try Self.constructors(arguments["requests"], "requests"),
            updates: try Self.constructors(arguments["updates"], "updates"),
            containers: try Self.constructors(arguments["containers"], "containers"),
            onRequest: try Self.callback(arguments["on_request"], context: context).id,
            onResponse: try Self.callback(arguments["on_response"], context: context).id,
            onUpdate: try Self.callback(arguments["on_update"], context: context).id,
            onUpdates: try Self.callback(arguments["on_updates"], context: context).id)
        let epoch = self.hookEpoch(for: owner)
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            self.lock.lock()
            guard self.owners[owner]?.epoch == epoch else { self.lock.unlock(); return }
            // One assignment replaces the whole set; three empty lists clear it.
            self.owners[owner]?.hooks = total == 0 ? nil : set
            let (filter, backend) = self.refreshFilterLocked()
            self.lock.unlock()
            if let filter { backend?.hookFilterDidChange(filter) }
        })
    }

    private static func constructors(_ value: AyuBridgeValue?, _ what: String) throws -> [UInt32: Int32] {
        guard let items = value?.array else { throw Self.invalid(what + " must be a list") }
        var result: [UInt32: Int32] = [:]
        var previous: Int64 = -1
        for item in items {
            guard let pair = item.array, pair.count == 2, let constructor = pair[0].integer, constructor > previous,
                  constructor <= Int64(UInt32.max), let priority = pair[1].integer, Self.int32Range.contains(priority) else {
                throw Self.invalid(what + " must hold [constructor, priority] pairs sorted by constructor without duplicates")
            }
            previous = constructor
            result[UInt32(constructor)] = Int32(priority)
        }
        return result
    }

    func prepareSendHook(owner: String, arguments: [String: AyuBridgeValue], context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        try Self.closed(arguments, required: ["priority", "callback"])
        let priority = Int32(try Self.integer(arguments["priority"], Self.int32Range, "priority"))
        let callbackID = try Self.callback(arguments["callback"], context: context).id
        let token = UUID().uuidString
        self.lock.lock()
        var state = self.owners[owner] ?? Owner()
        guard state.sendHooks.count < self.limits.sendHooksPerGeneration else {
            self.lock.unlock()
            throw AyuBridgeFailure("resource_limit", "Send hook quota exceeded")
        }
        self.sendHookOrder &+= 1
        state.sendHooks[token] = SendHook(priority: priority, callbackID: callbackID, order: self.sendHookOrder, committed: false)
        let epoch = state.epoch
        self.owners[owner] = state
        self.lock.unlock()
        return AyuBridgeProviderResult(.value(.string(token)), rollback: {
            self.removeSendHook(token: token, owner: owner, epoch: epoch)
        }, commit: { _ in
            // A detach between reservation and commit removed the owner entry.
            self.lock.lock()
            if self.owners[owner]?.epoch == epoch { self.owners[owner]?.sendHooks[token]?.committed = true }
            self.lock.unlock()
        })
    }

    /// `hooks.unregister {token}` for a token of `telegram.hooks.send_message`;
    /// nil when the token is not one, so the three-field hook's owner handles it.
    func prepareUnregister(pluginID: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult? {
        guard Set(arguments.keys) == ["token"], let token = arguments["token"]?.string else { return nil }
        self.lock.lock()
        let holder = self.owners.first(where: { $0.value.sendHooks[token] != nil })?.key
        self.lock.unlock()
        guard let holder else { return nil }
        guard holder == pluginID else { throw AyuBridgeFailure("invalid_handle", "Send hook token belongs to another plugin") }
        return AyuBridgeProviderResult(.value(.null), commit: { _ in self.removeSendHook(token: token, owner: pluginID, epoch: nil) })
    }

    private func removeSendHook(token: String, owner: String, epoch: UUID?) {
        self.lock.lock()
        if epoch == nil || self.owners[owner]?.epoch == epoch { self.owners[owner]?.sendHooks.removeValue(forKey: token) }
        self.lock.unlock()
    }

    /// `hooks.url_open`, `hooks.reaction_send` and `hooks.message_copy` `{priority, callback}`: the
    /// generation's one dispatcher for its hooks of that point; a second call replaces the first.
    func preparePointHook(_ point: WritableKeyPath<Owner, PointHook?>, owner: String, arguments: [String: AyuBridgeValue],
                          context: AyuBridgeAdapterContext) throws -> AyuBridgeProviderResult {
        try Self.closed(arguments, required: ["priority", "callback"])
        let callbackID = try Self.callback(arguments["callback"], context: context).id
        // A null priority retires this specific dispatcher after its last unhook.
        if arguments["priority"] == .null {
            return AyuBridgeProviderResult(.value(.null), commit: { _ in
                self.lock.lock(); defer { self.lock.unlock() }
                if self.owners[owner]?[keyPath: point]?.callbackID == callbackID {
                    self.owners[owner]?[keyPath: point] = nil
                }
            })
        }
        let hook = PointHook(priority: Int32(try Self.integer(arguments["priority"], Self.int32Range, "priority")), callbackID: callbackID)
        let epoch = self.hookEpoch(for: owner)
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            self.lock.lock(); defer { self.lock.unlock() }
            if self.owners[owner]?.epoch == epoch { self.owners[owner]?[keyPath: point] = hook }
        })
    }

    /// `hooks.override.* {enabled}`: whether this generation holds the override. The SDK sends
    /// it when the plugin's first hook on the point is added and when its last one is removed;
    /// the plugin's callback, which only sets a constant, is never called for it.
    func prepareOverride(_ point: AyuPluginStaticOverride, owner: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeProviderResult {
        try Self.closed(arguments, required: ["enabled"])
        let enabled = try Self.bool(arguments["enabled"], "enabled")
        let epoch = self.hookEpoch(for: owner)
        return AyuBridgeProviderResult(.value(.null), commit: { _ in
            self.lock.lock()
            guard self.owners[owner]?.epoch == epoch, self.owners[owner]?.overrides.contains(point) != enabled else {
                self.lock.unlock()
                return
            }
            if enabled { self.owners[owner]?.overrides.insert(point) } else { self.owners[owner]?.overrides.remove(point) }
            self.lock.unlock()
            if point == .unviewedDownloads { self.invalidateDownloadsOverride() }
        })
    }

    func invalidateDownloadsOverride() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("AyuPluginDownloadsOverrideChanged"), object: nil)
        }
    }

    /// Whether any plugin holds `point`. One lock and a scan of the loaded plugins; the app
    /// reads it where the user action the point stands for begins.
    public func hasOverride(_ point: AyuPluginStaticOverride) -> Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.owners.values.contains { $0.overrides.contains(point) }
    }

    /// Recomputes the union filter. Returns it only when it changed, with the
    /// backend to tell; the caller holds `lock` and notifies after unlocking.
    func refreshFilterLocked() -> (AyuPluginTelegramHookFilter?, AyuPluginTelegramBackend?) {
        var filter = AyuPluginTelegramHookFilter()
        for state in self.owners.values {
            guard let hooks = state.hooks else { continue }
            filter.requests.formUnion(hooks.requests.keys)
            filter.updates.formUnion(hooks.updates.keys)
            filter.containers.formUnion(hooks.containers.keys)
        }
        guard filter != self.publishedFilter else { return (nil, self.backend) }
        self.publishedFilter = filter
        return (filter, self.backend)
    }

    // MARK: Interception (called by the backend)

    public var hookFilter: AyuPluginTelegramHookFilter {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.publishedFilter
    }

    /// Whether any plugin hooks outgoing messages, through either operation.
    public var hasSendMessageHooks: Bool { !self.sendParticipants().isEmpty }

    /// Before an outgoing API request is serialized. `.cancel` completes the
    /// request for its sender with no response and no error. A replacement is
    /// never one of the functions `telegram.request` refuses; the backend must
    /// still check that it is a function of its layer.
    public func interceptRequest(account: Int64, function: Data, completion: @escaping @Sendable (AyuPluginTelegramHookDecision) -> Void) {
        let limit = self.limits.inboundTLBytes
        self.interceptObject(account: account, object: function, field: "request", completion: completion, select: { hooks, constructor in
            hooks.requests[constructor].map { ($0, hooks.onRequest) }
        }, accept: { data in
            data.count <= limit && AyuPluginTelegramRefusedFunctions.table[AyuPluginTelegramTL.constructor(of: data)] == nil
        })
    }

    /// For each listed update inside a processed container; `.cancel` drops the update.
    public func interceptUpdate(account: Int64, update: Data, completion: @escaping @Sendable (AyuPluginTelegramHookDecision) -> Void) {
        self.interceptObject(account: account, object: update, field: "update", completion: completion, select: { hooks, constructor in
            hooks.updates[constructor].map { ($0, hooks.onUpdate) }
        }, accept: { _ in true })
    }

    /// Before a listed container is processed; `.cancel` drops the container.
    public func interceptUpdates(account: Int64, container: Data, completion: @escaping @Sendable (AyuPluginTelegramHookDecision) -> Void) {
        self.interceptObject(account: account, object: container, field: "updates", completion: completion, select: { hooks, constructor in
            hooks.containers[constructor].map { ($0, hooks.onUpdates) }
        }, accept: { _ in true })
    }

    /// When the response of a hooked request arrives, before it is delivered.
    /// `constructor` is the id of the request that was sent. A plugin can
    /// replace the response and the error but cannot remove either.
    public func interceptResponse(account: Int64, constructor: UInt32, result: AyuPluginTelegramResponse,
                                  completion: @escaping @Sendable (AyuPluginTelegramResponse) -> Void) {
        let participants = self.participants { $0.hooks.flatMap { hooks in hooks.requests[constructor].map { ($0, hooks.onResponse) } } }
        guard result.response.map(AyuPluginTelegramTL.isBoxed) ?? true else { completion(result); return }
        let limits = self.limits
        self.runChain(participants, state: result, arguments: { current, _ in
            let error = current.error.map { AyuPluginTelegramTL.error(code: $0.code, text: $0.text) }
            let values: [AyuBridgeValue] = [.integer(account), .integer(Int64(constructor)),
                current.response.map(AyuPluginTelegramTL.encode) ?? .null, error.map(AyuPluginTelegramTL.encode) ?? .null]
            return Self.hookArguments(values, payload: (current.response?.count ?? 0) + (error?.count ?? 0), limits: limits)
        }, apply: { current, _, answer in
            guard let object = answer.object, Set(object.keys).isSubset(of: ["strategy", "response", "error"]),
                  let strategy = object["strategy"]?.integer, strategy == 2 || strategy == 3 else { return .next(current) }
            var next = current
            if let value = object["response"], value != .null,
               let data = try? AyuPluginTelegramTL.decode(value, limit: limits.inboundTLBytes, what: "response") {
                next.response = data
            }
            if let value = object["error"], value != .null,
               let data = try? AyuPluginTelegramTL.decode(value, limit: limits.inboundTLBytes, what: "error"),
               let error = AyuPluginTelegramTL.parseError(data) {
                next.error = error
            }
            return strategy == 3 ? .final(next) : .next(next)
        }, completion: { completion($0 ?? result) })
    }

    /// Before an outgoing message is enqueued (text and media, not forwards).
    /// Runs the typed hooks and the three-field `hooks.register` hooks as one
    /// priority-ordered chain; a plugin registered both ways is asked through
    /// the typed hook only. A plugin result that is invalid, or that changes a
    /// field outside the backend's `sendHookMutableFields`, changes nothing.
    ///
    /// A plugin has `Limits.sendHookAnswerTimeout` for its answer, long enough for the
    /// blocking request Android plugins make here; the message waits and is then sent as
    /// the plugin decided. A plugin that fails or runs out of time changes nothing and the
    /// message is sent: it is never lost to a slow hook. The messages of one chat complete
    /// in the order of these calls, so a later message whose hooks answer at once does not
    /// overtake an earlier one that is still with a plugin.
    public func interceptSendMessage(account: Int64, message: AyuPluginTelegramHookedMessage,
                                     completion: @escaping @Sendable (AyuPluginTelegramSendDecision) -> Void) {
        var initial = message
        initial.replyToMessageID = message.replyTo?.messageID
        initial.replyToTopMessageID = message.replyToTop?.messageID
        if initial.entities?.isEmpty == true { initial.entities = nil }
        let mutable = self.currentBackend()?.sendHookMutableFields ?? []
        let limits = self.limits
        let participants = self.sendParticipants()
        let lane = SendLane(account: account, peer: message.peer)
        self.lock.lock()
        let queued = self.sendLanes[lane]?.count ?? 0
        // Nothing to ask and nothing ahead: the caller's thread, as before. Past the bound a
        // message takes no place in the order rather than queue without limit.
        let ticket = (!participants.isEmpty || queued > 0) && queued < limits.pendingHookEvents ? SendTicket() : nil
        if let ticket { self.sendLanes[lane, default: []].append(ticket) }
        self.lock.unlock()
        let finish: @Sendable (AyuPluginTelegramSendDecision) -> Void = { decision in
            guard let ticket else { completion(decision); return }
            // Always from the bridge's queue, so that releases cannot pass each other.
            self.queue.async { self.releaseSend(ticket, lane: lane) { completion(decision) } }
        }
        self.runChain(participants, state: SendState(message: initial), timeout: limits.sendHookAnswerTimeout, arguments: { state, participant in
            if participant.epoch == nil {
                return AyuBridgeSendHookChain(message: state.message.message, caption: state.message.caption,
                                              peerID: state.message.peer, accountIndex: account).arguments
            }
            let payload = [state.message.replyTo?.message, state.message.replyToTop?.message, state.message.document, state.message.photo]
                .reduce((state.message.entities ?? []).reduce(0) { $0 + $1.count }) { $0 + ($1?.count ?? 0) }
            return Self.hookArguments([.integer(account), .object(Self.hookParameters(state.message))], payload: payload, limits: limits)
        }, apply: { state, participant, answer in
            participant.epoch == nil ? Self.legacySendStep(answer, state: state, account: account, mutable: mutable)
                : Self.typedSendStep(answer, state: state, mutable: mutable, limit: limits.inboundTLBytes)
        }, completion: { state in
            finish(state.map { .send($0.message, remapEntities: $0.remapEntities) } ?? .cancel)
        })
    }

    /// The hooks of `ticket` are done. Hands over, oldest first, every message of the chat
    /// that is done and has nothing unfinished before it. Runs on `queue`.
    private func releaseSend(_ ticket: SendTicket, lane: SendLane, _ release: @escaping @Sendable () -> Void) {
        self.lock.lock()
        ticket.release = release
        var tickets = self.sendLanes[lane] ?? []
        var ready: [@Sendable () -> Void] = []
        while let release = tickets.first?.release {
            ready.append(release)
            tickets.removeFirst()
        }
        self.sendLanes[lane] = tickets.isEmpty ? nil : tickets
        self.lock.unlock()
        for release in ready { release() }
    }

    /// Whether any plugin hooks the URLs the app opens.
    public var hasURLOpenHooks: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.owners.values.contains { $0.urlHook != nil }
    }

    /// Before the app opens a URL (`systemBrowser`: outside the app). Each
    /// hooking plugin is asked once; `completion` gets the URL to open, which a
    /// plugin may have replaced, or nil when one cancelled the opening.
    public func interceptOpenURL(_ url: String, systemBrowser: Bool, completion: @escaping @Sendable (String?) -> Void) {
        let participants = self.participants { $0.urlHook.map { ($0.priority, $0.callbackID) } }
        self.runChain(participants, state: url, arguments: { current, _ in
            // A URL too long to show a plugin passes it by unchanged.
            current.utf8.count <= Self.maximumURLBytes ? [.string(current), .bool(systemBrowser)] : nil
        }, apply: { current, _, answer in
            guard let fields = answer.object, Set(fields.keys) == ["url"], let value = fields["url"] else { return .next(current) }
            if value == .null { return .cancel }
            guard let next = value.string, !next.isEmpty, next.utf8.count <= Self.maximumURLBytes else { return .next(current) }
            return .next(next)
        }, completion: completion)
    }

    static let maximumURLBytes = 8192

    /// Whether any plugin hooks the calls the user starts. Cheap: the app checks it before it asks.
    public var hasCallStartHooks: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.owners.values.contains { $0.callHook != nil }
    }

    /// Before the app calls a user (`confirmed`: without asking first; `isEntry`: the tap that starts
    /// the call, false once the person confirmed it). Each hooking plugin is asked once, in priority
    /// order, and may rewrite `confirmed`; `completion` gets the flag to go on with, or nil when a
    /// plugin skipped the call. No answer or one of another shape changes nothing.
    public func interceptStartCall(account: Int64, userID: Int64, isVideo: Bool, confirmed: Bool, isEntry: Bool = true, completion: @escaping @Sendable (Bool?) -> Void) {
        self.runCallChain(confirmed: confirmed, arguments: { [.integer(account), .integer(userID), .bool(isVideo), .bool($0), .string(isEntry ? "entry" : "confirmed")] }, completion: completion)
    }

    /// Before the app joins or creates a chat's voice chat (`invite`: the hash of a link that is
    /// joined). Each hooking plugin is asked once, in priority order; `completion` gets false when
    /// one skipped it. No answer or one of another shape changes nothing.
    public func interceptStartGroupCall(account: Int64, chatID: Int64, start: AyuPluginTelegramGroupCallStart, invite: String?, completion: @escaping @Sendable (Bool) -> Void) {
        let invite: AyuBridgeValue = invite.flatMap { $0.utf8.count <= Self.maximumURLBytes ? .string($0) : nil } ?? .null
        self.runCallChain(confirmed: true, arguments: { _ in [.integer(account), .integer(chatID), .bool(false), .bool(true), .string(start.rawValue), invite] }, completion: { completion($0 != nil) })
    }

    private func runCallChain(confirmed: Bool, arguments: @escaping @Sendable (Bool) -> [AyuBridgeValue], completion: @escaping @Sendable (Bool?) -> Void) {
        let participants = self.participants { $0.callHook.map { ($0.priority, $0.callbackID) } }
        self.runChain(participants, state: confirmed, arguments: { current, _ in
            arguments(current)
        }, apply: { current, _, answer in
            guard let fields = answer.object, Set(fields.keys) == ["confirmed"], let value = fields["confirmed"] else { return .next(current) }
            if value == .null { return .cancel }
            return .next(value.bool ?? current)
        }, completion: completion)
    }

    /// Whether any plugin hooks the reactions the user sets. Cheap: the app checks it before it
    /// describes a reaction.
    public var hasReactionSendHooks: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.owners.values.contains { $0.reactionHook != nil }
    }

    /// Before the app applies a reaction the user set or removed. Each hooking plugin is asked
    /// once, in priority order, and may rewrite the `big` flag; `completion` gets the flag to
    /// send the reaction with. A plugin cannot stop the reaction, and an answer of any other
    /// shape changes nothing.
    public func interceptSendReaction(account: Int64, reaction: AyuPluginTelegramHookedReaction, completion: @escaping @Sendable (Bool) -> Void) {
        let participants = self.participants { $0.reactionHook.map { ($0.priority, $0.callbackID) } }
        let limits = self.limits
        guard AyuPluginTelegramTL.isBoxed(reaction.message), reaction.reactions.count <= Self.maximumReactions else {
            completion(reaction.isBig)
            return
        }
        self.runChain(participants, state: reaction.isBig, arguments: { big, _ in
            Self.hookArguments([.integer(account), AyuPluginTelegramTL.encode(reaction.message), .array(reaction.reactions.map(\.wire)),
                                reaction.added?.wire ?? .null, .bool(big), .bool(reaction.addToRecent)], payload: reaction.message.count, limits: limits)
        }, apply: { big, _, answer in
            guard let fields = answer.object, Set(fields.keys) == ["big"], let value = fields["big"]?.bool else { return .next(big) }
            return .next(value)
        }, completion: { completion($0 ?? reaction.isBig) })
    }

    /// More chosen reactions than any message holds; a longer list is not shown to plugins.
    static let maximumReactions = 64

    /// Whether any plugin hooks the text the chat screen copies. Cheap: the app checks it before
    /// it describes the message.
    public var hasMessageCopyHooks: Bool {
        self.lock.lock(); defer { self.lock.unlock() }
        return self.owners.values.contains { $0.copyHook != nil }
    }

    /// Before the app puts the text of one message on the clipboard. Each hooking plugin is
    /// asked once, in priority order, and may replace the text; `completion` gets the text to
    /// copy. No answer, an answer of another shape or a text above the limit changes nothing.
    public func interceptCopyMessage(account: Int64, message: Data, text: String, completion: @escaping @Sendable (String) -> Void) {
        let participants = self.participants { $0.copyHook.map { ($0.priority, $0.callbackID) } }
        let limits = self.limits
        guard AyuPluginTelegramTL.isBoxed(message) else { completion(text); return }
        self.runChain(participants, state: text, arguments: { current, _ in
            // A text too long to show a plugin passes it by unchanged.
            guard current.utf8.count <= Self.maximumCopiedTextBytes else { return nil }
            return Self.hookArguments([.integer(account), AyuPluginTelegramTL.encode(message), .string(current)],
                                      payload: message.count + current.utf8.count, limits: limits)
        }, apply: { current, _, answer in
            guard let fields = answer.object, Set(fields.keys) == ["text"], let next = fields["text"]?.string,
                  next.utf8.count <= Self.maximumCopiedTextBytes else { return .next(current) }
            return .next(next)
        }, completion: { completion($0 ?? text) })
    }

    static let maximumCopiedTextBytes = 65_536

    // MARK: Chains

    private func interceptObject(account: Int64, object: Data, field: String, completion: @escaping @Sendable (AyuPluginTelegramHookDecision) -> Void,
                                 select: @escaping @Sendable (HookSet, UInt32) -> (Int32, String)?, accept: @escaping @Sendable (Data) -> Bool) {
        guard AyuPluginTelegramTL.isBoxed(object) else { completion(.proceed(object)); return }
        let constructor = AyuPluginTelegramTL.constructor(of: object)
        let participants = self.participants { $0.hooks.flatMap { select($0, constructor) } }
        let limits = self.limits
        self.runChain(participants, state: object, arguments: { current, _ in
            var values: [AyuBridgeValue] = [.integer(account), AyuPluginTelegramTL.encode(current)]
            // Android fixes the event name before the chain, even if a plugin changes the TL class.
            if AyuPluginTelegramTL.constructor(of: current) != constructor {
                values.append(.integer(Int64(constructor)))
            }
            return Self.hookArguments(values, payload: current.count, limits: limits)
        }, apply: { current, _, answer in
            guard let fields = answer.object, Set(fields.keys).isSubset(of: ["strategy", field]), let strategy = fields["strategy"]?.integer else {
                return .next(current)
            }
            switch strategy {
            case 1: return .cancel
            case 2, 3:
                var next = current
                // A replacement of the wrong shape changes nothing, but MODIFY_FINAL still ends the chain.
                if let value = fields[field], value != .null,
                   let data = try? AyuPluginTelegramTL.decode(value, limit: limits.inboundTLBytes, what: field), accept(data) {
                    next = data
                }
                return strategy == 3 ? .final(next) : .next(next)
            default: return .next(current)
            }
        }, completion: { completion($0.map { .proceed($0) } ?? .cancel) })
    }

    /// Interested plugins of one TL hook stream, in calling order.
    private func participants(_ select: @escaping @Sendable (Owner) -> (Int32, String)?) -> [Participant] {
        self.lock.lock()
        let found: [Participant] = self.owners.compactMap { owner, state in
            guard let (priority, callbackID) = select(state) else { return nil }
            return Participant(owner: owner, epoch: state.epoch, priority: priority, callbackID: callbackID,
                               subscribed: { select($0)?.1 == callbackID })
        }
        self.lock.unlock()
        return Self.ordered(found)
    }

    private func sendParticipants() -> [Participant] {
        self.lock.lock()
        var found: [Participant] = self.owners.compactMap { owner, state in
            // One call per plugin per event: its highest-priority registration.
            let hooks = state.sendHooks.filter { $0.value.committed }
            guard let (token, hook) = hooks.max(by: {
                $0.value.priority == $1.value.priority ? $0.value.order > $1.value.order : $0.value.priority < $1.value.priority
            }) else { return nil }
            return Participant(owner: owner, epoch: state.epoch, priority: hook.priority, callbackID: hook.callbackID,
                               subscribed: { $0.sendHooks[token]?.committed == true })
        }
        let environment = self.environment
        self.lock.unlock()
        var seen = Set(found.map(\.owner))
        // The source lists hooks by descending priority, then registration order.
        for hook in environment?.legacySendHooks() ?? [] where seen.insert(hook.pluginID).inserted {
            found.append(Participant(owner: hook.pluginID, epoch: nil, priority: Int32(clamping: hook.priority),
                                     callbackID: hook.callbackID, subscribed: { _ in false }))
        }
        return Self.ordered(found)
    }

    private static func ordered(_ participants: [Participant]) -> [Participant] {
        participants.sorted { $0.priority == $1.priority ? $0.owner < $1.owner : $0.priority > $1.priority }
    }

    private static func hookArguments(_ values: [AyuBridgeValue], payload: Int, limits: Limits) -> [AyuBridgeValue]? {
        guard payload <= limits.outboundTLBytes, Self.fits(values, payload: payload, limit: limits.hookPayloadBytes) else { return nil }
        return values
    }

    private func runChain<State: Sendable>(_ participants: [Participant], state: State, timeout: TimeInterval? = nil,
                                           arguments: @escaping @Sendable (State, Participant) -> [AyuBridgeValue]?,
                                           apply: @escaping @Sendable (State, Participant, AyuBridgeValue) -> Step<State>,
                                           completion: @escaping @Sendable (State?) -> Void) {
        self.lock.lock()
        // Past the bound, events pass unchanged rather than queue without limit.
        guard !participants.isEmpty, self.activeChains < self.limits.pendingHookEvents else {
            self.lock.unlock()
            completion(state)
            return
        }
        self.activeChains += 1
        self.lock.unlock()
        let timeout = timeout ?? self.limits.hookAnswerTimeout
        self.queue.async {
            self.step(participants, 0, state, timeout, arguments, apply) { result in
                self.lock.lock(); self.activeChains -= 1; self.lock.unlock()
                completion(result)
            }
        }
    }

    private func step<State: Sendable>(_ participants: [Participant], _ index: Int, _ state: State, _ timeout: TimeInterval,
                                       _ arguments: @escaping @Sendable (State, Participant) -> [AyuBridgeValue]?,
                                       _ apply: @escaping @Sendable (State, Participant, AyuBridgeValue) -> Step<State>,
                                       _ finish: @escaping @Sendable (State?) -> Void) {
        guard index < participants.count else { finish(state); return }
        let participant = participants[index]
        // An object too large to show a plugin passes it by unchanged.
        guard let values = arguments(state, participant) else {
            self.step(participants, index + 1, state, timeout, arguments, apply, finish)
            return
        }
        self.ask(participant, values, timeout: timeout) { answer in
            guard let answer else {
                self.step(participants, index + 1, state, timeout, arguments, apply, finish)
                return
            }
            switch apply(state, participant, answer) {
            case let .next(next): self.step(participants, index + 1, next, timeout, arguments, apply, finish)
            case let .final(next): finish(next)
            case .cancel: finish(nil)
            }
        }
    }

    /// One bounded round trip. `completion` runs once on `queue` with the
    /// decoded answer, or nil after `timeout`, a failed callback or a detach.
    private func ask(_ participant: Participant, _ arguments: [AyuBridgeValue], timeout: TimeInterval,
                     completion: @escaping @Sendable (AyuBridgeValue?) -> Void) {
        let queue = self.queue
        let box = AnswerBox(owner: participant.owner) { value in queue.async { completion(value) } }
        let registered = participant.epoch != nil || (self.currentEnvironment()?.legacySendHooks() ?? []).contains {
            $0.pluginID == participant.owner && $0.callbackID == participant.callbackID
        }
        let key = UUID()
        self.lock.lock()
        let live = participant.epoch == nil ? registered : self.owners[participant.owner].map {
            $0.epoch == participant.epoch && participant.subscribed($0)
        } ?? false
        guard live, let invoker = self.invoker else {
            self.lock.unlock()
            box.fire(nil)
            return
        }
        self.pendingAnswers[key] = box
        let timer = self.hookTimer
        self.lock.unlock()
        if let timer {
            timer(timeout) { self.resolve(key, nil) }
        } else {
            queue.asyncAfter(deadline: .now() + timeout) { self.resolve(key, nil) }
        }
        invoker(participant.owner, participant.callbackID, arguments) { value in self.resolve(key, value) }
    }

    private func resolve(_ key: UUID, _ value: AyuBridgeValue?) {
        self.lock.lock()
        let box = self.pendingAnswers.removeValue(forKey: key)
        self.lock.unlock()
        box?.fire(value)
    }

    // MARK: Send-message hook values

    /// The longest quote a hook may set, in UTF-16 units: four times the server's current limit of 1024.
    static let maximumQuoteUnits = 4096

    /// `params` to the plugin. Defaults are omitted: the SDK object then holds Android's.
    static func hookParameters(_ message: AyuPluginTelegramHookedMessage) -> [String: AyuBridgeValue] {
        var params: [String: AyuBridgeValue] = ["peer": .integer(message.peer), "notify": .bool(message.notify)]
        if let text = message.message { params["message"] = .string(text) }
        if let caption = message.caption { params["caption"] = .string(caption) }
        if let entities = message.entities, !entities.isEmpty { params["entities"] = .array(entities.map(AyuPluginTelegramTL.encode)) }
        if let reply = message.replyTo, reply.messageID == message.replyToMessageID { params["replyToMsg"] = AyuPluginTelegramTL.encode(reply.message) }
        if let top = message.replyToTop, top.messageID == message.replyToTopMessageID { params["replyToTopMsg"] = AyuPluginTelegramTL.encode(top.message) }
        if let path = message.path { params["path"] = .string(path) }
        if let document = message.document { params["document"] = AyuPluginTelegramTL.encode(document) }
        if let photo = message.photo { params["photo"] = AyuPluginTelegramTL.encode(photo) }
        if let page = message.webPage { params["webPage"] = AyuPluginTelegramTL.encode(page) }
        if let media = message.mediaWebPage { params["mediaWebPage"] = AyuPluginTelegramTL.encode(media) }
        // A quote is a range of the replied message: without that message the hook cannot be shown it.
        if let quote = message.replyQuote, params["replyToMsg"] != nil {
            params["replyQuote"] = .object(["text": .string(quote.text), "offset": quote.offset.map { .integer(Int64($0)) } ?? .null,
                                            "entities": .array(quote.entities.map(AyuPluginTelegramTL.encode))])
        }
        if message.scheduleDate != 0 { params["scheduleDate"] = .integer(Int64(message.scheduleDate)) }
        if message.scheduleRepeatPeriod != 0 { params["scheduleRepeatPeriod"] = .integer(Int64(message.scheduleRepeatPeriod)) }
        if !message.searchLinks { params["searchLinks"] = .bool(false) }
        if message.invertMedia { params["invert_media"] = .bool(true) }
        if message.effectID != 0 { params["effect_id"] = .integer(message.effectID) }
        if message.hasMediaSpoilers { params["hasMediaSpoilers"] = .bool(true) }
        if message.monoForumPeer != 0 { params["monoForumPeer"] = .integer(message.monoForumPeer) }
        if message.quickReplyShortcutID != 0 { params["quick_reply_shortcut_id"] = .integer(Int64(message.quickReplyShortcutID)) }
        if message.payStars != 0 { params["payStars"] = .integer(message.payStars) }
        // A reply target a plugin of the chain changed is an id without its message: no longer the whole description.
        if message.isComplete, message.replyTo?.messageID == message.replyToMessageID, message.replyToTop?.messageID == message.replyToTopMessageID {
            params["complete"] = .bool(true)
        }
        return params
    }

    private static func typedSendStep(_ answer: AyuBridgeValue, state: SendState, mutable: Set<String>, limit: Int) -> Step<SendState> {
        guard let object = answer.object, Set(object.keys).isSubset(of: ["strategy", "params"]), let strategy = object["strategy"]?.integer else {
            return .next(state)
        }
        switch strategy {
        case 1: return .cancel
        case 2, 3:
            var next = state
            let params = object["params"]?.object
            if let params, let (message, changed) = Self.modifiedMessage(params, current: state.message, limit: limit),
               changed.isSubset(of: mutable) {
                next.message = message
                // The plugin's entities belong to the text it returned.
                if !changed.isDisjoint(with: ["message", "caption", "entities"]) { next.remapEntities = false }
            } else if let params, Self.stopsWhenRefused(params) {
                return .cancel
            }
            return strategy == 3 ? .final(next) : .next(next)
        default: return .next(state)
        }
    }

    private static func legacySendStep(_ answer: AyuBridgeValue, state: SendState, account: Int64, mutable: Set<String>) -> Step<SendState> {
        var chain = AyuBridgeSendHookChain(message: state.message.message, caption: state.message.caption, peerID: state.message.peer, accountIndex: account)
        chain.apply(answer)
        if chain.isCancelled { return .cancel }
        var next = state
        var changed: Set<String> = []
        if let text = chain.message, let previous = state.message.message, !text.utf8.elementsEqual(previous.utf8) { changed.insert("message") }
        if let text = chain.caption, let previous = state.message.caption, !text.utf8.elementsEqual(previous.utf8) { changed.insert("caption") }
        if !changed.isEmpty, changed.isSubset(of: mutable) {
            next.message.message = chain.message
            next.message.caption = chain.caption
            next.remapEntities = true
        }
        return chain.isFinal ? .final(next) : .next(next)
    }

    /// Whether a typed answer that cannot be applied stops the message instead of leaving it unchanged: it
    /// names `path`, the file the plugin put in place of the one being sent (a copy it stripped or
    /// re-encoded). The original file is never sent in its place. The SDK answers `path` only when the
    /// hook changed it.
    static func stopsWhenRefused(_ params: [String: AyuBridgeValue]) -> Bool {
        params["path"] != nil
    }

    /// The longest file path a hook may answer, in UTF-8 bytes (`PATH_MAX` of the platform is 1024).
    static let maximumPathBytes = 4096

    /// The message a typed hook result asks for and the fields it changes, or
    /// nil for a result of the wrong shape. Text can be rewritten, not moved
    /// between `message` and `caption` or removed.
    static func modifiedMessage(_ params: [String: AyuBridgeValue], current: AyuPluginTelegramHookedMessage,
                                limit: Int) -> (AyuPluginTelegramHookedMessage, Set<String>)? {
        var next = current
        var changed: Set<String> = []
        func note<Value: Equatable>(_ key: String, _ path: WritableKeyPath<AyuPluginTelegramHookedMessage, Value>, _ value: Value) {
            if next[keyPath: path] != value { next[keyPath: path] = value; changed.insert(key) }
        }
        for (key, value) in params {
            switch key {
            case "peer":
                guard let peer = value.integer, peer != 0, peer != Int64.min else { return nil }
                note(key, \.peer, peer)
            case "message", "caption":
                let path: WritableKeyPath<AyuPluginTelegramHookedMessage, String?> = key == "message" ? \.message : \.caption
                if value == .null {
                    guard current[keyPath: path] == nil else { return nil }
                } else {
                    guard let text = value.string, let previous = current[keyPath: path], text.utf8.count <= AyuBridgeSendHookChain.maximumTextBytes,
                          key != "message" || !text.isEmpty else { return nil }
                    // Swift String equality folds canonical equivalents with different UTF-16 offsets.
                    if !previous.utf8.elementsEqual(text.utf8) {
                        next[keyPath: path] = text
                        changed.insert(key)
                    }
                }
            case "entities":
                var entities: [Data]?
                if value != .null {
                    guard let items = value.array, items.count <= 1024 else { return nil }
                    var decoded: [Data] = []
                    for item in items {
                        guard let data = try? AyuPluginTelegramTL.decode(item, limit: limit, what: key) else { return nil }
                        decoded.append(data)
                    }
                    entities = decoded.isEmpty ? nil : decoded
                }
                note(key, \.entities, entities)
            case "replyToMsg", "replyToTopMsg":
                var id: Int32?
                if value != .null {
                    guard let raw = value.integer, raw != 0, Self.int32Range.contains(raw) else { return nil }
                    id = Int32(raw)
                }
                if key == "replyToMsg" {
                    if next.replyToMessageID != id { next.replyTo = nil }
                    note(key, \.replyToMessageID, id)
                } else {
                    if next.replyToTopMessageID != id { next.replyToTop = nil }
                    note(key, \.replyToTopMessageID, id)
                }
            case "notify", "searchLinks", "invert_media", "hasMediaSpoilers":
                guard let flag = value.bool else { return nil }
                switch key {
                case "notify": note(key, \.notify, flag)
                case "searchLinks": note(key, \.searchLinks, flag)
                case "invert_media": note(key, \.invertMedia, flag)
                default: note(key, \.hasMediaSpoilers, flag)
                }
            case "scheduleDate", "scheduleRepeatPeriod":
                guard let raw = value.integer, (0...Int64(Int32.max)).contains(raw) else { return nil }
                note(key, key == "scheduleDate" ? \.scheduleDate : \.scheduleRepeatPeriod, Int32(raw))
            case "effect_id":
                guard let effect = value.integer else { return nil }
                note(key, \.effectID, effect)
            case "path":
                // Another file for a message that is sent from a local file; any other message has none to replace.
                guard let path = value.string, current.path != nil, path.hasPrefix("/"), !path.utf8.contains(0),
                      path.utf8.count <= Self.maximumPathBytes else { return nil }
                note(key, \.path, path)
            case "mediaWebPage":
                // Only a message that carries a preview has one to resize or to leave to the server.
                guard current.webPage != nil else { return nil }
                var media: Data?
                if value != .null {
                    guard let data = try? AyuPluginTelegramTL.decode(value, limit: limit, what: key) else { return nil }
                    media = data
                }
                note(key, \.mediaWebPage, media)
            case "replyQuote":
                var quote: AyuPluginTelegramReplyQuote?
                if value != .null {
                    guard let object = value.object, Set(object.keys) == ["text", "offset", "entities"], let text = object["text"]?.string,
                          !text.isEmpty, text.utf16.count <= Self.maximumQuoteUnits, let items = object["entities"]?.array, items.count <= 1024 else { return nil }
                    var offset: Int32?
                    if object["offset"] != .null {
                        guard let raw = object["offset"]?.integer, (0...Int64(Int32.max)).contains(raw) else { return nil }
                        offset = Int32(raw)
                    }
                    var entities: [Data] = []
                    for item in items {
                        guard let data = try? AyuPluginTelegramTL.decode(item, limit: limit, what: key) else { return nil }
                        entities.append(data)
                    }
                    quote = AyuPluginTelegramReplyQuote(text: text, offset: offset, entities: entities)
                }
                note(key, \.replyQuote, quote)
            default:
                return nil
            }
        }
        if changed.contains("replyToMsg"), !changed.contains("replyQuote") {
            // The quote was a part of the message the reply went to before.
            next.replyQuote = nil
        }
        // A quote needs the message it is a part of.
        guard next.replyQuote == nil || next.replyToMessageID != nil else { return nil }
        return (next, changed)
    }
}
