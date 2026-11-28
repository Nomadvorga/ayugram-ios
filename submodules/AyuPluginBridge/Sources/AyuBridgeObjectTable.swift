import Foundation

/// One host object of a plugin generation. References to other objects are handle strings and
/// `{"$handle"}` values inside `fields`; callbacks it owns are `{"$callback"}` values there.
struct AyuBridgeRemote {
    let owner: String
    let className: String
    let kind: String
    var fields: [String: AyuBridgeValue]
    var arrayCost: AyuBridgeArrayCost? = nil
    /// The plugin's Python side holds a reference: the host sent it one and has not been told it was dropped.
    var held = false
}

struct AyuBridgeArrayCost {
    let elements: Int
    let encodedBytes: Int
}

/// The host's object table. It counts what each plugin owns as the table changes, undoes the
/// changes of a failed operation from a journal instead of copying the table, and remembers the
/// encoded size of adapter states, so no operation walks every object to check a quota.
/// Worker-only, like the host state it belongs to.
struct AyuBridgeObjectTable: Sequence {
    struct Counts {
        var objects = 0
        var views = 0
    }

    private var storage: [String: AyuBridgeRemote] = [:]
    private var counts: [String: Counts] = [:]
    private var journal: [(handle: String, previous: AyuBridgeRemote?)] = []
    private var journaling = false
    /// Encoded size of the state of the adapter objects it was computed for, and their sum by owner.
    private var adapterBytes: [String: Int] = [:]
    private var adapterTotals: [String: Int] = [:]
    /// Adapter objects whose size is not in `adapterBytes`.
    private var unmeasured: [String: Set<String>] = [:]

    func makeIterator() -> Dictionary<String, AyuBridgeRemote>.Iterator { self.storage.makeIterator() }
    var values: Dictionary<String, AyuBridgeRemote>.Values { self.storage.values }
    var count: Int { self.storage.count }
    func filter(_ isIncluded: (Dictionary<String, AyuBridgeRemote>.Element) throws -> Bool) rethrows -> [String: AyuBridgeRemote] {
        try self.storage.filter(isIncluded)
    }

    func counts(owner: String) -> Counts { self.counts[owner] ?? Counts() }

    subscript(handle: String) -> AyuBridgeRemote? {
        get { self.storage[handle] }
        _modify {
            let previous = self.storage[handle]
            if self.journaling { self.journal.append((handle, previous)) }
            defer { self.account(handle, previous: previous) }
            yield &self.storage[handle]
        }
    }

    @discardableResult
    mutating func removeValue(forKey handle: String) -> AyuBridgeRemote? {
        let previous = self.storage[handle]
        self[handle] = nil
        return previous
    }

    /// Everything one plugin owns leaves; nothing of it can be restored.
    mutating func removeAll(owner: String) {
        let remaining = self.storage.filter { $0.value.owner != owner }
        self.storage = remaining
        self.journal.removeAll(keepingCapacity: true)
        self.counts.removeValue(forKey: owner)
        self.adapterTotals.removeValue(forKey: owner)
        self.unmeasured.removeValue(forKey: owner)
        self.adapterBytes = self.adapterBytes.filter { remaining[$0.key] != nil }
    }

    /// The table's changes are recorded from here to `endRequest`, so `rollback(to:)` can undo them.
    mutating func beginRequest() {
        self.journal.removeAll(keepingCapacity: true)
        self.journaling = true
    }

    mutating func endRequest() {
        self.journaling = false
        self.journal.removeAll(keepingCapacity: true)
    }

    /// A point of the current request to return to.
    func mark() -> Int { self.journal.count }

    /// Undoes every change made since `mark`, newest first.
    mutating func rollback(to mark: Int) {
        guard self.journaling, mark < self.journal.count else { return }
        let undone = self.journal[mark...]
        self.journal.removeSubrange(mark...)
        let wasJournaling = self.journaling
        self.journaling = false
        for entry in undone.reversed() { self[entry.handle] = entry.previous }
        self.journaling = wasJournaling
    }

    private mutating func account(_ handle: String, previous: AyuBridgeRemote?) {
        let current = self.storage[handle]
        if let previous, previous.kind == "adapter" {
            if let bytes = self.adapterBytes.removeValue(forKey: handle) { self.adapterTotals[previous.owner, default: 0] -= bytes }
            if current == nil { self.unmeasured[previous.owner]?.remove(handle) }
        }
        if let current, current.kind == "adapter" { self.unmeasured[current.owner, default: []].insert(handle) }
        guard (previous == nil) != (current == nil), let changed = current ?? previous else { return }
        let step = current == nil ? -1 : 1
        self.counts[changed.owner, default: Counts()].objects += step
        if changed.kind == "view" { self.counts[changed.owner, default: Counts()].views += step }
    }

    /// The encoded size of every adapter state of `owner` except `excluding`, as `JSONEncoder` writes them.
    mutating func adapterStateBytes(owner: String, excluding: String?) throws -> Int {
        if let pending = self.unmeasured[owner], !pending.isEmpty {
            let encoder = JSONEncoder()
            for handle in pending {
                if let remote = self.storage[handle] {
                    let bytes = try encoder.encode(remote.fields).count
                    self.adapterBytes[handle] = bytes
                    self.adapterTotals[owner, default: 0] += bytes
                }
                self.unmeasured[owner]?.remove(handle)
            }
        }
        let total = self.adapterTotals[owner] ?? 0
        guard let excluding, self.storage[excluding]?.owner == owner else { return total }
        return total - (self.adapterBytes[excluding] ?? 0)
    }
}
