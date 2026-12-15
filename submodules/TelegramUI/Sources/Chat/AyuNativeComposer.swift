import Foundation
import UIKit
import AccountContext
import TelegramCore
import ChatPresentationInterfaceState
import ChatInterfaceState
import SwiftSignalKit
import Display
import TextFormat

enum AyuComposerAdapter {
    static func settingsJSON(read: (String) -> Any?) -> String? {
        let fields = ["protect_filter.keywords", "antispam.count", "split_forwards.size", "meow_reply.trigger", "meow_reply.answer", "itt.proxy", "translatica.lang", "formatsend.mode", "TextReplacement.english_style", "TextReplacement.russian_style", "TextReplacement.message_format", "LatRussLang.latin_rus_on", "fast_answers.min_len", "fast_answers.text_search", "sticker_hints_ecubz.case_sensitive"]
        var values: [String: Any] = [:]
        for key in fields { values[key] = read(key) }
        guard !values.isEmpty, JSONSerialization.isValidJSONObject(values), let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func proofreadText(_ text: String, plain: Bool, protected: Bool) -> String? {
        guard plain, !protected, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

extension ChatControllerImpl {
    private var ayuProofreadText: String? {
        let state = self.presentationInterfaceState
        guard self.chatLocation.peerId?.namespace != Namespaces.Peer.SecretChat, state.interfaceState.editMessage == nil else { return nil }
        let content = state.interfaceState.composeInputState.content
        return AyuComposerAdapter.proofreadText(content.plainText, plain: content.ayuIsPlainDraft, protected: state.copyProtectionEnabled || state.myCopyProtectionEnabled)
    }

    func ayuTranslateDraft(_ argument: String, insert: @escaping (String) -> Void) {
        guard let request = AyuTextTools.translation(argument, language: AyuChatOption.text("translatica.lang", "ru")) else {
            self.ayuChoices("Перевод", message: ".tr текст или .tr :en текст")
            return
        }
        guard let original = self.ayuProofreadText else { self.ayuChoices("Перевод недоступен в этом чате"); return }
        let scope = self.ayuScope
        self.ayuChoices("Передать текст в Telegram для перевода на \(request.language)?", message: String(request.text.prefix(160)), rows: [("Перевести", { [weak self] in
            guard let self, self.ayuScope == scope, self.ayuProofreadText == original, AyuChatOption.enabled("translatica") else { return }
            let signal = self.context.engine.messages.translate(text: request.text, toLang: request.language)
            self.ayuChatTools.extras.native.request.set((signal |> deliverOnMainQueue).start(next: { [weak self] response in
                guard let self, self.ayuScope == scope, self.ayuProofreadText == original, AyuChatOption.enabled("translatica") else { return }
                guard let text = response?.0, !text.isEmpty else { self.ayuChoices("Нет перевода"); return }
                insert(text)
            }, error: { [weak self] _ in
                guard let self, self.ayuScope == scope, AyuChatOption.enabled("translatica") else { return }
                self.ayuChoices("Перевод недоступен")
            }))
        })])
    }
    func ayuNativeComposerActions() -> [AyuChatAction] {
        var result: [AyuChatAction] = [
            ("shareui_advcalc", "Калькулятор", "function", { chat in
                chat.ayuAsk("Пример · (2+3)^2 * 10%") { [weak chat] expr in
                    guard let chat, AyuChatOption.enabled("shareui_advcalc") else { return }
                    guard let value = AyuTextTools.calculate(expr) else { chat.ayuChoices("Проверьте выражение"); return }
                    let answer = String(format: "%.12g", value)
                    chat.ayuChoices(expr, message: answer, rows: [("В черновик", { [weak chat] in chat?.ayuInsert(answer) })])
                }
            }),
            ("BarcodeLang", "Штрихкод из черновика", "barcode", { chat in
                let text = chat.presentationInterfaceState.interfaceState.composeInputState.content.plainText
                guard !text.isEmpty else { chat.ayuChoices("Введите текст в поле сообщения"); return }
                let encoded = AyuTextTools.barcode(text, decode: false)
                chat.ayuOfferReplacement(text, encoded, plugin: "BarcodeLang")
            }),
            ("latex_plugin", "Вставить формулу", "sum", { chat in
                chat.ayuAsk("LaTeX", initial: "E=mc^2") { [weak chat] input in
                    guard let chat, !input.isEmpty else { return }
                    let text = "$$" + input + "$$"
                    chat.ayuChoices("LaTeX", message: AyuTextTools.formula(text), rows: [("Вставить", { [weak chat] in chat?.ayuInsert(text) })])
                }
            }),
            ("itt", "Ссылка TikTok с превью", "link", { chat in
                let text = chat.presentationInterfaceState.interfaceState.composeInputState.content.plainText
                let changed = AyuTextTools.previewLinks(text, proxy: AyuChatOption.int("itt.proxy", 0, 0...2))
                guard changed != text else { chat.ayuChoices("Вставьте ссылку TikTok в черновик"); return }
                chat.ayuOfferReplacement(text, changed, plugin: "itt")
            }),
            ("shikimori_search", "Shikimori", "magnifyingglass", { chat in
                let scope = chat.ayuScope
                let generation = AyuChatOption.text("shikimori_search.native_generation")
                var actions: [(String, AyuShikimori.Mode)] = [("Найти аниме", .anime), ("Найти мангу", .manga), ("Расписание на неделю", .schedule), ("Случайное аниме", .random), ("Профиль", .profile)]
                if AyuChatOption.flag("shikimori_search.show_my_list", true) { actions.append(("Мой список", .list)) }
                chat.ayuChoices("Shikimori", rows: actions.map { title, mode in
                    (title, { [weak chat] in
                        guard let chat, chat.ayuScope == scope, generation == AyuChatOption.text("shikimori_search.native_generation") else { return }
                        chat.ayuAnime("", mode: mode)
                    })
                })
            }),
            ("mikoto_nikki", "Дневник Микото", "book", { $0.ayuDiary(0) }),
            ("cactus_export", "Экспорт настроек чата", "square.and.arrow.up", { chat in
                guard let json = AyuComposerAdapter.settingsJSON(read: { UserDefaults.standard.object(forKey: AyuChatOption.key($0)) }) else { chat.ayuChoices("Изменённых настроек нет"); return }
                chat.ayuChoices("Настройки чата", message: json, rows: [("Экспорт JSON", { [weak chat] in
                    guard let chat, AyuChatOption.enabled("cactus_export") else { return }
                    let sheet = UIActivityViewController(activityItems: [json], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = chat.view
                    sheet.popoverPresentationController?.sourceRect = chat.view.bounds
                    chat.view.window?.rootViewController?.present(sheet, animated: true)
                })])
            })
        ]
        if self.chatLocation.peerId?.namespace != Namespaces.Peer.SecretChat {
            result.append(("AI_TG_PLUS", "Проверить черновик с Telegram AI", "wand.and.stars", { chat in
                guard let text = chat.ayuProofreadText else { chat.ayuChoices("Нужен доступный черновик без форматирования"); return }
                let scope = chat.ayuScope
                chat.ayuChoices("Передать текст в Telegram AI?", message: String(text.prefix(160)), rows: [("Проверить", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, chat.ayuProofreadText == text, AyuChatOption.enabled("AI_TG_PLUS") else { return }
                    let request = chat.context.engine.messages.composeMessageWithAI(text: text, entities: [], proofread: true)
                    chat.ayuChatTools.extras.native.request.set((request |> deliverOnMainQueue).start(next: { [weak chat] response in
                        guard let chat, chat.ayuScope == scope, chat.ayuProofreadText == text else { return }
                        chat.ayuOfferReplacement(text, response.0, plugin: "AI_TG_PLUS")
                    }, error: { [weak chat] _ in chat?.ayuChoices("Telegram AI недоступен для этого запроса") }))
                })])
            }))
        }
        return result
    }

    private func ayuOfferReplacement(_ original: String, _ text: String, plugin: String) {
        let draft = self.presentationInterfaceState.interfaceState.composeInputState
        guard AyuChatOption.enabled(plugin), draft.content.plainText == original, !text.isEmpty else { return }
        guard draft.content.ayuIsPlainDraft else { self.ayuChoices("Нужен черновик без форматирования"); return }
        let scope = self.ayuScope
        self.ayuChoices("Заменить черновик обычным текстом?", message: text, rows: [("Заменить", { [weak self] in
            guard let self, self.ayuScope == scope, self.presentationInterfaceState.interfaceState.composeInputState == draft, AyuChatOption.enabled(plugin) else { return }
            self.ayuInsert(text, replacing: true)
        })])
    }

    func ayuAnime(_ input: String, mode: AyuShikimori.Mode = .anime, page: Int = 1, insert: ((String) -> Void)? = nil) {
        let generation = AyuChatOption.text("shikimori_search.native_generation")
        let scope = self.ayuScope
        let draft = self.presentationInterfaceState.interfaceState
        let nickname = AyuChatOption.text("shikimori_search.nickname").trimmingCharacters(in: .whitespacesAndNewlines)
        let current: () -> ChatControllerImpl? = { [weak self] in
            guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil, !self.context.isFrozen,
                  !generation.isEmpty, AyuChatOption.enabled("shikimori_search"), generation == AyuChatOption.text("shikimori_search.native_generation") else { return nil }
            let state = self.presentationInterfaceState
            let now = state.interfaceState
            guard !state.isNotAccessible, canSendMessagesToChat(state), now.editMessage == nil, now.forwardMessageIds == nil, now.mediaDraftState == nil,
                  now.composeInputState == draft.composeInputState, now.replyMessageSubject == draft.replyMessageSubject else { return nil }
            return self
        }
        guard current() != nil else { return }
        if input.isEmpty && (mode == .anime || mode == .manga) {
            self.ayuAsk(mode == .anime ? "Поиск аниме" : "Поиск манги") { query in
                if !query.isEmpty { current()?.ayuAnime(query, mode: mode, insert: insert) }
            }
            return
        }
        let task = Task { @MainActor in
            do {
                let results = try await AyuShikimori.load(mode, input: input, nickname: nickname, page: page)
                guard !Task.isCancelled, let chat = current() else { return }
                guard !results.isEmpty else { chat.ayuChoices("Shikimori", message: "Ничего не найдено"); return }
                var titles = results.map(\.title)
                if mode == .list && results.count == 100 { titles.append("Следующая страница") }
                if mode == .profile { titles.append("Список аниме") }
                let grid = AyuResultGrid(title: "В черновик", rows: titles, grid: AyuChatOption.flag("shikimori_search.grid_view", false)) { index in
                    guard let owner = current() else { return }
                    if !results.indices.contains(index) {
                        owner.ayuAnime("", mode: .list, page: mode == .profile ? 1 : page + 1, insert: insert)
                    } else if let insert { insert(results[index].draft) }
                    else { owner.ayuInsert(results[index].draft) }
                }
                chat.viewIfLoaded?.window?.rootViewController?.present(UINavigationController(rootViewController: grid), animated: true)
            } catch {
                guard !Task.isCancelled, let chat = current() else { return }
                let message: String
                switch error {
                case AyuShikimori.Failure.nickname: message = "Укажите ник в настройках плагина."
                case AyuShikimori.Failure.genre: message = "Укажите до трёх жанров или используйте «план» без жанров."
                default: message = "Не удалось загрузить данные. Повторите запрос позже."
                }
                chat.ayuChoices("Shikimori", message: message)
            }
        }
        self.ayuChatTools.extras.native.request.set(ActionDisposable { task.cancel() })
    }

    private func ayuDiary(_ page: Int) {
        guard AyuChatOption.enabled("mikoto_nikki"), let scene = AyuDiary.scene(page) else { return }
        self.ayuChoices("Дневник Микото", message: scene.0, rows: scene.1.map { name, next in (name, { [weak self] in self?.ayuDiary(next) }) })
    }
}

enum AyuDiary {
    static func scene(_ page: Int) -> (String, [(String, Int)])? {
        let scenes: [(String, [(String, Int)])] = [
            ("После уроков Микото зовёт тебя в гости. В её тетради мелькает твоё имя.", [("Согласиться", 1), ("Спросить о тетради", 2)]),
            ("На кухне закипает чайник. Под стулом лежит обрывок дневника с завтрашней датой.", [("Поднять обрывок", 3), ("Помочь с чаем", 4)]),
            ("Она протягивает тебе ручку. «Я записываю то, что случится завтра. Выберешь, чем закончится этот день?»", [("Написать вместе", 4), ("Закрыть тетрадь", 5)]),
            ("На листке написано «Не уходи до заката». Часы на стене идут назад.", [("Позвать Микото", 2), ("Выйти за дверь", 5)]),
            ("Вы оставляете последнюю страницу чистой. На улице зажигаются фонари, и время снова идёт вперёд.", []),
            ("За дверью снова школьный коридор. Звенит звонок. Микото машет тебе из класса, будто вы только познакомились.", [("Начать заново", 0)])
        ]
        return scenes.indices.contains(page) ? scenes[page] : nil
    }
}
