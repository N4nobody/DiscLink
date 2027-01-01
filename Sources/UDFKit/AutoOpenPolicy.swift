// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Decides when a disc in a drive is opened without a click: once per insertion.
///
/// The only sign of a disc is that its drive has a BSD name, and the name also disappears while
/// we hold the drive exclusively and for some seconds after we let go, until macOS has mounted
/// the disc again. Neither may count as the disc being taken out: that would reopen a disc the
/// user closed, or keep grabbing one that can't be opened at all.
public struct AutoOpenPolicy {
    /// Drives whose current disc was already opened, closed by the user, or passed over.
    private var handled = Set<UInt64>()
    private var releasedAt: [UInt64: Date] = [:]
    private var seenAt: [UInt64: Date] = [:]
    /// How long macOS may take to mount a disc again after we release its drive.
    static let remountTime: TimeInterval = 15
    /// A disc that just went in is still being mounted by macOS; give it a moment.
    static let settleTime: TimeInterval = 2

    public enum Next: Equatable { case nothing, wait(TimeInterval), open(DriveInfo) }

    public init() {}

    /// Don't open this drive's current disc by itself (again).
    public mutating func markHandled(_ id: UInt64) { handled.insert(id) }

    /// The disc was ejected: open whatever goes in next.
    public mutating func markEjected(_ id: UInt64) { handled.remove(id); releasedAt[id] = nil }

    /// We gave the drive back to macOS, after closing its disc or failing to open it.
    public mutating func markReleased(_ id: UInt64, at now: Date = Date()) { releasedAt[id] = now }

    /// Takes in the current drive list. `held` is the drive we have open or are opening.
    /// Returns the drives that really have no disc.
    @discardableResult
    public mutating func update(_ drives: [DriveInfo], held: UInt64?, at now: Date = Date()) -> Set<UInt64> {
        var empty = Set<UInt64>()
        for d in drives {
            guard d.bsdName.isEmpty else {
                if seenAt[d.stableID] == nil { seenAt[d.stableID] = now }
                continue
            }
            seenAt[d.stableID] = nil
            let remounting = releasedAt[d.stableID].map { now.timeIntervalSince($0) < Self.remountTime } ?? false
            if d.stableID != held && !remounting {
                handled.remove(d.stableID)
                empty.insert(d.stableID)
            }
        }
        return empty
    }

    /// The disc to open now, if any.
    public func next(_ drives: [DriveInfo], at now: Date = Date()) -> Next {
        guard let d = drives.first(where: { !$0.bsdName.isEmpty && !handled.contains($0.stableID) }) else { return .nothing }
        if let seen = seenAt[d.stableID], now.timeIntervalSince(seen) < Self.settleTime {
            return .wait(Self.settleTime - now.timeIntervalSince(seen))
        }
        return .open(d)
    }
}
