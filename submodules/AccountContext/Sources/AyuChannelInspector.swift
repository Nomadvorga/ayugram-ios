import UIKit
import TelegramCore

public struct AyuChannelInspector: Equatable {
    public static let id = "channel_inspector"
    private let generation: String
    private let fields: Set<String>

    public init?() {
        guard AyuProfileTools.enabled(Self.id) else { return nil }
        let generation = AyuProfileTools.text(Self.id, "native_generation")
        guard !generation.isEmpty else { return nil }
        self.init(generation: generation) { AyuProfileTools.flag(Self.id, $0, $0 != "su_dc") }
    }

    fileprivate init(generation: String, enabled: (String) -> Bool) {
        self.generation = generation
        self.fields = Set([
            "inject_sheet", "b_gallery", "b_report", "s_type", "s_join", "s_count", "s_flags", "s_price", "s_botver", "s_color", "s_idnote", "s_limits",
            "s_pdc", "s_pid", "s_psizes", "s_panim", "s_link", "s_users", "su_ids", "su_flags", "su_dc", "su_photo", "su_extra", "s_usersummary", "c_admins"
        ].filter(enabled))
    }

    public func shows(_ key: String) -> Bool { self.fields.contains(key) }
    public var isCurrent: Bool { Self() == self }
    public var readsMembers: Bool { self.shows("s_users") || self.shows("s_usersummary") }

    public func add(_ key: String, _ title: String, _ detail: String?, to rows: inout [AyuProfileList.Row]) {
        if self.shows(key), let detail, !detail.isEmpty { rows.append(.init(title, detail)) }
    }

    public func photoRows(_ photo: TelegramMediaImageRepresentation) -> [AyuProfileList.Row] {
        var rows: [AyuProfileList.Row] = []
        let datacenter: Int?
        let id: Int64?
        if let resource = photo.resource as? CloudPeerPhotoSizeMediaResource {
            datacenter = resource.datacenterId
            id = resource.photoId
        } else if let resource = photo.resource as? CloudPhotoSizeMediaResource {
            datacenter = resource.datacenterId
            id = resource.photoId
        } else {
            datacenter = nil
            id = nil
        }
        self.add("s_pdc", "Дата-центр фотографии", datacenter.map { String($0) }, to: &rows)
        self.add("s_pid", "ID фотографии", id.map { String($0) }, to: &rows)
        self.add("s_psizes", "Размер доступной фотографии", "\(photo.dimensions.width) × \(photo.dimensions.height)", to: &rows)
        if photo.hasVideo { self.add("s_panim", "Фотография", "Есть видео", to: &rows) }
        return rows
    }

