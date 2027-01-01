// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Write-once discs whose last write was cut off (power failure, unplugged drive, crash).
///
/// Every finished write ends with a new VAT, the table all files are found through. When one is
/// cut off, its data hides the previous VAT, which is still on the disc together with everything
/// it refers to. Recovery has two separate steps: finding that VAT, which only reads, and
/// recording it again at the end, which makes the disc usable everywhere.
extension UDFVolume {

    public struct Interruption: Sendable, Equatable {
        /// When the last finished write was made; the files are shown as they were then.
        public let lastGoodWrite: Date?
        /// What was recorded after it and belongs to no file.
        public let unfinishedBytes: UInt64

        init(after vat: VATCandidate, lastRecorded: UInt32, sectorSize: Int) {
            lastGoodWrite = vat.entry.modified
            unfinishedBytes = UInt64(lastRecorded - vat.sector) * UInt64(sectorSize)
        }
    }

    /// A file entry that describes a VAT, with the table it points to.
    struct VATCandidate {
        let sector: UInt32
        let entry: FileEntry
        let header: [UInt8]
        let entries: [UInt32]
        let isIntact: Bool
    }

    /// Opens a disc like `open`, but when there is no VAT near its end, searches the whole
    /// disc backwards for the last intact one. Nothing is written.
    public static func recover(_ device: SectorDevice, isCancelled: (() -> Bool)? = nil,
                               progress: @escaping (_ scanned: UInt64, _ total: UInt64) -> Void = { _, _ in }) throws -> UDFVolume {
        let v = UDFVolume(cache: PacketCache(device))
        v.isCancelled = isCancelled
        defer { v.isCancelled = nil }
        try v.mount(search: progress)
        return v
    }

    /// Records the VAT in use again at the end of the disc, so that this app, Windows and macOS
    /// find the files as usual. Uses a few sectors; no file is changed. Ends by mounting the disc
    /// afresh and checking that the new VAT is the one found.
    public func repairInterruptedWrite() throws {
        guard interruption != nil else { return }
        try requireTrustedReadSession()
        try device.repairRecording()
        try prepareWriteOnceAccess()
        let deep = needsRepair
        needsRepair = false
        do {
            try rewriteVAT()
            let expected = vatICBSector
            let verify = { [self] in
                let fresh = try UDFVolume.open(device)
                guard fresh.vatICBSector == expected, fresh.vat == vat, fresh.interruption == nil else {
                    throw UDFError(L("目录已经写入，但读回来的不是刚写的那一份。请关闭并重新打开光盘再检查。", "The file table was written, but a different one was read back. Close and reopen the disc and check it."))
                }
            }
            do { try verify() } catch {
                // Some drives need a new session before they show what was just appended.
                guard let renewable = device as? RenewableReadSession else { throw error }
                try renewable.renewReadSession(validating: verify)
            }
        } catch {
            needsRepair = deep
            throw error
        }
        cache.discardReadCache()
        interruption = nil
    }

    // MARK: Finding a VAT

    /// The VAT described by the sector, if it is one. `isIntact` is false when the table itself
    /// can't be right although its file entry is. The entry must name the block it is in; one that
    /// doesn't belongs to a disc image stored as a file.
    func vatCandidate(_ raw: [UInt8], at s: UInt32) -> VATCandidate? {
        let start = maps[Int(physRef)].partition.start
        guard s >= start, let tag = Tag.parse(raw, checkCRC: false), tag.location == s - start,
              tag.identifier == TagID.fileEntry.rawValue || tag.identifier == TagID.extendedFileEntry.rawValue,
              let fe = try? loadFileEntry(LBAddr(block: s - start, partition: physRef)),
              fe.fileType == 248 || fe.fileType == 0, let data = try? readAll(fe) else { return nil }
        if fe.fileType == 248, data.count >= 152 {
            let hl = Int(data.u16(0))
            guard hl >= 152, hl <= data.count else { return VATCandidate(sector: s, entry: fe, header: [], entries: [], isIntact: false) }
            return VATCandidate(sector: s, entry: fe, header: Array(data[0 ..< hl]),
                                entries: stride(from: hl, to: data.count - 3, by: 4).map { data.u32($0) }, isIntact: true)
        }
        if fe.fileType == 0, data.count >= 36,
           EntityID.parse(data, data.count - 36).identifier.hasPrefix("*UDF Virtual Alloc Tbl") {
            return VATCandidate(sector: s, entry: fe, header: [],
                                entries: stride(from: 0, to: data.count - 36 - 3, by: 4).map { data.u32($0) }, isIntact: true)
        }
        return nil
    }

