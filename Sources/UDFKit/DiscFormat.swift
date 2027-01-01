// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An empty disc that can be made into the kind Windows creates with "Like a USB flash drive".
public struct BlankDisc: Equatable, Sendable {
    /// "DVD-R", "CD-RW", …
    public let profile: String
    public let capacity: UInt64
    /// Can be formatted again. Otherwise formatting uses the disc up, whatever comes of it.
    public let isRewritable: Bool
    /// The drive has to go over the whole disc first, which takes minutes.
    public let needsLongFormat: Bool
}

/// The medium is empty, so there is nothing to open, but it can be formatted.
public struct BlankDiscError: Error, LocalizedError {
    public let disc: BlankDisc
    public var errorDescription: String? { L("这是一张空白盘，还没有格式化", "This disc is blank; it hasn't been formatted yet") }
}

/// Creates an empty UDF 2.01 file system laid out like Windows' Live File System:
///
/// - On write-once discs a physical partition with a virtual one on top. Everything goes to the
///   start of the disc in one go and ends with the VAT, so further files can be appended.
/// - On CD-RW and DVD±RW a sparable partition, whose bad packets can be replaced from a spare area.
/// - On DVD-RAM and BD-RE a plain partition, because the drive replaces bad sectors itself.
///
/// Sources: ECMA-167 3rd edition, UDF 2.01; compared with what macOS's newfs_udf creates.
public enum DiscFormat {
    /// Windows doesn't show longer volume names.
    public static let maxNameLength = 32

    /// The name as it will be on the disc.
    public static func checkedName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty else { throw UDFError(L("请给光盘起个名字", "Give the disc a name")) }
        guard name.utf16.count <= maxNameLength else { throw UDFError(L("名字太长了，最多 \(maxNameLength) 个字", "The name is too long; use at most \(maxNameLength) characters")) }
        // The characters Windows doesn't accept in a volume name.
        guard !name.unicodeScalars.contains(where: { $0.value < 0x20 || DiscName.forbidden.unicodeScalars.contains($0) }) else {
            throw UDFError(L("名字里不能有 \\ / : * ? \" < > | 这些符号", "The name can't contain \\ / : * ? \" < > or |"))
        }
        return name
    }

    /// Formats an empty disc. `erase` also takes one that isn't empty, and everything on it is lost.
    /// `progress` runs from 0 to 1 while the drive formats a rewritable disc.
    public static func format(_ device: SectorDevice, name: String, erase: Bool = false, progress: (Double) -> Void = { _ in }) throws {
        let name = try checkedName(name)
        guard erase || device.blankDisc() != nil else {
            throw UDFError(L("这张盘不是空白的，没有格式化", "This disc isn't blank, so it wasn't formatted"))
        }
        try device.prepareForFormatting(progress: progress)
        if let r = device.readOnlyReason { throw UDFError(r) }
        let image = device.isSequential
            ? try Layout.writeOnce(name: name, sectors: try device.nextWritableAddress() + device.appendableSectors, alignment: device.appendAlignment)
            : try Layout.rewritable(name: name, sectors: device.sectorCount, packet: device.packetSectors, sparing: !device.managesDefects)
        if device.isSequential {
            guard try device.nextWritableAddress() == 0 else { throw UDFError(L("这张盘已经写过东西，不能格式化", "This disc has been written to, so it can't be formatted")) }
        }
        for range in image.ranges { try device.writeSectors(range.lowerBound, image.data(range)) }
        try device.synchronize()
    }
}

extension DiscFormat {
    /// The sectors to record; anything in `ranges` that isn't in `sectors` is empty.
    final class Layout {
        static let blockSize = 2048
        private(set) var sectors: [UInt32: [UInt8]] = [:]
        /// In writing order. The part with the anchor comes last: until it's there, an
        /// interrupted disc isn't taken for a finished one.
        private(set) var ranges: [Range<UInt32>] = []

        private let name: String
        private let now = Date()
        /// Differs each time, so leftovers of an earlier format can be told apart.
        private let serial = UInt16.random(in: 1 ... 0xFFFE)
        private static let revision: UInt16 = 0x0201
        private static let sequenceLength: UInt32 = 16     // sectors reserved for each descriptor sequence

        private init(name: String) { self.name = name }

        func data(_ range: Range<UInt32>) -> [UInt8] {
            var out = [UInt8]()
            out.reserveCapacity(range.count * Self.blockSize)
            for s in range { out += sectors[s] ?? [UInt8](repeating: 0, count: Self.blockSize) }
            return out
        }

        // MARK: Write-once

