import CryptoKit
import Foundation
import UIKit
import AyuPluginPython

private final class AyuPluginResourceAnchor: NSObject {}

public struct AyuInstalledPlugin: Codable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public var blockers: [String]
    // Findings from an older SDK must not prevent a fresh inspection after an update.
    var inspectionBuild: String? = nil
    static var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development" }
    var availableForBatchEnable: Bool { !isBusy && !isEnabled && blockers.isEmpty }
    public var isEnabled = false
    public var isBusy = false
    public var error: String?
    /// A source-verified native adapter, not an assertion that Android APIs executed.
    public var nativeAdapter: String?
    public var author: String? = nil
    public var description: String? = nil
    public var requirements: [String]? = nil
    public var icon: String? = nil
    /// `elyx` or `eaf` when the stored bytes are a package archive; nil for a `.plugin` source.
    public var packageExtension: String? = nil
    public var status: String {
        if self.isBusy { return "Выполняется операция…" }
        if self.isEnabled { return self.error == nil ? (self.nativeAdapter == nil ? "Включён" : "Включён · нативный адаптер") : "Включён · ошибка" }
        if !self.blockers.isEmpty { return "Не поддерживается этой сборкой" }
        return self.error == nil ? "Выключен" : "Ошибка · выключен"
    }
}

public struct AyuPluginSetting: Sendable {
    public let descriptor: AyuBridgeValue
    public var value: AyuBridgeValue
    // Bound by the host, including for rows with no callbacks.
    let pythonGeneration: String?
    let adapterInstance: UUID?
    init(descriptor: AyuBridgeValue, value: AyuBridgeValue, pythonGeneration: String? = nil, adapterInstance: UUID? = nil) {
        self.descriptor = descriptor
        self.value = value
        self.pythonGeneration = pythonGeneration
        self.adapterInstance = adapterInstance
    }
    public var type: String { self.descriptor["type"].string ?? "Unknown" }
    public var key: String? { self.descriptor["key"].string }
    var isDynamicSwitch: Bool { self.type == "Switch" && self.descriptor["current_value"].bool != nil }
    public var text: String { String((self.descriptor["text"].string ?? self.type).prefix(256)) }
    public var isSecret: Bool { ["key", "token", "password", "secret"].contains { self.key?.lowercased().contains($0) == true } }
}

/// Read-only inspection of the exact bytes shown in the installation sheet.
/// Previewing does not persist, authorize or execute plugin code.
public struct AyuPluginImportPreview: Sendable {
    public let plugin: AyuInstalledPlugin
    public let author: String
    public let description: String
    public let requirements: [String]
    public let sourceSHA256: String
    public let isUpdate: Bool
    public let batchBlockers: [AyuPluginBatchBlocker]
}

@MainActor public final class AyuPluginService {
    public static let shared: AyuPluginService = {
        let application = AyuPluginApplicationBridge.shared
        let provider = AyuPluginMenuHostProvider(application: application)
        do { return AyuPluginService(provider: provider, classRegistry: try application.classRegistry()) }
        catch { preconditionFailure("Invalid compiled application adapters") }
    }()
    nonisolated public static let didChange = Notification.Name("AyuPluginServiceDidChange")
    nonisolated static let groupMentionsID = "group_mentions"
    nonisolated static let groupMentionsSHA256 = "25ae71486b29481d57cc36eaf40e931522a655227d2870dfc898174b8d96f28e"
    nonisolated static let unsupportedBlocker = "Плагин требует возможности, которые ещё не реализованы в этой версии iOS-моста."
    nonisolated static let missingVersion = "—"
    /// Shown when the plugin's callback queue was full and a delivery was discarded.
    nonisolated static let deliveryOverflowMessage = "Очередь обратных вызовов плагина переполнена: часть событий отброшена. Плагин остаётся включённым."
    nonisolated public static let packageExtensions = ["elyx", "eaf"]
    public private(set) var plugins: [AyuInstalledPlugin] = []
    public private(set) var startupError: String?
    public let host: AyuPluginNativeHost
    let registry: AyuPluginRegistryBridge
    private let runtime = APBPythonRuntime()
    private let relay: AyuPluginRuntimeRelay
    private let sendHookSource: AyuPluginSendHookSource?
    private let chatLifecycle: AyuPluginChatLifecycle?
    private let screenLifecycle: AyuPluginScreenLifecycle?
    private let defaults: UserDefaults
    private let root: URL
    private let batchLogRoot: URL
    private var cachedLatestBatchLogURL: URL?
    private var preparation: Task<Void, Error>?
    private var runtimePreparation: Task<Void, Error>?
    private var atmosphericAdapter: AyuAtmosphericPluginAdapter?
    private var nativeAdapters: [String: AyuNativePluginAdapter] = [:]
    private var pending: Set<String> = []
    private var pendingImportSlots = 0
    private var currentBatchID: String?
    private var classes: Set<String> = []
    private var modules: Set<String> = []
    private var pythonGenerations: [String: String] = [:]
    private var appInForeground = false
    private var appIsActive = false
    nonisolated private static let maximumBytes = 1_048_576
    nonisolated public static let maximumSourceBytes = 4_194_304
    /// The SDK's archive bound (`_ayu_packages.MAX_ARCHIVE_BYTES`).
    nonisolated public static let maximumPackageBytes = 67_108_864

    public init(defaults: UserDefaults = .standard, provider: AyuPluginHostProvider = AyuUnsupportedPluginHostProvider(), classRegistry: AyuBridgeClassRegistry = .standard, limits: AyuPluginBridgeLimits = AyuPluginBridgeLimits()) {
        let relay = AyuPluginRuntimeRelay()
        self.relay = relay; self.defaults = defaults
        let registry = AyuPluginRegistryBridge()
        self.registry = registry
        self.sendHookSource = provider as? AyuPluginSendHookSource
        let lifecycle = (provider as? AyuPluginMenuHostProvider).map(AyuPluginChatLifecycle.init)
        self.chatLifecycle = lifecycle
        let screens = lifecycle.map { AyuPluginScreenLifecycle($0) }
        self.screenLifecycle = screens
        let lifecycleProvider: AyuPluginHostProvider
        if let screens { lifecycleProvider = screens }
        else if let lifecycle { lifecycleProvider = lifecycle }
        else { lifecycleProvider = provider }
        let registryProvider = AyuPluginRegistryHostProvider(base: lifecycleProvider, registry: registry)
        self.host = AyuPluginNativeHost(defaults: defaults, provider: registryProvider, classRegistry: classRegistry, limits: limits, trustedOwner: { nil }, callback: { owner, callback, arguments in relay.deliver(owner, callback, arguments) }, delivery: { relay.deliver($0) })
        self.root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AyuPlugins", isDirectory: true)
        self.batchLogRoot = self.root.appendingPathComponent("BatchLogs", isDirectory: true)
        relay.attach(self.runtime) { [weak self] owner, generation, problem in Task { @MainActor in
            guard let self, let generation, self.pythonGenerations[owner] == generation,
                  self.plugins.contains(where: { $0.id == owner && $0.isEnabled && !$0.isBusy }) else { return }
            switch problem {
            case .handler: self.update(owner) { $0.error = "Ошибка обработчика Python. Плагин остаётся включённым; его можно выключить." }
            case .overflow: self.update(owner) { $0.error = Self.deliveryOverflowMessage }
            }
        } }
        registry.bind(self.registryScreens())
        AyuPluginMenuBridge.shared.invokeCallback = { [weak self] owner, callbackID, arguments in
            guard let self else { return nil }
            return await self.menuCallbackResult(owner, callbackID: callbackID, arguments: arguments)
        }
        // Telegram hook answers use the same generation-checked relay as menu conditions.
        AyuPluginTelegramBridge.shared.setAnswerInvoker { [weak self] owner, callbackID, arguments, completion in
            Task { @MainActor in
                guard let self else { completion(nil); return }
                completion(await self.menuCallbackResult(owner, callbackID: callbackID, arguments: arguments))
            }
        }
    }

    public enum Failure: LocalizedError, Sendable {
        case resources, pythonResources, sdkResources, runtimeStartup, sdkStartup, runtimeQueue
        case source, identity, duplicate, storage, inactive, busy, runtime, protocolError, operation(String)
        case sourceMissing, sourceDenied, sourceRead, sourceHandles
        case sourceChanged, updateRequiresDisable
        case unsupportedPlugin
        public var errorDescription: String? {
            switch self {
            case .resources: return "Не удалось найти встроенный тестовый плагин."
            case .pythonResources: return "Не найдена стандартная библиотека Python: AyuPythonResources.bundle/python."
            case .sdkResources: return "Не найден SDK плагинов: AyuPluginSDK.bundle/Python."
            case .runtimeStartup: return "Не удалось запустить встроенный Python. Перезапустите приложение; если ошибка повторится, сообщите номер сборки."
            case .sdkStartup: return "Встроенный Python не смог загрузить SDK плагинов. Сообщите номер сборки."
            case .runtimeQueue: return "Очередь Python заполнена. Дождитесь завершения текущих операций."
            case .source: return "Нужен обычный UTF-8 файл .plugin размером до 4 МиБ или пакет .elyx/.eaf размером до 64 МиБ."
            case .sourceMissing: return "Файл больше недоступен. Выберите его заново."
            case .sourceDenied: return "Система не разрешила чтение файла."
            case .sourceRead: return "Не удалось прочитать файл."
            case .sourceHandles: return "Система не может открыть ещё один файл."
            case .identity: return "Неверный идентификатор плагина или метаданные."
            case .duplicate: return "Плагин с таким идентификатором уже установлен. Сначала удалите его."
            case .sourceChanged: return "Файл изменился после просмотра. Откройте его заново перед установкой."
            case .updateRequiresDisable: return "Выключите плагин перед обновлением. Его настройки сохранятся."
            case .storage: return "Не удалось безопасно прочитать или сохранить плагин."
            case .inactive: return "Сначала включите плагин."
            case .busy: return "Дождитесь завершения текущей операции."
            case .runtime: return "Python отклонил операцию. Проверьте зависимости и поддерживаемые API."
            case .protocolError: return "SDK вернул неподдерживаемый формат данных."
            case .unsupportedPlugin: return AyuPluginService.unsupportedBlocker
            case .operation("STALE_SETTING"): return "Плагин перезапущен. Откройте настройки заново."
            case .operation("SETTING_DISABLED"): return "Эта настройка отключена."
            case let .operation(code): return "Операция моста отклонена: \(code)."
            }
        }
    }

