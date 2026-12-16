import Foundation
import TelegramCore

/// Account-local media identifiers. Retain a store while its keyboard or management UI is alive:
/// initialization restores once; snapshot reads never access preferences or run a codec.
/// Use `load(account:defaults:)` for the first opening from UI.
/// Mutation methods evaluate `whileActive` synchronously on the calling thread after acquiring
/// the mutation lock and immediately before publication under the snapshot lock. Supply a fast,
/// thread-safe gate without UIKit, store calls, IO, or waits for main. Gates are never retained
/// or dispatched to main; perform large mutations on a worker.
public final class AyuMediaFolders: @unchecked Sendable {
    public enum Kind: String, Codable, CaseIterable, CodingKey {
        case gif, sticker, emoji

        fileprivate var allName: String {
            switch self {
            case .gif: return "All GIFs"
            case .sticker: return "All Stickers"
            case .emoji: return "All Emoji"
            }
        }
    }

    public struct Folder: Codable, Equatable {
        public let id: String
        public var name: String
        public var files: [EngineMedia.Id] {
            didSet { self.fileIds = Set(self.files) }
        }
        public var packs: [Int64] {
            didSet {
                self.packIds = Set(self.packs)
                self.packNames = self.packNames.filter { self.packIds.contains($0.key) }
            }
        }
        /// Display aliases for whole packs; `packs` retains their independent relative order.
        public var packNames: [Int64: String]
        public var emojis: [String] {
            didSet { self.emojiValues = Set(self.emojis) }
        }
        public var messages: [EngineMessage.Id]
        fileprivate var fileIds: Set<EngineMedia.Id> = []
        fileprivate var packIds: Set<Int64> = []
        fileprivate var emojiValues: Set<String> = []

        // Only identifiers are persisted, including which membership needs a source message.
        // A message may resolve several files, so removing one file must not remove the others' source.
        fileprivate var sources: [Source]

        public init(id: String, name: String, files: [EngineMedia.Id] = [], packs: [Int64] = [], packNames: [Int64: String] = [:], emojis: [String] = [], messages: [EngineMessage.Id] = []) {
            self.id = id
            self.name = name
            self.files = files
            self.packs = packs
            self.packNames = packNames
            self.emojis = emojis
            self.messages = messages
            self.sources = []
            self.normalize()
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, files, packs, packNames, emojis, messages, sources
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try values.decode(String.self, forKey: .id)
            guard !self.id.isEmpty, self.id != "all" else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Invalid folder identifier")
            }
            self.name = (try? values.decode(String.self, forKey: .name)) ?? "Folder"
            self.files = (try? values.decode(LossyArray<EngineMedia.Id>.self, forKey: .files).values) ?? []
            self.packs = (try? values.decode(LossyArray<Int64>.self, forKey: .packs).values) ?? []
            self.packNames = (try? values.decode([Int64: String].self, forKey: .packNames)) ?? [:]
            self.emojis = (try? values.decode(LossyArray<String>.self, forKey: .emojis).values) ?? []
            self.messages = (try? values.decode(LossyArray<EngineMessage.Id>.self, forKey: .messages).values) ?? []
            self.sources = (try? values.decode(LossyArray<Source>.self, forKey: .sources).values) ?? []
            self.normalize()
        }

        public static func ==(lhs: Folder, rhs: Folder) -> Bool {
            return lhs.id == rhs.id && lhs.name == rhs.name && lhs.files == rhs.files && lhs.packs == rhs.packs && lhs.packNames == rhs.packNames && lhs.emojis == rhs.emojis && lhs.messages == rhs.messages && lhs.sources == rhs.sources
        }

        fileprivate func has(_ member: Member) -> Bool {
            switch member {
            case let .file(value): return self.fileIds.contains(value)
            case let .pack(value): return self.packIds.contains(value)
            case let .emoji(value): return self.emojiValues.contains(value)
            case let .message(value): return self.sources.contains(Source(member: member, message: value))
            }
        }

        fileprivate mutating func normalize() {
            self.name = Self.cleanName(self.name) ?? "Folder"
            self.files = unique(self.files)
            self.packs = unique(self.packs)
            self.packNames = self.packNames.reduce(into: [:]) { names, entry in
                if self.packIds.contains(entry.key), let name = Self.cleanName(entry.value) {
                    names[entry.key] = name
                }
            }
            self.emojis = unique(self.emojis.filter { !$0.isEmpty })
            self.messages = unique(self.messages)
            self.sources = unique(self.sources.filter { source in
                switch source.member {
                case let .file(value): return self.fileIds.contains(value)
                case let .pack(value): return self.packIds.contains(value)
                case let .emoji(value): return self.emojiValues.contains(value)
                case let .message(value): return value == source.message
                }
            })
            let associated = Set(self.sources.map { $0.message })
            // Older or independently decoded folders may have message IDs without an association.
            for message in self.messages where !associated.contains(message) {
                self.sources.append(Source(member: .message(message), message: message))
            }
            self.updateMessages()
        }

        fileprivate mutating func updateMessages() {
            let needed = Set(self.sources.map { $0.message })
            self.messages = unique(self.messages.filter { needed.contains($0) } + self.sources.map { $0.message })
        }