        static func writeOnce(name: String, sectors total: UInt32, alignment: Int) throws -> Layout {
            let start: UInt32 = 272                        // after the anchor at 256, on a recording unit
            guard total >= start + 1024 else { throw UDFError(L("光盘太小，无法格式化", "The disc is too small to be formatted")) }
            let l = Layout(name: name)
            let length = total - start
            l.recognition()
            l.anchor(at: [256], main: 32, reserve: 48)
            for at: UInt32 in [32, 48] {
                l.volumeSequence(at: at, integrity: 64, partition: (start, length), access: 2, bitmap: nil, fileSetPartition: 1,
                                 maps: [physicalMap(), virtualMap()])
            }
            // Never updated: what is in use later on is worked out from the VAT.
            l.integrity(at: 64, open: true, free: [length - 2, .max], size: [length, .max])
            // Virtual blocks 0 and 1, recorded at the same place in the physical partition.
            l.fileSet(at: start, block: 0, partition: 1)
            l.rootDirectory(at: start + 1, block: 1, partition: 1)
            let unit = UInt32(max(1, alignment))
            let vat = (start + 2 + unit) / unit * unit - 1  // the last sector of a recording unit
            l.allocationTable(at: vat, block: vat - start, entries: [0, 1])
            l.ranges = [0 ..< vat + 1]
            return l
        }

        // MARK: Rewritable

        static func rewritable(name: String, sectors total: UInt32, packet: Int, sparing: Bool) throws -> Layout {
            let p = UInt32(max(1, packet))
            func up(_ n: UInt32) -> UInt32 { (n + p - 1) / p * p }
            let total = total / p * p
            guard total >= 4096 else { throw UDFError(L("光盘太小，无法格式化", "The disc is too small to be formatted")) }
            let l = Layout(name: name)
            // The end: second and third anchor, the reserve descriptors, a copy of the sparing table.
            let tail = (total - 257) / p * p
            let head = up(257)
            var start = head, end = tail
            var tables: [UInt32] = []
            var tableSize = 0
            if sparing {
                let spares = max(2, total / 50 / p)        // 2% of the disc, half of it at either end
                let front = spares / 2, back = spares - front
                start = head + front * p
                end = tail - back * p
                let locations = (0 ..< front).map { head + $0 * p } + (0 ..< back).map { end + $0 * p }
                tables = [up(96), up(total - 256)]
                tableSize = 56 + 8 * locations.count
                for at in tables { l.sparingTable(at: at, spares: locations) }
            }
            let length = end - start
            let bitmapBytes = 24 + (Int(length) + 7) / 8
            let bitmapBlocks = UInt32((bitmapBytes + blockSize - 1) / blockSize)
            let bitmapAt = max(2, p)                       // in packets of its own: it changes with every write
            l.recognition()
            l.anchor(at: [256, total - 257, total - 1], main: 32, reserve: total - 17)
            for at in [32, total - 17] {
                l.volumeSequence(at: at, integrity: 64, partition: (start, length), access: 4, bitmap: (bitmapAt, bitmapBytes), fileSetPartition: 0,
                                 maps: [sparing ? sparableMap(packet: UInt16(p), tables: tables, size: tableSize) : physicalMap()])
            }
            l.integrity(at: 64, open: false, free: [length - 2 - bitmapBlocks], size: [length])
            l.fileSet(at: start, block: 0, partition: 0)
            l.rootDirectory(at: start + 1, block: 1, partition: 0)
            l.spaceBitmap(at: start + bitmapAt, block: bitmapAt, length: length, used: [0 ..< 2, bitmapAt ..< bitmapAt + bitmapBlocks])
            l.ranges = [start ..< start + up(bitmapAt + bitmapBlocks), tail ..< total, 0 ..< head]
            return l
        }

        // MARK: Descriptors

        private func put(_ at: UInt32, _ id: TagID, location: UInt32? = nil, length: Int = 512, _ fill: (inout [UInt8]) -> Void) {
            var b = [UInt8](repeating: 0, count: max(Self.blockSize, (length + Self.blockSize - 1) / Self.blockSize * Self.blockSize))
            fill(&b)
            Tag.write(into: &b, id: id, version: 3, serial: serial, location: location ?? at, length: length)
            for i in 0 ..< b.count / Self.blockSize { sectors[at + UInt32(i)] = b.bytes(i * Self.blockSize, Self.blockSize) }
        }

        private func recognition() {
            for (i, id) in ["BEA01", "NSR03", "TEA01"].enumerated() {
                var b = [UInt8](repeating: 0, count: Self.blockSize)
                b.putBytes(1, Array(id.utf8))
                b[6] = 1
                sectors[16 + UInt32(i)] = b
            }
        }

