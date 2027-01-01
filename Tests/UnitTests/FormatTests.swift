// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import UDFKit

/// A drive with one disc, answering SCSI commands the way MMC-5 describes. It is strict: what the
/// standard doesn't allow fails here, even where real drives may be more forgiving.
final class SimulatedDrive: CommandLink {
    enum Medium { case cdr, dvdr, dvdPlusR, cdrw, dvdrw, dvdPlusRW, bdre }
    let medium: Medium
    let capacity: UInt32
    private(set) var recorded: [UInt32: [UInt8]] = [:]
    private var status: UInt8 = 0                 // disc status: 0 blank, 1 open, 2 complete, 3 random access
    private var next: UInt32 = 0                  // next writable address of a write-once disc
    private var unsynchronized = false
    private var restrictedOverwrite = false       // DVD-RW after a format
    private var background: UInt8 = 0
    private var formatStepsLeft = 0
    private var formatSteps = 0
    private var changed = true                    // unit attention, once
    private(set) var log: [UInt8] = []
    /// Recorded in a way READ(10) can't handle.
    var audioTrack = false
    /// The write that fails, counted from 1.
    var failingWrite: Int?
    private var writes = 0
    /// How often a write is turned down while the laser is being calibrated for a disc.
    var busyAnswers = 0
    /// How another program began the track of a CD-R: control nibble, data mode, and size of its fixed packets (0: variable).
    var foreignTrack: (mode: UInt8, data: UInt8, packet: UInt32)? { didSet { while next % unit != 0 { next += 1 } } }
    /// Which write parameters the drive takes. Real ones differ in how closely they look.
    var accepts: ([UInt8]) -> Bool = { _ in true }
    /// Write parameters mode page, as a drive powers up with it.
    var defaults: [UInt8] = [5, 0x32, 0x41, 4, 8, 7] + [UInt8](repeating: 0, count: 46)
    private lazy var page = defaults
    func powerCycle() { page = defaults; changed = true }

    init(_ medium: Medium, capacity: UInt32 = 40960) { self.medium = medium; self.capacity = capacity }

    /// As after a quick format: formatted, but most of the disc was never written to.
    func forget() { recorded.removeAll() }

    /// A disc someone already wrote to.
    func record(_ s: UInt32, _ data: [UInt8]) { recorded[s] = data; status = 1; next = max(next, s + 1) }

    var isWriteOnce: Bool { [.cdr, .dvdr, .dvdPlusR].contains(medium) }
    private var unit: UInt32 { medium == .cdr ? max(1, foreignTrack?.packet ?? 0) : medium == .cdrw || medium == .bdre ? 32 : 16 }
    private var profile: UInt16 {
        switch medium {
        case .cdr: return 0x09
        case .cdrw: return 0x0A
        case .dvdr: return 0x11
        case .dvdrw: return restrictedOverwrite ? 0x13 : 0x14
        case .dvdPlusRW: return 0x1A
        case .dvdPlusR: return 0x1B
        case .bdre: return 0x43
        }
    }
    private var usesPage: Bool { [.cdr, .dvdr, .cdrw].contains(medium) }
    private var formatType: UInt8 { medium == .cdrw ? 0x10 : medium == .dvdPlusRW ? 0x26 : 0x00 }

    func close() {}

    func execute(_ cdb: [UInt8], data: inout [UInt8], sending: Bool, timeout: UInt32) throws -> (status: Int32, sense: OpticalDrive.Sense, moved: UInt64) {
        log.append(cdb[0])
        do {
            if changed && cdb[0] == 0x00 { changed = false; throw OpticalDrive.Sense(key: 6, asc: 0x28, ascq: 0) }
            if formatStepsLeft > 0 && background == 0 && ![0x03, 0x46].contains(cdb[0]) { throw OpticalDrive.Sense(key: 2, asc: 4, ascq: 4) }
            let reply = try answer(cdb, sending ? data : [])
            if !sending { for i in 0 ..< min(reply.count, data.count) { data[i] = reply[i] } }
            return (0, .init(key: 0, asc: 0, ascq: 0), UInt64(sending ? data.count : min(reply.count, data.count)))
        } catch let s as OpticalDrive.Sense {
            return (2, s, 0)
        }
    }

