import Foundation
import SGGTranslate
import SwiftSignalKit

/// Identifies a single user-selected translation, including the revision of the source text.
public struct TranslatorPlus: Hashable {
    /// Notify other visible copies of this message without putting its text in the notification.
    public static let visibilityChanged = Notification.Name("AyuTranslatorPlusVisibilityChanged")
    private static let prefix = "ayu.plugin.runtime.translatorplus"
    private static let languages = ["", "ru", "en", "uk", "de", "fr", "es", "it", "pt", "tr", "zh", "ja", "ko", "ar", "pl"]
    private enum Provider: Int { case apple, google, yandex }
    private let account: EnginePeer.Id
    private let message: EngineMessage.Id
    private let text: String
    private let language: String
    private let provider: Provider

    public static var enabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: prefix) && defaults.bool(forKey: prefix + ".enable_in_message_translation")
    }

    public init?(account: EnginePeer.Id, message: EngineMessage.Id, text: String, target: String) {
        guard Self.enabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let defaults = UserDefaults.standard
        let index = defaults.integer(forKey: Self.prefix + ".language")
        guard Self.languages.indices.contains(index), let provider = Provider(rawValue: defaults.integer(forKey: Self.prefix + ".provider")) else { return nil }
        self.account = account
        self.message = message
        self.text = text
        self.language = index == 0 ? normalizeTranslationLanguage(target) : Self.languages[index]
        self.provider = provider
    }

    // The layout queue reads while the main queue toggles. Never persist chat text or
    // replace Postbox message attributes. Hidden entries can be reused until eviction.
    private final class Cache {
        let lock = NSLock()
        var entries: [TranslatorPlus: (text: String, visible: Bool)] = [:]
        var order: [TranslatorPlus] = []
        var observer: NSObjectProtocol?

        init() {
            self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
                guard event.object as? String == "translatorplus", let self else { return }
                self.lock.lock()
                self.entries.removeAll()
                self.order.removeAll()
                self.lock.unlock()
            }
        }
    }
    private static let cache = Cache()

    public var displayedText: String? {
        let cache = Self.cache
        cache.lock.lock()
        defer { cache.lock.unlock() }
        guard let entry = cache.entries[self], entry.visible else { return nil }
        return entry.text
    }

    /// Returns false when a provider request is needed.
    public func toggleCached() -> Bool {
        let cache = Self.cache
        cache.lock.lock()
        guard let entry = cache.entries[self] else {
            cache.lock.unlock()
            return false
        }
        if entry.visible && !UserDefaults.standard.bool(forKey: Self.prefix + ".cache") {
            cache.entries.removeValue(forKey: self)
            cache.order.removeAll { $0 == self }
        } else {
            cache.entries[self] = (entry.text, !entry.visible)
            cache.order.removeAll { $0 == self }
            cache.order.append(self)
        }
        cache.lock.unlock()
        NotificationCenter.default.post(name: Self.visibilityChanged, object: self.message, userInfo: ["account": self.account])
        return true
    }

    public func display(_ result: String) {
        let cache = Self.cache
        cache.lock.lock()
        var removed: TranslatorPlus?
        cache.order.removeAll { $0 == self }
        cache.order.append(self)
        cache.entries[self] = (result, true)
        if cache.order.count > 128 {
            let oldest = cache.order.removeFirst()
            if cache.entries.removeValue(forKey: oldest)?.visible == true { removed = oldest }
        }
        cache.lock.unlock()
        if let removed {
            NotificationCenter.default.post(name: Self.visibilityChanged, object: removed.message, userInfo: ["account": removed.account])
        }
        NotificationCenter.default.post(name: Self.visibilityChanged, object: self.message, userInfo: ["account": self.account])
    }

    /// Only called on a button press. Never fall back to another service.
    public func translate() -> Signal<String?, NoError> {
        switch self.provider {
        case .apple:
            guard let service = engineExperimentalInternalTranslationService else { return .single(nil) }
            return service.translate(texts: [0: self.text], fromLang: "", toLang: self.language)
            |> map { $0?[0] }
        case .google:
            return gtranslate(self.text, self.language)
            |> map { Optional($0) }
            |> `catch` { _ -> Signal<String?, NoError> in .single(nil) }
        case .yandex:
            return sgYandexTranslate(texts: [self.text], toLang: self.language)
            |> map { $0.first?.0 }
            |> `catch` { _ -> Signal<String?, NoError> in .single(nil) }
        }
    }
}