        private func anchor(at places: [UInt32], main: UInt32, reserve: UInt32) {
            for at in places {
                put(at, .anchor) { b in
                    for (o, start) in [(16, main), (24, reserve)] {
                        b.put32(o, Self.sequenceLength * UInt32(Self.blockSize)); b.put32(o + 4, start)
                    }
                }
            }
        }

        private func volumeSequence(at: UInt32, integrity: UInt32, partition: (start: UInt32, length: UInt32), access: UInt32,
                                             bitmap: (block: UInt32, bytes: Int)?, fileSetPartition: UInt16, maps: [[UInt8]]) {
            let unique = String(format: "%08X%08X", UInt32(truncatingIfNeeded: Int(now.timeIntervalSince1970)), UInt32(serial) << 16 | UInt32(serial))
            put(at, .primaryVolume) { b in
                b.put32(16, 1)
                b.putBytes(24, CS0.encodeD(name, 32))
                b.put16(56, 1); b.put16(58, 1)             // volume 1 of 1
                b.put16(60, 2); b.put16(62, 3)             // interchange levels for a single volume
                b.put32(64, 1); b.put32(68, 1)             // character set 0 only
                b.putBytes(72, CS0.encodeD(unique + " " + name, 128))
                b.putBytes(200, CS0.charspec); b.putBytes(264, CS0.charspec)
                EntityID.implementation.write(&b, 344)
                Timestamp.encode(now, into: &b, 376)
                EntityID.implementation.write(&b, 388)
            }
            put(at + 1, .implUseVolume) { b in
                b.put32(16, 2)
                Self.udfID("*UDF LV Info").write(&b, 20)
                b.putBytes(52, CS0.charspec)
                b.putBytes(116, CS0.encodeD(name, 128))
                EntityID.implementation.write(&b, 352)
            }
            put(at + 2, .partition) { b in
                b.put32(16, 3)
                b.put16(20, 1)                             // space has been allocated for it
                EntityID(identifier: "+NSR03").write(&b, 24)
                if let bitmap { b.put32(64, UInt32(bitmap.bytes)); b.put32(68, bitmap.block) }
                b.put32(184, access)                       // 2 = write once, 4 = overwritable
                b.put32(188, partition.start); b.put32(192, partition.length)
                EntityID.implementation.write(&b, 196)
            }
            let mapBytes = maps.flatMap { $0 }
            put(at + 3, .logicalVolume, length: 440 + mapBytes.count) { b in
                b.put32(16, 4)
                b.putBytes(20, CS0.charspec)
                b.putBytes(84, CS0.encodeD(name, 128))
                b.put32(212, UInt32(Self.blockSize))
                Self.domain.write(&b, 216)
                b.putBytes(248, FID.longAD(block: 0, partition: fileSetPartition, length: UInt32(Self.blockSize)))
                b.put32(264, UInt32(mapBytes.count)); b.put32(268, UInt32(maps.count))
                EntityID.implementation.write(&b, 272)
                b.put32(432, Self.sequenceLength * UInt32(Self.blockSize)); b.put32(436, integrity)
                b.putBytes(440, mapBytes)
            }
            put(at + 4, .unallocatedSpace, length: 24) { b in b.put32(16, 5) }
            put(at + 5, .terminating) { _ in }
        }

        private func integrity(at: UInt32, open: Bool, free: [UInt32], size: [UInt32]) {
            let n = free.count, iu = 80 + 8 * n
            put(at, .integrity, length: iu + 46) { b in
                Timestamp.encode(now, into: &b, 16)
                b.put32(28, open ? 0 : 1)
                b.put64(40, 16)                            // next unique ID; the ones below are reserved
                b.put32(72, UInt32(n)); b.put32(76, 46)
                for i in 0 ..< n { b.put32(80 + 4 * i, free[i]); b.put32(80 + 4 * (n + i), size[i]) }
                EntityID.implementation.write(&b, iu)
                b.put32(iu + 36, 1)                        // no files, one directory
                for o in [40, 42, 44] { b.put16(iu + o, Self.revision) }
            }
            put(at + 1, .terminating) { _ in }
        }

        private func fileSet(at: UInt32, block: UInt32, partition: UInt16) {
            put(at, .fileSet, location: block) { b in
                Timestamp.encode(now, into: &b, 16)
                b.put16(28, 3); b.put16(30, 3)
                b.put32(32, 1); b.put32(36, 1)
                b.putBytes(48, CS0.charspec)
                b.putBytes(112, CS0.encodeD(name, 128))
                b.putBytes(240, CS0.charspec)
                b.putBytes(304, CS0.encodeD(name, 32))
                b.putBytes(400, FID.longAD(block: block + 1, partition: partition, length: UInt32(Self.blockSize)))
                Self.domain.write(&b, 416)
            }
        }