    private func invalid() -> OpticalDrive.Sense { .init(key: 5, asc: 0x24, ascq: 0) }

    private func answer(_ c: [UInt8], _ sent: [UInt8]) throws -> [UInt8] {
        func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        switch c[0] {
        case 0x00:
            if status == 0 && medium == .bdre { throw OpticalDrive.Sense(key: 3, asc: 0x31, ascq: 0) }
            return []
        case 0x03:
            var b = [UInt8](repeating: 0, count: 18)
            b[0] = 0x70
            guard formatStepsLeft > 0 else { return b }
            let done = UInt16(65535 * (formatSteps - formatStepsLeft) / formatSteps)
            b[2] = background == 0 ? 2 : 0; b[12] = 4; b[13] = 4
            b[15] = 0x80; b[16] = UInt8(done >> 8); b[17] = UInt8(done & 0xFF)
            formatStepsLeft -= 1
            if medium == .dvdPlusRW { background = formatStepsLeft == 0 ? 3 : 2 }
            return b
        case 0x04:
            guard !isWriteOnce, c[1] == 0x11, sent.count == 12, sent[1] == 0x02, sent[3] == 8 else { throw invalid() }
            let parameter: UInt32 = medium == .cdrw ? 32 : medium == .dvdPlusRW ? 0 : 2048
            guard sent.be32(4) == capacity, sent[8] == formatType << 2, sent.be32(8) & 0xFF_FFFF == parameter else { throw OpticalDrive.Sense(key: 5, asc: 0x26, ascq: 0) }
            if medium == .cdrw { guard page[2] & 0x0F == 0, page[3] & 0x20 != 0, page.be32(10) == 32 else { throw OpticalDrive.Sense(key: 5, asc: 0x26, ascq: 0) } }
            let empty = [UInt8](repeating: 0, count: 2048)
            for s in 0 ..< capacity { recorded[s] = empty }
            status = medium == .bdre ? 3 : 2
            restrictedOverwrite = medium == .dvdrw
            background = 0
            audioTrack = false
            formatSteps = 5; formatStepsLeft = 5
            return []
        case 0x23:
            var b: [UInt8] = [0, 0, 0, isWriteOnce ? 16 : 24] + be(capacity) + [status == 0 ? 1 : 2, 0, 8, 0] + be(capacity) + [0, 0, 8, 0]
            if !isWriteOnce { b += be(capacity) + [formatType << 2, 0, 0, medium == .cdrw ? 32 : 0] }
            return b
        case 0x25:
            guard status != 0 else { return be(0) + be(2048) }
            return be(isWriteOnce ? 0 : capacity - 1) + be(2048)
        case 0x28:
            guard !audioTrack else { throw OpticalDrive.Sense(key: 5, asc: 0x64, ascq: 0) }
            var out = [UInt8]()
            for s in c.be32(2) ..< c.be32(2) + UInt32(c.be16(7)) {
                guard s < capacity else { throw OpticalDrive.Sense(key: 5, asc: 0x21, ascq: 0) }
                guard let d = recorded[s] else { throw OpticalDrive.Sense(key: 8, asc: 0, ascq: 0) }
                out += d
            }
            return out
        case 0x2A:
            let at = c.be32(2), n = UInt32(c.be16(7))
            guard sent.count == Int(n) * 2048 else { throw invalid() }
            if busyAnswers > 0 { busyAnswers -= 1; throw OpticalDrive.Sense(key: 2, asc: 4, ascq: 8) }
            writes += 1
            if writes == failingWrite { throw OpticalDrive.Sense(key: 3, asc: 0x0C, ascq: 0) }
            if usesPage {
                // Packet or incremental writing only, with the settings the track was begun with.
                let fixed = medium == .cdrw ? 32 : foreignTrack?.packet ?? 0
                guard page[2] & 0x1F == 0, page[4] == (foreignTrack?.data == 2 ? 10 : 8), (page[3] & 0x20 != 0) == (fixed > 0), fixed == 0 || page.be32(10) == fixed,
                      medium != .dvdr || page[2] & 0x20 != 0 && page[5] == 16 else { throw OpticalDrive.Sense(key: 5, asc: 0x64, ascq: 0) }
            }
            if isWriteOnce {
                guard at == next, at + n <= capacity else { throw OpticalDrive.Sense(key: 5, asc: 0x21, ascq: 2) }
                next += n
                status = 1
                unsynchronized = true
            } else {
                guard status != 0, at % unit == 0, n % unit == 0, at + n <= capacity else { throw OpticalDrive.Sense(key: 5, asc: 0x21, ascq: 0) }
            }
            for i in 0 ..< n { recorded[at + i] = sent.bytes(Int(i) * 2048, 2048) }
            return []
        case 0x35:
            guard unsynchronized else { return [] }
            unsynchronized = false
            while next % unit != 0 { recorded[next] = [UInt8](repeating: 0, count: 2048); next += 1 }
            next += medium == .cdr ? (unit == 1 ? 7 : 0) : medium == .dvdr ? 16 : 0
            return []
        case 0x46: return [0, 0, 0, 12, 0, 0, UInt8(profile >> 8), UInt8(profile & 0xFF), 0, 0, 0, 0, 0, 0, 0, 0]
        case 0x51:
            var b = [UInt8](repeating: 0, count: 34)
            b[1] = 32; b[2] = (isWriteOnce ? 0 : 0x10) | status; b[3] = 1; b[4] = 1; b[5] = 1; b[6] = 1; b[7] = 0x20 | background
            return b
        case 0x52:
            var b = [UInt8](repeating: 0, count: 36)
            b[1] = 34; b[2] = 1; b[3] = 1
            b[5] = medium == .cdr || medium == .cdrw ? (recorded.isEmpty ? page[3] & 0x0F : 5) : medium == .dvdPlusR ? 7 : 4
            b[6] = (recorded.isEmpty ? 0x40 : 0) | (usesPage && page[2] & 0x0F != 0 ? 0 : 0x20) | (medium == .cdrw && status != 0 ? 0x10 : 0) | 1
            b.replaceSubrange(24 ..< 28, with: be(capacity))
            if medium == .cdrw { b.replaceSubrange(20 ..< 24, with: be(32)) }
            if let t = foreignTrack {
                b[5] = t.mode; b[6] = 0x20 | (t.packet > 0 ? 0x10 : 0) | t.data
                b.replaceSubrange(20 ..< 24, with: be(t.packet))
            }
            guard isWriteOnce else { return b }
            // Without incremental writing chosen, a blank DVD-R can't tell where to go on.
            if medium != .dvdr || status != 0 || page[2] & 0x0F == 0 { b[7] |= 1; b.replaceSubrange(12 ..< 16, with: be(next)); b.replaceSubrange(16 ..< 20, with: be(capacity - next)) }
            if let last = recorded.keys.max() { b[7] |= 2; b.replaceSubrange(28 ..< 32, with: be(last)) }
            return b
        case 0x55:
            guard c[1] == 0x10, sent.count == Int(c.be16(7)), sent.count == 8 + page.count, sent[8] == 5, sent[9] == 0x32 else { throw invalid() }
            guard accepts(Array(sent[8...])) else { throw OpticalDrive.Sense(key: 5, asc: 0x26, ascq: 0) }
            page = Array(sent[8...])
            return []
        case 0x5A: return [0, UInt8(page.count + 6), 0, 0, 0, 0, 0, 0] + (c[2] >> 6 == 2 ? defaults : page)
        default: throw OpticalDrive.Sense(key: 5, asc: 0x20, ascq: 0)
        }
    }
}

