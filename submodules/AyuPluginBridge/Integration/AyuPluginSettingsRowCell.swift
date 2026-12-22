import UIKit

/// One settings snapshot. The controller owns writes, callback delivery and row invalidation.
@MainActor final class AyuPluginSettingsRowCell: UITableViewCell {
    init(row: AyuPluginSetting, highlighted: Bool, onSwitch: @escaping (Bool) -> Void, onLongPress: @escaping () -> Bool) {
        super.init(style: .default, reuseIdentifier: nil)
        let descriptor = row.descriptor
        let enabled = descriptor["enabled"] != .bool(false)
        let header = row.type == "Header"
        let divider = row.type == "Divider"
        let subpage = descriptor["create_sub_fragment"]["$callback"].string != nil
        let editText = row.type == "Input" && descriptor["max_length"].integer != nil
        let hasValue = row.type == "Selector" || (row.type == "Input" && !editText)
        var content = hasValue ? UIListContentConfiguration.valueCell() : UIListContentConfiguration.subtitleCell()
        content.text = row.text
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = hasValue ? .systemBlue : .secondaryLabel
        content.prefersSideBySideTextAndSecondaryText = hasValue
        content.textToSecondaryTextVerticalPadding = 3
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        var actionable = false
        var minimumHeight: CGFloat = 48
        var color: UIColor = .label
        if descriptor["destructive"] == .bool(true) { color = .systemRed }
        else if descriptor["accent"] == .bool(true) { color = .systemBlue }

        switch row.type {
        case "Header":
            color = .systemBlue
            content.textProperties.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
            self.accessibilityTraits = .header
            minimumHeight = 40
        case "Divider":
            let text = String((descriptor["text"].string ?? "").prefix(512))
            content.text = text.isEmpty ? nil : text
            content.textProperties.font = .preferredFont(forTextStyle: .footnote)
            color = .secondaryLabel
            self.backgroundColor = .systemGroupedBackground
            self.accessibilityElementsHidden = text.isEmpty
            minimumHeight = text.isEmpty ? 12 : 36
            if text.isEmpty { content.directionalLayoutMargins = .zero }
        case "Switch", "Text":
            if let subtitle = descriptor["subtext"].string, !subtitle.isEmpty {
                content.secondaryText = String(subtitle.prefix(512))
                minimumHeight = 60
            }
            if row.type == "Switch" {
                let toggle = UISwitch()
                toggle.isOn = row.value == .bool(true)
                toggle.isEnabled = enabled
                toggle.onTintColor = .systemBlue
                toggle.accessibilityLabel = row.text
                toggle.addAction(UIAction { [weak toggle] _ in
                    guard let toggle, toggle.isEnabled else { return }
                    onSwitch(toggle.isOn)
                }, for: .valueChanged)
                self.accessoryView = toggle
                actionable = true
            } else {
                actionable = subpage || descriptor["on_click"]["$callback"].string != nil || descriptor["native_action"].string != nil
                if subpage { self.accessoryType = .disclosureIndicator }
            }
        case "Selector":
            if let items = descriptor["items"].array, !items.isEmpty, items.count <= 128 {
                let current = row.value.integer ?? -1
                let fallback = min(max(descriptor["default"].integer ?? 0, 0), Int64(items.count - 1))
                let choice = current >= 0 && current < Int64(items.count) ? current : fallback
                content.secondaryText = String((items[Int(choice)].string ?? "—").prefix(128))
                actionable = true
            } else {
                content.secondaryText = "Нет доступных вариантов"
            }
        case "Input":
            actionable = true
            let value = row.value.string ?? ""
            if row.isSecret {
                content.secondaryText = value.isEmpty ? "Не задано" : "Сохранено"
            } else if editText {
                content.text = value.isEmpty ? row.text : String(value.prefix(256))
                if value.isEmpty { color = .placeholderText }
                self.accessibilityLabel = row.text
                self.accessibilityValue = value.isEmpty ? nil : content.text
            } else {
                content.secondaryText = String(value.prefix(128))
            }
        default:
            content.secondaryText = "Этот тип настройки не поддерживается"
        }
        if !header && !divider, let name = descriptor["icon"].string,
           name.utf8.count <= AyuPluginResources.maximumNameBytes,
           let image = AyuPluginResources.icon(drawable: name)?.image() {
            content.image = image.withRenderingMode(.alwaysTemplate)
            content.imageProperties.maximumSize = CGSize(width: 24, height: 24)
            content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            content.imageProperties.tintColor = enabled ? (color == .label ? .secondaryLabel : color) : .tertiaryLabel
        }
        content.textProperties.color = enabled ? color : .tertiaryLabel
        if !enabled {
            content.secondaryTextProperties.color = .tertiaryLabel
            self.accessibilityTraits.insert(.notEnabled)
        }
        if actionable && row.type != "Switch" { self.accessibilityTraits.insert(.button) }
        if enabled && descriptor["on_long_click"]["$callback"].string != nil {
            self.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Долгое нажатие") { _ in onLongPress() }]
        }
        self.selectionStyle = enabled && actionable ? .default : .none
        self.contentConfiguration = content
        if highlighted { self.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.25) }
        let height = self.contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight)
        height.priority = .defaultHigh
        height.isActive = true
    }

    required init?(coder: NSCoder) { return nil }
}
