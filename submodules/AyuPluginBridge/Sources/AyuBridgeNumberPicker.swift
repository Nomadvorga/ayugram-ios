import Foundation
import UIKit

/// `android.widget.NumberPicker` and Telegram's `org.telegram.ui.Components.NumberPicker` over a
/// `UIPickerView`. The two Android classes share the member names but not the rules (how the
/// wheel wraps, what a new bound does to the value); `AyuBridgeNumberPickerModel` holds both.
///
/// Every member runs on main while the host worker waits, so a getter sees what the user
/// scrolled to and a setter fails where Android throws. Members outside `members` are refused.
enum AyuBridgeNumberPicker {
    static let androidClassName = "android.widget.NumberPicker"
    static let telegramClassName = "org.telegram.ui.Components.NumberPicker"

    static func isPickerClass(_ name: String) -> Bool {
        name == self.androidClassName || name == self.telegramClassName
    }

    /// Member name to argument count. `setFormatterSource` and `setFormattedValues` are not
    /// Android members: the SDK's `setFormatter` is composed over them (labels are computed in
    /// Python, in windows, because main never waits for the interpreter).
    static let members: [String: Int] = [
        "setMinValue": 1, "getMinValue": 0, "setMaxValue": 1, "getMaxValue": 0, "setValue": 1, "getValue": 0,
        "setWrapSelectorWheel": 1, "getWrapSelectorWheel": 0, "setDisplayedValues": 1, "setTextColor": 1,
        "setOnValueChangedListener": 1, "setFormatterSource": 1, "setFormattedValues": 3,
    ]
    /// Members only Telegram's class has.
    static let telegramMembers: [String: Int] = ["setItemCount": 1, "getItemsCount": 0]

    static func arity(of method: String, className: String) -> Int? {
        self.members[method] ?? (className == self.telegramClassName ? self.telegramMembers[method] : nil)
    }

    /// Selectable values of one picker. A `UIPickerView` keeps a row per value.
    static let maximumValues = 1_000_000
    static let maximumLabels = 4096
    static let maximumLabelBytes = 512
    /// Values formatted per request, and how many of them are kept.
    static let formatterPage = 128
    static let formatterCache = 2048

    /// One validated call, ready for main.
    struct Call: Sendable {
        let method: String
        var integers: [Int] = []
        var flag = false
        var strings: [String]?
        var callbackID: String?
    }

    /// Validates a member call on the host worker. `strings` resolves a host `String[]`,
    /// `callback` a listener (a callable or a proxy of the named method).
    static func prepare(method: String, className: String, args: [AyuBridgeValue],
                        strings: (AyuBridgeValue) throws -> [AyuBridgeValue],
                        callback: (AyuBridgeValue, String) throws -> String) throws -> Call {
        guard let arity = self.arity(of: method, className: className) else { throw AyuBridgeFailure.unsupported(className + "." + method) }
        guard args.count == arity else { throw AyuBridgeFailure("invalid_arguments", "NumberPicker." + method + " takes \(arity) argument(s)") }
        func int(_ index: Int) throws -> Int {
            guard case let .integer(value) = args[index], let exact = Int32(exactly: value) else {
                throw AyuBridgeFailure("invalid_arguments", "NumberPicker." + method + " takes an int")
            }
            return Int(exact)
        }
        func labels(_ value: AyuBridgeValue, limit: Int) throws -> [String] {
            let items = try value.array ?? strings(value)
            guard items.count <= limit else { throw AyuBridgeFailure("resource_limit", "Too many NumberPicker labels") }
            return try items.map { item in
                guard let text = item.string, text.utf8.count <= self.maximumLabelBytes else {
                    throw AyuBridgeFailure("invalid_arguments", "NumberPicker labels are strings of at most \(self.maximumLabelBytes) bytes")
                }
                return text
            }
        }
        switch method {
        case "setMinValue", "setMaxValue", "setValue", "setItemCount":
            return Call(method: method, integers: [try int(0)])
        case "setTextColor":
            guard let color = args[0].integer, Int32(exactly: color) != nil || UInt32(exactly: color) != nil else {
                throw AyuBridgeFailure("invalid_arguments", "NumberPicker.setTextColor takes a colour")
            }
            return Call(method: method, integers: [Int(UInt32(truncatingIfNeeded: color))])
        case "setWrapSelectorWheel":
            guard let flag = args[0].bool else { throw AyuBridgeFailure("invalid_arguments", "NumberPicker.setWrapSelectorWheel takes a boolean") }
            return Call(method: method, flag: flag)
        case "setDisplayedValues":
            return Call(method: method, strings: args[0] == .null ? nil : try labels(args[0], limit: self.maximumLabels))
        case "setOnValueChangedListener":
            return Call(method: method, callbackID: args[0] == .null ? nil : try callback(args[0], "onValueChange"))
        case "setFormatterSource":
            // The SDK passes the function that formats a window of values; a listener proxy has no such method.
            guard args[0] == .null || args[0]["$callback"].string != nil else {
                throw AyuBridgeFailure("invalid_arguments", "NumberPicker.setFormatterSource takes a callback")
            }
            return Call(method: method, callbackID: args[0] == .null ? nil : try callback(args[0], ""))
        case "setFormattedValues":
            return Call(method: method, integers: [try int(0), try int(2)], strings: try labels(args[1], limit: self.formatterPage))
        default:
            return Call(method: method)
        }
    }

