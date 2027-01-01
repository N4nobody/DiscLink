// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

final class StagedDirectory {
    let fe: FileEntry
    var fids: [FID]
    var dirty = false
    var touchedAt: Date?

    init(fe: FileEntry, fids: [FID]) {
        self.fe = fe
        self.fids = fids
    }

    func markDirty(now: Date?) {
        dirty = true
        if let now { touchedAt = now }
    }
}

/// Write support: add files, create folders, delete. Every public mutation runs as one
/// transaction: the integrity descriptor is marked "open" on the disc first, all metadata is
/// staged in the packet cache, flushed, and only then the integrity descriptor is closed again.
extension UDFVolume {

    // MARK: Transactions

    func stageDirectory(_ dir: FileEntry) throws -> StagedDirectory {
        if let existing = stagedDirectories[dir.addr] { return existing }
        let state = StagedDirectory(fe: dir, fids: try readFIDs(dir))
        stagedDirectories[dir.addr] = state
        stagedDirectoryOrder.append(dir.addr)
        return state
    }

    func flushStagedDirectories() throws {
        for addr in stagedDirectoryOrder {
            guard let state = stagedDirectories[addr], state.dirty else { continue }
            state.dirty = false
            try writeDirectory(state.fe, state.fids, now: state.touchedAt)
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        if let r = readOnlyReason { throw UDFError(L("无法写入：\(r)", "Can't write: \(r)")) }
        guard !transactionInProgress else { throw UDFError(L("写入操作尚未完成", "A write operation is already in progress")) }
        transactionInProgress = true
        stagedDirectories.removeAll()
        stagedDirectoryOrder.removeAll()
        defer {
            transactionInProgress = false
            stagedDirectories.removeAll()
            stagedDirectoryOrder.removeAll()
        }
        if vatRef != nil { try vatTransaction(body); return }
        guard let bm = bitmap else { throw UDFError(L("无法写入：没有空间位图", "Can't write: there is no space bitmap")) }
        let savedBitmap = bm.raw
        let savedLVID = lvid
        // 1. Mark the volume open so an interrupted write is detectable.
        setLVID(open: true)
        try writeLVID()
        try cache.flush()
        do {
            try body()
            try flushStagedDirectories()
            try writeBitmap()
            try cache.flush()
            // 2. Close it only once everything else is on the disc.
            setLVID(open: false)
            try writeLVID()
            try cache.flush()
        } catch {
            stagedDirectories.removeAll()
            stagedDirectoryOrder.removeAll()
            cache.discard()
            bm.raw = savedBitmap
            bm.dirtyBlocks.removeAll()
            lvid = savedLVID
            try? writeLVID()
            try? cache.flush()
            throw error
        }
    }

    private func setLVID(open: Bool) {
        Timestamp.encode(Date(), into: &lvid, 16)
        lvid.put32(28, open ? 0 : 1)
        let n = Int(lvid.u32(72))
        if let bm = bitmap, Int(bm.ref) < n { lvid.put32(80 + 4 * Int(bm.ref), UInt32(bm.freeCount)) }
        let iu = 80 + 8 * n
        if lvid.u32(76) >= 32 { EntityID.implementation.write(&lvid, iu) }
    }

    private func writeLVID() throws {
        let n = Int(lvid.u32(72))
        let length = 80 + 8 * n + Int(lvid.u32(76))
        let t = Tag.parse(lvid, checkCRC: false)!
        Tag.write(into: &lvid, id: .integrity, version: t.version, serial: t.serial, location: lvidSector, length: length)
        // The LVID lives at a physical sector outside the partitions.
        try cache.write(lvidSector, padToBlocks(lvid), allowDirect: false)
    }

    private func writeBitmap() throws {
        guard let bm = bitmap, !bm.dirtyBlocks.isEmpty else { return }
        let t = Tag.parse(bm.raw, checkCRC: false)!
        let crcLen = Int(t.crcLength)
        Tag.write(into: &bm.raw, id: .spaceBitmap, version: t.version, serial: t.serial,
                  location: bm.firstBlock, length: 16 + crcLen)
        var blocks = bm.dirtyBlocks
        blocks.insert(0)
        let padded = padToBlocks(bm.raw)
        for b in blocks.sorted() where (b + 1) * blockSize <= padded.count {
            try writeBlocks(LBAddr(block: bm.firstBlock + UInt32(b), partition: bm.ref),
                            Array(padded[(b * blockSize) ..< ((b + 1) * blockSize)]))
        }
        bm.dirtyBlocks.removeAll()
    }

    private func padToBlocks(_ b: [UInt8]) -> [UInt8] {
        let n = (b.count + blockSize - 1) / blockSize * blockSize
        return n == b.count ? b : b + [UInt8](repeating: 0, count: n - b.count)
    }

    // MARK: Counters

    private func nextUniqueID() -> UInt64 {
        if vatRef != nil {
            if nextUnique & 0xFFFF_FFFF < 16 { nextUnique = (nextUnique & ~0xFFFF_FFFF) | 16 }
            defer { nextUnique += 1 }
            return nextUnique
        }
        var id = lvid.u64(40)
        if id & 0xFFFF_FFFF < 16 { id = (id & ~0xFFFF_FFFF) | 16 }
        lvid.put64(40, id + 1)
        return id
    }

    private func adjustCounts(files: Int = 0, dirs: Int = 0) {
        if vatRef != nil {
            guard vatHeader.count >= 144 else { return }
            vatHeader.put32(136, UInt32(max(0, Int(vatHeader.u32(136)) + files)))
            vatHeader.put32(140, UInt32(max(0, Int(vatHeader.u32(140)) + dirs)))
            return
        }
        let n = Int(lvid.u32(72))
        guard lvid.u32(76) >= 40 else { return }
        let o = 80 + 8 * n + 32
        lvid.put32(o, UInt32(max(0, Int(lvid.u32(o)) + files)))
        lvid.put32(o + 4, UInt32(max(0, Int(lvid.u32(o + 4)) + dirs)))
    }

    private var packetAlign: Int {
        switch maps[Int(rootICB.partition)].kind {
        case .sparable(let pl): return Int(pl)
        default: return max(1, device.packetSectors)
        }
    }

    // MARK: Low-level allocation

    private func allocate(_ count: Int, align: Int = 1, near: UInt32? = nil) throws -> [Extent] {
        if let v = vatRef {
            // Virtual block numbers: reuse a freed one for single blocks, else take fresh ones.
            let ref = UInt16(v)
            if count == 1, let i = vat.firstIndex(of: 0xFFFF_FFFF) {
                vat[i] = 0xFFFF_FFFE
                return [Extent(length: UInt32(blockSize), kind: .recorded, location: LBAddr(block: UInt32(i), partition: ref))]
            }
            let first = vat.count
            vat += [UInt32](repeating: 0xFFFF_FFFE, count: count)
            return [Extent(length: UInt32(count * blockSize), kind: .recorded, location: LBAddr(block: UInt32(first), partition: ref))]
        }
        guard let bm = bitmap else { throw UDFError(L("没有空间位图", "There is no space bitmap")) }
        let maxExtentBlocks = (0x3FFF_FFFF / blockSize)
        var out: [Extent] = []
        for run in try bm.allocate(count, align: align, near: near.map { Int($0) }) {
            var start = run.start, left = run.count
            while left > 0 {
                let n = min(left, maxExtentBlocks)
                out.append(Extent(length: UInt32(n * blockSize), kind: .recorded, location: LBAddr(block: start, partition: bm.ref)))
                start += UInt32(n); left -= n
            }
        }
        return out
    }

    private func free(_ e: Extent) {
        if let v = vatRef {
            // Only virtual blocks can be released; recorded sectors stay used forever.
            guard Int(e.location.partition) == v else { return }
            let n = (Int(e.length) + blockSize - 1) / blockSize
            for i in 0 ..< n {
                let b = Int(e.location.block) + i
                if b < vat.count { vat[b] = 0xFFFF_FFFF; staged[UInt32(b)] = nil }
            }
            return
        }
        guard let bm = bitmap, e.location.partition == bm.ref, e.kind != .notAllocated else { return }
        let n = (Int(e.length) + blockSize - 1) / blockSize
        for i in 0 ..< n {
            let b = Int(e.location.block) + i
            if b < bm.numBits { bm.set(b, free: true) }
        }
    }

    private func freeBlock(_ a: LBAddr) { free(Extent(length: UInt32(blockSize), kind: .recorded, location: a)) }

    // MARK: File entry serialisation

    func newFileEntry(at addr: LBAddr, directory: Bool, now: Date, modified: Date?) -> FileEntry {
        let fe = FileEntry(addr: addr, raw: FileEntry.template(blockSize: blockSize, directory: directory, now: now, modified: modified), extended: false)
        fe.uniqueID = nextUniqueID()
        return fe
    }

    func writeFileEntry(_ fe: FileEntry, inline: [UInt8]? = nil) throws {
        var ads: [UInt8] = []
        if let data = inline {
            fe.adType = 3
            ads = data
            fe.blocksRecorded = 0
        } else {
            let long = fe.adType == 1
            if fe.adType != 0 && fe.adType != 1 { fe.adType = 0 }
            var recorded: UInt64 = 0
            for e in fe.extents {
                var d = [UInt8](repeating: 0, count: long ? 16 : 8)
                d.put32(0, e.length | (e.kind.rawValue << 30))
                if long { e.location.write(&d, 4) } else { d.put32(4, e.location.block) }
                ads += d
                if e.kind != .notAllocated { recorded += UInt64((Int(e.length) + blockSize - 1) / blockSize) }
            }
            fe.blocksRecorded = recorded
        }
        let base = fe.adOffset
        // Continuation blocks are rebuilt from scratch every time the entry is written.
        for a in fe.aedBlocks { freeBlock(a) }
        fe.aedBlocks.removeAll()
        if base + ads.count > blockSize {
            ads = try spillToAllocationExtents(fe, ads: ads)
        }
        fe.raw.replaceSubrange(base ..< blockSize, with: [UInt8](repeating: 0, count: blockSize - base))
        fe.raw.putBytes(base, ads)
        fe.adLength = ads.count
        let old = Tag.parse(fe.raw, checkCRC: false).flatMap { $0.identifier == 0 ? nil : $0 }
        Tag.write(into: &fe.raw, id: fe.extended ? .extendedFileEntry : .fileEntry,
                  version: old?.version ?? tagVersion, serial: old?.serial ?? tagSerial,
                  location: fe.addr.block, length: base + ads.count)
        try writeBlocks(fe.addr, fe.raw)
    }

    /// A file with more extents than fit in its entry keeps the rest in a chain of Allocation
    /// Extent Descriptors. Returns the descriptors that stay in the entry itself.
    private func spillToAllocationExtents(_ fe: FileEntry, ads: [UInt8]) throws -> [UInt8] {
        let long = fe.adType == 1
        let adSize = long ? 16 : 8
        var entries = stride(from: 0, to: ads.count, by: adSize).map { Array(ads[$0 ..< $0 + adSize]) }
        let inEntry = (blockSize - fe.adOffset) / adSize - 1
        let perAED = (blockSize - 24) / adSize - 1
        guard inEntry >= 1, perAED >= 1 else { throw UDFError(L("文件条目空间不足，无法记录分配信息", "Not enough room in the file entry to record where the data is")) }
        let head = Array(entries.prefix(inEntry))
        entries.removeFirst(inEntry)
        var chunks: [[[UInt8]]] = []
        while !entries.isEmpty {
            let n = entries.count <= perAED + 1 ? entries.count : perAED
            chunks.append(Array(entries.prefix(n)))
            entries.removeFirst(n)
        }
        let addrs = try chunks.map { _ in try allocate(1, near: fe.addr.block)[0].location }
        func continuation(_ a: LBAddr) -> [UInt8] {
            var d = [UInt8](repeating: 0, count: adSize)
            d.put32(0, UInt32(blockSize) | (ExtentKind.continuation.rawValue << 30))
            if long { a.write(&d, 4) } else { d.put32(4, a.block) }
            return d
        }
        for (i, chunk) in chunks.enumerated() {
            var region = chunk.flatMap { $0 }
            if i + 1 < chunks.count { region += continuation(addrs[i + 1]) }
            var b = [UInt8](repeating: 0, count: blockSize)
            b.put32(16, i == 0 ? 0 : addrs[i - 1].block)    // previous allocation extent
            b.put32(20, UInt32(region.count))
            b.putBytes(24, region)
            Tag.write(into: &b, id: .allocationExtent, version: tagVersion, serial: tagSerial,
                      location: addrs[i].block, length: 24 + region.count)
            try writeBlocks(addrs[i], b)
        }
        fe.aedBlocks = addrs
        fe.blocksRecorded += UInt64(addrs.count)
        return head.flatMap { $0 } + continuation(addrs[0])
    }

    private func touch(_ fe: FileEntry, _ now: Date) {
        Timestamp.encode(now, into: &fe.raw, fe.modTimeOffset)
        Timestamp.encode(now, into: &fe.raw, fe.attrTimeOffset)
    }

    // MARK: Directories

    /// Rewrites a directory's FIDs and its file entry, preserving the supplied entries.
    private func writeDirectory(_ dir: FileEntry, _ originalFIDs: [FID], now: Date?) throws {
        var fids = originalFIDs
        var offsets: [Int] = []
        var size = 0
        for i in fids.indices {
            // Strip boundary padding we added in an earlier pass so repeated edits never
            // accumulate redundant ImplementationUse bytes.
            if fids[i].implUse.count >= 32,
               EntityID.parse(fids[i].implUse, 0).identifier == EntityID.implementation.identifier,
               fids[i].implUse.dropFirst(32).allSatisfy({ $0 == 0 }) {
                fids[i].implUse = []
            }
            // UDF 2.01 2.3.4.4: on all partition types, a FID body may cross a logical
            // block boundary, but its 16-byte descriptor tag must not. Extend this FID so
            // the next tag has at least 16 bytes in the current block.
            let remaining = (blockSize - (size + fids[i].size) % blockSize) % blockSize
            if remaining > 0 && remaining < 16 {
                let wasEmpty = fids[i].implUse.isEmpty
                let extra = wasEmpty ? 32 : remaining
                fids[i].implUse += [UInt8](repeating: 0, count: extra)
                guard fids[i].implUse.count >= 32 else {
                    throw UDFError(L("目录条目的实现信息损坏", "A folder entry has invalid implementation information"))
                }
                if wasEmpty { EntityID.implementation.write(&fids[i].implUse, 0) }
            }
            guard fids[i].size <= blockSize else {
                throw UDFError(L("目录条目过大，无法按扇区边界写入", "A folder entry is too large to fit the sector layout"))
            }
            offsets.append(size)
            size += fids[i].size
        }
        let inlineCap = blockSize - dir.adOffset
        func serialize(locationFor: (Int) -> UInt32, total: Int) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: total)
            var o = 0
            for f in fids {
                buf.put16(o + 16, f.version)
                buf[o + 18] = f.characteristics
                buf[o + 19] = UInt8(f.nameRaw.count)
                buf.putBytes(o + 20, f.icb)
                buf.put16(o + 36, UInt16(f.implUse.count))
                buf.putBytes(o + 38, f.implUse)
                buf.putBytes(o + 38 + f.implUse.count, f.nameRaw)
                Tag.write(into: &buf, at: o, id: .fileIdentifier, version: tagVersion, serial: tagSerial,
                          location: locationFor(o), length: f.size)
                o += f.size
            }
            return buf
        }