    public func prepare() async throws {
        if let preparation = self.preparation { return try await preparation.value }
        let task = Task { @MainActor in
            let root = self.root
            self.plugins = try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                guard (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw Failure.storage }
                // Archives a previous process staged and never installed.
                try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true))
                let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return AyuPluginCapacity.boundedMetadataURLs(files).compactMap { url -> AyuInstalledPlugin? in
                    guard let data = try? Self.read(url, limit: 65_536), var record = try? JSONDecoder().decode(AyuInstalledPlugin.self, from: data), Self.validID(record.id), url.deletingPathExtension().lastPathComponent == record.id else { return nil }
                    record.isEnabled = false; record.isBusy = false; record.error = nil
                    if record.inspectionBuild != AyuInstalledPlugin.currentBuild { record.blockers = [] }
                    record.nativeAdapter = nil
                    // Recheck bytes instead of trusting saved native-adapter metadata.
                    let sourceURL = root.appendingPathComponent(record.id + ".plugin")
                    if record.id == AyuAtmosphericPluginAdapter.pluginID {
                        if let source = try? Self.read(sourceURL, limit: Self.maximumSourceBytes),
                           let verified = AyuAtmosphericPluginAdapter.record(for: source) {
                            record = verified
                        } else {
                            record.nativeAdapter = nil
                            record.blockers = ["Нативный адаптер требует исходный Atmospheric Snow 1.0.1 с проверенной контрольной суммой."]
                        }
                    } else if AyuNativePluginCatalog.descriptor(id: record.id) != nil {
                        if let ext = record.packageExtension, Self.packageExtensions.contains(ext),
                           let digest = try? Self.packageDigest(root.appendingPathComponent(record.id + "." + ext)),
                           let verified = AyuNativePluginCatalog.packageRecord(extension: ext, sha256: digest), verified.id == record.id {
                            record = verified
                        } else if record.packageExtension == nil, let source = try? Self.read(sourceURL, limit: Self.maximumSourceBytes),
                           let verified = AyuNativePluginCatalog.record(for: source), verified.id == record.id {
                            record = verified
                        } else if record.id == "NoColorButton", record.packageExtension == nil,
                                  let source = try? Self.read(sourceURL, limit: Self.maximumSourceBytes), AyuNativePluginCatalog.usesSDK(source) {
                            record.blockers = []
                        } else {
                            record.nativeAdapter = nil
                            record.blockers = [AyuNativePluginCatalog.blocker(for: record.id)]
                        }
                    } else if let packageExtension = record.packageExtension {
                        // The archive is inspected by Python at explicit enable, never here.
                        record.nativeAdapter = nil
                        let archive = root.appendingPathComponent(record.id + "." + packageExtension)
                        if !Self.packageExtensions.contains(packageExtension) || (try? Self.requireRegularFile(archive)) == nil {
                            record.blockers = ["Архив пакета недоступен."]
                        }
                    } else {
                        record.nativeAdapter = nil
                        if let source = try? Self.read(sourceURL, limit: Self.maximumSourceBytes),
                           String(data: source, encoding: .utf8) != nil {
                            if let verified = Self.pinnedPythonRecord(for: source) { record = verified }
                        } else {
                            record.blockers = ["Исходник недоступен или не является допустимым UTF-8 файлом .plugin."]
                        }
                    }
                    return record
                }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }.value
            self.changed()
        }
        self.preparation = task
        do { try await task.value } catch { self.startupError = (error as? Failure)?.localizedDescription ?? Failure.storage.localizedDescription; self.changed(); throw error }
    }

    /// Python remains lazy: the pinned Atmospheric Snow adapter never starts an interpreter.
    private func prepareRuntime() async throws {
        if let task = self.runtimePreparation { return try await task.value }
        // Resolve before caching a task: a resource lookup failure did not start
        // Python and must not become a permanently cached interpreter failure.
        guard let home = Self.resource(.pythonHome) else { throw Failure.pythonResources }
        guard let sdk = Self.resource(.sdk) else { throw Failure.sdkResources }
        let task = Task { @MainActor in
            _ = try await self.complete(starting: true) { done in self.runtime.start(pythonHome: home.path, sdkPath: sdk.path, dispatchHandler: { [host = self.host] owner, request in host.dispatch(request, owner: owner) }, completion: done) }
            let caps = try await self.command("runtime.capabilities", owner: "inspector", arguments: [:], bootstrap: true)
            self.classes = Set(caps["classes"].array?.compactMap(\.string) ?? caps["classes"].object?.keys.map { $0 } ?? [])
            self.modules = Set(caps["modules"].array?.compactMap(\.string) ?? [])
        }
        self.runtimePreparation = task
        // Once native startup was attempted, retain failures until process exit.
        // CPython may already own the process even when importing the SDK failed.
        try await task.value
    }

    public func previewPlugin(from url: URL) async throws -> AyuPluginImportPreview {
        try await self.prepare()
        let source = try await Self.importSource(from: url, root: self.root)
        defer { Self.discard(source) }
        let (record, report) = try await self.inspect(source)
        let metadata = report["metadata"]
        return AyuPluginImportPreview(plugin: record,
            author: record.author ?? String((metadata["__author__"].string ?? "").prefix(256)),
            description: record.description ?? String((metadata["__description__"].string ?? "").prefix(8192)),
            requirements: record.requirements ?? [],
            sourceSHA256: source.sha256,
            isUpdate: self.plugins.contains(where: { $0.id == record.id }),
            batchBlockers: Self.batchBlockers(record: record, report: report))
    }

    /// Re-inspects the selected bytes before committing. Updating preserves the
    /// existing settings namespace and always leaves the new version disabled.
    public func importPlugin(from url: URL, replacingExisting: Bool = false, expectedSHA256: String? = nil) async throws {
        try await self.prepare()
        let source = try await Self.importSource(from: url, root: self.root)
        defer { Self.discard(source) }
        if let expectedSHA256, source.sha256 != expectedSHA256 { throw Failure.sourceChanged }
        let (record, _) = try await self.inspect(source)
        try await self.install(source, record: record, replacingExisting: replacingExisting)
    }

    /// Reserve only at commit time. The inspected value owns the text or private archive,
    /// so a batch never has to reopen a picker URL or repeat preflight to install it.
    private func install(_ source: ImportedSource, record: AyuInstalledPlugin, replacingExisting: Bool) async throws {
        if let existing = self.plugins.first(where: { $0.id == record.id }) {
            guard replacingExisting else { throw Failure.duplicate }
            guard !existing.isBusy else { throw Failure.busy }
            guard !existing.isEnabled else { throw Failure.updateRequiresDisable }
        } else {
            guard !replacingExisting else { throw Failure.identity }
            guard AyuPluginCapacity.canReserveImport(installed: self.plugins.count, pending: self.pendingImportSlots) else { throw Failure.operation("RESOURCE_LIMIT") }
        }
        guard self.pending.insert(record.id).inserted else { throw Failure.busy }
        defer { self.pending.remove(record.id) }
        if replacingExisting { try self.begin(record.id) } else { self.pendingImportSlots += 1 }
        defer { if !replacingExisting { self.pendingImportSlots -= 1 } }
        let root = self.root
        do {
            try await Task.detached(priority: .utility) {
                try Self.store(source, record: record, root: root, replacingExisting: replacingExisting)
            }.value
        } catch {
            if replacingExisting { self.finish(record.id) }
            throw (error as? Failure) ?? Failure.storage
        }
        if replacingExisting { self.plugins.removeAll { $0.id == record.id } }
        var low = 0, high = self.plugins.count
        while low < high {
            let mid = (low + high) / 2
            if self.plugins[mid].name.localizedCaseInsensitiveCompare(record.name) == .orderedDescending { high = mid }
            else { low = mid + 1 }
        }
        self.plugins.insert(record, at: low)
        self.changed()
    }

    /// Bytes selected for import, or the stored bytes of an installed plugin. A selected package is
    /// first copied into the store's staging directory, so the archive that was hashed and inspected
    /// is the file that gets installed.
    private enum ImportedSource: Sendable {
        case plugin(String, AyuPluginSourceDigest)
        case package(archive: URL, fileExtension: String, sha256: String)
        var sha256: String {
            switch self {
            case let .plugin(_, digest): return digest.raw
            case let .package(_, _, sha256): return sha256
            }
        }

        func descriptor(for id: String) -> AyuNativePluginDescriptor? {
            switch self {
            case let .plugin(_, digest):
                guard let match = AyuNativePluginCatalog.descriptor(for: digest), match.id == id else { return nil }
                return match
            case let .package(_, ext, digest):
                guard let match = AyuNativePluginCatalog.descriptor(id: id, digest: digest), match.packageExtension == ext else { return nil }
                return match
            }
        }
    }

    nonisolated private static let stagingDirectoryName = "Staging"

    nonisolated private static func importSource(from url: URL, root: URL) async throws -> ImportedSource {
        try await Task.detached(priority: .utility) {
            let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let fileExtension = url.pathExtension.lowercased()
            if Self.packageExtensions.contains(fileExtension) {
                let staged = try Self.stageFile(url, fileExtension: fileExtension, directory: Self.stagingDirectory(root))
                return .package(archive: staged.url, fileExtension: fileExtension, sha256: staged.sha256)
            }
            guard fileExtension == "plugin" else { throw Failure.source }
            return try Self.readPlugin(url)
        }.value
    }

    nonisolated private static func readPlugin(_ url: URL) throws -> ImportedSource {
        let bytes = try Self.read(url, limit: Self.maximumSourceBytes)
        guard !bytes.isEmpty, let text = String(data: bytes, encoding: .utf8) else { throw Failure.source }
        return .plugin(text, AyuPluginSourceDigest(bytes))
    }

    /// Removes a staged archive that was not installed. An installed one has already been moved away.
    nonisolated private static func discard(_ source: ImportedSource) {
        guard case let .package(archive, _, _) = source else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: archive) }
    }

    nonisolated private static func stagingDirectory(_ root: URL) throws -> URL {
        let staging = root.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        guard try staging.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.storage }
        return staging
    }

    /// Stream the picker file once. Enforce both budgets against bytes actually read.
    nonisolated private static func stageFile(_ url: URL, fileExtension: String, directory: URL,
                                              remainingBytes: Int = AyuPluginService.maximumPackageBytes) throws -> (url: URL, sha256: String, bytes: Int) {
        let limit = fileExtension == "plugin" ? Self.maximumSourceBytes : Self.maximumPackageBytes
        try Self.requireRegularFile(url)
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: url) } catch { throw Self.readFailure(error) }
        defer { try? input.close() }
        let destination = directory.appendingPathComponent(UUID().uuidString.lowercased() + "." + fileExtension)
        let output: FileHandle
        do {
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.storage }
            output = try FileHandle(forWritingTo: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw Failure.storage
        }
        do {
            var hasher = SHA256(), total = 0
            while true {
                let chunk: Data
                do { chunk = try input.read(upToCount: min(1_048_576, remainingBytes - total + 1)) ?? Data() } catch { throw Self.readFailure(error) }
                if chunk.isEmpty { break }
                total += chunk.count
                guard total <= limit else { throw Failure.source }
                guard total <= remainingBytes else { throw Failure.operation("BATCH_BYTES") }
                hasher.update(data: chunk)
                do { try output.write(contentsOf: chunk) } catch { throw Failure.storage }
            }
            guard total > 0 else { throw Failure.source }
            do { try output.close() } catch { throw Failure.storage }
            return (destination, hasher.finalize().map { String(format: "%02x", $0) }.joined(), total)
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// SHA-256 of a stored archive, read in pieces.
    nonisolated private static func packageDigest(_ url: URL) throws -> String {
        do { return try Self.hashArchive(url) } catch { throw Self.readFailure(error) }
    }

    nonisolated private static func hashArchive(_ url: URL) throws -> String {
        try Self.requireRegularFile(url)
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hasher = SHA256(), total = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            total += chunk.count
            guard total <= Self.maximumPackageBytes else { throw Failure.source }
            hasher.update(data: chunk)
        }
        guard total > 0 else { throw Failure.source }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Replaces one plugin's stored bytes and metadata. A failed step restores the previous version,
    /// and settings are never touched here. The previous bytes are set aside by rename, so an
    /// archive is never held in memory.
    nonisolated private static func store(_ source: ImportedSource, record: AyuInstalledPlugin, root: URL, replacingExisting: Bool) throws {
        let manager = FileManager.default
        let metadataURL = root.appendingPathComponent(record.id + ".json")
        let stored = (["plugin"] + Self.packageExtensions).map { root.appendingPathComponent(record.id + "." + $0) }
            .filter { manager.fileExists(atPath: $0.path) }
        var previous: (url: URL, parked: URL, metadata: Data)?
        if replacingExisting {
            guard stored.count == 1 else { throw Failure.storage }
            try Self.requireRegularFile(stored[0])
            let parked = try Self.stagingDirectory(root).appendingPathComponent(UUID().uuidString.lowercased() + ".previous")
            previous = (stored[0], parked, try Self.read(metadataURL, limit: 65_536))
        } else {
            guard stored.isEmpty, !manager.fileExists(atPath: metadataURL.path) else { throw Failure.duplicate }
        }
        var storedRecord = record
        storedRecord.inspectionBuild = AyuInstalledPlugin.currentBuild
        let metadata = try JSONEncoder().encode(storedRecord)
        guard metadata.count <= 65_536 else { throw Failure.operation("METADATA_QUOTA") }
        let target = root.appendingPathComponent(record.id + "." + (record.packageExtension ?? "plugin"))
        if let previous { try manager.moveItem(at: previous.url, to: previous.parked) }
        do {
            switch source {
            case let .plugin(text, _): try Data(text.utf8).write(to: target, options: .atomic)
            case let .package(archive, _, _): try manager.moveItem(at: archive, to: target)
            }
            try metadata.write(to: metadataURL, options: .atomic)
        } catch {
            try? manager.removeItem(at: target)
            if let previous {
                try manager.moveItem(at: previous.parked, to: previous.url)
                try previous.metadata.write(to: metadataURL, options: .atomic)
            }
            throw Failure.storage
        }
        if let previous { try? manager.removeItem(at: previous.parked) }
    }

    /// `<Application Support>/AyuPluginFiles/plugins/ElyxPlugins/<id>`, where the SDK unpacks a package.
    /// A link in place of one of the directories is left alone and reported.
    nonisolated private static func removeUnpackedPackage(_ id: String) throws {
        var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for component in ["AyuPluginFiles", "plugins", "ElyxPlugins"] {
            directory.appendPathComponent(component, isDirectory: true)
            guard let flags = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
            guard flags.isDirectory == true, flags.isSymbolicLink != true else { throw Failure.storage }
        }
        let unpacked = directory.appendingPathComponent(id, isDirectory: true)
        guard (try? unpacked.resourceValues(forKeys: [.isSymbolicLinkKey])) != nil else { return }
        try FileManager.default.removeItem(at: unpacked)
    }

    nonisolated private static func requireRegularFile(_ url: URL) throws {
        guard url.isFileURL else { throw Failure.source }
        do {
            let flags = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink != true else { throw Failure.source }
        } catch { throw Self.readFailure(error) }
    }

    /// File access errors must not be mistaken for Python exceptions. Never log paths or error text.
    nonisolated static func readFailure(_ error: Error) -> Failure {
        if let failure = error as? Failure { return failure }
        let fileError = error as NSError
        if fileError.domain == NSCocoaErrorDomain {
            switch fileError.code {
            case CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue: return .sourceMissing
            case CocoaError.fileReadNoPermission.rawValue: return .sourceDenied
            default: break
            }
        }
        let cause = fileError.userInfo[NSUnderlyingErrorKey] as? NSError ?? fileError
        if cause.domain == NSPOSIXErrorDomain {
            switch cause.code {
            case Int(ENOENT): return .sourceMissing
            case Int(EPERM), Int(EACCES): return .sourceDenied
            case Int(EMFILE), Int(ENFILE): return .sourceHandles
            default: break
            }
        }
        return .sourceRead
    }

    /// Call only after the user explicitly trusts this installed plugin for this process.
    public func enable(_ id: String) async throws { _ = try await self.enable(id, phaseReporter: { _, _ in }) }

    private func enable(_ id: String, phaseReporter: AyuPluginBatchRunner.PhaseReporter) async throws -> AyuPluginBatchLoadContext {
        try await self.prepare()
        if self.plugins.contains(where: { $0.id == id && $0.isEnabled && !$0.isBusy }) {
            return AyuPluginBatchLoadContext(sourceSHA256: nil, pluginVersion: nil, blockers: [])
        }
        try self.begin(id)
        defer { self.finish(id) }
        let packageExtension = self.plugins.first(where: { $0.id == id })?.packageExtension
        let url = self.root.appendingPathComponent(id + "." + (packageExtension ?? "plugin"))
        do {
            try await phaseReporter(.readSource, nil)
            let source: ImportedSource = try await Task.detached(priority: .utility) {
                if let packageExtension {
                    guard Self.packageExtensions.contains(packageExtension) else { throw Failure.source }
                    return .package(archive: url, fileExtension: packageExtension, sha256: try Self.packageDigest(url))
                }
                return try Self.readPlugin(url)
            }.value
            let sourceSHA256 = source.sha256
            var context = AyuPluginBatchLoadContext(sourceSHA256: sourceSHA256, pluginVersion: nil, blockers: [])
            try await phaseReporter(.inspect, context)
            let (inspection, report) = try await self.inspect(source)
            let blockers = Self.batchBlockers(record: inspection, report: report)
            context = AyuPluginBatchLoadContext(sourceSHA256: sourceSHA256, pluginVersion: inspection.version, blockers: blockers)
            try await phaseReporter(.inspect, context)
            guard inspection.id == id else { throw Failure.identity }
            self.update(id) { $0.blockers = inspection.blockers; $0.error = nil; $0.nativeAdapter = inspection.nativeAdapter }
            guard inspection.blockers.isEmpty else { throw Failure.operation("UNSUPPORTED_API") }
            if inspection.nativeAdapter == AyuAtmosphericPluginAdapter.adapterID {
                try await phaseReporter(.nativeEnable, context)
                let adapter = AyuAtmosphericPluginAdapter(defaults: self.defaults, reportError: { [weak self] message in
                    self?.update(id) { $0.error = message }
                })
                try adapter.enable()
                self.atmosphericAdapter = adapter
                self.update(id) { $0.isEnabled = true; $0.nativeAdapter = inspection.nativeAdapter }
                return context
            }
            if let adapterID = inspection.nativeAdapter {
                guard let descriptor = source.descriptor(for: id), adapterID == descriptor.adapterID else { throw Failure.sourceChanged }
                try await phaseReporter(.nativeEnable, context)
                let adapter = descriptor.make(self.defaults, AyuNativePluginReporter { [weak self] message in
                    self?.update(id) { $0.error = message }
                })
                if case let .plugin(text, digest) = source {
                    adapter.verifiedSource = digest.raw == descriptor.sha256 ? text : text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
                }
                try adapter.enable()
                self.nativeAdapters[id] = adapter
                self.update(id) { $0.isEnabled = true; $0.nativeAdapter = inspection.nativeAdapter }
                return context
            }
            try await phaseReporter(.runtimePrepare, context)
            try await self.prepareRuntime()
            try await phaseReporter(.runtimeLoad, context)
            let loaded: AyuBridgeValue
            switch source {
            case let .plugin(source, _):
                let json = try await self.complete { self.runtime.load(source: source, filename: id + ".plugin", completion: $0) }
                loaded = try self.decode(json)
            case let .package(archive, fileExtension, _):
                let json = try await self.complete { self.runtime.loadPackage(path: archive.path, filename: id + "." + fileExtension, completion: $0) }
                loaded = try self.decode(json)
            }
            guard loaded["plugin_id"].string == id, let generation = loaded["generation"].string,
                  generation.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw Failure.protocolError }
            self.pythonGenerations[id] = generation
            self.update(id) { $0.isEnabled = true }
            self.relay.event(id, generation: generation, name: "START")
            if self.appIsActive { self.relay.event(id, generation: generation, name: "RESUME") }
            return context
        } catch {
            try? await phaseReporter(.cleanup, nil)
            self.pythonGenerations.removeValue(forKey: id)
            // Also handle a successful load followed by a malformed result: revoke both layers.
            if id == AyuAtmosphericPluginAdapter.pluginID {
                self.atmosphericAdapter?.disable(); self.atmosphericAdapter = nil
            }
            self.nativeAdapters.removeValue(forKey: id)?.disable()
            self.relay.cancel(id)
            if self.runtimePreparation != nil { _ = try? await self.complete { self.runtime.unload(pluginID: id, completion: $0) } }
            await self.detach(id); self.relay.cancel(id); self.update(id) { $0.isEnabled = false; $0.error = self.message(error) }; throw error
        }
    }

    /// Batch consent is supplied by the manager. Plugin owners still pass through
    /// the normal begin/finish and generation cleanup paths one at a time.
    public func enableBatch(_ ids: [String], isCancelled: @escaping @MainActor () -> Bool = { false },
                            progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> AyuPluginBatchSummary {
        try await self.prepare()
        guard self.currentBatchID == nil else { throw Failure.busy }
        let batchID = UUID().uuidString.lowercased()
        self.currentBatchID = batchID
        defer { self.currentBatchID = nil }
        let journal = AyuPluginBatchJournal(root: self.batchLogRoot, sourceRoot: self.root, batchID: batchID)
        self.cachedLatestBatchLogURL = journal.url
        let summary = try await AyuPluginBatchRunner.run(ids: ids, journal: journal,
            isEnabled: { id in self.plugins.contains(where: { $0.id == id && $0.isEnabled }) },
            isCancelled: isCancelled,
            pluginName: { id in self.plugins.first(where: { $0.id == id })?.name ?? "[redacted]" },
            diagnostic: Self.batchDiagnostic,
            progress: progress,
            enable: { id, report in
                let context = try await self.enable(id, phaseReporter: report)
                return AyuPluginBatchLoadResult(generation: self.pythonGenerations[id], context: context)
            })
        return summary
    }

    /// Application Support path for the most recent report. Directory metadata
    /// is enumerated on a utility executor and cached by the manager.
    public func latestBatchLog() async throws -> URL? {
        let root = self.batchLogRoot
        if let cachedLatestBatchLogURL {
            let isReadable = await Task.detached(priority: .utility) {
                (try? AyuPluginBatchJournal.readReport(at: cachedLatestBatchLogURL, within: root)) != nil
            }.value
            return isReadable ? cachedLatestBatchLogURL : nil
        }
        let latest = try await Task.detached(priority: .utility) { try AyuPluginBatchJournal.latestReport(in: root) }.value
        self.cachedLatestBatchLogURL = latest
        return latest
    }
    /// Opens only a validated generated report inside the private log directory.
    public func batchLogData(at url: URL) async throws -> Data {
        let root = self.batchLogRoot
        return try await Task.detached(priority: .utility) { try AyuPluginBatchJournal.readReport(at: url, within: root) }.value
    }

    /// The picker and the confirmation sheet may go away before a large batch is inspected.
    /// This private directory owns all copies until installation, cancellation or dismissal.
    final class StagedBatch: Sendable {
        fileprivate enum File: Sendable {
            case ready(URL, String)
            case unavailable(AyuPluginBatchDiagnostic)
        }
        fileprivate let files: [(name: String, file: File)]
        private let directory: URL

        fileprivate init(directory: URL, files: [(name: String, file: File)]) {
            self.directory = directory
            self.files = files
        }

        deinit {
            let directory = self.directory
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
        }
    }

    /// Start copying immediately upon selection. No preflight, installation or plugin code here.
    func stageBatch(_ urls: [URL], isCancelled: @MainActor () -> Bool = { false }) async throws -> StagedBatch {
        guard !urls.isEmpty, urls.count <= AyuPluginCapacity.maximumInstalledPlugins else { throw Failure.operation("RESOURCE_LIMIT") }
        try await self.prepare()
        let root = self.root
        let directory = try await Task.detached(priority: .userInitiated) {
            do {
                let path = try Self.stagingDirectory(root).appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
                return path
            } catch { throw Failure.storage }
        }.value
        var remaining = AyuPluginCapacity.maximumSelectionBytes
        var files: [(name: String, file: StagedBatch.File)] = []
        for url in urls {
            let name = Self.safeImportFileName(url)
            if Task.isCancelled || isCancelled() {
                files.append((name, .unavailable(.cancelled)))
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard ext == "plugin" || Self.packageExtensions.contains(ext) else {
                files.append((name, .unavailable(.unsupportedExtension)))
                continue
            }
            do {
                let copy = try await Task.detached(priority: .userInitiated) { [remaining] in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try Self.stageFile(url, fileExtension: ext, directory: directory, remainingBytes: remaining)
                }.value
                remaining -= copy.bytes
                files.append((name, .ready(copy.url, copy.sha256)))
            } catch { files.append((name, .unavailable(Self.batchDiagnostic(error)))) }
        }
        return StagedBatch(directory: directory, files: files)
    }

    /// Batch and single-file imports share the commit checks. Only a separately
    /// confirmed single-file import can replace an installed ID.
    public func importBatch(from urls: [URL], isCancelled: @escaping @MainActor () -> Bool = { false },
                            progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> AyuPluginBatchSummary {
        guard self.currentBatchID == nil else { throw Failure.busy }
        let selection = try await self.stageBatch(urls, isCancelled: isCancelled)
        return try await self.importBatch(selection, isCancelled: isCancelled, progress: progress)
    }

    func importBatch(_ selection: StagedBatch, isCancelled: @MainActor () -> Bool = { false },
                     progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> AyuPluginBatchSummary {
        guard self.currentBatchID == nil else { throw Failure.busy }
        defer { withExtendedLifetime(selection) {} }
        let batchID = UUID().uuidString.lowercased()
        self.currentBatchID = batchID
        defer { self.currentBatchID = nil }
        let journal = AyuPluginBatchJournal(root: self.batchLogRoot, sourceRoot: self.root, batchID: batchID)
        self.cachedLatestBatchLogURL = journal.url
        let started = ProcessInfo.processInfo.systemUptime
        var summary = AyuPluginBatchSummary(batchID: batchID, requested: selection.files.count, logPath: journal.url.lastPathComponent)
        try await journal.open()
        try await journal.append(phase: .batch, result: "import_started", totals: summary)
        var logFailed = false
        let existing = Set(self.plugins.map(\.id))
        for (index, item) in selection.files.enumerated() {
            let fileName = item.name
            defer { progress(index + 1, summary.requested) }
            let file: StagedBatch.File = Task.isCancelled || isCancelled() ? .unavailable(.cancelled) : item.file
            switch file {
            case let .unavailable(reason):
                let result: String
                switch reason {
                case .cancelled: summary.cancelled += 1; result = "cancelled"
                case .unsupportedExtension: summary.skipped += 1; result = "skipped"
                default: summary.failed += 1; result = "failed"
                }
                do { try await journal.append(fileName: fileName, phase: .readSource, result: result, diagnostic: reason, fileIndex: index + 1) }
                catch { logFailed = true }
                continue
            case .ready: break
            }
            guard case let .ready(url, digest) = file else { continue }
            let itemStarted = ProcessInfo.processInfo.systemUptime
            var phase = AyuPluginBatchPhase.readSource
            var pluginID: String?
            var pluginName: String?
            var context: AyuPluginBatchLoadContext?
            do {
                context = AyuPluginBatchLoadContext(sourceSHA256: digest, pluginVersion: nil, blockers: [])
                try await journal.append(fileName: fileName, phase: phase, result: "started", context: context, fileIndex: index + 1)
                let source: ImportedSource = try await Task.detached(priority: .utility) {
                    if url.pathExtension == "plugin" { return try Self.readPlugin(url) }
                    return .package(archive: url, fileExtension: url.pathExtension, sha256: try Self.packageDigest(url))
                }.value
                guard source.sha256 == digest else { throw Failure.sourceChanged }
                phase = .inspect
                try await journal.append(fileName: fileName, phase: phase, result: "started", context: context, fileIndex: index + 1)
                let (record, report) = try await self.inspect(source)
                pluginID = record.id
                pluginName = record.name
                context = AyuPluginBatchLoadContext(sourceSHA256: source.sha256,
                    pluginVersion: record.version, blockers: Self.batchBlockers(record: record, report: report))
                try await journal.append(pluginID: pluginID, pluginName: pluginName, fileName: fileName,
                    phase: .inspect, result: "validated_disabled", context: context, fileIndex: index + 1)
                phase = .importPlugin
                if self.plugins.contains(where: { $0.id == record.id }) { throw Failure.duplicate }
                try await journal.append(pluginID: pluginID, pluginName: pluginName, fileName: fileName,
                    phase: phase, result: "started", context: context, fileIndex: index + 1)
                try await self.install(source, record: record, replacingExisting: false)
                summary.succeeded += 1
                do {
                    try await journal.append(pluginID: pluginID, pluginName: pluginName, fileName: fileName,
                        phase: phase, result: "installed_disabled", durationMilliseconds: Self.elapsedMilliseconds(since: itemStarted),
                        context: context, fileIndex: index + 1)
                } catch { logFailed = true }
            } catch {
                var diagnostic = Self.batchDiagnostic(error)
                let skipped: Bool
                if case .duplicate = diagnostic {
                    skipped = true
                    if let pluginID, existing.contains(pluginID) { diagnostic = .alreadyInstalled }
                } else { skipped = false }
                if skipped { summary.skipped += 1 } else { summary.failed += 1 }
                do { try await journal.append(pluginID: pluginID, pluginName: pluginName, fileName: fileName,
                    phase: phase, result: skipped ? "skipped" : "failed", diagnostic: diagnostic,
                    durationMilliseconds: Self.elapsedMilliseconds(since: itemStarted), context: context, fileIndex: index + 1) }
                catch { logFailed = true }
            }
        }
        summary.durationMilliseconds = Self.elapsedMilliseconds(since: started)
        try await journal.append(phase: .summary, result: logFailed ? "log_incomplete" : (summary.cancelled > 0 ? "cancelled" : "import_completed"),
            diagnostic: logFailed ? .storage : nil, durationMilliseconds: summary.durationMilliseconds, totals: summary)
        if logFailed { throw Failure.storage }
        return summary
    }

    private nonisolated static func batchDiagnostic(_ error: Error) -> AyuPluginBatchDiagnostic {
        guard let failure = error as? Failure else { return .storage }
        switch failure {
        case .resources: return .resources
        case .pythonResources: return .pythonResources
        case .sdkResources: return .sdkResources
        case .runtimeStartup: return .runtimeStartup
        case .sdkStartup: return .sdkStartup
        case .runtimeQueue: return .runtimeQueue
        case .source: return .source
        case .sourceRead: return .sourceRead
        case .sourceMissing: return .sourceMissing
        case .sourceHandles: return .sourceHandles
        case .sourceDenied: return .sourceDenied
        case .identity: return .identity
        case .duplicate: return .duplicate
        case .storage: return .storage
        case .inactive: return .inactive
        case .busy: return .busy
        case .runtime: return .runtime
        case .protocolError: return .protocolError
        case .sourceChanged: return .sourceChanged
        case .updateRequiresDisable: return .updateRequiresDisable
        case .unsupportedPlugin: return .unsupported
        case let .operation(code): return .operation(code)
        }
    }

    nonisolated static func batchBlockers(record: AyuInstalledPlugin, report: AyuBridgeValue) -> [AyuPluginBatchBlocker] {
        var safe: [AyuPluginBatchBlocker] = []
        for finding in (report["blockers"].array ?? []).prefix(32) {
            guard let blocker = AyuPluginBatchBlocker.sanitized(code: finding["code"].string, identifier: finding["detail"].string) else { continue }
            if !safe.contains(blocker) { safe.append(blocker) }
        }
        if !record.blockers.isEmpty {
            if record.blockers.contains(AyuNativePluginCatalog.blocker(for: record.id)) || record.id == AyuAtmosphericPluginAdapter.pluginID {
                safe.insert(AyuPluginBatchBlocker(code: "ADAPTER_SOURCE", identifier: "source_pin"), at: 0)
            } else if safe.isEmpty {
                safe.append(AyuPluginBatchBlocker(code: "PREFLIGHT", identifier: nil))
            }
        }
        return safe
    }

    private static func safeImportFileName(_ url: URL) -> String {
        let basename = url.lastPathComponent
        return String(basename.unicodeScalars.filter { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-.()")).contains($0) }.prefix(80))
    }

    private static func elapsedMilliseconds(since started: TimeInterval) -> Int {
        Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
    }

    public func disable(_ id: String) async throws {
        try self.begin(id); defer { self.finish(id) }
        self.pythonGenerations.removeValue(forKey: id)
        if id == AyuAtmosphericPluginAdapter.pluginID, let adapter = self.atmosphericAdapter {
            adapter.disable(); self.atmosphericAdapter = nil
            self.update(id) { $0.isEnabled = false; $0.error = nil }
            return
        }
        if let adapter = self.nativeAdapters.removeValue(forKey: id) {
            adapter.disable()
            self.update(id) { $0.isEnabled = false; $0.error = nil }
            return
        }
        var failure: Error?
        // Deliveries still queued for this generation never reach the interpreter.
        self.relay.cancel(id)
        if self.plugins.first(where: { $0.id == id })?.isEnabled == true {
            do { _ = try await self.complete { self.runtime.unload(pluginID: id, completion: $0) } } catch { failure = error }
        }
        await self.detach(id)
        self.relay.cancel(id)
        self.update(id) { $0.isEnabled = false; $0.error = failure.map(self.message) }
        if let failure { throw failure }
    }

    public func delete(_ id: String) async throws {
        guard Self.validID(id) else { throw Failure.identity }
        if self.plugins.first(where: { $0.id == id })?.isEnabled == true { try await self.disable(id) }
        try self.begin(id); defer { self.finish(id) }
        let root = self.root
        do { try await Task.detached(priority: .utility) {
            try Self.removeUnpackedPackage(id)
            if id == "player_clip", let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let clips = support.appendingPathComponent("AyuPlayerClips", isDirectory: true)
                if FileManager.default.fileExists(atPath: clips.path) { try FileManager.default.removeItem(at: clips) }
            }
            for ext in Self.packageExtensions { let path = root.appendingPathComponent(id + "." + ext); if FileManager.default.fileExists(atPath: path.path) { try Self.requireRegularFile(path); try FileManager.default.removeItem(at: path) } }
            for ext in ["plugin", "json"] { let path = root.appendingPathComponent(id + "." + ext); if FileManager.default.fileExists(atPath: path.path) { _ = try Self.read(path, limit: ext == "plugin" ? Self.maximumSourceBytes : 65_536); try FileManager.default.removeItem(at: path) } }
        }.value }
        catch { throw Failure.storage }
        self.defaults.removeObject(forKey: "AyuPluginBridge.v1." + id)
        if id == "proxy_name_editor" { self.defaults.removeObject(forKey: "AyuPluginBridge.proxy_name_editor.proxy_names") }
        let prefix = "ayu.plugin.runtime.\(id)."
        let storage = ["local_gift_hider": "hidden.", "voice_collector": "library.", "voice_chapters": "marks.", "player_clip": "track."]
        let chatStorage = ["formatsend": "ayu.chat.format.", "personal_quick_reactions": "ayu.chat.personal.", "smart_bookmark": "ayu.chat.marks.",
                           "local_pin": "ayu.chat.pin.", "channel_autoread": "ayu.chat.autoread.", "chat_colors": "ayu.chat.hue.", "edit_mode": "ayu.chat.hideScroll.",
                           "passguard": "ayu.chat.passguard.", "mnd_swagsafe": "ayu.chat.mnd_swagsafe.", "mute_ls": "ayu.chat.mute_ls.", "shadow_ban": "ayu.chat.shadow_ban."]
        let extraPrefix = chatStorage[id] ?? storage[id].map { prefix + $0 }
        for key in self.defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix + "local.") || key.hasPrefix("ayu.chat.library." + id + ".") || (extraPrefix.map { key.hasPrefix($0) } ?? false) {
            self.defaults.removeObject(forKey: key)
        }
        if id == "profile_wallpaper" {
            self.defaults.removeObject(forKey: "ayu.plugin.runtime.profile_wallpaper.image_path")
            if let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("ayu-profile-wallpaper.jpg"))
            }
        }
        // What the plugin's web views stored (cookies, DOM storage, caches) goes with it.
        AyuBridgeWebView.removeWebsiteData(owner: id)
        self.plugins.removeAll { $0.id == id }; self.changed()
    }

    /// A private copy of the stored file for the share sheet, named `<id>.<extension>`. Only the
    /// stored bytes are read; the caller removes the copy's directory when the sheet closes.
    public func exportCopy(_ id: String) async throws -> URL {
        guard Self.validID(id), let plugin = self.plugins.first(where: { $0.id == id }) else { throw Failure.identity }
        guard !plugin.isBusy else { throw Failure.busy }
        let fileExtension = plugin.packageExtension ?? "plugin"
        guard fileExtension == "plugin" || Self.packageExtensions.contains(fileExtension) else { throw Failure.source }
        let stored = self.root.appendingPathComponent(id + "." + fileExtension)
        do {
            return try await Task.detached(priority: .utility) {
                try Self.requireRegularFile(stored)
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AyuPluginShare-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let copy = directory.appendingPathComponent(stored.lastPathComponent)
                do { try FileManager.default.copyItem(at: stored, to: copy) }
                catch { try? FileManager.default.removeItem(at: directory); throw error }
                return copy
            }.value
        } catch { throw (error as? Failure) ?? Failure.storage }
    }

    public func settings(_ id: String) async throws -> [AyuPluginSetting] {
        guard self.plugins.contains(where: { $0.id == id && $0.isEnabled && !$0.isBusy }) else { throw Failure.inactive }
        if id == AyuAtmosphericPluginAdapter.pluginID, let adapter = self.atmosphericAdapter { return try adapter.settings() }
        if let adapter = self.nativeAdapters[id] { return try adapter.boundSettings() }
        guard let generation = self.pythonGenerations[id] else { throw Failure.inactive }
        let json = try await self.complete { self.runtime.settings(pluginID: id, completion: $0) }
        return try await self.settingsPage(json, owner: id, generation: generation)
    }

    /// Rows returned by a `create_sub_fragment` callback. The same bounded
    /// persistence keys are used as on the root settings page.
    public func subpage(pluginID: String, callbackID: String) async throws -> [AyuPluginSetting] {
        guard self.plugins.contains(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy }) else { throw Failure.inactive }
        guard !callbackID.isEmpty, callbackID.utf8.count <= 128 else { throw Failure.protocolError }
        guard let generation = self.pythonGenerations[pluginID], callbackID.hasPrefix(generation + ":") else { throw Failure.operation("STALE_SETTING") }
        let json = try await self.invokeCallback(pluginID, callbackID, [])
        return try await self.settingsPage(json, owner: pluginID, generation: generation)
    }

    private func settingsPage(_ json: String, owner: String, generation: String) async throws -> [AyuPluginSetting] {
        guard self.shouldReloadSettings(pluginID: owner, generation: generation) else { throw Failure.operation("STALE_SETTING") }
        guard let rows = try self.decode(json).array, rows.count <= 256 else { throw Failure.protocolError }
        let values: AyuBridgeValue
        if rows.contains(where: { $0["key"].string != nil && $0["current_value"] == .null }) {
            values = try await self.command("settings.all", owner: owner, arguments: [:])
        } else {
            values = .object([:])
        }
        guard self.shouldReloadSettings(pluginID: owner, generation: generation) else { throw Failure.operation("STALE_SETTING") }
        return try rows.map { row in
            let value: AyuBridgeValue
            if row["current_value"] != .null {
                guard row["type"] == .string("Switch"), let current = row["current_value"].bool else { throw Failure.protocolError }
                value = .bool(current)
            } else {
                value = row["key"].string.flatMap { values.object?[$0] } ?? row["default"]
            }
            guard (value.string?.utf8.count ?? 0) <= 8192 else { throw Failure.operation("SETTING_VALUE_TOO_LARGE") }
            return AyuPluginSetting(descriptor: row, value: value, pythonGeneration: generation)
        }
    }

    private func invokeCallback(_ owner: String, _ callback: String, _ arguments: [AyuBridgeValue]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.relay.invoke(owner, callback, arguments) { json, error in
                if let json, error == nil { continuation.resume(returning: json) }
                else { continuation.resume(throwing: Self.runtimeFailure(error, starting: false)) }
            }
        }
    }

    public var hasSendHooks: Bool { self.sendHookSource?.sendHooks().isEmpty == false }

    /// Settings UI drops queued notifications from a previous activation.
    func shouldReloadSettings(pluginID: String, generation: String) -> Bool {
        self.pythonGenerations[pluginID] == generation &&
            self.plugins.contains(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy })
    }

    /// `plugins.settings` reload: the open settings screens of this plugin serialize its rows again.
    func reloadSettings(pluginID: String) {
        guard let generation = self.pythonGenerations[pluginID], self.shouldReloadSettings(pluginID: pluginID, generation: generation) else { return }
        NotificationCenter.default.post(name: AyuPluginNativeHost.settingsDidChange, object: self.host,
            userInfo: ["pluginID": pluginID, "generation": generation])
    }

    /// One callback round trip. `relay.invoke` may complete on the Python
    /// thread, so the result is handed back through a continuation and the
    /// caller stays on its own executor.
    private func sendHookResult(_ owner: String, _ callback: String, _ arguments: [AyuBridgeValue]) async -> AyuBridgeValue? {
        await withCheckedContinuation { (continuation: CheckedContinuation<AyuBridgeValue?, Never>) in
            self.relay.invoke(owner, callback, arguments) { json, error in
                guard error == nil, let json, json.utf8.count <= Self.maximumBytes,
                      let decoded = try? AyuBridgeJSON.decode(Data(json.utf8)) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: decoded)
            }
        }
    }

    /// Menu conditions and clicks use the same generation gate as send hooks;
    /// Python is invoked only through the serialized runtime relay, never on UI.
    private func menuCallbackResult(_ owner: String, callbackID: String, arguments: [AyuBridgeValue]) async -> AyuBridgeValue? {
        guard let generation = self.pythonGenerations[owner], callbackID.hasPrefix(generation + ":"),
              self.plugins.contains(where: { $0.id == owner && $0.isEnabled && !$0.isBusy }) else { return nil }
        let result = await self.sendHookResult(owner, callbackID, arguments)
        guard self.pythonGenerations[owner] == generation,
              self.plugins.contains(where: { $0.id == owner && $0.isEnabled && !$0.isBusy }) else { return nil }
        return result
    }

    /// Runs the original plugin `on_send_message_hook` chain before enqueueing.
    /// A plugin result with CANCEL suppresses the send; MODIFY/MODIFY_FINAL
    /// replaces the mutable `message`/`caption` fields. Completion is on main.
    public func applySendHooks(message: String?, caption: String?, peerID: Int64, accountIndex: Int64, completion: @escaping @MainActor (String?, String?, Bool) -> Void) {
        let hooks = self.sendHookSource?.sendHooks() ?? []
        guard !hooks.isEmpty else { completion(message, caption, false); return }
        Task { @MainActor in
            var chain = AyuBridgeSendHookChain(message: message, caption: caption, peerID: peerID, accountIndex: accountIndex)
            for hook in hooks {
                guard !chain.isFinished else { break }
                // A snapshot may outlive a disable/update while awaiting Python.
                guard let generation = self.pythonGenerations[hook.pluginID],
                      hook.callbackID.hasPrefix(generation + ":"),
                      self.plugins.contains(where: { $0.id == hook.pluginID && $0.isEnabled && !$0.isBusy }) else { continue }
                let result = await self.sendHookResult(hook.pluginID, hook.callbackID, chain.arguments)
                guard self.pythonGenerations[hook.pluginID] == generation,
                      self.plugins.contains(where: { $0.id == hook.pluginID && $0.isEnabled && !$0.isBusy }) else { continue }
                chain.apply(result)
            }
            completion(chain.message, chain.caption, chain.isCancelled)
        }
    }

    public func set(_ row: AyuPluginSetting, value: AyuBridgeValue, pluginID: String) async throws {
        guard self.plugins.contains(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy }) else { throw Failure.inactive }
        guard row.pythonGeneration == self.pythonGenerations[pluginID] else { throw Failure.operation("STALE_SETTING") }
        guard row.descriptor["enabled"] != .bool(false) else { throw Failure.operation("SETTING_DISABLED") }
        guard (value.string?.utf8.count ?? 0) <= 8192 else { throw Failure.protocolError }
        if let key = row.key {
            guard !key.isEmpty, key.utf8.count <= 256 else { throw Failure.protocolError }
        } else if !row.isDynamicSwitch || row.pythonGeneration == nil { throw Failure.protocolError }
        if pluginID == AyuAtmosphericPluginAdapter.pluginID, let adapter = self.atmosphericAdapter {
            try adapter.set(row, value: value); self.changed(); return
        }
        if let adapter = self.nativeAdapters[pluginID] {
            guard adapter.owns(row) else { throw Failure.operation("STALE_SETTING") }
            try adapter.set(row, value: value); self.changed(); return
        }
        guard let generation = row.pythonGeneration else { throw Failure.inactive }
        let callback = row.descriptor["on_change"]["$callback"].string
        if row.isDynamicSwitch {
            guard value.bool != nil, row.key != nil || callback != nil else { throw Failure.protocolError }
            if let callback {
                guard callback.utf8.count <= 128, callback.hasPrefix(generation + ":") else { throw Failure.operation("STALE_SETTING") }
            }
        }
        if let key = row.key {
            do {
                _ = try await self.command("settings.set", owner: pluginID, arguments: [
                    "key": .string(key), "value": value, "reload_settings": .bool(!row.isDynamicSwitch), "expected_generation": .string(generation)
                ])
            } catch Failure.operation("callback_expired") { throw Failure.operation("STALE_SETTING") }
            guard self.shouldReloadSettings(pluginID: pluginID, generation: generation) else { throw Failure.operation("STALE_SETTING") }
        }
        if row.isDynamicSwitch {
            // A new root serialization revokes the previous listeners. Wait for the
            // change before requesting the authoritative value from get_value.
            if let callback { _ = try await self.invokeCallback(pluginID, callback, [value]) }
            guard self.shouldReloadSettings(pluginID: pluginID, generation: generation) else { throw Failure.operation("STALE_SETTING") }
            self.reloadSettings(pluginID: pluginID)
        } else if let callback {
            self.relay.deliver(pluginID, callback, [value])
        }
    }
    public func activate(_ row: AyuPluginSetting, pluginID: String, presenter: UIViewController? = nil, completion: @escaping () -> Void = {}) {
        guard row.descriptor["enabled"] != .bool(false), row.pythonGeneration == self.pythonGenerations[pluginID],
              self.plugins.contains(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy }) else { completion(); return }
        if pluginID == AyuAtmosphericPluginAdapter.pluginID, let adapter = self.atmosphericAdapter {
            do { try adapter.activate(row); self.changed() }
            catch { self.update(pluginID) { $0.error = self.message(error) } }
            completion()
            return
        }
        if let adapter = self.nativeAdapters[pluginID] {
            guard adapter.owns(row) else { completion(); return }
            do { try adapter.activate(row, presenter: presenter, completion: { [weak self] in self?.changed(); completion() }) }
            catch { self.update(pluginID) { $0.error = self.message(error) }; completion() }
            return
        }
        if let callback = row.descriptor["on_click"]["$callback"].string { self.relay.deliver(pluginID, callback, [.null]) }
        completion()
    }
    /// Android's long click on a settings row: runs the row's `on_long_click`. False when the row has
    /// none, so the caller can leave the gesture to the table.
    @discardableResult public func longPress(_ row: AyuPluginSetting, pluginID: String) -> Bool {
        guard row.descriptor["enabled"] != .bool(false), row.pythonGeneration == self.pythonGenerations[pluginID],
              self.plugins.contains(where: { $0.id == pluginID && $0.isEnabled && !$0.isBusy }),
              let callback = row.descriptor["on_long_click"]["$callback"].string else { return false }
        self.relay.deliver(pluginID, callback, [.null])
        return true
    }

    /// Nil unless the enabled source-verified adapter contributes a full-screen
    /// or host-owned surface. The plugin manager uses this for its action row.
    public func nativeActionTitle(for id: String) -> String? {
        guard self.plugins.contains(where: { $0.id == id && $0.isEnabled && !$0.isBusy }) else { return nil }
        return self.nativeAdapters[id]?.actionTitle
    }

    public func openNativePlugin(_ id: String, from presenter: UIViewController) throws {
        guard self.plugins.contains(where: { $0.id == id && $0.isEnabled && !$0.isBusy }) else { throw Failure.inactive }
        guard let adapter = self.nativeAdapters[id] else { throw Failure.inactive }
        switch id {
        case "screenshot_privacy":
            guard let privacy = adapter as? AyuScreenshotPrivacyAdapter else { throw Failure.inactive }
            privacy.open(from: presenter)
        case "sand_box":
            guard let sand = adapter as? AyuSandBoxAdapter else { throw Failure.inactive }
            sand.open(from: presenter)
        case "ball":
            guard let ball = adapter as? AyuBallAdapter else { throw Failure.inactive }
            ball.open(from: presenter)
        default:
            adapter.open(from: presenter)
        }
    }
    public func mount(_ view: UIView?, pluginID: String) { self.host.setMountContainer(view, pluginID: pluginID) }

    public enum ChatVisibility { case appeared, leaving, disappeared }

    /// Native visibility notifications carry the emitting controller. Resolution
    /// stays synchronous on main; callback delivery never waits for Python.
    public func screenVisibility(_ notification: Notification,
        resolve: (Int64, UIViewController?, Bool) -> AyuPluginTelegramAccount?) {
        guard self.appIsActive, self.appInForeground else {
            self.invalidateScreenVisibility()
            return
        }
        self.screenLifecycle?.receive(notification, generations: self.pythonGenerations, resolve: resolve)
    }

    /// Account and lock transitions clear screen appearances and revoke unsent
    /// chat/screen callbacks captured in the previous context.
    public func invalidateScreenVisibility() {
        self.screenLifecycle?.reset()
        self.chatLifecycle?.reset()
    }

    /// Keep the screen read lazy. The sender retains the native generation and uses the
    /// host's bounded callback path into the relay, with no response awaited by UIKit.
    /// Even an exit-only subscription needs a verified appearance for this controller.
    public func chatVisibility(_ phase: ChatVisibility, snapshot: () -> (UUID, Int64, AyuPluginTelegramScreen)?) -> Bool {
        guard self.appIsActive, self.appInForeground, !self.pythonGenerations.isEmpty,
              let observers = self.chatLifecycle?.snapshot(), !observers.methods.isEmpty else { return false }
        let methods: [AyuPluginChatLifecycle.Method]
        switch phase {
        case .appeared: methods = [.onResume, .onBecomeFullyVisible]
        case .leaving: methods = [.onPause]
        case .disappeared: methods = [.onBecomeFullyHidden]
        }
        let subscribed = methods.contains(where: observers.methods.contains)
        guard phase == .appeared || subscribed, let (identity, slot, chat) = snapshot(),
              chat.kind == .chat, let dialog = chat.dialogID, dialog != 0, dialog != Int64.min,
              AyuPluginTelegramBridge.shared.currentEnvironment()?.account(slot) != nil else { return false }
        guard subscribed else { return true }
        var info: [String: AyuBridgeValue] = [
            "account": .integer(slot), "dialog_id": .integer(dialog), "topic_id": .integer(Int64(chat.topicID ?? 0)),
            "chat_mode": .integer(Int64(chat.chatMode ?? 0))
        ]
        if let thread = chat.discussionThreadID {
            guard thread > 0, chat.topicID == nil else { return false }
            info["thread_id"] = .integer(thread)
        }
        let arguments: [AyuBridgeValue] = [.string(identity.uuidString), .object(info)]
        observers.send(methods: methods, generations: self.pythonGenerations, arguments: arguments)
        return true
    }

    /// Fed by Telegram's application bindings. Never starts Python and never
    /// synchronously waits for it. Queued events carry the exact load generation.
    public func applicationDidChange(inForeground: Bool, isActive: Bool) {
        if !inForeground || !isActive { self.invalidateScreenVisibility() }
        if self.appIsActive && !isActive { self.emitApplicationEvent("PAUSE") }
        if self.appInForeground && !inForeground { self.emitApplicationEvent("STOP") }
        if !self.appIsActive && isActive { self.emitApplicationEvent("RESUME") }
        self.appInForeground = inForeground; self.appIsActive = isActive
    }
    private func emitApplicationEvent(_ name: String) {
        for (id, generation) in self.pythonGenerations {
            guard self.plugins.contains(where: { $0.id == id && $0.isEnabled && !$0.isBusy }) else { continue }
            self.relay.event(id, generation: generation, name: name)
        }
    }

    private func inspect(_ source: String, digest: AyuPluginSourceDigest) async throws -> (AyuInstalledPlugin, AyuBridgeValue) {
        if let record = AyuAtmosphericPluginAdapter.record(for: digest, size: source.utf8.count) { return (record, .object([:])) }
        if let record = AyuNativePluginCatalog.record(for: source, digest: digest) { return (record, .object([:])) }
        if let record = Self.pinnedPythonRecord(for: digest, size: source.utf8.count) { return (record, .object([:])) }
        try await self.prepareRuntime()
        let json = try await self.complete { self.runtime.preflight(source: source, filename: "import.plugin", completion: $0) }
        let report = try self.decode(json)
        return (try self.record(from: report, source: digest), report)
    }

    private func inspect(_ source: ImportedSource) async throws -> (AyuInstalledPlugin, AyuBridgeValue) {
        switch source {
        case let .plugin(text, digest): return try await self.inspect(text, digest: digest)
        case let .package(archive, fileExtension, digest):
            if let verified = AyuNativePluginCatalog.packageRecord(extension: fileExtension, sha256: digest) {
                return (verified, .object([:]))
            }
            return try await self.inspectPackage(at: archive, fileExtension: fileExtension)
        }
    }

    /// Static package preflight on the interpreter worker: nothing is authorized, unpacked or executed.
    private func inspectPackage(at archive: URL, fileExtension: String) async throws -> (AyuInstalledPlugin, AyuBridgeValue) {
        try await self.prepareRuntime()
        let json = try await self.complete { self.runtime.preflightPackage(path: archive.path, filename: "import." + fileExtension, completion: $0) }
        let report = try self.decode(json)
        guard report["package"] == .bool(true) else { throw Failure.protocolError }
        var record = try self.record(from: report)
        record.packageExtension = fileExtension
        return (record, report)
    }

    /// The installed-plugin record of a preflight report, with its blockers.
    private func record(from report: AyuBridgeValue, source: AyuPluginSourceDigest? = nil) throws -> AyuInstalledPlugin {
        let metadata = report["metadata"]
        guard let id = metadata["__id__"].string, Self.validID(id),
              let name = metadata["__name__"].string, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 1024, let findings = report["blockers"].array else { throw Failure.protocolError }
        let version = metadata["__version__"].string ?? Self.missingVersion
        guard version.utf8.count <= 128 else { throw Failure.source }
        var blockers: [String] = []
        for finding in findings.prefix(64) {
            guard let code = finding["code"].string, let detail = finding["detail"].string else { throw Failure.protocolError }
            blockers.append("\(Self.apiLabel(code)): \(String(detail.prefix(160)))")
        }
        if id == AyuAtmosphericPluginAdapter.pluginID {
            blockers.append("Нативный адаптер требует исходный Atmospheric Snow 1.0.1 с проверенной контрольной суммой.")
        } else if AyuNativePluginCatalog.descriptor(id: id) != nil,
                  !(id == "NoColorButton" && source.map(AyuNativePluginCatalog.usesSDK) == true) {
            blockers.append(AyuNativePluginCatalog.blocker(for: id))
        }
        var record = AyuInstalledPlugin(id: id, name: name, version: version, blockers: blockers, nativeAdapter: nil)
        record.author = String((metadata["__author__"].string ?? "").prefix(256))
        record.description = String((metadata["__description__"].string ?? "").prefix(8192))
        record.requirements = (report["requirements"].array ?? []).prefix(64).compactMap { $0.string.map { String($0.prefix(256)) } }
        record.icon = metadata["__icon__"].string.flatMap { $0.isEmpty || $0.utf8.count > 256 ? nil : $0 }
        return record
    }

    nonisolated private static func pinnedPythonRecord(for source: Data) -> AyuInstalledPlugin? {
        guard source.count <= self.maximumBytes else { return nil }
        return self.pinnedPythonRecord(for: AyuPluginSourceDigest(source), size: source.count)
    }

    nonisolated private static func pinnedPythonRecord(for digest: AyuPluginSourceDigest, size: Int) -> AyuInstalledPlugin? {
        guard size <= self.maximumBytes, digest.matches(self.groupMentionsSHA256) else { return nil }
        return AyuInstalledPlugin(id: self.groupMentionsID, name: "Group Mentions", version: "1.2", blockers: [], nativeAdapter: nil)
    }

    private func command(_ operation: String, owner: String, arguments: [String: AyuBridgeValue], bootstrap: Bool = false) async throws -> AyuBridgeValue {
        let body: AyuBridgeValue = .object(["version": .integer(1), "id": .string("1"), "plugin_id": .string(bootstrap ? "$runtime" : owner), "operation": .string(operation), "arguments": .object(arguments)])
        let request = String(decoding: try AyuBridgeJSON.encode(body), as: UTF8.self), host = self.host
        let response = try self.decode(await Task.detached(priority: .userInitiated) { host.dispatch(request, owner: owner) }.value)
        if let code = response["error"]["code"].string { throw Failure.operation(Self.apiLabel(code)) }
        guard response["version"].number == 1 else { throw Failure.protocolError }; return response["result"]
    }
    private func complete(starting: Bool = false, _ work: (@escaping @Sendable (String?, Error?) -> Void) -> Void) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in work { json, error in if let json, error == nil { continuation.resume(returning: json) } else { continuation.resume(throwing: Self.runtimeFailure(error, starting: starting)) } } }
    }
    // Never forward localizedDescription/userInfo/tracebacks from Python. Only
    // native-owned domain and numeric codes affect these fixed diagnostics.
    nonisolated static func runtimeFailure(_ error: Error?, starting: Bool) -> Failure {
        if let error = error as NSError?, error.domain == "AyuPluginPython" {
            if error.code == 4 { return .runtimeQueue }
            if error.code == 3 { return .source }
            if starting && error.code == 2 { return .sdkStartup }
        }
        return starting ? .runtimeStartup : .runtime
    }
    private func detach(_ id: String) async { await withCheckedContinuation { continuation in self.host.detach(pluginID: id) { continuation.resume() } } }
    private func decode(_ json: String) throws -> AyuBridgeValue { guard json.utf8.count <= Self.maximumBytes else { throw Failure.protocolError }; do { return try AyuBridgeJSON.decode(Data(json.utf8)) } catch { throw Failure.protocolError } }
    private func begin(_ id: String) throws { guard Self.validID(id), let row = self.plugins.first(where: { $0.id == id }) else { throw Failure.identity }; guard !row.isBusy else { throw Failure.busy }; self.update(id) { $0.isBusy = true; $0.error = nil } }
    private func finish(_ id: String) { self.update(id) { $0.isBusy = false } }
    private func update(_ id: String, _ change: (inout AyuInstalledPlugin) -> Void) { if let index = self.plugins.firstIndex(where: { $0.id == id }) { change(&self.plugins[index]); self.changed() } }
    private var commandCache: [String]?
    private var commandGeneration: UInt64 = 0
    public func commandSuggestions(prefix: String) async -> [String] {
        let key = "ayu.plugin.runtime.plugins_command_scanner"
        guard self.defaults.bool(forKey: key), !prefix.isEmpty else { return [] }
        let root = self.root
        let ids = self.plugins.filter { $0.isEnabled && !$0.isBusy && $0.packageExtension == nil }.map(\.id)
        let hidden = Set((self.defaults.string(forKey: key + ".disabled_commands") ?? "").lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init))
        let query = prefix.lowercased()
        func matches(_ commands: [String]) -> [String] {
            commands.filter { command in
                let normalized = command.lowercased()
                return normalized.hasPrefix(query) && !hidden.contains(normalized)
            }
        }
        if let commands = self.commandCache { return matches(commands) }
        let generation = self.commandGeneration
        let commands = await Task.detached(priority: .utility) { () -> [String] in
            guard let regex = try? NSRegularExpression(pattern: #"['"]([.][a-zA-Z0-9_]{1,64})['"]"#) else { return [] }
            var results = Set<String>()
            for id in ids {
                guard let bytes = try? Self.read(root.appendingPathComponent(id + ".plugin"), limit: Self.maximumSourceBytes), let source = String(data: bytes, encoding: .utf8) else { continue }
                regex.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, stop in
                    guard let match, let range = Range(match.range(at: 1), in: source) else { return }
                    let command = String(source[range])
                    results.insert(command)
                    if results.count >= 256 { stop.pointee = true }
                }
                if results.count >= 256 { break }
            }
            return results.sorted()
        }.value
        guard generation == self.commandGeneration, self.defaults.bool(forKey: key) else { return [] }
        self.commandCache = commands
        return matches(commands)
    }

    private func changed() {
        self.commandCache = nil
        self.commandGeneration &+= 1
        self.registry.update(self.plugins.map(AyuPluginRegistryRecord.init))
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
    private func message(_ error: Error) -> String { (error as? Failure)?.localizedDescription ?? Failure.runtime.localizedDescription }
    nonisolated private static func validID(_ id: String) -> Bool { id.range(of: "^[A-Za-z][A-Za-z0-9_-]{1,31}$", options: .regularExpression) != nil }
    nonisolated private static func apiLabel(_ text: String) -> String { text.utf8.count <= 180 && text.range(of: "^[A-Za-z][A-Za-z0-9_.$<>=!+,-]*$", options: .regularExpression) != nil ? text : "неизвестная или вычисляемая зависимость" }
    nonisolated private static func read(_ url: URL, limit: Int) throws -> Data {
        try Self.requireRegularFile(url)
        do {
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            var data = Data()
            while let bytes = try handle.read(upToCount: limit + 1 - data.count), !bytes.isEmpty {
                data.append(bytes)
                guard data.count <= limit else { throw Failure.source }
            }
            return data
        } catch { throw Self.readFailure(error) }
    }
    private static func resource(_ payload: AyuPluginResourceLocator.Payload) -> URL? {
        let roots = [Bundle.main, Bundle(for: AyuPluginResourceAnchor.self), Bundle(for: APBPythonRuntime.self)].compactMap(\.resourceURL)
        return AyuPluginResourceLocator.locate(payload, roots: roots)
    }
}