    /// Runs a prepared call on the picker of `view`.
    @MainActor static func perform(_ call: Call, on view: AyuBridgeView) throws -> AyuBridgeValue {
        guard let picker = view.numberPicker else { throw AyuBridgeFailure.unsupported(view.className + "." + call.method) }
        switch call.method {
        case "getValue": return .integer(Int64(picker.model.value))
        case "getMinValue": return .integer(Int64(picker.model.minimum))
        case "getMaxValue": return .integer(Int64(picker.model.maximum))
        case "getWrapSelectorWheel": return .bool(picker.model.wraps)
        case "getItemsCount": return .integer(Int64(picker.model.itemCount))
        case "setMinValue": try picker.change { try $0.setMinimum(call.integers[0]) }
        case "setMaxValue": try picker.change { try $0.setMaximum(call.integers[0]) }
        case "setValue": try picker.change { $0.setValue(call.integers[0]) }
        case "setWrapSelectorWheel": try picker.change { $0.setWrap(call.flag) }
        case "setDisplayedValues": try picker.change { try $0.setDisplayedValues(call.strings) }
        case "setItemCount":
            try picker.change { try $0.setItemCount(call.integers[0]) }
            view.invalidateBridgeLayout()
        case "setTextColor":
            let bits = UInt32(truncatingIfNeeded: call.integers[0])
            picker.textColor = UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
        case "setOnValueChangedListener": picker.valueChangeCallback = call.callbackID
        case "setFormatterSource": picker.setFormatter(call.callbackID)
        case "setFormattedValues": picker.setFormatted(first: call.integers[0], labels: call.strings ?? [], token: call.integers[1])
        default: throw AyuBridgeFailure.unsupported(view.className + "." + call.method)
        }
        if ["setMinValue", "setMaxValue", "setDisplayedValues"].contains(call.method) { view.invalidateBridgeLayout() }
        return .null
    }
}

/// The state of a NumberPicker as its Android class keeps it. No UIKit.
struct AyuBridgeNumberPickerModel: Equatable {
    enum Flavor: Equatable { case android, telegram }

    let flavor: Flavor
    private(set) var minimum = 0
    private(set) var maximum = 0
    private(set) var value = 0
    /// Telegram's `mFantomValue`: the value last set, restored when a bound that cut it moves back.
    private var phantom = 0
    private var minimumSet = false
    private var maximumSet = false
    /// `mWrapSelectorWheelPreferred` (Android, true) / `mWrapSelectorWheelSetting` (Telegram, false).
    private var wrapPreferred: Bool
    private(set) var wraps = false
    private(set) var displayedValues: [String]?
    /// Telegram's `SELECTOR_WHEEL_ITEM_COUNT`; Android's wheel always shows three.
    private(set) var itemCount = 3

    init(flavor: Flavor) {
        self.flavor = flavor
        self.wrapPreferred = flavor == .android
    }

    /// Number of selectable values; 0 while the bounds are crossed (Android draws nothing useful then).
    var count: Int { max(0, self.maximum - self.minimum + 1) }

    private mutating func updateWrap() {
        switch self.flavor {
        // `(mMaxValue - mMinValue) >= mSelectorIndices.length`.
        case .android: self.wraps = self.maximum - self.minimum >= 3 && self.wrapPreferred
        // Wrapping stops once both bounds were set (nothing here provides `setAllItemsCount`).
        case .telegram: self.wraps = !(self.minimumSet && self.maximumSet) && self.wrapPreferred
        }
    }