        fileprivate static func cleanName(_ name: String) -> String? {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
    }

    public struct State: Codable, Equatable {
        /// Folders are in tab order; `order` also contains the reserved, potentially hidden `all` tab.
        public var folders: [Folder]
        public var allName: String
        public var allHidden: Bool
        public var order: [String]

        public init(folders: [Folder] = [], allName: String = "All", allHidden: Bool = false, order: [String] = ["all"]) {
            self.folders = folders
            self.allName = allName
            self.allHidden = allHidden
            self.order = order
            self.normalize()
        }

        private enum CodingKeys: String, CodingKey {
            case folders, allName, allHidden, order
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.folders = (try? values.decode(LossyArray<Folder>.self, forKey: .folders).values) ?? []
            self.allName = (try? values.decode(String.self, forKey: .allName)) ?? ""
            self.allHidden = (try? values.decode(Bool.self, forKey: .allHidden)) ?? false
            self.order = (try? values.decode(LossyArray<String>.self, forKey: .order).values) ?? []
            self.normalize()
        }

        fileprivate mutating func normalize() {
            var foldersById: [String: Folder] = [:]
            var ids: [String] = []
            for var folder in self.folders where !folder.id.isEmpty && folder.id != "all" {
                folder.normalize()
                if var previous = foldersById[folder.id] {
                    // A malformed backup with duplicate IDs must neither trap nor discard membership.
                    previous.files += folder.files
                    previous.packs += folder.packs
                    previous.packNames.merge(folder.packNames, uniquingKeysWith: { first, _ in first })
                    previous.emojis += folder.emojis
                    previous.messages += folder.messages
                    previous.sources += folder.sources
                    previous.normalize()
                    foldersById[folder.id] = previous
                } else {
                    ids.append(folder.id)
                    foldersById[folder.id] = folder
                }
            }
            let valid = Set(ids + ["all"])
            self.order = unique((self.order + ["all"] + ids).filter { valid.contains($0) })
            self.folders = self.order.compactMap { foldersById[$0] }
        }

        fileprivate mutating func sortFolders() {
            let positions = Dictionary(self.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            self.folders.sort { (positions[$0.id] ?? Int.max) < (positions[$1.id] ?? Int.max) }
        }
    }

    fileprivate enum Member: Codable, Hashable {
        case file(EngineMedia.Id)
        case pack(Int64)
        case emoji(String)
        case message(EngineMessage.Id)
    }

    fileprivate struct Source: Codable, Hashable {
        let member: Member
        let message: EngineMessage.Id
    }

    private struct Snapshot: Codable {
        let states: [Kind: State]