    public static func labels(verified: Bool, scam: Bool, fake: Bool) -> String? {
        let values = [(verified, "Верификация Telegram"), (scam, "Предупреждение: скам"), (fake, "Предупреждение: фейк")].compactMap { $0.0 ? $0.1 : nil }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    public func memberDetail(_ peer: EnginePeer) -> String {
        var fields: [String] = []
        if self.shows("su_ids") {
            fields.append("ID \(peer.id.id._internalGetInt64Value())")
            if let name = peer.addressName { fields.append("@" + name) }
        }
        if self.shows("su_flags") {
            if peer.isPremium { fields.append("Premium") }
            if case let .user(user) = peer, user.botInfo != nil { fields.append("Бот") }
            if let labels = Self.labels(verified: peer.isVerified, scam: peer.isScam, fake: peer.isFake) { fields.append(labels) }
        }
        if let photo = peer.largeProfileImage {
            if self.shows("su_dc"), let resource = photo.resource as? CloudPeerPhotoSizeMediaResource { fields.append("Фото: DC \(resource.datacenterId)") }
            if self.shows("su_photo") { fields.append("Фото: \(photo.dimensions.width) × \(photo.dimensions.height)") }
        }
        if self.shows("su_extra"), peer.emojiStatus != nil { fields.append("Эмодзи-статус") }
        return fields.joined(separator: " · ")
    }

    public func inviteRows(_ invite: ExternalJoiningChatState.Invite, link: String) -> [AyuProfileList.Row] {
        var rows: [AyuProfileList.Row] = []
        let flags = invite.flags
        let kind = flags.isBroadcast ? "Канал" : (flags.isMegagroup ? "Супергруппа" : "Группа")
        self.add("s_type", "Тип", kind + (flags.isPublic ? " · Публичный" : " · Закрытый"), to: &rows)
        self.add("s_join", "Вступление", flags.requestNeeded ? "По заявке" : "По приглашению", to: &rows)
        self.add("s_count", "Всего участников", String(invite.participantsCount), to: &rows)
        self.add("s_flags", "Метки", Self.labels(verified: flags.isVerified, scam: flags.isScam, fake: flags.isFake), to: &rows)
        if let pricing = invite.subscriptionPricing {
            let days = pricing.period / 86400
            let period = pricing.period > 0 && pricing.period % 86400 == 0 ? "\(days) дн." : "\(pricing.period) сек."
            self.add("s_price", "Подписка", "\(pricing.amount) ★ / \(period)", to: &rows)
        }
        self.add("s_botver", "Верификация ботом", invite.verification.map { $0.description.isEmpty ? "Есть" : $0.description }, to: &rows)
        self.add("s_color", "Цвет имени", invite.nameColor.map { String($0.rawValue) }, to: &rows)
        if self.shows("s_link"), !link.isEmpty, link.utf8.count <= 256, link.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) || (65...90).contains($0) || $0 == 95 || (97...122).contains($0) }) {
            rows.append(.init("Ссылка приглашения", "https://t.me/+" + link))
        }
        if let photo = invite.photoRepresentation { rows += self.photoRows(photo) }
        if let about = invite.about, !about.isEmpty { rows.append(.init("Описание", about)) }
        self.add("s_idnote", "ID чата", "Не передаётся в приглашении", to: &rows)
        self.add("s_limits", "Доступ к данным", "В отчёте только сведения из предварительного просмотра Telegram.", to: &rows)
        if self.readsMembers {
            if let participants = invite.participants {
                var seen = Set<EnginePeer.Id>()
                let members = participants.filter { seen.insert($0.id).inserted }.prefix(100)
                self.add("s_usersummary", "Участников в отчёте", String(members.count), to: &rows)
                if seen.count > members.count { self.add("s_limits", "Список", "Показаны первые 100 участников", to: &rows) }
                if self.shows("s_users") { rows += members.map { .init($0.debugDisplayTitle, self.memberDetail($0)) } }
            } else {
                self.add("s_limits", "Участники", "Список недоступен", to: &rows)
            }
        }
        return rows
    }

    private static func reportText(_ rows: [AyuProfileList.Row], excluding actionIndex: Int?) -> String {
        rows.enumerated().compactMap { index, row -> String? in
            guard index != actionIndex else { return nil }
            return row.detail.isEmpty ? row.title : "\(row.title): \(row.detail)"
        }.joined(separator: "\n")
    }

    public func configure(_ list: AyuProfileList, galleryIndex: Int? = nil) {
        list.retainedContext = AyuInspectorObservation { [weak list] in
            guard let list, !self.isCurrent else { return }
            list.request.dispose()
            list.nextPage = nil
            list.rows = []
            list.navigationController?.dismiss(animated: true)
        }
        guard self.shows("b_report") else { return }
        list.button("Копировать") { [weak list] in
            guard let list, self.isCurrent, list.viewIfLoaded?.window != nil else { return }
            let body = Self.reportText(list.rows, excluding: galleryIndex)
            UIPasteboard.general.string = [list.title ?? "", body].joined(separator: "\n")
        }
    }

    public func showInvite(_ invite: ExternalJoiningChatState.Invite, link: String, from host: UIViewController) {
        guard self.isCurrent, self.shows("inject_sheet"), host.viewIfLoaded?.window != nil, host.presentedViewController == nil else { return }
        let report = AyuProfileList(invite.title)
        report.rows = self.inviteRows(invite, link: link)
        self.configure(report)
        report.show(host)
    }

    public static func buttonFrame(card: CGRect, band: CGRect, close: CGRect, leading: Bool) -> CGRect? {
        let intersection = card.intersection(band)
        guard !intersection.isNull, intersection.width >= 68 else { return nil }
        let safe = intersection.insetBy(dx: 12, dy: 0)
        let frame = CGRect(x: leading ? safe.minX : safe.maxX - 44, y: close.minY, width: 44, height: 44)
        let artwork = CGRect(x: band.midX - 58, y: frame.minY, width: 116, height: 44)
        return !frame.intersects(artwork) && !frame.intersects(close.insetBy(dx: -8, dy: 0)) && safe.contains(frame) ? frame : nil
    }

    #if targetEnvironment(simulator)
    public static func behaviorProbe() -> Bool {
        let settings = Self(generation: "1", enabled: { ["s_count", "s_usersummary"].contains($0) })
        var rows: [AyuProfileList.Row] = []
        settings.add("s_idnote", "ID", "77", to: &rows)
        settings.add("s_count", "Всего участников", "250", to: &rows)
        settings.add("s_usersummary", "Показано", "0", to: &rows)
        guard settings.readsMembers, rows.map(\.detail) == ["250", "0"], !settings.shows("s_users"), !settings.shows("inject_sheet"),
              Self.labels(verified: true, scam: false, fake: true) == "Верификация Telegram · Предупреждение: фейк" else { return false }
        rows.append(.init("Фото", action: {}))
        rows.append(.init("Ирина", action: {}))
        guard Self.reportText(rows, excluding: 2) == "Всего участников: 250\nПоказано: 0\nИрина" else { return false }
        for width in [CGFloat(320), 402, 520] {
            let card = CGRect(x: 0, y: 20, width: width, height: 300)
            for inset in [CGFloat(0), 32] {
                for leading in [false, true] {
                    let band = card.inset(by: UIEdgeInsets(top: 0, left: leading ? inset : 0, bottom: 0, right: leading ? 0 : inset))
                    let close = CGRect(x: leading ? band.maxX - 60 : band.minX + 16, y: 36, width: 44, height: 44)
                    guard let frame = Self.buttonFrame(card: card, band: band, close: close, leading: leading), frame.size == close.size,
                          band.contains(frame), frame.midY == close.midY, !frame.intersects(close) else { return false }
                }
            }
        }
        let narrow = CGRect(x: 0, y: 0, width: 180, height: 200)
        return Self.buttonFrame(card: narrow, band: narrow, close: CGRect(x: 0, y: 16, width: 44, height: 44), leading: false) == nil
    }
    #endif
}