    private func checkRange(minimum: Int, maximum: Int) throws {
        guard maximum - minimum < AyuBridgeNumberPicker.maximumValues else {
            throw AyuBridgeFailure("resource_limit", "A NumberPicker holds at most \(AyuBridgeNumberPicker.maximumValues) values")
        }
    }

    mutating func setMinimum(_ minimum: Int) throws {
        self.minimumSet = true
        if self.minimum == minimum { return }
        guard minimum >= 0 else { throw AyuBridgeFailure("invalid_arguments", "IllegalArgumentException: minValue must be >= 0") }
        try self.checkRange(minimum: minimum, maximum: self.maximum)
        self.minimum = minimum
        if minimum > self.value {
            self.value = self.flavor == .telegram && minimum <= self.phantom ? self.phantom : minimum
        }
        self.updateWrap()
        try self.checkDisplayed()
    }

    mutating func setMaximum(_ maximum: Int) throws {
        self.maximumSet = true
        if self.maximum == maximum { return }
        guard maximum >= 0 else { throw AyuBridgeFailure("invalid_arguments", "IllegalArgumentException: maxValue must be >= 0") }
        try self.checkRange(minimum: self.minimum, maximum: maximum)
        self.maximum = maximum
        if maximum < self.value {
            self.value = self.flavor == .telegram && maximum >= self.phantom ? self.phantom : maximum
        }
        self.updateWrap()
        try self.checkDisplayed()
    }

    /// `getWrappedSelectorIndex`, with the arithmetic both classes use.
    private func wrapped(_ index: Int) -> Int {
        let span = self.maximum - self.minimum
        if self.flavor == .telegram {
            if self.maximumSet, index > self.maximum, span != 0 { return self.minimum + (index - self.maximum) % span - 1 }
            if self.minimumSet, index < self.minimum, span != 0 { return self.maximum - (self.minimum - index) % span + 1 }
            return index
        }
        // Android wraps only while `span >= 3`, so the divisor is never 0.
        if index > self.maximum { return self.minimum + (index - self.maximum) % span - 1 }
        if index < self.minimum { return self.maximum - (self.minimum - index) % span + 1 }
        return index
    }

    mutating func setValue(_ value: Int) {
        if self.value == value { return }
        let current = self.wraps ? self.wrapped(value) : min(max(value, self.minimum), self.maximum)
        // A crossed range leaves Android with a value outside it; keep what a wheel can show.
        self.value = self.count == 0 ? current : min(max(current, self.minimum), self.maximum)
        self.phantom = self.value
    }

    /// What the user scrolled to. Returns the previous value when it changed.
    mutating func select(_ value: Int) -> Int? {
        guard value != self.value, (self.minimum...max(self.minimum, self.maximum)).contains(value) else { return nil }
        let previous = self.value
        self.value = value
        self.phantom = value
        return previous
    }

    mutating func setWrap(_ wrap: Bool) {
        self.wrapPreferred = wrap
        self.updateWrap()
    }

    /// Android reads `mDisplayedValues[mValue - mMinValue]` at once and throws for a short array.
    private func checkDisplayed() throws {
        guard let values = self.displayedValues else { return }
        let index = self.value - self.minimum
        guard index >= 0, index < values.count else {
            throw AyuBridgeFailure("invalid_arguments", "ArrayIndexOutOfBoundsException: length=\(values.count); index=\(index)")
        }
    }

    mutating func setDisplayedValues(_ values: [String]?) throws {
        let previous = self.displayedValues
        self.displayedValues = values
        do { try self.checkDisplayed() } catch { self.displayedValues = previous; throw error }
    }

    mutating func setItemCount(_ count: Int) throws {
        // Telegram allocates `new int[count]` and centres the wheel on `count / 2`.
        guard (1...15).contains(count) else { throw AyuBridgeFailure("invalid_arguments", "NumberPicker.setItemCount takes 1 to 15 items") }
        self.itemCount = count
    }

    /// The label of a value that needs no formatter: a displayed value, else the number.
    /// Android draws an empty string for a value whose displayed label is missing only by throwing; here it is empty.
    func plainLabel(_ value: Int) -> String {
        if let values = self.displayedValues {
            let index = value - self.minimum
            return index >= 0 && index < values.count ? values[index] : ""
        }
        return String(value)
    }
}

private final class AyuBridgeNumberPickerLabel: UILabel {
    var value: Int?
}

