import Foundation

/// A terminal cancellation flag shared with utility work and the store's `whileActive` checks.
/// It never reads a controller or a UIKit object, including while waiting for an import's lock.
final class AyuMediaFoldersKeyboardGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.active
    }

    func cancel() {
        self.lock.lock()
        self.active = false
        self.lock.unlock()
    }
}
