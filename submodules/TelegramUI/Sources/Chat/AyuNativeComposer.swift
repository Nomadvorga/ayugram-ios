import Foundation
import UIKit
import AccountContext
import TelegramCore
import ChatPresentationInterfaceState
import ChatInterfaceState
import SwiftSignalKit
import Display
import TextFormat

extension ChatControllerImpl {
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
                let host = ["kktiktok.com", "tnktok.com", "tiktokfix.com"][AyuChatOption.int("itt.proxy", 0, 0...2)]
                let changed = AyuTextTools.tiktok(text, host: host)
                guard changed != text else { chat.ayuChoices("Вставьте ссылку TikTok в черновик"); return }
                chat.ayuOfferReplacement(text, changed, plugin: "itt")
            }),
            ("shikimori_search", "Поиск аниме · Shikimori", "magnifyingglass", { chat in
                chat.ayuAsk("Поиск на shikimori.one") { [weak chat] input in chat?.ayuAnime(input) }
            }),
            ("mikoto_nikki", "Дневник Микото", "book", { $0.ayuDiary(0) }),
            ("cactus_export", "Экспорт настроек чата", "square.and.arrow.up", { chat in
                let fields = ["protect_filter.keywords", "antispam.count", "split_forwards.size", "meow_reply.trigger", "meow_reply.answer", "itt.proxy", "translatica.lang"]
                var values: [String: Any] = [:]
                for key in fields { values[key] = UserDefaults.standard.object(forKey: AyuChatOption.key(key)) }
                guard !values.isEmpty, let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]), let json = String(data: data, encoding: .utf8) else { chat.ayuChoices("Изменённых настроек нет"); return }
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
                let state = chat.presentationInterfaceState
                let text = state.interfaceState.composeInputState.content.plainText
                guard !text.isEmpty, state.interfaceState.editMessage == nil, !state.copyProtectionEnabled, !state.myCopyProtectionEnabled else { chat.ayuChoices("Нужен доступный черновик"); return }
                let scope = chat.ayuScope
                chat.ayuChoices("Передать текст в Telegram AI?", message: String(text.prefix(160)), rows: [("Проверить", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("AI_TG_PLUS") else { return }
                    let request = chat.context.engine.messages.composeMessageWithAI(text: text, entities: [], proofread: true)
                    chat.ayuChatTools.extras.native.request.set((request |> deliverOnMainQueue).start(next: { [weak chat] response in
                        guard let chat, chat.ayuScope == scope else { return }
                        chat.ayuOfferReplacement(text, response.0, plugin: "AI_TG_PLUS")
                    }, error: { [weak chat] _ in chat?.ayuChoices("Telegram AI недоступен для этого запроса") }))
                })])
            }))
        }
        return result
    }

    private func ayuOfferReplacement(_ original: String, _ text: String, plugin: String) {
        guard AyuChatOption.enabled(plugin) else { return }
        let scope = self.ayuScope
        self.ayuChoices("Заменить черновик обычным текстом?", message: text, rows: [("Заменить", { [weak self] in
            guard let self, self.ayuScope == scope, self.presentationInterfaceState.interfaceState.composeInputState.content.plainText == original, AyuChatOption.enabled(plugin) else { return }
            self.ayuInsert(text, replacing: true)
        })])
    }

    private func ayuAnime(_ input: String) {
        guard !input.isEmpty, AyuChatOption.enabled("shikimori_search"), var components = URLComponents(string: "https://shikimori.one/api/animes") else { return }
        components.queryItems = [URLQueryItem(name: "search", value: input), URLQueryItem(name: "limit", value: "10")]
        guard let url = components.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("AyuGram-iOS-Chat", forHTTPHeaderField: "User-Agent")
        let scope = self.ayuScope
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            struct Show: Decodable { let id: Int; let name: String; let russian: String? }
            let shows = data.flatMap { try? JSONDecoder().decode([Show].self, from: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ayuScope == scope, AyuChatOption.enabled("shikimori_search") else { return }
                guard let shows else { self.ayuChoices("Ошибка Shikimori"); return }
                self.ayuChoices("В черновик · \(shows.count)", rows: shows.map { show in
                    let title = show.russian?.isEmpty == false ? show.russian ?? show.name : show.name
                    return (title, { [weak self] in self?.ayuInsert("\(title) https://shikimori.one/animes/\(show.id)") })
                })
            }
        }
        self.ayuChatTools.extras.native.request.set(ActionDisposable { task.cancel() })
        task.resume()
    }

    private func ayuDiary(_ page: Int) {
        guard AyuChatOption.enabled("mikoto_nikki") else { return }
        let scenes: [(String, [(String, Int)])] = [
            ("После уроков Микото зовёт тебя в гости. В её тетради мелькает твоё имя.", [("Согласиться", 1), ("Спросить о тетради", 2)]),
            ("На кухне закипает чайник. Под стулом лежит обрывок дневника с завтрашней датой.", [("Поднять обрывок", 3), ("Помочь с чаем", 4)]),
            ("Она протягивает тебе ручку. «Я записываю то, что случится завтра. Выберешь, чем закончится этот день?»", [("Написать вместе", 4), ("Закрыть тетрадь", 5)]),
            ("На листке написано «Не уходи до заката». Часы на стене идут назад.", [("Позвать Микото", 2), ("Выйти за дверь", 5)]),
            ("Вы оставляете последнюю страницу чистой. На улице зажигаются фонари, и время снова идёт вперёд.", []),
            ("За дверью снова школьный коридор. Звенит звонок. Микото машет тебе из класса, будто вы только познакомились.", [("Начать заново", 0)])
        ]
        let scene = scenes[page]
        self.ayuChoices("Дневник Микото", message: scene.0, rows: scene.1.map { name, next in (name, { [weak self] in self?.ayuDiary(next) }) })
    }
}