/// The wheel of one NumberPicker. Main-only.
@MainActor final class AyuBridgeNumberPickerView: UIView, UIPickerViewDataSource, UIPickerViewDelegate {
    private(set) var model: AyuBridgeNumberPickerModel
    let wheel = UIPickerView()
    /// Sends a callback of the owning view (the view reference is prepended by the owner).
    var send: ((String, [AyuBridgeValue]) -> Void)?
    var valueChangeCallback: String?
    var textColor: UIColor = .label { didSet { self.liveLabels().forEach { $0.textColor = self.textColor } } }
    /// `NumberPicker(context, textSize)` of Telegram's class; both classes default to 18.
    let textSize: CGFloat

    private var formatterCallback: String?
    /// Changes with every formatter and range, so labels of an older one are dropped.
    private(set) var formatterToken = 0
    private var formatted: [Int: String] = [:]
    private var requestedPages: Set<Int> = []
    private let labels = NSHashTable<AyuBridgeNumberPickerLabel>.weakObjects()
    private var rows = 0
    private var repeats = 1

    /// Android's `internalMaxHeight` and `internalMinWidth` (both classes): 180dp and 64dp.
    static let height: CGFloat = 180
    static let minimumWidth: CGFloat = 64

    init(flavor: AyuBridgeNumberPickerModel.Flavor, textSize: CGFloat = 18) {
        self.model = AyuBridgeNumberPickerModel(flavor: flavor)
        self.textSize = textSize
        super.init(frame: .zero)
        self.wheel.dataSource = self
        self.wheel.delegate = self
        self.addSubview(self.wheel)
        self.reload()
    }
    required init?(coder: NSCoder) { return nil }

    var hasFormatter: Bool { self.formatterCallback != nil }

    /// Applies a model change and shows it.
    func change(_ body: (inout AyuBridgeNumberPickerModel) throws -> Void) throws {
        var next = self.model
        try body(&next)
        guard next != self.model else { return }
        let rangeChanged = next.minimum != self.model.minimum || next.maximum != self.model.maximum
        self.model = next
        if rangeChanged, self.hasFormatter { self.forgetFormatted() }
        self.reload()
    }

    func setFormatter(_ callbackID: String?) {
        self.formatterCallback = callbackID
        self.forgetFormatted()
        self.reload()
    }

    private func forgetFormatted() {
        self.formatterToken += 1
        self.formatted.removeAll(keepingCapacity: true)
        self.requestedPages.removeAll(keepingCapacity: true)
    }

    func setFormatted(first: Int, labels: [String], token: Int) {
        guard token == self.formatterToken, self.hasFormatter else { return }
        for (offset, label) in labels.enumerated() where (self.model.minimum...max(self.model.minimum, self.model.maximum)).contains(first + offset) {
            self.formatted[first + offset] = label
        }
        if self.formatted.count > AyuBridgeNumberPicker.formatterCache {
            // Keep what is around the selection; the rest is asked for again when it scrolls into view.
            let keep = (self.model.value - AyuBridgeNumberPicker.formatterCache / 4)...(self.model.value + AyuBridgeNumberPicker.formatterCache / 4)
            self.formatted = self.formatted.filter { keep.contains($0.key) }
            self.requestedPages = self.requestedPages.filter { page in
                let start = self.model.minimum + page * AyuBridgeNumberPicker.formatterPage
                return keep.contains(start) && keep.contains(start + AyuBridgeNumberPicker.formatterPage - 1)
            }
        }
        // In place: reloading the wheel would stop a scroll in flight.
        for label in self.liveLabels() { if let value = label.value { label.text = self.label(for: value) } }
        self.setNeedsLayout()
    }

    private func liveLabels() -> [AyuBridgeNumberPickerLabel] { self.labels.allObjects }

    /// The text of a value as shown now; empty while a formatted label is on its way.
    func label(for value: Int) -> String {
        // Android: displayed values win over the formatter.
        if self.hasFormatter, self.model.displayedValues == nil { return self.formatted[value] ?? "" }
        return self.model.plainLabel(value)
    }