        init(states: [Kind: State]) {
            self.states = states
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Kind.self)
            var states: [Kind: State] = [:]
            for kind in Kind.allCases {
                states[kind] = try? values.decode(State.self, forKey: kind)
            }
            self.states = states
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: Kind.self)
            for kind in Kind.allCases {
                if let state = self.states[kind] {
                    try values.encode(state, forKey: kind)
                }
            }
        }
    }

    /// A failed element consumes its own decoder, allowing intact siblings to survive malformed restores.
    fileprivate struct LossyArray<Element: Decodable>: Decodable {
        let values: [Element]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var result: [Element] = []
            while !container.isAtEnd {
                let decoder = try container.superDecoder()
                if let value = try? Element(from: decoder) { result.append(value) }
            }
            self.values = result
        }
    }

    private static let pluginId = "media_folders"
    private static let registry = Registry()
    private static let persistenceQueue = DispatchQueue(label: "AyuMediaFolders.persistence", qos: .utility)
    private let storage: Storage
    private let generation: String
    private let currentGeneration: () -> String?

    /// Account strings are used verbatim as identities, without integer or floating-point conversion.
    /// The first instance for an account and suite restores synchronously; construct it off main,
    /// or use `load(account:defaults:)` to suspend the calling UI task during restoration.
    public convenience init(account: String, defaults: UserDefaults = .standard) {
        self.init(account: account, defaults: defaults, currentGeneration: {
            guard AyuProfileTools.enabled(Self.pluginId) else { return nil }
            let value = AyuProfileTools.text(Self.pluginId, "native_generation")
            return value.isEmpty ? nil : value
        })
    }

    /// Restores on a utility worker without blocking the calling actor. After awaiting, UI owners
    /// should check cancellation and the active plugin generation before attaching the store.
    public static func load(account: String, defaults: UserDefaults = .standard) async -> AyuMediaFolders {
        let request = LoadRequest(account: account, defaults: defaults)
        return await Task.detached(priority: .utility) {
            AyuMediaFolders(account: request.account, defaults: request.defaults)
        }.value
    }

    private struct LoadRequest: @unchecked Sendable {
        let account: String
        // UserDefaults supports concurrent access; this immutable reference crosses to the worker
        // without requiring SDK-specific Sendable conformance on Foundation's class.
        let defaults: UserDefaults
    }

    private init(account: String, defaults: UserDefaults, currentGeneration: @escaping () -> String?) {
        self.storage = Self.registry.storage(account: account, defaults: defaults)
        self.currentGeneration = currentGeneration
        self.generation = currentGeneration() ?? ""
    }

    /// Returns a value snapshot with copy-on-write arrays, independent of later mutations.
    public func state(_ kind: Kind) -> State {
        self.storage.lock.lock()
        let state = self.storage.states[kind] ?? State(allName: kind.allName)
        self.storage.lock.unlock()
        return state
    }

    /// Captures every kind from the same revision for exports and cross-kind operations.
    public func snapshot() -> [Kind: State] {
        self.storage.lock.lock()
        let states = self.storage.states
        self.storage.lock.unlock()
        return states
    }

    /// Shared by concurrent instances for this account and suite; also advances on runtime changes.
    public var revision: UInt64 {
        self.storage.lock.lock()
        let revision = self.storage.revision
        self.storage.lock.unlock()
        return revision
    }

    /// Duplicate display names are allowed; a folder's identity is always its UUID.
    @discardableResult public func create(_ kind: Kind, name: String, whileActive: () -> Bool = { true }) -> String? {
        guard let name = Folder.cleanName(name) else { return nil }
        let id = UUID().uuidString
        return self.mutate(kind, fallback: nil, whileActive: whileActive) { state in
            state.folders.append(Folder(id: id, name: name))
            state.order.append(id)
            return (true, id)
        }
    }

    /// The reserved ID `all` changes only the unfiltered tab's display name.
    public func rename(_ kind: Kind, id: String, name: String, whileActive: () -> Bool = { true }) {
        guard let name = Folder.cleanName(name) else { return }
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            if id == "all" {
                guard state.allName != name else { return (false, ()) }
                state.allName = name
            } else {
                guard let index = state.folders.firstIndex(where: { $0.id == id }), state.folders[index].name != name else { return (false, ()) }
                state.folders[index].name = name
            }
            return (true, ())
        }
    }

    /// Sets a whole-pack display alias. An empty or whitespace-only name restores its native name.
    public func renamePack(_ kind: Kind, id: String, pack: Int64, name: String, whileActive: () -> Bool = { true }) {
        let name = Folder.cleanName(name)
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            guard let index = state.folders.firstIndex(where: { $0.id == id }),
                  state.folders[index].packIds.contains(pack), state.folders[index].packNames[pack] != name else { return (false, ()) }
            state.folders[index].packNames[pack] = name
            return (true, ())
        }
    }

    /// Moves an existing pack within its folder, clamping even extreme deltas to the endpoints.
    public func movePack(_ kind: Kind, id: String, pack: Int64, delta: Int, whileActive: () -> Bool = { true }) {
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            guard let folderIndex = state.folders.firstIndex(where: { $0.id == id }), delta != 0,
                  let index = state.folders[folderIndex].packs.firstIndex(of: pack) else { return (false, ()) }
            var packs = state.folders[folderIndex].packs
            let sum = index.addingReportingOverflow(delta)
            let destination = sum.overflow ? (delta > 0 ? packs.count - 1 : 0) : min(packs.count - 1, max(0, sum.partialValue))
            guard index != destination else { return (false, ()) }
            packs.remove(at: index)
            packs.insert(pack, at: destination)
            // Assign once so temporarily removing a reordered pack does not discard its alias.
            state.folders[folderIndex].packs = packs
            return (true, ())
        }
    }

    /// Visibility is separate from membership and order. Callers may still run unfiltered searches.
    public func setAllHidden(_ kind: Kind, _ hidden: Bool, whileActive: () -> Bool = { true }) {
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            guard state.allHidden != hidden else { return (false, ()) }
            state.allHidden = hidden
            return (true, ())
        }
    }

    public func move(_ kind: Kind, id: String, delta: Int, whileActive: () -> Bool = { true }) {
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            guard let index = state.order.firstIndex(of: id), delta != 0 else { return (false, ()) }
            let sum = index.addingReportingOverflow(delta)
            let destination = sum.overflow ? (delta > 0 ? state.order.count - 1 : 0) : min(state.order.count - 1, max(0, sum.partialValue))
            guard index != destination else { return (false, ()) }
            state.order.remove(at: index)
            state.order.insert(id, at: destination)
            state.sortFolders()
            return (true, ())
        }
    }

    /// Removing `all` hides its tab; it never deletes the user's media or folders.
    public func remove(_ kind: Kind, id: String, whileActive: () -> Bool = { true }) {
        if id == "all" { self.setAllHidden(kind, true, whileActive: whileActive); return }
        self.mutate(kind, fallback: (), whileActive: whileActive) { state in
            guard let index = state.folders.firstIndex(where: { $0.id == id }) else { return (false, ()) }
            state.folders.remove(at: index)
            state.order.removeAll { $0 == id }
            return (true, ())
        }
    }

    /// Toggles the exact supplied IDs, without expanding packs into files. Multiple supplied IDs
    /// are added together unless all are already explicit members, in which case they are removed.
    /// `message` associates a source with those IDs; alone, it toggles a source-message entry.
    @discardableResult public func toggle(_ kind: Kind, id: String, file: EngineMedia.Id? = nil, pack: Int64? = nil, emoji: String? = nil, message: EngineMessage.Id? = nil, whileActive: () -> Bool = { true }) -> Bool {
        var members: [Member] = []
        if let file { members.append(.file(file)) }
        if let pack { members.append(.pack(pack)) }
        if let emoji, !emoji.isEmpty { members.append(.emoji(emoji)) }
        if members.isEmpty, let message { members.append(.message(message)) }
        guard !members.isEmpty else { return false }
        return self.mutate(kind, fallback: false, whileActive: whileActive) { state in
            guard let index = state.folders.firstIndex(where: { $0.id == id }) else { return (false, false) }
            var folder = state.folders[index]
            let added = !members.allSatisfy { folder.has($0) }
            let selected = Set(members)
            if added {
                for member in members where !folder.has(member) {
                    switch member {
                    case let .file(value): folder.files.append(value)
                    case let .pack(value): folder.packs.append(value)
                    case let .emoji(value): folder.emojis.append(value)
                    case .message: break
                    }
                }
                if let message {
                    let existing = Set(folder.sources)
                    for member in members {
                        let source = Source(member: member, message: message)
                        if !existing.contains(source) { folder.sources.append(source) }
                    }
                }
            } else {
                folder.files.removeAll { selected.contains(.file($0)) }
                folder.packs.removeAll { selected.contains(.pack($0)) }
                folder.emojis.removeAll { selected.contains(.emoji($0)) }
                folder.sources.removeAll { selected.contains($0.member) }
            }
            folder.updateMessages()
            state.folders[index] = folder
            return (true, added)
        }
    }

    /// A file, its containing pack, or a plain emoji can independently match a folder.
    public static func contains(_ folder: Folder, file: EngineMedia.Id? = nil, pack: Int64? = nil, emoji: String? = nil) -> Bool {
        if let file, folder.fileIds.contains(file) { return true }
        if let pack, folder.packIds.contains(pack) { return true }
        if let emoji, folder.emojiValues.contains(emoji) { return true }
        return false
    }

    public static func kind(_ file: TelegramMediaFile) -> Kind? {
        if file.isCustomEmoji { return .emoji }
        if file.isSticker { return .sticker }
        if file.isAnimated { return .gif }
        return nil
    }

    /// Atomically publishes normalized replacements for the supplied kinds, preserving others.
    /// Returns false for cancellation or a stale/disabled generation; an identical or empty replacement succeeds
    /// without publishing. Large imports should call this synchronous method on a worker.
    @discardableResult public func replace(_ states: [Kind: State], whileActive: () -> Bool = { true }) -> Bool {
        guard !self.generation.isEmpty else { return false }
        self.storage.mutationLock.lock()
        defer { self.storage.mutationLock.unlock() }
        guard whileActive(), self.currentGeneration() == self.generation else { return false }
        self.storage.lock.lock()
        let previous = self.storage.states
        self.storage.lock.unlock()
        var updated = previous
        var changed: Set<Kind> = []
        for (kind, var state) in states {
            state.normalize()
            if Folder.cleanName(state.allName) == nil { state.allName = kind.allName }
            if state != previous[kind] {
                updated[kind] = state
                changed.insert(kind)
            }
        }
        // Normalization can take time for a large backup. Recheck while still owning the
        // mutation lock, immediately before committing its complete snapshot.
        guard self.currentGeneration() == self.generation else { return false }
        self.storage.lock.lock()
        guard whileActive() else {
            self.storage.lock.unlock()
            return false
        }
        if !changed.isEmpty {
            self.storage.states = updated
            self.storage.revision &+= 1
            self.storage.dirty.formUnion(changed)
            self.storage.schedulePersistenceLocked()
            self.storage.scheduleNotificationLocked()
        }
        self.storage.lock.unlock()
        // Releasing a large replaced snapshot must also happen outside the read lock.
        withExtendedLifetime(previous) {}
        return true
    }

    private func mutate<Result>(_ kind: Kind, fallback: Result, whileActive: () -> Bool = { true }, _ update: (inout State) -> (Bool, Result)) -> Result {
        // A dialog created by a previous enable must not mutate a newly enabled generation.
        guard !self.generation.isEmpty, self.currentGeneration() == self.generation else { return fallback }
        self.storage.mutationLock.lock()
        defer { self.storage.mutationLock.unlock() }
        guard whileActive(), self.currentGeneration() == self.generation else { return fallback }
        self.storage.lock.lock()
        var state = self.storage.states[kind] ?? State(allName: kind.allName)
        self.storage.lock.unlock()
        let previous = state
        // Serialize mutations separately from reads. Rebuilding a large membership index must
        // not hold the snapshot lock while a keyboard layout asks for the previous state.
        let (changed, result) = update(&state)
        guard self.currentGeneration() == self.generation else { return fallback }
        self.storage.lock.lock()
        guard whileActive() else {
            self.storage.lock.unlock()
            return fallback
        }
        if changed {
            self.storage.states[kind] = state
            self.storage.revision &+= 1
            self.storage.dirty.insert(kind)
            self.storage.schedulePersistenceLocked()
            self.storage.scheduleNotificationLocked()
        }
        self.storage.lock.unlock()
        withExtendedLifetime(previous) {}
        return result
    }

    private final class Registry: @unchecked Sendable {
        private final class Entry {
            weak var storage: Storage?
            let token: UUID
            init(_ storage: Storage) {
                self.storage = storage
                self.token = storage.registryToken
            }
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func storage(account: String, defaults: UserDefaults) -> Storage {
            self.lock.lock()
            defer { self.lock.unlock() }
            // UserDefaults exposes no suite-name getter. A per-domain identifier lets separate
            // UserDefaults objects for the same suite share a transaction lock and snapshot.
            let domainKey = "ayu.mediaFolders.domain.v1"
            let domain: String
            if let stored = defaults.string(forKey: domainKey), !stored.isEmpty {
                domain = stored
            } else {
                domain = UUID().uuidString
                defaults.set(domain, forKey: domainKey)
            }
            let key = domain + ":" + Data(account.utf8).base64EncodedString()
            if let storage = self.entries[key]?.storage { return storage }
            let storage = Storage(account: account, defaults: defaults, registryKey: key)
            self.entries[key] = Entry(storage)
            return storage
        }

        func remove(_ key: String, token: UUID) {
            self.lock.lock()
            if self.entries[key]?.token == token { self.entries.removeValue(forKey: key) }
            self.lock.unlock()
        }
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        let mutationLock = NSLock()
        let defaults: UserDefaults
        let prefix: String
        let registryKey: String
        let registryToken = UUID()
        var states: [Kind: State] = [:]
        var revision: UInt64 = 0
        var dirty: Set<Kind> = []
        private var persistencePending = false
        private var notificationPending = false
        private var runtimeGeneration: String
        private var runtimeEnabled: Bool
        private var observer: NSObjectProtocol?

        init(account: String, defaults: UserDefaults, registryKey: String) {
            self.defaults = defaults
            self.prefix = "ayu.mediaFolders.v1." + Data(account.utf8).base64EncodedString() + "."
            self.registryKey = registryKey
            self.runtimeGeneration = AyuProfileTools.text(AyuMediaFolders.pluginId, "native_generation")
            self.runtimeEnabled = AyuProfileTools.enabled(AyuMediaFolders.pluginId)
            let decoder = PropertyListDecoder()
            let snapshot = defaults.data(forKey: self.prefix + "snapshot").flatMap { try? decoder.decode(Snapshot.self, from: $0) }
            for kind in Kind.allCases {
                var state: State
                if let snapshot {
                    state = snapshot.states[kind] ?? State(allName: kind.allName)
                } else {
                    state = defaults.data(forKey: self.prefix + kind.rawValue).flatMap { try? decoder.decode(State.self, from: $0) } ?? State(allName: kind.allName)
                }
                if Folder.cleanName(state.allName) == nil { state.allName = kind.allName }
                self.states[kind] = state
            }
            self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: nil) { [weak self] event in
                guard event.object as? String == AyuMediaFolders.pluginId, let self else { return }
                let generation = AyuProfileTools.text(AyuMediaFolders.pluginId, "native_generation")
                let enabled = AyuProfileTools.enabled(AyuMediaFolders.pluginId)
                self.lock.lock()
                if self.runtimeGeneration != generation || self.runtimeEnabled != enabled {
                    self.runtimeGeneration = generation
                    self.runtimeEnabled = enabled
                    self.revision &+= 1
                }
                self.lock.unlock()
            }
        }

        deinit {
            if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
            AyuMediaFolders.registry.remove(self.registryKey, token: self.registryToken)
        }

        // One queued writer per live account, regardless of the number of mutations. Encoding
        // happens outside the snapshot lock, so keyboard reads never wait for serialization or IO.
        func schedulePersistenceLocked() {
            guard !self.persistencePending else { return }
            self.persistencePending = true
            AyuMediaFolders.persistenceQueue.async { self.persist() }
        }

        private func persist() {
            self.lock.lock()
            let snapshot = self.states
            self.dirty.removeAll(keepingCapacity: true)
            self.lock.unlock()
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            // One preference value keeps cross-kind restores together after a restart as well.
            // Legacy per-kind values are read only until the first complete snapshot is saved.
            if let data = try? encoder.encode(Snapshot(states: snapshot)) {
                self.defaults.set(data, forKey: self.prefix + "snapshot")
            }
            self.lock.lock()
            self.persistencePending = false
            if !self.dirty.isEmpty { self.schedulePersistenceLocked() }
            self.lock.unlock()
        }

        func scheduleNotificationLocked() {
            guard !self.notificationPending else { return }
            self.notificationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.notificationPending = false
                self.lock.unlock()
                AyuProfileTools.changed(AyuMediaFolders.pluginId)
            }
        }

        #if targetEnvironment(simulator)
        /// Probe only: UserDefaults normally manages disk flushing itself. Never wait on main.
        func flushForProbe() -> Bool {
            guard !Thread.isMainThread else { return false }
            // A writer ahead of the first fence can append its coalesced follow-up behind it.
            // Drain that follow-up as well, without manufacturing a new write that could mask
            // a broken production save or race a probe's subsequent corruption fixture.
            AyuMediaFolders.persistenceQueue.sync {}
            AyuMediaFolders.persistenceQueue.sync {
                _ = self.defaults.synchronize()
            }
            return true
        }
        #endif
    }

    #if targetEnvironment(simulator)
    /// Run on a worker queue: a synchronous probe cannot await persistence on the UI thread.
    public static func behaviorProbe() -> Bool {
        guard !Thread.isMainThread else { return false }
        let suite = "ayu.mediaFolders.probe." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite), let otherDefaults = UserDefaults(suiteName: suite) else { return false }
        var generation = "probe-generation"
        let current: () -> String? = { generation }
        let first = Self(account: "9007199254740993", defaults: defaults, currentGeneration: current)
        let second = Self(account: "9007199254740993", defaults: otherDefaults, currentGeneration: current)
        let other = Self(account: "9007199254740994", defaults: defaults, currentGeneration: current)
        defer {
            _ = first.storage.flushForProbe()
            _ = other.storage.flushForProbe()
            defaults.removePersistentDomain(forName: suite)
            _ = defaults.synchronize()
        }
        guard let a = first.create(.gif, name: "One"), let b = first.create(.gif, name: "One"), a != b else { return false }
        let file = EngineMedia.Id(namespace: 1, id: 9_007_199_254_740_993)
        let nextFile = EngineMedia.Id(namespace: 1, id: Int64.max)
        let message = EngineMessage.Id(peerId: EnginePeer.Id(9_007_199_254_740_993), namespace: 0, id: 7)
        guard first.toggle(.gif, id: a, file: file, message: message),
              first.toggle(.gif, id: a, pack: Int64.max),
              first.toggle(.gif, id: a, emoji: "👩🏽‍💻"),
              second.state(.gif).folders[0].files == [file], other.state(.gif).folders.isEmpty else { return false }
        for _ in 0 ..< 20 {
            guard !second.toggle(.gif, id: a, file: file, message: message), first.toggle(.gif, id: a, file: file, message: message) else { return false }
        }
        guard first.toggle(.gif, id: a, file: nextFile, message: message), !first.toggle(.gif, id: a, file: nextFile),
              first.state(.gif).folders[0].messages == [message] else { return false }
        let pack: Int64 = 9_007_199_254_740_993
        guard first.toggle(.gif, id: a, pack: Int64.min), first.toggle(.gif, id: a, pack: pack) else { return false }
        first.renamePack(.gif, id: a, pack: Int64.max, name: " Featured ")
        first.renamePack(.gif, id: a, pack: pack, name: "Symbols")
        first.movePack(.gif, id: a, pack: pack, delta: Int.min)
        first.movePack(.gif, id: a, pack: Int64.max, delta: Int.max)
        first.movePack(.gif, id: a, pack: Int64.min, delta: Int.min)
        first.renamePack(.gif, id: a, pack: Int64.max, name: " \n ")
        guard first.state(.gif).folders[0].packNames[Int64.max] == nil else { return false }
        first.renamePack(.gif, id: a, pack: Int64.max, name: "Featured")
        guard !first.toggle(.gif, id: a, pack: pack), first.state(.gif).folders[0].packNames[pack] == nil,
              first.toggle(.gif, id: a, pack: pack) else { return false }
        first.renamePack(.gif, id: a, pack: pack, name: "Symbols")
        first.movePack(.gif, id: a, pack: pack, delta: -1)
        first.rename(.gif, id: a, name: "Renamed")
        first.rename(.gif, id: "all", name: "Everything")
        first.setAllHidden(.gif, true)
        first.move(.gif, id: b, delta: Int.min)
        first.move(.gif, id: "all", delta: Int.max)
        first.remove(.gif, id: b)
        let expected = first.state(.gif)
        guard expected.order == [a, "all"], expected.allHidden, expected.allName == "Everything",
              expected.folders.first?.files == [file], expected.folders.first?.packs == [Int64.min, pack, Int64.max],
              expected.folders.first?.packNames == [Int64.max: "Featured", pack: "Symbols"],
              expected.folders.first?.messages == [message], first.storage.flushForProbe() else { return false }
        // Construct an uncached backing store to exercise the persisted bytes, not the registry.
        let restored = Storage(account: "9007199254740993", defaults: otherDefaults, registryKey: UUID().uuidString)
        guard restored.states[.gif] == expected, other.state(.gif).folders.isEmpty,
              first.state(.sticker).folders.isEmpty, first.state(.emoji).folders.isEmpty else { return false }
        let folder = Folder(id: "replacement", name: "Restored", packs: [pack, Int64.max], packNames: [pack: "Symbols"])
        var replacement = State(folders: [folder], allName: "", order: ["replacement", "all"])
        replacement.order = ["missing", "replacement", "replacement"]
        replacement.folders[0].packNames[0] = "Unknown pack"
        let emojiState = State(folders: [folder], allName: "Emoji library")
        let before = first.revision
        guard first.replace([.sticker: replacement, .emoji: emojiState]), first.revision == before &+ 1,
              first.state(.gif) == expected, first.state(.sticker).order == ["replacement", "all"],
              first.state(.sticker).allName == Kind.sticker.allName,
              first.state(.sticker).folders[0].packNames == [pack: "Symbols"], first.state(.emoji) == emojiState,
              first.replace([:]), first.revision == before &+ 1 else { return false }
        generation = "next-generation"
        guard !first.replace([.gif: State()]) else { return false }
        first.renamePack(.gif, id: a, pack: pack, name: "Stale")
        first.movePack(.gif, id: a, pack: pack, delta: Int.max)
        guard first.state(.gif) == expected else { return false }
        let fresh = Self(account: "9007199254740993", defaults: defaults, currentGeneration: current)
        guard fresh.replace([.emoji: State()]), fresh.state(.emoji).folders.isEmpty,
              fresh.state(.sticker).folders.count == 1, fresh.storage.flushForProbe() else { return false }
        let replaced = Storage(account: "9007199254740993", defaults: otherDefaults, registryKey: UUID().uuidString)
        guard replaced.states[.gif] == expected, replaced.states[.sticker] == fresh.state(.sticker),
              replaced.states[.emoji] == fresh.state(.emoji) else { return false }
        fresh.remove(.gif, id: "all")
        fresh.remove(.gif, id: a)
        guard fresh.state(.gif).order == ["all"], fresh.state(.gif).folders.isEmpty,
              fresh.storage.flushForProbe() else { return false }
        return Self.snapshotPersistenceProbe(defaults: defaults)
            && Self.consistentSnapshotProbe(defaults: defaults)
            && Self.cancellationProbe(defaults: defaults)
    }

    private static func snapshotPersistenceProbe(defaults: UserDefaults) -> Bool {
        let account = "legacy-migration"
        let prefix = "ayu.mediaFolders.v1." + Data(account.utf8).base64EncodedString() + "."
        let key = prefix + "snapshot"
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let decoder = PropertyListDecoder()
        let file = EngineMedia.Id(namespace: 1, id: 9_007_199_254_740_993)
        let pack = Int64.max
        let folder = Folder(id: "legacy", name: "Legacy", files: [file], packs: [pack], packNames: [pack: "Legacy alias"])
        var legacy: [Kind: State] = [:]
        do {
            // Seed the old keys before the first opening, including data that the new snapshot
            // will explicitly reset. A readable snapshot must never revive that old data.
            for kind in Kind.allCases {
                let state = State(folders: [folder], allName: "Legacy " + kind.rawValue, allHidden: true, order: ["legacy", "all"])
                legacy[kind] = state
                defaults.set(try encoder.encode(state), forKey: prefix + kind.rawValue)
            }
            guard defaults.object(forKey: key) == nil else { return false }
            let migrated = Self(account: account, defaults: defaults, currentGeneration: { "probe-migration" })
            defer { _ = migrated.storage.flushForProbe() }
            let original = migrated.snapshot()
            guard original == legacy else { return false }
            let resetGif = State(allName: "Reset GIFs")
            let resetEmoji = State(allName: "Reset Emoji")
            var expected = legacy
            expected[.gif] = resetGif
            expected[.emoji] = resetEmoji
            guard migrated.replace([.gif: resetGif, .emoji: resetEmoji]), migrated.snapshot() == expected,
                  original == legacy, migrated.storage.flushForProbe(),
                  let data = defaults.data(forKey: key), data.starts(with: Data("bplist00".utf8)),
                  try decoder.decode(Snapshot.self, from: data).states == expected else { return false }
            let restarted = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
            guard restarted.states == expected else { return false }
            for kind in Kind.allCases {
                guard let old = defaults.data(forKey: prefix + kind.rawValue),
                      try decoder.decode(State.self, from: old) == legacy[kind] else { return false }
            }
            guard var object = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
            object[Kind.gif.rawValue] = "corrupt kind"
            object.removeValue(forKey: Kind.emoji.rawValue)
            defaults.set(try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0), forKey: key)
            let damaged = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
            guard damaged.states[.gif] == State(allName: Kind.gif.allName),
                  damaged.states[.emoji] == State(allName: Kind.emoji.allName),
                  damaged.states[.sticker] == expected[.sticker] else { return false }
            let empty: [String: String] = [:]
            defaults.set(try PropertyListSerialization.data(fromPropertyList: empty, format: .binary, options: 0), forKey: key)
            let emptySnapshot = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
            for kind in Kind.allCases {
                guard emptySnapshot.states[kind] == State(allName: kind.allName) else { return false }
            }
            // Only a wholly unreadable or absent snapshot permits the documented legacy fallback.
            defaults.set(Data([0xff, 0x00, 0x01]), forKey: key)
            let unreadable = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
            guard unreadable.states == legacy else { return false }
            defaults.removeObject(forKey: key)
            let absent = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
            return absent.states == legacy
        } catch {
            return false
        }
    }

    private final class ProbeResult: @unchecked Sendable {
        private let lock = NSLock()
        private var passed = true

        func record(_ passed: Bool) {
            guard !passed else { return }
            self.lock.lock()
            self.passed = false
            self.lock.unlock()
        }

        var value: Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.passed
        }
    }

    private static func consistentSnapshotProbe(defaults: UserDefaults) -> Bool {
        let account = "snapshot-consistency"
        let store = Self(account: account, defaults: defaults, currentGeneration: { "probe-snapshots" })
        defer { _ = store.storage.flushForProbe() }
        let initial = State(allName: "Initial snapshot")
        guard store.replace([.gif: initial, .sticker: initial, .emoji: initial]) else { return false }
        let original = store.snapshot()
        let result = ProbeResult()
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            if index % 2 == 0 {
                let state = State(allName: "Snapshot \(index)")
                result.record(store.replace([.gif: state, .sticker: state, .emoji: state]))
            } else {
                for _ in 0 ..< 32 {
                    let snapshot = store.snapshot()
                    result.record(snapshot.count == Kind.allCases.count && snapshot[.gif] == snapshot[.sticker] && snapshot[.gif] == snapshot[.emoji])
                }
            }
        }
        guard result.value, original == [.gif: initial, .sticker: initial, .emoji: initial],
              store.storage.flushForProbe() else { return false }
        let restarted = Storage(account: account, defaults: defaults, registryKey: UUID().uuidString)
        return restarted.states == store.snapshot()
    }

    private final class ProbeActivity: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        private var checks = 0
        private let allowedChecks: Int?

        init(allowedChecks: Int? = nil) {
            self.allowedChecks = allowedChecks
        }

        func allows() -> Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.checks += 1
            return self.active && (self.allowedChecks.map { self.checks <= $0 } ?? true)
        }

        func cancel() {
            self.lock.lock()
            self.active = false
            self.lock.unlock()
        }

        var checkCount: Int {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.checks
        }
    }

    private static func cancellationProbe(defaults: UserDefaults) -> Bool {
        let attempted = DispatchSemaphore(value: 0)
        let store = Self(account: "cancelled-mutation", defaults: defaults, currentGeneration: {
            attempted.signal()
            return "probe-cancellation"
        })
        defer { _ = store.storage.flushForProbe() }
        guard let id = store.create(.gif, name: "Original"), store.create(.gif, name: "Other") != nil,
              store.toggle(.gif, id: id, pack: Int64.min), store.toggle(.gif, id: id, pack: Int64.max) else { return false }
        store.renamePack(.gif, id: id, pack: Int64.min, name: "Original alias")
        guard store.storage.flushForProbe() else { return false }
        let original = store.snapshot()
        let revision = store.revision
        let key = store.storage.prefix + "snapshot"
        let persisted = defaults.data(forKey: key)
        while attempted.wait(timeout: .now()) == .success {}

        // The generation check signals from inside create, before its mutation-lock acquisition.
        // Revoke the owner while that lock is held, without disabling the plugin generation.
        let waiting = ProbeActivity()
        let result = ProbeResult()
        let finished = DispatchSemaphore(value: 0)
        store.storage.mutationLock.lock()
        DispatchQueue.global(qos: .utility).async {
            result.record(store.create(.gif, name: "Cancelled while waiting", whileActive: waiting.allows) == nil)
            finished.signal()
        }
        let reachedMutation = attempted.wait(timeout: .now() + 3) == .success
        waiting.cancel()
        store.storage.mutationLock.unlock()
        let completed = finished.wait(timeout: .now() + 3) == .success
        guard reachedMutation, completed, result.value, store.snapshot() == original, store.revision == revision else { return false }

        // Every public mutation must forward the owner gate. Allow entry, then revoke at its
        // publication check, including the All path and an otherwise successful empty replace.
        for operation in 0 ..< 12 {
            let activity = ProbeActivity(allowedChecks: 1)
            switch operation {
            case 0:
                guard store.create(.gif, name: "Cancelled", whileActive: activity.allows) == nil else { return false }
            case 1:
                store.rename(.gif, id: id, name: "Cancelled", whileActive: activity.allows)
            case 2:
                store.rename(.gif, id: "all", name: "Cancelled", whileActive: activity.allows)
            case 3:
                store.renamePack(.gif, id: id, pack: Int64.min, name: "Cancelled", whileActive: activity.allows)
            case 4:
                store.movePack(.gif, id: id, pack: Int64.min, delta: 1, whileActive: activity.allows)
            case 5:
                store.setAllHidden(.gif, true, whileActive: activity.allows)
            case 6:
                store.move(.gif, id: id, delta: 1, whileActive: activity.allows)
            case 7:
                store.remove(.gif, id: id, whileActive: activity.allows)
            case 8:
                store.remove(.gif, id: "all", whileActive: activity.allows)
            case 9:
                guard !store.toggle(.gif, id: id, file: EngineMedia.Id(namespace: 1, id: Int64.max), whileActive: activity.allows) else { return false }
            case 10:
                guard !store.replace([.gif: State()], whileActive: activity.allows) else { return false }
            default:
                guard !store.replace([:], whileActive: activity.allows) else { return false }
            }
            guard activity.checkCount == 2, store.snapshot() == original, store.revision == revision else { return false }
        }

        // Cancel after a local state change has actually been computed, before publication.
        let computing = ProbeActivity()
        let published = store.mutate(.gif, fallback: false, whileActive: computing.allows) { state in
            state.allName = "Cancelled during computation"
            computing.cancel()
            return (true, true)
        }
        guard !published, computing.checkCount == 2, store.snapshot() == original,
              store.revision == revision, store.storage.flushForProbe() else { return false }
        return defaults.data(forKey: key) == persisted
    }
    #endif
}

private func unique<Value: Hashable>(_ values: [Value]) -> [Value] {
    var seen = Set<Value>()
    return values.filter { seen.insert($0).inserted }
}
