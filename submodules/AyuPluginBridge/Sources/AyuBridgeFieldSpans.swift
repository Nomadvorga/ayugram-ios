import UIKit

/// One `ui.text_spans` change: the spans a program set on and took off the live `Editable` of a field in one turn.
struct AyuBridgeFieldSpanUpdate {
    struct Entry {
        let id: Int64
        let range: NSRange
        /// Nil for an object that marks a range and draws nothing.
        let style: (kind: AyuBridgeTextSpan.Kind, value: AyuBridgeValue)?
    }
    var set: [Entry] = []
    var remove: [Int64] = []

    /// `set`: `[[id, start, end, kind, value], ...]` in attachment order, kind `mark` with null for a span that
    /// draws nothing; `remove`: `[id, ...]`.
    init(set: AyuBridgeValue?, remove: AyuBridgeValue?) throws {
        guard let set = set?.array, let remove = remove?.array, set.count <= AyuBridgeTextSpans.spanLimit, remove.count <= AyuBridgeTextSpans.spanLimit else {
            throw AyuBridgeFailure("invalid_arguments", "ui.text_spans takes a list of spans to set and a list of ids to remove")
        }
        for item in remove {
            guard let id = item.integer, id > 0 else { throw AyuBridgeFailure("invalid_arguments", "Malformed span id") }
            self.remove.append(id)
        }
        var seen = Set<Int64>()
        for item in set {
            guard let fields = item.array, fields.count == 5, let id = fields[0].integer, id > 0, seen.insert(id).inserted,
                  let start = fields[1].integer, let end = fields[2].integer, start >= 0, end > start, end <= Int64(Int32.max),
                  let name = fields[3].string else { throw AyuBridgeFailure("invalid_arguments", "Malformed span of a field") }
            let range = NSRange(location: Int(start), length: Int(end - start))
            if name == "mark", fields[4] == .null {
                self.set.append(Entry(id: id, range: range, style: nil))
            } else if let kind = AyuBridgeTextSpan.Kind(rawValue: name), AyuBridgeTextSpans.accepts(fields[4], for: kind) {
                self.set.append(Entry(id: id, range: range, style: (kind, fields[4])))
            } else {
                throw AyuBridgeFailure("invalid_arguments", "Malformed span of a field")
            }
        }
    }
}

/// The spans set on the live `Editable` of a field. Their ranges live in the field's text storage under a private
/// attribute, so every edit moves them, the user's included, and a span whose text is deleted is gone, as an
/// exclusive span of an Android `Editable` is. What a run looked like before its first live span is kept beside
/// it and comes back when the last one is taken off.
@MainActor final class AyuBridgeFieldSpans {
    static let operation = "ui.text_spans"
    private static let live = NSAttributedString.Key("AyuBridgeLiveSpans")
    private static let under = NSAttributedString.Key("AyuBridgeUnderSpans")
    private static let visuals: [NSAttributedString.Key] = [.font, .foregroundColor, .backgroundColor, .underlineStyle, .strikethroughStyle]

    private struct Style { let drawn: (kind: AyuBridgeTextSpan.Kind, value: AyuBridgeValue)? }
    private var styles: [Int64: Style] = [:]

    var isEmpty: Bool { self.styles.isEmpty }

    func reset() { self.styles.removeAll() }

    /// Where every live span is now, in attachment order.
    func ranges(in text: NSAttributedString) -> [(id: Int64, range: NSRange)] {
        guard !self.styles.isEmpty else { return [] }
        var found: [Int64: NSRange] = [:]
        text.enumerateAttribute(Self.live, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            for id in (value as? [Int64]) ?? [] { found[id] = found[id].map { NSUnionRange($0, range) } ?? range }
        }
        self.styles = self.styles.filter { found[$0.key] != nil }
        return found.sorted { $0.key < $1.key }.map { (id: $0.key, range: $0.value) }
    }

    /// Nothing is changed when the update is refused.
    func apply(_ update: AyuBridgeFieldSpanUpdate, to text: NSMutableAttributedString) throws {
        let gone = Set(update.remove)
        for entry in update.set {
            guard NSMaxRange(entry.range) <= text.length else { throw AyuBridgeFailure("invalid_arguments", "A span ends beyond the text of the field") }
            guard self.styles[entry.id] == nil else { throw AyuBridgeFailure("invalid_arguments", "A span id is in use") }
        }
        guard self.styles.count - self.styles.keys.filter(gone.contains).count + update.set.count <= AyuBridgeTextSpans.spanLimit else {
            throw AyuBridgeFailure("resource_limit", "Too many spans for a text container")
        }
        if !gone.isEmpty, !self.styles.isEmpty {
            var changed: [(NSRange, [Int64])] = []
            text.enumerateAttribute(Self.live, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let ids = value as? [Int64], ids.contains(where: gone.contains) else { return }
                changed.append((range, ids.filter { !gone.contains($0) }))
            }
            for (range, ids) in changed { self.restyle(text, range, ids) }
            for id in gone { self.styles[id] = nil }
        }
        for entry in update.set {
            self.styles[entry.id] = Style(drawn: entry.style)
            self.cover(text, entry.range, with: entry.id)
        }
    }

    /// Takes every live span off the text and answers where they were: a font or colour command rebuilds the
    /// text from what is under them.
    func lift(from text: NSMutableAttributedString) -> [(id: Int64, range: NSRange)] {
        let ranges = self.ranges(in: text)
        var covered: [NSRange] = []
        text.enumerateAttribute(Self.live, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { covered.append(range) }
        }
        for range in covered { self.restyle(text, range, []) }
        return ranges
    }

    func put(_ ranges: [(id: Int64, range: NSRange)], on text: NSMutableAttributedString) {
        for item in ranges {
            let range = NSIntersectionRange(item.range, NSRange(location: 0, length: text.length))
            if range.length > 0 { self.cover(text, range, with: item.id) }
        }
    }

    private func cover(_ text: NSMutableAttributedString, _ range: NSRange, with id: Int64) {
        var runs: [(NSRange, [Int64])] = []
        text.enumerateAttribute(Self.live, in: range) { value, run, _ in
            runs.append((run, (((value as? [Int64]) ?? []) + [id]).sorted()))
        }
        for (run, ids) in runs { self.restyle(text, run, ids) }
    }

    /// The look of `range` with the live spans `ids` over what was under them, a later span winning.
    private func restyle(_ text: NSMutableAttributedString, _ range: NSRange, _ ids: [Int64]) {
        var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
        text.enumerateAttributes(in: range) { attributes, run, _ in runs.append((run, attributes)) }
        for (run, found) in runs {
            var attributes = found
            let under = (found[Self.under] as? [NSAttributedString.Key: Any]) ?? found.filter { Self.visuals.contains($0.key) }
            for key in Self.visuals + [Self.live, Self.under] { attributes[key] = nil }
            var drawn = under
            if !ids.isEmpty {
                let piece = NSMutableAttributedString(string: " ", attributes: under)
                let spans = ids.compactMap { id in
                    self.styles[id]?.drawn.map { AyuBridgeTextSpan(range: NSRange(location: 0, length: 1), kind: $0.kind, value: $0.value) }
                }
                AyuBridgeTextSpans.apply(spans, to: piece)
                drawn = piece.attributes(at: 0, effectiveRange: nil)
                attributes[Self.live] = ids
                attributes[Self.under] = under
            }
            attributes.merge(drawn) { _, new in new }
            text.setAttributes(attributes, range: run)
        }
    }
}