    func adopt(_ found: VATCandidate) {
        vatHeader = found.header
        vat = found.entries
        vatICBSector = found.sector
    }

    /// Walks the whole recorded area backwards in large reads; the first VAT that leads to a
    /// readable root folder is the newest usable one.
    func searchForVAT(from last: UInt32, progress: (UInt64, UInt64) -> Void) throws {
        let start = maps[Int(physRef)].partition.start
        guard last >= start else { throw MissingVATError() }
        let total = UInt64(last - start + 1) * UInt64(blockSize)
        var end = last + 1   // everything from here on has been searched
        while end > start {
            try checkCancelled()
            let count = min(4096, Int(end - start))
            if let found = try newestVAT(in: end - UInt32(count), count: count) {
                interruption = Interruption(after: found, lastRecorded: last, sectorSize: blockSize)
                needsRepair = true
                return
            }
            end -= UInt32(count)
            progress(UInt64(last + 1 - end) * UInt64(blockSize), total)
        }
        throw UDFError(L("整张盘上都没有找到完好的文件目录，无法找回文件", "No intact file table was found anywhere on the disc, so its files can't be recovered"))
    }

    /// Searches one range from its end, reading it in ever smaller pieces around bad spots.
    private func newestVAT(in first: UInt32, count: Int) throws -> VATCandidate? {
        try checkCancelled()
        if let data = try? device.readSectors(first, count: count), data.count == count * blockSize {
            let start = maps[Int(physRef)].partition.start
            for i in stride(from: count - 1, through: 0, by: -1) {
                let o = i * blockSize, s = first + UInt32(i)
                // Cheap test first: this runs for every sector of the disc.
                let id = data.u16(o)
                guard id == TagID.fileEntry.rawValue || id == TagID.extendedFileEntry.rawValue, data.u32(o + 12) == s - start,
                      let found = vatCandidate(Array(data[o ..< o + blockSize]), at: s), found.isIntact, leadsToFiles(found) else { continue }
                return found
            }
            return nil
        }
        // An ECC block is readable as a whole or not at all; retrying its sectors takes the drive ages.
        guard count > max(1, device.appendAlignment) else { return nil }
        let piece = count > 256 ? 256 : (count > 16 ? 16 : 1)
        var end = count
        while end > 0 {
            let from = (end - 1) / piece * piece
            if let found = try newestVAT(in: first + UInt32(from), count: end - from) { return found }
            end = from
        }
        return nil
    }

    /// Tries the VAT out: everything it maps was recorded before it, and the root folder can be listed.
    func leadsToFiles(_ found: VATCandidate) -> Bool {
        let block = found.sector - maps[Int(physRef)].partition.start
        guard found.entries.allSatisfy({ $0 < block || $0 == 0xFFFF_FFFF }) else { return false }
        let previous = (vatHeader, vat, vatICBSector)
        adopt(found)
        if let fsd = try? readBlocks(fsdAddr, 1), Tag.parse(fsd)?.identifier == TagID.fileSet.rawValue,
           let root = try? loadFileEntry(LBAddr.parse(fsd, 404)), root.isDirectory, (try? readFIDs(root)) != nil { return true }
        (vatHeader, vat, vatICBSector) = previous
        return false
    }
}