    /// Asks the formatter for the pages around `value` that were not asked for yet.
    private func requestLabels(around value: Int) {
        guard let callback = self.formatterCallback, self.model.displayedValues == nil, self.model.count > 0 else { return }
        let page = AyuBridgeNumberPicker.formatterPage, count = self.model.count
        let lastPage = (count - 1) / page
        let centre = (min(max(value, self.model.minimum), self.model.maximum) - self.model.minimum) / page
        var wanted = [centre, centre - 1, centre + 1]
        if self.model.wraps { wanted = wanted.map { ($0 % (lastPage + 1) + lastPage + 1) % (lastPage + 1) } }
        for index in wanted where index >= 0 && index <= lastPage && !self.requestedPages.contains(index) {
            self.requestedPages.insert(index)
            let first = self.model.minimum + index * page
            self.send?(callback, [.integer(Int64(first)), .integer(Int64(min(page, self.model.maximum - first + 1))), .integer(Int64(self.formatterToken))])
        }
    }

    /// Rows and selection from the model.
    private func reload() {
        let count = self.model.count
        // A wrapping wheel repeats its values; the selection is kept in the middle copy.
        self.repeats = self.model.wraps && count > 0 ? max(3, min(401, 20_000 / count)) | 1 : 1
        self.rows = count * self.repeats
        self.wheel.reloadAllComponents()
        if count > 0 { self.wheel.selectRow(self.row(for: self.model.value), inComponent: 0, animated: false) }
        self.requestLabels(around: self.model.value)
    }

    private func row(for value: Int) -> Int {
        self.model.count * (self.repeats / 2) + min(max(value - self.model.minimum, 0), max(0, self.model.count - 1))
    }

    private func value(at row: Int) -> Int {
        self.model.minimum + (self.model.count > 0 ? row % self.model.count : 0)
    }

    /// The value in the middle of the wheel, also while it is still turning.
    var selectedValue: Int { self.model.value }

    // MARK: Layout

    var rowHeight: CGFloat { Self.height / CGFloat(self.model.itemCount) }

    private var font: UIFont { .systemFont(ofSize: self.textSize) }

    /// Android: 180dp tall where the parent allows it; as wide as the widest label, at least 64dp.
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: self.font]
        var widest: CGFloat = 0
        if let values = self.model.displayedValues {
            widest = values.reduce(0) { max($0, ceil(($1 as NSString).size(withAttributes: attributes).width)) }
        } else {
            // `tryComputeMaxWidth`: the widest digit times the digits of the maximum, with or without a formatter.
            let digit = (0...9).reduce(CGFloat(0)) { max($0, (String($1) as NSString).size(withAttributes: attributes).width) }
            widest = ceil(digit * CGFloat(String(max(0, self.model.maximum)).count))
        }
        // Android's picker measures its text field, whose background pads it; Telegram's has none.
        return CGSize(width: max(Self.minimumWidth, widest + (self.model.flavor == .android ? 8 : 0)),
                      height: size.height.isFinite && size.height > 0 ? min(Self.height, size.height) : Self.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if self.wheel.frame != self.bounds { self.wheel.frame = self.bounds }
    }

    // MARK: UIPickerView

    func numberOfComponents(in pickerView: UIPickerView) -> Int { 1 }
    func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int { self.rows }
    func pickerView(_ pickerView: UIPickerView, rowHeightForComponent component: Int) -> CGFloat { self.rowHeight }
    func pickerView(_ pickerView: UIPickerView, widthForComponent component: Int) -> CGFloat { max(1, self.bounds.width) }

    func pickerView(_ pickerView: UIPickerView, viewForRow row: Int, forComponent component: Int, reusing view: UIView?) -> UIView {
        let label = (view as? AyuBridgeNumberPickerLabel) ?? AyuBridgeNumberPickerLabel()
        let value = self.value(at: row)
        label.value = value
        label.textAlignment = .center
        label.font = self.font
        label.textColor = self.textColor
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.text = self.label(for: value)
        self.labels.add(label)
        if self.hasFormatter, self.formatted[value] == nil { self.requestLabels(around: value) }
        return label
    }

    func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
        self.userSelected(row: row)
    }

    /// The wheel came to rest on `row`.
    func userSelected(row: Int) {
        guard self.model.count > 0, row >= 0, row < self.rows else { return }
        let value = self.value(at: row)
        let previous = self.model.select(value)
        // Back to the middle copy, so a wrapping wheel never runs out of rows.
        if self.repeats > 1, row != self.row(for: value) { self.wheel.selectRow(self.row(for: value), inComponent: 0, animated: false) }
        self.requestLabels(around: value)
        if let previous, let callback = self.valueChangeCallback {
            self.send?(callback, [.integer(Int64(previous)), .integer(Int64(value))])
        }
    }
}