func runFormatTests() {
    func open(_ sim: SimulatedDrive) throws -> OpticalDrive {
        let d = try OpticalDrive(link: sim, allowWrite: true)
        d.pollInterval = 0
        return d
    }
    func blank(_ d: SectorDevice) -> BlankDisc? {
        do { _ = try UDFVolume.open(d); return nil } catch { return (error as? BlankDiscError)?.disc }
    }
    let media: [(SimulatedDrive.Medium, name: String, rewritable: Bool, long: Bool)] = [
        (.cdr, "CD-R", false, false), (.dvdr, "DVD-R", false, false), (.dvdPlusR, "DVD+R", false, false),
        (.cdrw, "CD-RW", true, true), (.dvdrw, "DVD-RW", true, true), (.dvdPlusRW, "DVD+RW", true, true), (.bdre, "BD-RE", true, true),
    ]

    for m in media {
        test("空白 \(m.name)：认出来，格式化，写入后重新打开（模拟光驱）") {
            let sim = SimulatedDrive(m.0)
            var drive = try open(sim)
            expect(blank(drive) == BlankDisc(profile: m.name, capacity: 40960 * 2048, isRewritable: m.rewritable, needsLongFormat: m.long))
            expect(drive.readOnlyReason != nil, "格式化之前不能写")
            expect(!sim.log.contains(0x2A) && !sim.log.contains(0x04), "只是查看时不能动盘")

            var steps: [Double] = []
            try DiscFormat.format(drive, name: " 我的光盘 ") { steps.append($0) }
            expect(steps == steps.sorted() && (steps.last == 1) == m.rewritable, "进度：\(steps)")
            var v = try UDFVolume.open(drive)
            expect(v.volumeName == "我的光盘" && v.readOnlyReason == nil && v.isWriteOnce == !m.rewritable, "\(v.readOnlyReason ?? "")")
            expect(try v.list("/").isEmpty && v.check().isClean)
            expect(v.revisionString == "2.01" && v.warnings.isEmpty, "\(v.warnings)")

            let file = work.appendingPathComponent("format-\(UUID().uuidString)")
            try Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)
            try v.add(from: file, to: "/数据.bin")
            // Like taking the disc out and putting it back.
            drive = try open(sim)
            v = try UDFVolume.open(drive)
            expect(v.readOnlyReason == nil, "\(v.readOnlyReason ?? "")")
            expect(try v.list("/").map(\.name) == ["数据.bin"] && v.verify("/数据.bin", against: file) && v.check().isClean)
            try v.makeDirectory("/文件夹")
            expect(try UDFVolume.open(open(sim)).list("/").count == 2)
            // Never close a track or session, reserve, repair or blank anything.
            expect(sim.log.allSatisfy { ![0x5B, 0x53, 0x58, 0xA1].contains($0) }, "用了不该用的命令")
            if !m.rewritable, let at = v.vatLocation { expect(m.0 == .cdr || (at + 1) % 16 == 0, "VAT 没有对齐：\(at)") }
        }
    }

    test("已经格式化过、但没有文件系统的可擦写盘不用再让光驱处理一遍") {
        for m in [SimulatedDrive.Medium.cdrw, .dvdrw, .dvdPlusRW, .bdre] {
            let sim = SimulatedDrive(m)
            var d = try open(sim)
            // The drive has done its part, but then the cable came off.
            sim.failingWrite = 1
            expectThrows({ try DiscFormat.format(d, name: "A") }, "写入失败要报错")
            d = try open(sim)
            expect(blank(d)?.needsLongFormat == false, "\(m)")
            let formats = sim.log.filter { $0 == 0x04 }.count
            try DiscFormat.format(d, name: "B")
            expect(sim.log.filter { $0 == 0x04 }.count == formats)
            expect(try UDFVolume.open(d).volumeName == "B")
        }
    }

    test("有内容的盘不当成空白盘，也不会被格式化") {
        let data = [UInt8](repeating: 7, count: 2048)
        for m in [SimulatedDrive.Medium.cdr, .dvdr, .dvdPlusR] {
            let sim = SimulatedDrive(m)
            for s in 0 ..< UInt32(32) { sim.record(s, data) }
            let d = try open(sim)
            expect(d.blankDisc() == nil)
            expectThrows({ try DiscFormat.format(d, name: "A") })
            expectThrows({ try DiscFormat.format(d, name: "A", erase: true) }, "一次性写入盘不能抹掉")
            expect(!sim.log.contains(0x2A))
        }
        let sim = SimulatedDrive(.dvdPlusRW)
        var d = try open(sim)
        try DiscFormat.format(d, name: "旧盘")
        d = try open(sim)
        expect(d.blankDisc() == nil)
        expectThrows({ try DiscFormat.format(d, name: "新盘") })
        expect(try UDFVolume.open(d).volumeName == "旧盘")
        try DiscFormat.format(d, name: "新盘", erase: true)
        expect(try UDFVolume.open(open(sim)).volumeName == "新盘")
    }

    test("第一次写入前光驱要校准很久：一直等到它准备好") {
        let sim = SimulatedDrive(.dvdr)
        sim.busyAnswers = 1000        // over a minute and a half; a real drive took about 15 seconds
        let d = try open(sim)
        try DiscFormat.format(d, name: "A")
        expect(try UDFVolume.open(d).check().isClean)
    }

    test("快速格式化过、大部分还没写过的可擦写盘也算空白盘") {
        let sim = SimulatedDrive(.dvdPlusRW)
        try DiscFormat.format(open(sim), name: "A")
        sim.forget()
        let d = try open(sim)
        expect(blank(d)?.needsLongFormat == false)
        try DiscFormat.format(d, name: "B")
        expect(try UDFVolume.open(d).check().isClean)
    }

    test("音乐 CD-RW 读不出数据，但不是空白盘") {
        let sim = SimulatedDrive(.cdrw)
        let d = try open(sim)
        try DiscFormat.format(d, name: "A")
        sim.audioTrack = true
        expect(try open(sim).blankDisc() == nil)
    }

    test("光驱不接受写入设置时，盘仍然能打开和读取") {
        for m in [SimulatedDrive.Medium.cdr, .dvdr, .cdrw] {
            let sim = SimulatedDrive(m)
            try DiscFormat.format(open(sim), name: "A")
            try UDFVolume.open(open(sim)).makeDirectory("/照片")
            sim.powerCycle()
            sim.accepts = { _ in false }
            let before = sim.log.count
            let v = try UDFVolume.open(open(sim))
            expect(try v.volumeName == "A" && v.list("/").map(\.name) == ["照片"])
            expect(v.readOnlyReason?.contains("5/26/00") == true, "\(m)：\(v.readOnlyReason ?? "可写")")
            expectThrows({ try v.makeDirectory("/不该写入") })
            expect(!sim.log[before...].contains(0x2A), "只读时不能写盘")
        }
    }

    test("CD-R 的固定包不是 32 扇区时只读") {
        let sim = SimulatedDrive(.cdr)
        try DiscFormat.format(open(sim), name: "A")
        sim.foreignTrack = (5, 1, 16)
        let before = sim.log.count
        let v = try UDFVolume.open(open(sim))
        expect(v.volumeName == "A" && v.readOnlyReason?.contains("16") == true && !sim.log[before...].contains(0x55), v.readOnlyReason ?? "可写")
    }

    test("别的程序格式化的 CD-R：按它的轨道继续写，光驱要求严格也可以") {
        // Combinations some drives turn down: a track begun with Mode 2 needs the XA session format and
        // subheader, packets are incremental tracks, and the link size on a CD is 7.
        func strict(_ p: [UInt8]) -> Bool {
            p[3] & 0x05 == 0x05 && (p[2] & 0x20 == 0 || p[5] == 7) && (p[3] & 0x20 == 0 || p.be32(10) == 32)
                && (p[4] == 8 ? p[8] == 0 : p[4] == 10 && p[8] == 0x20 && Array(p[48 ..< 52]) == [0, 0, 8, 0])
        }
        for track in [(4, 1, 0), (4, 2, 0), (5, 2, 0), (7, 2, 0), (5, 1, 32), (4, 2, 32)] as [(mode: UInt8, data: UInt8, packet: UInt32)] {
            let sim = SimulatedDrive(.cdr)
            try DiscFormat.format(open(sim), name: "Windows")
            sim.foreignTrack = track
            sim.defaults[2] |= 0x20; sim.defaults[5] = 7
            sim.accepts = strict
            sim.powerCycle()
            var v = try UDFVolume.open(open(sim))
            expect(v.readOnlyReason == nil, "\(track)：\(v.readOnlyReason ?? "")")
            let file = work.appendingPathComponent("foreign-\(UUID().uuidString)")
            try Data((0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0 &* 13) }).write(to: file)
            try v.add(from: file, to: "/数据.bin")
            sim.powerCycle()
            v = try UDFVolume.open(open(sim))
            expect(try v.verify("/数据.bin", against: file) && v.check().isClean, "\(track)")
            if track.packet > 0, let at = v.vatLocation { expect((at + 1) % track.packet == 0, "VAT 不在包的末尾：\(at)") }
        }
    }

    test("只读打开时不格式化") {
        let sim = SimulatedDrive(.dvdr)
        let d = try OpticalDrive(link: sim, allowWrite: false)
        expect(blank(d) != nil)
        expectThrows({ try DiscFormat.format(d, name: "A") })
        expect(!sim.log.contains(0x2A) && !sim.log.contains(0x55))
    }

    test("光盘名字：去掉首尾空格，拒绝空名、过长和 Windows 不接受的符号") {
        expect(try DiscFormat.checkedName("  照片 2026  ") == "照片 2026")
        for bad in ["", "   ", String(repeating: "长", count: 33), "a/b", "a:b", "a\nb"] { expectThrows({ _ = try DiscFormat.checkedName(bad) }, bad) }
        for name in [String(repeating: "长", count: 32), String(repeating: "x", count: 32), "é", "👍👍👍👍👍👍👍👍👍"] {
            let url = work.appendingPathComponent("name-\(UUID().uuidString)")
            let d = try ImageDevice.blank(at: url, sectors: 4096)
            try DiscFormat.format(d, name: name)
            expect(try UDFVolume.open(d).volumeName == name)
        }
    }

    test("各种容量的可擦写盘：结构不重叠，写满后仍然一致") {
        for (sectors, packet) in [(4096, 1), (4100, 16), (8192, 32), (8191, 32), (20000, 16), (359_840, 32)] as [(UInt32, Int)] {
            let layout = try DiscFormat.Layout.rewritable(name: "X", sectors: sectors, packet: packet, sparing: packet > 1)
            expect(layout.sectors.keys.max()! < sectors, "超出光盘")
            expect(layout.sectors.keys.allSatisfy { s in layout.ranges.contains { $0.contains(s) } }, "有的结构没有写")
            expect(zip(layout.ranges, layout.ranges.dropFirst()).allSatisfy { !$0.overlaps($1) }, "范围重叠")
            expect(layout.ranges.allSatisfy { Int($0.lowerBound) % packet == 0 && $0.count % packet == 0 }, "没有按包对齐")
            guard sectors < 10000 else { continue }
            let url = work.appendingPathComponent("size-\(UUID().uuidString)")
            let d = try ImageDevice.blank(at: url, sectors: sectors, packet: packet, strictPackets: true)
            try DiscFormat.format(d, name: "X")
            let v = try UDFVolume.open(d)
            let file = work.appendingPathComponent("fill-\(UUID().uuidString)")
            try Data(repeating: 0xA5, count: Int(v.freeBytes) - 4 * 2048).write(to: file)
            try v.add(from: file, to: "/fill")
            let again = try UDFVolume.open(d)
            expect(try again.verify("/fill", against: file) && again.check().isClean)
            expect(again.volumeName == "X")
        }
        expectThrows({ _ = try DiscFormat.Layout.rewritable(name: "X", sectors: 2000, packet: 16, sparing: true) }, "太小的盘")
        expectThrows({ _ = try DiscFormat.Layout.writeOnce(name: "X", sectors: 600, alignment: 16) }, "太小的盘")
    }
}
