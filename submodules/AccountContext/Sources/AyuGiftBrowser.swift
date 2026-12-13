import UIKit
import SwiftSignalKit
import TelegramCore
import Display

public enum AyuGiftBrowser {
    private static func open(_ slug: String, context: AccountContext, controller: UIViewController) {
        context.sharedContext.openExternalUrl(context: context, urlContext: .generic, url: "https://t.me/nft/\(slug)", forceExternal: false, presentationData: context.sharedContext.currentPresentationData.with { $0 }, navigationController: controller.navigationController as? NavigationController, dismissInput: {})
    }

    public static func catalog(context: AccountContext, controller: UIViewController) {
        let list = AyuProfileList("Подарки")
        list.show(controller)
        let requests = DisposableSet()
        list.request.set(requests)
        requests.add(context.engine.payments.keepStarGiftsUpdated().start())
        requests.add((context.engine.payments.cachedStarGifts() |> deliverOnMainQueue).start(next: { [weak list, weak controller] gifts in
            list?.rows = (gifts ?? []).compactMap { gift -> AyuProfileList.Row? in
                guard case let .generic(item) = gift else { return nil }
                let title = item.title ?? "Подарок \(item.id)"
                let counts = item.availability.map { " · осталось \($0.remains) из \($0.total) · в продаже \($0.resale)" } ?? ""
                return AyuProfileList.Row(title, "\(item.price) ★" + counts, action: { [weak list, weak controller] in
                    guard let list, let controller else { return }
                    let offers = AyuProfileList(title)
                    list.navigationController?.pushViewController(offers, animated: true)
                    market(context: context, controller: controller, list: offers, giftId: item.id, attributes: [])
                })
            }
        }))
        list.button("По ссылке") { [weak list, weak controller] in
            guard let list, let controller else { return }
            AyuProfileTools.input(list, title: "Коллекционный подарок", hint: "Название-123 или t.me/nft/…") { [weak list] text in
                let slug = String(text.split(separator: "/").last ?? "")
                guard !slug.isEmpty, slug.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return }
                list?.navigationController?.dismiss(animated: true) { open(slug, context: context, controller: controller) }
            }
        }
    }

    public static func similar(_ gift: StarGift.UniqueGift, context: AccountContext, controller: UIViewController) {
        let menu = UIAlertController(title: gift.title, message: "Найти похожие предложения", preferredStyle: .alert)
        func option(_ title: String, _ attribute: ResaleGiftsContext.Attribute?) {
            menu.addAction(UIAlertAction(title: title, style: .default) { [weak controller] _ in
                guard let controller else { return }
                let list = AyuProfileList(title)
                list.show(controller)
                market(context: context, controller: controller, list: list, giftId: gift.giftId, attributes: attribute.map { [$0] } ?? [])
            })
        }
        for attribute in gift.attributes {
            switch attribute {
            case let .model(name, file, _, _): option("Модель · " + name, .model(file.fileId.id))
            case let .pattern(name, file, _): option("Символ · " + name, .pattern(file.fileId.id))
            case let .backdrop(name, id, _, _, _, _, _): option("Фон · " + name, .backdrop(id))
            default: break
            }
        }
        option("Вся коллекция", nil)
        menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        controller.present(menu, animated: true)
    }

    private static func market(context: AccountContext, controller: UIViewController, list: AyuProfileList, giftId: Int64, attributes: [ResaleGiftsContext.Attribute]) {
        let market = ResaleGiftsContext(account: context.account, giftId: giftId, forCrafting: false)
        list.retainedContext = market
        market.updateSorting(.value)
        market.updateFilterAttributes(attributes)
        let starsOnly = AyuProfileTools.enabled("similar_nft") && AyuProfileTools.flag("similar_nft", "stars_only", false)
        market.updateStarsOnly(starsOnly)
        list.button("Порядок") { [weak list, weak market] in
            let menu = UIAlertController(title: "Сортировка", message: nil, preferredStyle: .alert)
            for (name, sort) in [("По цене", ResaleGiftsContext.Sorting.value), ("По номеру", .number), ("По дате", .date)] {
                menu.addAction(UIAlertAction(title: name, style: .default) { _ in market?.updateSorting(sort) })
            }
            menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            list?.present(menu, animated: true)
        }
        list.request.set((market.state |> deliverOnMainQueue).start(next: { [weak list, weak market, weak controller] state in
            guard let list, state.filterAttributes == attributes, state.starsOnly == starsOnly else { return }
            list.nextPage = nil
            let lots = state.gifts.compactMap { value -> StarGift.UniqueGift? in
                if case let .unique(item) = value { return item }; return nil
            }
            let prices = lots.compactMap { $0.resellAmounts?.first(where: { $0.currency == .stars })?.amount.value }.sorted()
            var rows: [AyuProfileList.Row] = []
            if let low = prices.first {
                let middle = prices.count / 2
                let median = (Double(prices[middle]) + Double(prices[(prices.count - 1) / 2])) / 2
                rows.append(.init("Цены загруженных лотов · \(prices.count)", "Минимум \(low) ★ · медиана \(median) ★"))
            }
            for item in lots {
                let prices = (item.resellAmounts ?? []).map { $0.currency == .stars ? "\($0.amount) ★" : "\(Double($0.amount.value) / 1e9) TON" }.joined(separator: " · ")
                let details = item.attributes.compactMap { attribute -> String? in
                    switch attribute {
                    case let .model(name, _, _, _), let .pattern(name, _, _), let .backdrop(name, _, _, _, _, _, _): return name
                    default: return nil
                    }
                }.joined(separator: " · ")
                rows.append(.init("\(item.title) #\(item.number)", prices + "\n" + details, hold: { UIPasteboard.general.string = "https://t.me/nft/" + item.slug }, action: { [weak list, weak controller] in
                    guard let controller else { return }
                    list?.navigationController?.dismiss(animated: true) { open(item.slug, context: context, controller: controller) }
                }))
            }
            if case .ready(true, _) = state.dataState {
                list.nextPage = { [weak market] in market?.loadMore() }
            } else if case .loading = state.dataState { rows.append(.init("Загрузка…")) }
            list.rows = rows
        }))
    }
}