        /// An empty root directory: only the entry for its parent, which is itself.
        private func rootDirectory(at: UInt32, block: UInt32, partition: UInt16) {
            var parent = [UInt8](repeating: 0, count: 40)
            parent.put16(16, 1)
            parent[18] = 0x0A                              // directory, parent
            parent.putBytes(20, FID.longAD(block: block, partition: partition, length: UInt32(Self.blockSize)))
            Tag.write(into: &parent, id: .fileIdentifier, version: 3, serial: serial, location: block, length: 40)
            entry(at: at, block: block, type: 4, links: 1, contents: parent)
        }

        /// See `UDFVolume.writeVATFile`, which records the following ones.
        private func allocationTable(at: UInt32, block: UInt32, entries: [UInt32]) {
            var vat = [UInt8](repeating: 0, count: 152 + 4 * entries.count)
            vat.put16(0, 152)
            vat.putBytes(4, CS0.encodeD(name, 128))
            vat.put32(132, .max)                           // no previous one
            vat.put32(140, 1)                              // no files, one directory
            for o in [144, 146, 148] { vat.put16(o, Self.revision) }
            for (i, e) in entries.enumerated() { vat.put32(152 + 4 * i, e) }
            entry(at: at, block: block, type: 248, links: 0, contents: vat)
        }

        /// A file entry with its contents inside. Unique ID 0 is right for both that need one.
        private func entry(at: UInt32, block: UInt32, type: UInt8, links: UInt16, contents: [UInt8]) {
            let fe = FileEntry(addr: LBAddr(block: block, partition: 0),
                               raw: FileEntry.template(blockSize: Self.blockSize, directory: type == 4, now: now, modified: nil), extended: false)
            fe.raw[27] = type
            fe.linkCount = links
            fe.adType = 3
            fe.infoLength = UInt64(contents.count)
            fe.raw.putBytes(fe.adOffset, contents)
            fe.adLength = contents.count
            Tag.write(into: &fe.raw, id: .fileEntry, version: 3, serial: serial, location: block, length: fe.adOffset + contents.count)
            sectors[at] = fe.raw
        }

        private func spaceBitmap(at: UInt32, block: UInt32, length: UInt32, used: [Range<UInt32>]) {
            let bytes = (Int(length) + 7) / 8
            var b = [UInt8](repeating: 0, count: (24 + bytes + Self.blockSize - 1) / Self.blockSize * Self.blockSize)
            b.put32(16, length); b.put32(20, UInt32(bytes))
            for i in 0 ..< bytes { b[24 + i] = 0xFF }
            if length % 8 != 0 { b[24 + bytes - 1] = UInt8(1 << (length % 8)) - 1 }
            for i in used.joined() { b[24 + Int(i >> 3)] &= ~(1 << UInt8(i & 7)) }
            // As UDF recommends, the checksum doesn't cover the bits.
            Tag.write(into: &b, id: .spaceBitmap, version: 3, serial: serial, location: block, length: 24)
            for i in 0 ..< b.count / Self.blockSize { sectors[at + UInt32(i)] = b.bytes(i * Self.blockSize, Self.blockSize) }
        }

        private func sparingTable(at: UInt32, spares: [UInt32]) {
            put(at, .sparingTable, length: 56 + 8 * spares.count) { b in
                Self.udfID("*UDF Sparing Table").write(&b, 16)
                b.put16(48, UInt16(spares.count))
                b.put32(52, 1)
                for (i, s) in spares.enumerated() { b.put32(56 + 8 * i, .max); b.put32(60 + 8 * i, s) }   // all available
            }
        }

        // MARK: Partition maps and identifiers

        private static func physicalMap() -> [UInt8] { [1, 6, 1, 0, 0, 0] }

        private static func type2Map(_ id: String) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: 64)
            b[0] = 2; b[1] = 64
            udfID(id).write(&b, 4)
            b.put16(36, 1)                                 // volume 1, partition 0
            return b
        }

        private static func virtualMap() -> [UInt8] { type2Map("*UDF Virtual Partition") }

        private static func sparableMap(packet: UInt16, tables: [UInt32], size: Int) -> [UInt8] {
            var b = type2Map("*UDF Sparable Partition")
            b.put16(40, packet)
            b[42] = UInt8(tables.count)
            b.put32(44, UInt32(size))
            for (i, t) in tables.enumerated() { b.put32(48 + 4 * i, t) }
            return b
        }

        private static var domain: EntityID { EntityID(identifier: "*OSTA UDF Compliant", suffix: [UInt8(revision & 0xFF), UInt8(revision >> 8), 0, 0, 0, 0, 0, 0]) }
        private static func udfID(_ id: String) -> EntityID { EntityID(identifier: id, suffix: EntityID.udfSuffix(revision: revision)) }
    }
}