        dir.infoLength = UInt64(size)
        if let now { touch(dir, now) }
        if dir.adType == 3 && size <= inlineCap {
            let data = serialize(locationFor: { _ in dir.addr.block }, total: size)
            try writeFileEntry(dir, inline: data)
            return
        }
        // Block-backed directory.
        let need = max(1, (size + blockSize - 1) / blockSize)
        if vatRef != nil {
            // UDF 2.01 2.3.10: directory data belongs in physical space, even when
            // its ICB is virtual. A short_ad spanning virtual blocks is not valid.
            var data = serialize(locationFor: { _ in 0 }, total: size)
            data += [UInt8](repeating: 0, count: need * blockSize - data.count)
            let partition = maps[Int(physRef)].partition
            var extents: [Extent] = []
            var fidIndex = 0
            for i in 0 ..< need {
                let at = try device.nextWritableAddress()
                guard at >= partition.start,
                      UInt64(at) < UInt64(partition.start) + UInt64(partition.length) else {
                    throw UDFError(L("目录数据超出可写分区", "Folder data is outside the writable partition"))
                }
                let begin = i * blockSize, end = begin + blockSize
                // Query each sector's actual address: CD-R packet writes can leave
                // link blocks. Retag the full buffer so a crossing FID keeps its CRC.
                while fidIndex < fids.count && offsets[fidIndex] < end {
                    Tag.write(into: &data, at: offsets[fidIndex], id: .fileIdentifier,
                              version: tagVersion, serial: tagSerial,
                              location: at - partition.start, length: fids[fidIndex].size)
                    fidIndex += 1
                }
                let runs = try cache.append(Array(data[begin ..< end]))
                guard runs.count == 1, runs[0].start == at, runs[0].count == 1 else {
                    throw UDFError(L("目录没有写在预期位置（光驱报告的地址变了）", "The folder didn't land where expected (the drive reported a different address)"))
                }
                let length = UInt32(min(blockSize, size - begin))
                let location = LBAddr(block: at - partition.start, partition: physRef)
                if var last = extents.last, last.length % UInt32(blockSize) == 0,
                   last.location.block + last.length / UInt32(blockSize) == location.block,
                   UInt64(last.length) + UInt64(length) <= 0x3FFF_FFFF {
                    last.length += length
                    extents[extents.count - 1] = last
                } else {
                    extents.append(Extent(length: length, kind: .recorded, location: location))
                }
            }
            if dir.adType != 3 { for e in dir.extents { free(e) } }
            dir.adType = 1
            dir.extents = extents
            try writeFileEntry(dir)
            return
        }
        var blocks: [LBAddr] = []
        if dir.adType != 3 {
            for e in dir.extents where e.kind != .notAllocated {
                let n = (Int(e.length) + blockSize - 1) / blockSize
                for i in 0 ..< n { blocks.append(LBAddr(block: e.location.block + UInt32(i), partition: e.location.partition)) }
            }
        } else {
            dir.adType = 0
        }
        while blocks.count > need { freeBlock(blocks.removeLast()) }
        if blocks.count < need {
            let near = blocks.last.map { $0.block + 1 } ?? dir.addr.block
            for e in try allocate(need - blocks.count, near: near) {
                for i in 0 ..< Int(e.length) / blockSize { blocks.append(LBAddr(block: e.location.block + UInt32(i), partition: e.location.partition)) }
            }
        }
        var data = serialize(locationFor: { blocks[$0 / blockSize].block }, total: size)
        data += [UInt8](repeating: 0, count: need * blockSize - data.count)
        for (i, b) in blocks.enumerated() {
            try writeBlocks(b, Array(data[(i * blockSize) ..< ((i + 1) * blockSize)]))
        }
        // Coalesce into extents; only the last one may end mid-block.
        var extents: [Extent] = []
        for b in blocks {
            if var last = extents.last, last.location.partition == b.partition,
               last.location.block + last.length / UInt32(blockSize) == b.block, Int(last.length) + blockSize <= 0x3FFF_FFFF {
                last.length += UInt32(blockSize)
                extents[extents.count - 1] = last
            } else {
                extents.append(Extent(length: UInt32(blockSize), kind: .recorded, location: b))
            }
        }
        let slack = need * blockSize - size
        extents[extents.count - 1].length -= UInt32(slack)
        dir.extents = extents
        try writeFileEntry(dir)
    }

    private func childFID(name: String, fe: FileEntry, directory: Bool) throws -> FID {
        let raw = CS0.encode(name)
        guard raw.count <= 255 else { throw UDFError(L("文件名太长：\(name)", "File name is too long: \(name)")) }
        return FID(characteristics: directory ? 0x02 : 0,
                   icb: FID.longAD(block: fe.addr.block, partition: fe.addr.partition, length: UInt32(blockSize),
                                   uniqueID: UInt32(truncatingIfNeeded: fe.uniqueID)),
                   nameRaw: raw)
    }

    static func validateFilename(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw UDFError(L("文件名无效：\(name)", "Invalid file name: \(name)"))
        }
    }

    private func parentAndName(_ path: String) throws -> (FileEntry, String, String) {
        var comps = Self.components(path)
        guard let name = comps.popLast() else { throw UDFError(L("路径无效：\(path)", "Invalid path: \(path)")) }
        try Self.validateFilename(name)
        let parentPath = comps.joined(separator: "/")
        let parent = try resolve(parentPath).fe
        guard parent.isDirectory else { throw UDFError(L("不是文件夹：\(parentPath)", "Not a folder: \(parentPath)")) }
        return (parent, name, parentPath)
    }

    // MARK: Public write API

    /// Upper bound for writing one folder again plus a complete recovery VAT, checked before any append.
    private func checkDirectoryCapacity(_ dir: FileEntry, fids: [FID]) throws {
        guard vatRef != nil else { return }
        func add(_ a: UInt64, _ b: UInt64) throws -> UInt64 {
            let (value, overflow) = a.addingReportingOverflow(b)
            guard !overflow else { throw UDFError(L("空间不足：改动这个文件夹需要的空间太大", "Not enough space: changing this folder needs too much room")) }
            return value
        }
        func multiply(_ a: UInt64, _ b: UInt64) throws -> UInt64 {
            let (value, overflow) = a.multipliedReportingOverflow(by: b)
            guard !overflow else { throw UDFError(L("空间不足：改动这个文件夹需要的空间太大", "Not enough space: changing this folder needs too much room")) }
            return value
        }
        func roundedUp(_ value: UInt64, by unit: UInt64) -> UInt64 {
            value / unit + (value % unit == 0 ? 0 : 1)
        }

        // At most 32 padding bytes are added per FID. Assume every directory sector
        // lands in a separate physical extent, so CD-R links also bound the AED count.
        var directoryBytes: UInt64 = 0
        for fid in fids { directoryBytes = try add(directoryBytes, add(UInt64(fid.size), 32)) }
        let directoryBlocks = max(1, roundedUp(directoryBytes, by: UInt64(blockSize)))
        let entryCapacity = (blockSize - dir.adOffset) / 16
        let aedCapacity = (blockSize - 24) / 16 - 1
        var aedBlocks: UInt64 = 0
        if directoryBlocks > UInt64(entryCapacity) {
            guard entryCapacity >= 2, aedCapacity >= 1 else {
                throw UDFError(L("目录条目空间不足，无法记录分配信息", "Not enough space in the folder entry for allocation descriptors"))
            }
            aedBlocks = roundedUp(directoryBlocks - UInt64(entryCapacity - 1), by: UInt64(aedCapacity))
        }
        let metadataBlocks = try add(1, aedBlocks) // directory ICB and replacement AEDs
        let vatEntries = try add(UInt64(vat.count), aedBlocks)
        let vatBytes = try add(UInt64(vatHeader.count), multiply(vatEntries, 4))
        let vatBlocks = vatBytes > UInt64(blockSize - 176)
            ? roundedUp(vatBytes, by: UInt64(blockSize)) : 0

        let alignment = UInt64(max(1, device.appendAlignment))
        let gap = max(8, alignment) // conservative per-command link/recording-unit allowance
        // PacketCache appends at most 32 sectors per command. Each VAT needs its data,
        // up to one alignment unit for its final ICB, and another for a failed flush.
        // Include link allowance at every append and flush, then reserve TWO VATs:
        // the attempted commit and the old-state VAT written by vatTransaction on error.
        let vatCommands = try add(add(roundedUp(vatBlocks, by: 32), roundedUp(alignment, by: 32)), 1)
        let vatBudget = try add(add(vatBlocks, multiply(alignment, 2)), multiply(gap, vatCommands))
        let directoryBudget = try multiply(directoryBlocks, add(1, gap))
        let metadataBudget = try add(metadataBlocks, multiply(gap, roundedUp(metadataBlocks, by: 32)))
        let required = try add(add(directoryBudget, metadataBudget), multiply(vatBudget, 2))

        let nwa = UInt64(try device.nextWritableAddress())
        let partition = maps[Int(physRef)].partition
        let partitionEnd = try add(UInt64(partition.start), UInt64(partition.length))
        let inPartition = nwa >= UInt64(partition.start) && nwa < partitionEnd
        let available = min(UInt64(device.appendableSectors), inPartition ? partitionEnd - nwa : 0)
        guard available >= required else {
            throw UDFError(L("空间不足：改动这个文件夹需要预留 \(required) 个扇区（含失败恢复空间），当前可用 \(available) 个",
                             "Not enough space: changing this folder requires \(required) reserved sectors, including recovery space; \(available) are available"))
        }
    }

    /// Rewrites one existing directory's layout without adding or removing entries,
    /// changing its timestamps, or changing file contents. On write-once discs this
    /// appends replacement directory data and commits it with a new VAT.
    public func repairDirectoryLayout(_ path: String = "/") throws {
        let dir = try resolve(path).fe
        let fids = try readFIDs(dir)
        // Keep this outside vatTransaction: a rejected preflight must never attempt
        // even the transaction's recovery write.
        try checkDirectoryCapacity(dir, fids: fids)
        try transaction {
            try writeDirectory(dir, fids, now: nil)
        }
    }

    private struct ImportItemSpec {
        let path: String
        let directory: Bool
        let overwrite: Bool
        let size: UInt64
    }

    private func collectAddSpecs(from source: URL, to path: String, overwrite: Bool, depth: Int = 0) throws -> [ImportItemSpec] {
        guard depth < 256 else {
            throw UDFError(L("本地目录层级过深或存在循环链接：\(source.path)", "Local folder hierarchy is too deep or contains a symlink cycle: \(source.path)"))
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir) else {
            throw UDFError(L("找不到本地文件：\(source.path)", "Local file not found: \(source.path)"))
        }
        let comps = Self.components(path)
        guard let name = comps.last else { throw UDFError(L("路径无效：\(path)", "Invalid path: \(path)")) }
        try Self.validateFilename(name)
        guard CS0.encode(name).count <= 255 else { throw UDFError(L("文件名太长：\(name)", "File name is too long: \(name)")) }
        let normalizedPath = comps.joined(separator: "/")
        let parentPath = comps.dropLast().joined(separator: "/")
        var existingEntry: FID?
        if depth == 0 {
            let parent = try resolve(parentPath).fe
            guard parent.isDirectory else { throw UDFError(L("不是文件夹：\(parentPath)", "Not a folder: \(parentPath)")) }
            let fids = try readFIDs(parent)
            existingEntry = fids.first { !$0.isDeleted && !$0.isParent && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        } else if let parent = try? resolve(parentPath).fe, parent.isDirectory, let fids = try? readFIDs(parent) {
            existingEntry = fids.first { !$0.isDeleted && !$0.isParent && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        var specs: [ImportItemSpec] = []
        if let existing = existingEntry {
            if isDir.boolValue && existing.isDirectory {
                let items = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
                for item in items where !DiscName.isFinderFile(item.lastPathComponent) {
                    specs += try collectAddSpecs(from: item, to: normalizedPath + "/" + item.lastPathComponent, overwrite: overwrite, depth: depth + 1)
                }
                return specs
            }
            guard overwrite else { throw UDFError(L("已经存在：\(name)", "Already exists: \(name)")) }
        }
        if isDir.boolValue {
            specs.append(ImportItemSpec(path: normalizedPath, directory: true, overwrite: existingEntry != nil, size: 0))
            let items = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
            for item in items where !DiscName.isFinderFile(item.lastPathComponent) {
                specs += try collectAddSpecs(from: item, to: normalizedPath + "/" + item.lastPathComponent, overwrite: overwrite, depth: depth + 1)
            }
            return specs
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        specs.append(ImportItemSpec(path: normalizedPath, directory: false, overwrite: existingEntry != nil, size: size))
        return specs
    }

    private func verifyBatchCapacity(_ batches: [[ImportItemSpec]]) throws {
        if let r = readOnlyReason { throw UDFError(L("无法写入：\(r)", "Can't write: \(r)")) }
        let nonEmpty = batches.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return }
        let inlineLimit = UInt64(max(0, blockSize - 176))
        func blocksForData(_ bytes: UInt64) -> UInt64 {
            bytes == 0 ? 0 : (bytes - 1) / UInt64(blockSize) + 1
        }
        func aedBlocks(for dataBlocks: UInt64, longAD: Bool) -> UInt64 {
            let adSize = UInt64(longAD ? 16 : 8)
            let maxBlocksPerExtent = UInt64(max(1, 0x3FFF_FFFF / blockSize))
            let extents = dataBlocks == 0 ? 0 : (dataBlocks - 1) / maxBlocksPerExtent + 1
            let inEntry = UInt64(max(1, (blockSize - 176) / Int(adSize)))
            if extents <= inEntry { return 0 }
            let perAED = UInt64(max(1, (blockSize - 24) / Int(adSize) - 1))
            let spilled = extents - max(1, inEntry - 1)
            return (spilled - 1) / perAED + 1
        }
        func formatBytes(_ bytes: UInt64) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
        }

        if vatRef != nil {
            let available = UInt64(appendableSectors)
            let align = UInt64(max(1, device.appendAlignment))
            let cdLinkGap: UInt64 = device.appendAlignment == 1 ? 7 : 0
            let flushGap: UInt64 = device.appendAlignment > 1 ? align : 7
            var projectedVATEntries = UInt64(vat.count)
            var totalRequired: UInt64 = 0
            var totalBytes: UInt64 = 0
            var createdDirs = Set<String>()

            for batch in nonEmpty {
                var batchDataSectors: UInt64 = 0
                var batchVirtualBlocks: UInt64 = 0
                var byParent: [String: [ImportItemSpec]] = [:]
                for item in batch {
                    let parent = Self.components(item.path).dropLast().joined(separator: "/")
                    byParent[parent, default: []].append(item)
                    if item.directory { createdDirs.insert(Self.components(item.path).joined(separator: "/")) }
                    batchVirtualBlocks &+= 1
                    if !item.directory {
                        totalBytes &+= item.size
                        if item.size > inlineLimit {
                            let db = blocksForData(item.size)
                            let packets = (db + 31) / 32
                            batchDataSectors &+= db + packets * cdLinkGap
                            batchVirtualBlocks &+= aedBlocks(for: db, longAD: true)
                        }
                    }
                }
                for (parentPath, children) in byParent {
                    let existingLen: UInt64
                    if !createdDirs.contains(parentPath), let existingDir = try? resolve(parentPath).fe {
                        batchVirtualBlocks &+= 1
                        existingLen = existingDir.infoLength
                    } else {
                        existingLen = 40
                    }
                    let estDirBytes = existingLen + UInt64(children.count) * 96
                    if estDirBytes > inlineLimit {
                        let dirSectors = blocksForData(estDirBytes)
                        batchDataSectors &+= dirSectors * (1 + cdLinkGap)
                    }
                }
                let virtPackets = batchVirtualBlocks == 0 ? 0 : (batchVirtualBlocks + 31) / 32
                let virtSectors = batchVirtualBlocks + virtPackets * cdLinkGap
                projectedVATEntries &+= batchVirtualBlocks
                let vatBytes = UInt64(vatHeader.count) + projectedVATEntries * 4
                let vatDataBlocks = vatBytes > inlineLimit ? blocksForData(vatBytes) : 0
                let vatDataSectors = vatDataBlocks + (vatDataBlocks == 0 ? 0 : ((vatDataBlocks + 31) / 32) * cdLinkGap)
                let vatCommitSectors = vatDataSectors + align + flushGap
                totalRequired &+= batchDataSectors + virtSectors + vatCommitSectors
            }
            let curVATBytes = UInt64(vatHeader.count) + projectedVATEntries * 4
            let curVATBlocks = curVATBytes > inlineLimit ? blocksForData(curVATBytes) : 0
            let recoverySectors = curVATBlocks + (curVATBlocks == 0 ? 0 : ((curVATBlocks + 31) / 32) * cdLinkGap) + align + flushGap
            totalRequired &+= recoverySectors

            guard available >= totalRequired else {
                let needed = formatBytes(max(totalBytes, totalRequired * UInt64(blockSize)))
                let avail = formatBytes(available * UInt64(blockSize))
                throw UDFError(L("光盘空间不足：需要约 \(needed)（含目录与 VAT 预留），当前可用 \(avail)",
                                 "Not enough space on the disc: about \(needed) needed (including folder and VAT reserve), \(avail) available"))
            }
            return
        }

        guard let bm = bitmap else { throw UDFError(L("无法写入：没有空间位图", "Can't write: there is no space bitmap")) }
        let available = UInt64(bm.freeCount)
        var requiredBlocks: UInt64 = 0
        var reclaimedBlocks: UInt64 = 0
        var totalBytes: UInt64 = 0
        var seenReplaced = Set<LBAddr>()
        var allByParent: [String: [ImportItemSpec]] = [:]

        for batch in nonEmpty {
            for item in batch {
                let parent = Self.components(item.path).dropLast().joined(separator: "/")
                allByParent[parent, default: []].append(item)
                if item.overwrite, let old = try? resolve(item.path).fe, seenReplaced.insert(old.addr).inserted {
                    reclaimedBlocks &+= 1 + (old.adType == 3 ? 0 : blocksForData(old.infoLength)) + UInt64(old.aedBlocks.count)
                }
                requiredBlocks &+= 1
                if !item.directory {
                    totalBytes &+= item.size
                    if item.size > inlineLimit {
                        let db = blocksForData(item.size)
                        requiredBlocks &+= db + aedBlocks(for: db, longAD: false)
                    }
                }
            }
        }
        for (parentPath, children) in allByParent {
            if let existingDir = try? resolve(parentPath).fe {
                let oldBlocks = existingDir.adType == 3 ? 0 : blocksForData(existingDir.infoLength)
                let addedCount = children.filter { !$0.overwrite }.count
                let estBytes = existingDir.infoLength + UInt64(addedCount) * 80
                let newBlocks = estBytes > inlineLimit ? blocksForData(estBytes) : 0
                if newBlocks > oldBlocks { requiredBlocks &+= newBlocks - oldBlocks }
            } else {
                let estBytes = 40 + UInt64(children.count) * 80
                if estBytes > inlineLimit { requiredBlocks &+= blocksForData(estBytes) }
            }
        }
        guard available + reclaimedBlocks >= requiredBlocks else {
            let netBlocks = requiredBlocks - min(requiredBlocks, reclaimedBlocks)
            let needed = formatBytes(max(totalBytes, netBlocks * UInt64(blockSize)))
            let avail = formatBytes(available * UInt64(blockSize))
            throw UDFError(L("光盘空间不足：需要约 \(needed)，当前可用 \(avail)",
                             "Not enough space on the disc: about \(needed) needed, \(avail) available"))
        }
    }

    /// Checks whether all planned import groups fit on the disc before writing the first item.
    public func checkImportCapacity(_ groups: [DiscImportGroup]) throws {
        let batches = groups.map { group in
            group.steps.map { ImportItemSpec(path: $0.path, directory: $0.directory, overwrite: $0.overwrite, size: $0.size) }
        }
        try verifyBatchCapacity(batches)
    }

    /// Creates a folder. Intermediate folders must exist.
    public func makeDirectory(_ path: String) throws {
        if let name = Self.components(path).last { try Self.checkNewName(name, isDirectory: true) }
        try transaction { try makeDirectoryInTransaction(path) }
    }

    /// Gives a file or folder another name in the same folder. Only the folder's list of names is
    /// written again, so it takes as little room on a write-once disc for a large file as for a small one.
    public func rename(_ path: String, to name: String) throws {
        if let r = readOnlyReason { throw UDFError(L("无法写入：\(r)", "Can't write: \(r)")) }
        let (parent, oldName, _) = try parentAndName(path)
        var fids = try readFIDs(parent)
        func position(_ matches: (String) -> Bool) -> Int? { fids.firstIndex { !$0.isDeleted && !$0.isParent && matches($0.name) } }
        guard let i = position({ $0 == oldName }) ?? position({ DiscName.same($0, oldName) }) else {
            throw UDFError(L("找不到：\(path)", "Not found: \(path)"))
        }
        let raw = CS0.encode(name)
        guard raw != fids[i].nameRaw else { return }
        try Self.checkNewName(name, isDirectory: fids[i].isDirectory)
        // Changing only upper and lower case is fine: then the one that has the name is the item itself.
        guard !fids.indices.contains(where: { $0 != i && !fids[$0].isDeleted && !fids[$0].isParent && DiscName.same(fids[$0].name, name) }) else {
            throw UDFError(L("已经存在：\(name)", "Already exists: \(name)"))
        }
        fids[i].nameRaw = raw
        // Like a repair, this writes one existing folder again. Say so before the first write if there's no room.
        try checkDirectoryCapacity(parent, fids: fids)
        try transaction {
            let state = try stageDirectory(parent)
            state.fids = fids
            state.markDirty(now: Date())
        }
    }

    /// For names somebody typed. Files added from a Mac may keep theirs.
    private static func checkNewName(_ name: String, isDirectory: Bool) throws {
        guard let problem = DiscName.problem(in: name) else { return }
        let hint = problem == .empty ? "" : "\n" + L("可以改成“\(DiscName.fixed(name, isDirectory: isDirectory))”。", "You could use “\(DiscName.fixed(name, isDirectory: isDirectory))” instead.")
        throw UDFError(problem.explanation + hint)
    }

    private func makeDirectoryInTransaction(_ path: String) throws {
        let (parent, name, _) = try parentAndName(path)
        let parentState = try stageDirectory(parent)
        if parentState.fids.contains(where: { !$0.isDeleted && !$0.isParent && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw UDFError(L("已经存在：\(name)", "Already exists: \(name)"))
        }
        try addDirectory(name: name, parentState: parentState, now: Date())
    }

    @discardableResult
    private func addDirectory(name: String, parentState: StagedDirectory, now: Date) throws -> FileEntry {
        let parent = parentState.fe
        let icb = try allocate(1, near: parent.addr.block)[0].location
        let dir = newFileEntry(at: icb, directory: true, now: now, modified: nil)
        dir.adType = 3
        let parentFID = FID(characteristics: 0x0A,
                            icb: FID.longAD(block: parent.addr.block, partition: parent.addr.partition,
                                            length: UInt32(blockSize), uniqueID: UInt32(truncatingIfNeeded: parent.uniqueID)),
                            nameRaw: [])
        let dirState = StagedDirectory(fe: dir, fids: [parentFID])
        dirState.markDirty(now: now)
        stagedDirectories[icb] = dirState
        if !stagedDirectoryOrder.contains(icb) { stagedDirectoryOrder.append(icb) }
        parentState.fids = parentState.fids.filter { !$0.isDeleted }
        parentState.fids.append(try childFID(name: name, fe: dir, directory: true))
        parent.linkCount += 1
        parentState.markDirty(now: now)
        adjustCounts(dirs: 1)
        return dir
    }

    /// Copies a local file or folder onto the disc as `path`.
    public func add(from source: URL, to path: String, overwrite: Bool = false,
                    progress: ((UInt64) -> Void)? = nil) throws {
        if let r = readOnlyReason { throw UDFError(L("无法写入：\(r)", "Can't write: \(r)")) }
        let specs = try collectAddSpecs(from: source, to: path, overwrite: overwrite)
        try verifyBatchCapacity([specs])
        try transaction {
            var done: UInt64 = 0
            try addItem(from: source, to: path, overwrite: overwrite) { n in done += n; progress?(done) }
        }
    }

    /// Commit one selected top-level item, including its planned descendants, in one transaction.
    public func applyImport(_ group: DiscImportGroup, progress: ((UInt64) -> Void)? = nil) throws {
        try group.validateSources()
        try checkImportCapacity([group])
        try transaction {
            var done: UInt64 = 0
            for step in group.steps {
                try checkCancelled()
                if step.directory { try makeDirectoryInTransaction(step.path) }
                else {
                    try addItem(from: step.source, to: step.path, overwrite: step.overwrite, plannedFile: true) {
                        done += $0; progress?(done)
                    }
                }
            }
        }
    }

    private func addItem(from source: URL, to path: String, overwrite: Bool, plannedFile: Bool = false, progress: (UInt64) -> Void) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir) else {
            throw UDFError(L("找不到本地文件：\(source.path)", "Local file not found: \(source.path)"))
        }
        let (parent, name, _) = try parentAndName(path)
        let parentState = try stageDirectory(parent)
        let now = Date()
        let index = parentState.fids.firstIndex { !$0.isDeleted && !$0.isParent && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if plannedFile {
            guard !isDir.boolValue, (index != nil) == overwrite,
                  index.map({ !parentState.fids[$0].isDirectory }) ?? true else {
                throw UDFError(L("源文件或目标已发生变化：\(path)", "The source file or destination has changed: \(path)"))
            }
        }
        if let i = index {
            let existing = parentState.fids[i]
            if isDir.boolValue && existing.isDirectory {
                // Merge into the existing folder.
                try addContents(of: source, into: path, overwrite: overwrite, progress: progress)
                return
            }
            guard overwrite else { throw UDFError(L("已经存在：\(name)", "Already exists: \(name)")) }
            try removeItem(existing, from: parentState.fe, fids: &parentState.fids, now: now)
            parentState.markDirty(now: now)
        }
        if isDir.boolValue {
            try addDirectory(name: name, parentState: parentState, now: now)
            try addContents(of: source, into: path, overwrite: overwrite, progress: progress)
            return
        }
        let fe = try writeNewFile(from: source, near: parent.addr.block, now: now, plannedFile: plannedFile, progress: progress)
        parentState.fids = parentState.fids.filter { !$0.isDeleted }
        parentState.fids.append(try childFID(name: name, fe: fe, directory: false))
        parentState.markDirty(now: now)
        adjustCounts(files: 1)
    }

    private func addContents(of folder: URL, into path: String, overwrite: Bool, progress: (UInt64) -> Void) throws {
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
        for item in items where !DiscName.isFinderFile(item.lastPathComponent) {
            try addItem(from: item, to: path + "/" + item.lastPathComponent, overwrite: overwrite, progress: progress)
        }
    }

    private func writeNewFile(from source: URL, near: UInt32, now: Date, plannedFile: Bool, progress: (UInt64) -> Void) throws -> FileEntry {
        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = attrs[.modificationDate] as? Date
        let h: FileHandle
        if plannedFile {
            // Refuse a link or a named pipe swapped in since planning; regular files ignore O_NONBLOCK.
            let fd = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw UDFError(L("无法读取：\(source.path)", "Can't read: \(source.path)")) }
            h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var stat = Darwin.stat()
            guard fstat(fd, &stat) == 0, stat.st_mode & S_IFMT == S_IFREG, stat.st_size == size else {
                throw UDFError(L("源文件已发生变化：\(source.path)", "The source file has changed: \(source.path)"))
            }
        } else {
            guard let handle = FileHandle(forReadingAtPath: source.path) else {
                throw UDFError(L("无法读取：\(source.path)", "Can't read: \(source.path)"))
            }
            h = handle
        }
        defer { try? h.close() }

        let icb = try allocate(1, near: near)[0].location
        let fe = newFileEntry(at: icb, directory: false, now: now, modified: mtime)
        fe.infoLength = size
        let inlineCap = blockSize - fe.adOffset
        if size <= UInt64(inlineCap) {
            let data = [UInt8](try h.readToEnd() ?? Data())
            guard UInt64(data.count) == size else { throw UDFError(L("读取本地文件时大小变化：\(source.lastPathComponent)", "The local file changed size while being read: \(source.lastPathComponent)")) }
            try writeFileEntry(fe, inline: data)
            progress(size)
            return fe
        }
        let blocks = Int((size + UInt64(blockSize) - 1) / UInt64(blockSize))
        if vatRef != nil { return try appendNewFile(fe, handle: h, size: size, blocks: blocks, name: source.lastPathComponent, progress: progress) }
        guard let bm = bitmap, bm.freeCount >= blocks else {
            throw UDFError(L("光盘空间不足：需要 \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))", "Not enough space on the disc: \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) needed"))
        }
        var extents = try allocate(blocks, align: packetAlign, near: icb.block + 1)
        // Stream the data extent by extent.
        let chunkBlocks = max(packetAlign, 16) * 16
        var remaining = size
        for e in extents {
            var block = e.location.block
            var left = Int(e.length) / blockSize
            while left > 0 {
                try checkCancelled()
                let n = min(left, chunkBlocks)
                var chunk = [UInt8](try h.read(upToCount: n * blockSize) ?? Data())
                let real = chunk.count
                if real < n * blockSize && UInt64(real) < remaining {
                    throw UDFError(L("读取本地文件时大小变化：\(source.lastPathComponent)", "The local file changed size while being read: \(source.lastPathComponent)"))
                }
                if chunk.count < n * blockSize { chunk += [UInt8](repeating: 0, count: n * blockSize - chunk.count) }
                try writeBlocks(LBAddr(block: block, partition: e.location.partition), chunk, metadata: false)
                remaining -= UInt64(min(UInt64(real), remaining))
                progress(UInt64(real))
                block += UInt32(n); left -= n
            }
        }
        // The last extent records exact bytes, not whole blocks.
        let slack = UInt64(blocks * blockSize) - size
        extents[extents.count - 1].length -= UInt32(slack)
        fe.extents = extents
        fe.adType = 0
        try writeFileEntry(fe)
        return fe
    }

    /// Deletes a file, or a folder with everything in it.
    public func remove(_ path: String) throws {
        try transaction { try removeInTransaction(path, now: Date()) }
    }

    /// Deletes multiple files or folders in a single transaction, rewriting each affected parent once.
    public func removeAll(_ paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try transaction {
            let now = Date()
            for path in paths { try removeInTransaction(path, now: now) }
        }
    }

    private func removeInTransaction(_ path: String, now: Date) throws {
        let (parent, name, _) = try parentAndName(path)
        let parentState = try stageDirectory(parent)
        guard let f = parentState.fids.first(where: { !$0.isDeleted && !$0.isParent && $0.name == name })
                ?? parentState.fids.first(where: { !$0.isDeleted && !$0.isParent && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw UDFError(L("找不到：\(path)", "Not found: \(path)"))
        }
        try removeItem(f, from: parentState.fe, fids: &parentState.fids, now: now)
        parentState.markDirty(now: now)
    }

    /// Removes `fid` from `fids` (caller marks parent dirty) and frees its blocks.
    private func removeItem(_ fid: FID, from parent: FileEntry, fids: inout [FID], now: Date) throws {
        let fe = try currentFileEntry(fid.icbAddr)
        if fe.isDirectory {
            var children = try currentFIDs(fe)
            for c in children where !c.isDeleted && !c.isParent {
                try removeItem(c, from: fe, fids: &children, now: now)
            }
            parent.linkCount = parent.linkCount > 1 ? parent.linkCount - 1 : 1
            adjustCounts(dirs: -1)
            stagedDirectories[fe.addr] = nil
            stagedDirectoryOrder.removeAll { $0 == fe.addr }
        } else {
            adjustCounts(files: -1)
        }
        fids.removeAll { $0.icb == fid.icb && $0.nameRaw == fid.nameRaw }
        if !fe.isDirectory && fe.linkCount > 1 {
            fe.linkCount -= 1
            touch(fe, now)
            try writeFileEntry(fe, inline: fe.adType == 3 ? fe.inlineData : nil)
            return
        }
        // Frees data, continuation blocks and any macOS stream/attribute entries too.
        for b in try ownedBlocks(fe) { freeBlock(b) }
    }

    /// Re-reads a file from the disc (bypassing nothing but the drive) and compares it with a local copy.
    public func verify(_ path: String, against source: URL) throws -> Bool {
        cache.discard()
        return try verifyUncached(path, against: source)
    }

    /// `progress` gets the size of each piece as it is compared.
    func verifyUncached(_ path: String, against source: URL, progress: ((UInt64) -> Void)? = nil) throws -> Bool {
        let fe = try resolve(path).fe
        if fe.isDirectory {
            for e in try list(path) {
                if !(try verifyUncached(e.path, against: source.appendingPathComponent(e.name), progress: progress)) { return false }
            }
            return true
        }
        guard let h = FileHandle(forReadingAtPath: source.path) else { return false }
        defer { try? h.close() }
        var same = true
        try readData(fe) { chunk in
            try checkCancelled()
            guard same else { return }
            let local = [UInt8](try h.read(upToCount: chunk.count) ?? Data())
            if local != chunk { same = false }
            progress?(UInt64(chunk.count))
        }
        if same, let extra = try h.read(upToCount: 1), !extra.isEmpty { same = false }
        return same
    }
}