private final class AyuInspectorObservation {
    private let observer: NSObjectProtocol

    init(_ update: @escaping () -> Void) {
        self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { event in
            if event.object as? String == AyuChannelInspector.id { update() }
        }
    }

    deinit { NotificationCenter.default.removeObserver(self.observer) }
}

public final class AyuInviteInfoButton: UIButton {
    private var settings: () -> AyuChannelInspector? = { AyuChannelInspector() }
    private var observation: AyuInspectorObservation?
    private var action: ((AyuChannelInspector) -> Void)?
    private var hasRoom = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.setImage(UIImage(systemName: "info.circle"), for: .normal)
        self.accessibilityLabel = "Сведения о приглашении"
        self.isHidden = true
        self.addTarget(self, action: #selector(openReport), for: .touchUpInside)
        self.observation = AyuInspectorObservation { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    public func bind(_ action: ((AyuChannelInspector) -> Void)?) {
        self.action = action
        self.refresh()
    }

    public func updatePlacement(_ frame: CGRect?, apply: (CGRect) -> Void) {
        self.hasRoom = frame != nil
        if let frame { apply(frame) }
        self.refresh()
    }

    private func refresh() {
        self.isHidden = !self.hasRoom || self.action == nil || self.settings()?.shows("inject_sheet") != true
    }

    @objc private func openReport() {
        guard !self.isHidden, self.window != nil, let inspector = self.settings(), inspector.shows("inject_sheet") else { return }
        self.action?(inspector)
    }

    #if targetEnvironment(simulator)
    @MainActor public static func preview(_ window: UIWindow) async throws -> Bool {
        let page = UIViewController()
        window.rootViewController = page
        page.view.backgroundColor = .systemGroupedBackground
        window.layoutIfNeeded()
        for leading in [false, true] {
            window.overrideUserInterfaceStyle = leading ? .dark : .light
            let card = UIView(frame: CGRect(x: window.bounds.midX - 160, y: window.bounds.midY - 130, width: 320, height: 260))
            card.backgroundColor = .secondarySystemGroupedBackground
            card.layer.cornerRadius = 18
            page.view.addSubview(card)
            defer { card.removeFromSuperview() }
            let close = UIButton(type: .system)
            close.setImage(UIImage(systemName: "xmark"), for: .normal)
            close.frame = CGRect(x: leading ? 273 : 16, y: leading ? 6 : 16, width: 44, height: 44)
            let photo = UIImageView(image: UIImage(systemName: "person.2.circle.fill"))
            photo.frame = leading ? CGRect(x: 110, y: 32, width: 100, height: 100) : CGRect(x: 115, y: 31, width: 90, height: 90)
            let title = UILabel(frame: CGRect(x: 16, y: 144, width: 288, height: 30))
            title.text = "Обсуждение обновлений приложения"
            title.textAlignment = .center
            title.font = .preferredFont(forTextStyle: .headline)
            let join = UIButton(type: .system)
            join.frame = CGRect(x: 16, y: 192, width: 288, height: 48)
            join.setTitle("Вступить в группу", for: .normal)
            join.backgroundColor = .systemBlue
            join.setTitleColor(.white, for: .normal)
            join.layer.cornerRadius = 12
            let info = AyuInviteInfoButton(frame: .zero)
            let fixed: [UIView] = [close, photo, title, join]
            for view in fixed + [info] { card.addSubview(view) }
            let frames = fixed.map(\.frame)
            var taps = 0
            var enabled = false
            info.settings = { enabled ? AyuChannelInspector(generation: "preview", enabled: { $0 == "inject_sheet" }) : nil }
            info.bind { _ in taps += 1 }
            guard let frame = AyuChannelInspector.buttonFrame(card: card.bounds, band: card.bounds, close: close.frame, leading: leading),
                  !fixed.contains(where: { $0.frame.intersects(frame) }) else { return false }
            info.updatePlacement(frame) { info.frame = $0 }
            for visible in [false, true, false] {
                enabled = visible
                NotificationCenter.default.post(name: Notification.Name("AyuPluginRuntimeChanged"), object: AyuChannelInspector.id)
                try await Task.sleep(nanoseconds: 400_000_000)
                guard info.isHidden != visible, fixed.map(\.frame) == frames,
                      (card.hitTest(info.center, with: nil) === info) == visible,
                      card.hitTest(close.center, with: nil) === close, card.hitTest(join.center, with: nil) === join else { return false }
                info.sendActions(for: .touchUpInside)
            }
            guard taps == 1 else { return false }
        }
        return true
    }
    #endif
}
