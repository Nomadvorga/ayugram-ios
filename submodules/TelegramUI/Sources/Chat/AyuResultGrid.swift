import UIKit

final class AyuResultGrid: UIViewController {
    private let rows: [String]
    private let select: (Int) -> Void
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private var grid: Bool
    private let animated: Bool

    init(title: String, rows: [String], grid: Bool, animated: Bool = true, select: @escaping (Int) -> Void) {
        self.grid = grid
        self.animated = animated
        self.rows = rows
        self.select = select
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .systemGroupedBackground
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(self.close))
        let scroll = self.scroll
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(scroll)
        self.stack.axis = .vertical
        self.stack.spacing = 8
        self.stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(self.stack)
        let safe = self.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor), scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            self.stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            self.stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            self.stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
            self.stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
            self.stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -24)
        ])
    }

    private var columns = 0
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = self.view.safeAreaLayoutGuide.layoutFrame.width
        let available = Self.columnCount(width: width, accessibility: self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
        let columns = self.grid ? available : 1
        if available == 1 {
            if self.navigationItem.leftBarButtonItem != nil { self.navigationItem.leftBarButtonItem = nil }
        }
        else if self.navigationItem.leftBarButtonItem == nil || self.columns != columns {
            let item = UIBarButtonItem(image: UIImage(systemName: self.grid ? "list.bullet" : "square.grid.2x2"), style: .plain, target: self, action: #selector(self.toggle))
            item.accessibilityLabel = self.grid ? "Список" : "Сетка"
            self.navigationItem.leftBarButtonItem = item
        }
        guard self.columns != columns else { return }
        self.columns = columns
        for row in self.stack.arrangedSubviews { row.removeFromSuperview() }
        for start in stride(from: 0, to: self.rows.count, by: columns) {
            let row = UIStackView()
            row.spacing = 8
            row.distribution = .fillEqually
            self.stack.addArrangedSubview(row)
            for index in start..<(start + columns) {
                guard self.rows.indices.contains(index) else { row.addArrangedSubview(UIView()); continue }
                let button = UIButton(type: .system)
                button.backgroundColor = .secondarySystemGroupedBackground
                button.layer.cornerRadius = 12
                let label = UILabel()
                label.text = self.rows[index]
                label.font = .preferredFont(forTextStyle: .body, compatibleWith: self.traitCollection)
                label.adjustsFontForContentSizeCategory = true
                label.numberOfLines = 0
                label.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(label)
                let fit = button.heightAnchor.constraint(equalTo: label.heightAnchor, constant: 20)
                fit.priority = .defaultLow
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 12),
                    label.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -12),
                    label.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    label.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: 10), fit
                ])
                button.accessibilityLabel = self.rows[index]
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.dismiss(animated: self.animated) { self.select(index) }
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
        }
    }

    static func columnCount(width: CGFloat, accessibility: Bool) -> Int { accessibility || width < 300 ? 1 : 2 }

    @objc private func toggle() {
        let anchor = self.stack.arrangedSubviews.firstIndex(where: { $0.frame.maxY + self.stack.frame.minY > self.scroll.contentOffset.y }) ?? 0
        let index = anchor * self.columns
        self.grid.toggle()
        self.view.setNeedsLayout()
        self.view.layoutIfNeeded()
        self.scroll.layoutIfNeeded()
        guard self.columns > 0, self.stack.arrangedSubviews.indices.contains(index / self.columns) else { return }
        let y = self.stack.arrangedSubviews[index / self.columns].frame.minY + self.stack.frame.minY - 12
        self.scroll.contentOffset.y = min(y, max(0, self.scroll.contentSize.height - self.scroll.bounds.height))
    }

    @objc private func close() { self.dismiss(animated: self.animated) }

    #if targetEnvironment(simulator)
    static func preview(_ window: UIWindow) async throws -> Bool {
        let titles = ["Очень длинное название с переносом на несколько строк 👋", "Север", "⭐️ · №2 · ×17", "Закат", "🌕"]
        let screen = AyuResultGrid(title: "В черновик", rows: titles, grid: true) { _ in }
        let navigation = UINavigationController(rootViewController: screen)
        window.rootViewController = navigation
        func valid(_ columns: Int) -> Bool {
            var frames: [CGRect] = []
            guard screen.columns == columns else { return false }
            for row in screen.stack.arrangedSubviews.compactMap({ $0 as? UIStackView }) {
                for button in row.arrangedSubviews.compactMap({ $0 as? UIButton }) {
                    let rect = button.convert(button.bounds, to: screen.stack)
                    guard rect.height >= 52, rect.minX >= 0, rect.maxX <= screen.stack.bounds.width + 0.5,
                          !frames.contains(where: { $0.intersects(rect) }), titles.indices.contains(frames.count),
                          button.accessibilityLabel == titles[frames.count], let label = button.subviews.compactMap({ $0 as? UILabel }).first,
                          label.text == button.accessibilityLabel, button.bounds.contains(label.frame),
                          label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 1 else { return false }
                    frames.append(rect)
                }
            }
            return frames.count == titles.count
        }
        try await Task.sleep(nanoseconds: 550_000_000)
        guard valid(2) else { return false }
        screen.toggle()
        try await Task.sleep(nanoseconds: 450_000_000)
        guard valid(1) else { return false }
        screen.toggle()
        try await Task.sleep(nanoseconds: 450_000_000)
        guard valid(2) else { return false }
        if #available(iOS 17.0, *) {
            screen.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        } else {
            navigation.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge), forChild: screen)
        }
        screen.view.setNeedsLayout()
        try await Task.sleep(nanoseconds: 550_000_000)
        return valid(1) && screen.navigationItem.leftBarButtonItem == nil
    }
    #endif
}
