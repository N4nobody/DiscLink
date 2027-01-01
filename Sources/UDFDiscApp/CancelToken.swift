// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Stops a running operation: set on the main actor, polled on the I/O queue.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
