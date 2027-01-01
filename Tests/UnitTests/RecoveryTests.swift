// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import UDFKit

/// Power cuts on write-once discs. An image cut short at a given sector is exactly what is left
/// on the disc when the power fails there: everything before it recorded, nothing after it.
@MainActor
func runRecoveryTests() {
    /// Two kinds of drive: a CD-R leaves link blocks after every packet, a DVD-R pads 16-sector units.
    typealias Medium = (name: String, open: (URL) throws -> ImageDevice)
    let media: [Medium] = [
        ("DVD-R", { try ImageDevice(url: $0, writable: true, sequential: true, linkBlocks: 16, appendAlignment: 16, capacityMB: 64) }),
        ("CD-R", { try ImageDevice(url: $0, writable: true, sequential: true, linkBlocks: 7, capacityMB: 64) }),
    ]
    func sectors(_ url: URL) throws -> Int { try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int / 2048 }
    func cut(_ url: URL, at sector: Int, name: String, torn: Bool = false) throws -> URL {
        let copy = work.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: url, to: copy)
        let h = try FileHandle(forUpdating: copy)
        try h.truncate(atOffset: UInt64(sector * 2048))
        if torn {   // only the beginning of the last sector was recorded
            try h.seek(toOffset: UInt64(sector * 2048 - 1948))
            try h.write(contentsOf: Data(repeating: 0xA5, count: 1948))
        }
        try h.close()
        return copy
    }
    func names(_ v: UDFVolume, _ path: String = "/") throws -> [String] { try v.list(path).map(\.name).sorted() }

    let old = work.appendingPathComponent("recover-old.bin")
    let folder = work.appendingPathComponent("recover-folder")
    let big = work.appendingPathComponent("recover-big.bin")
    let oldData = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
    let bigData = Data((0 ..< 12 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ $0 >> 9 | 1) })
    try? oldData.write(to: old)
    try? bigData.write(to: big)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for i in 0 ..< 12 { try? Data(repeating: UInt8(i + 1), count: 3_000 * (i + 1)).write(to: folder.appendingPathComponent("f\(i).bin")) }

    /// Checks one interrupted disc from the first look to continued use.
    func checkRecovered(_ url: URL, _ medium: Medium, _ expected: [String], _ what: String) throws {
        let device = try medium.open(url)
        let before = device.sectorCount
        let v = try UDFVolume.recover(device)
        expect(try names(v) == expected, "\(what)：找回的目录是 \(try names(v))")
        expect(try v.readFile("/old.bin") == Array(oldData), "\(what)：旧文件内容")
        expect(device.sectorCount == before, "\(what)：查找不能写盘")
        expect(v.interruption != nil, "\(what)：应标明写入中断")
        try v.repairInterruptedWrite()
        expect(v.interruption == nil && v.readOnlyReason == nil, "\(what)：\(v.readOnlyReason ?? "")")
        device.close()

        let again = try UDFVolume.open(try medium.open(url))
        defer { again.device.close() }
        expect(again.interruption == nil)
        expect(try names(again) == expected, "\(what)：修复后正常打开")
        expect(try again.check().isClean, "\(what)：\(try again.check().problems)")
        try again.add(from: folder, to: "/again")
        expect(try again.verify("/again", against: folder) && again.readFile("/old.bin") == Array(oldData), "\(what)：修复后继续写入")
        expect(try again.check().isClean)
    }

    for medium in media {
        test("断电（\(medium.name)）：小批写入停在任何一个扇区，打开后只会是写入前或写入后的状态") {
            let url = try writeOnceImage("recover-every-\(medium.name).img")
            let v = try UDFVolume.open(try medium.open(url))
            try v.add(from: old, to: "/old.bin")
            let start = try sectors(url)
            try v.add(from: folder, to: "/new")
            v.device.close()
            let end = try sectors(url)
            let vat = Int(try { let v = try UDFVolume.open(try medium.open(url)); defer { v.device.close() }; return v.vatLocation! }())
            expect(end - start > 100, "\(end - start)")
            var sawOld = 0, sawNew = 0
            for at in start + 1 ... end {
                for torn in [false, true] where torn == false || at <= vat + 1 {
                    let c = try cut(url, at: at, name: "recover-cut.img", torn: torn)
                    let d = try medium.open(c)
                    defer { d.close() }
                    let r = try UDFVolume.open(d)   // close to the end, so found without searching
                    let finished = at > vat && !(torn && at == vat + 1)
                    let list = try names(r)
                    if finished { sawNew += 1 } else { sawOld += 1 }
                    guard list == (finished ? ["new", "old.bin"] : ["old.bin"]) else { expect(false, "停在 \(at)（半个扇区：\(torn)）：\(list)"); return }
                    expect((r.interruption == nil) == finished || !finished && at - start < 24, "停在 \(at)：中断标记")
                    if finished { expect(try names(r, "/new").count == 12) }
                }
            }
            expect(sawOld > 100 && sawNew > 0, "\(sawOld) \(sawNew)")
        }

        test("断电（\(medium.name)）：写大文件时中断，往回找到旧文件，修复后照常使用") {
            let url = try writeOnceImage("recover-big-\(medium.name).img")
            let v = try UDFVolume.open(try medium.open(url))
            try v.add(from: old, to: "/old.bin")
            let start = try sectors(url)
            try v.add(from: big, to: "/big.bin")
            v.device.close()
            let end = try sectors(url)
            for (i, at) in [start + 60, start + 4_090, start + 4_110, start + 5_555, end - 40].enumerated() {
                let c = try cut(url, at: at, name: "recover-big-cut\(i).img", torn: i % 2 == 0)
                if at > start + 4_200 {
                    do { _ = try UDFVolume.open(try medium.open(c)); expect(false, "停在 \(at)：应提示写入中断") }
                    catch { expect(error is MissingVATError, "\(error)") }
                }
                try checkRecovered(c, medium, ["old.bin"], "停在 \(at)")
            }
        }
    }

    test("断电：修复本身又被中断，仍能再次找回") {
        let medium = media[0]
        let url = try writeOnceImage("recover-twice.img")
        let v = try UDFVolume.open(try medium.open(url))
        try v.add(from: old, to: "/old.bin")
        let start = try sectors(url)
        try v.add(from: big, to: "/big.bin")
        v.device.close()
        let c = try cut(url, at: start + 5_000, name: "recover-twice-a.img")
        let r = try UDFVolume.recover(try medium.open(c))
        let before = try sectors(c)
        try r.repairInterruptedWrite()
        r.device.close()
        for at in before + 1 ..< Int(r.vatLocation!) + 1 {
            try checkRecovered(try cut(c, at: at, name: "recover-twice-b.img"), medium, ["old.bin"], "修复停在 \(at)")
        }
    }

    test("断电：没有修复前不允许写入，取消查找会立即停下，正常的盘不受影响") {
        let medium = media[0]
        let url = try writeOnceImage("recover-guard.img")
        let v = try UDFVolume.open(try medium.open(url))
        try v.add(from: old, to: "/old.bin")
        expect(v.interruption == nil)
        let healthy = try UDFVolume.recover(v.device)
        expect(healthy.interruption == nil && healthy.readOnlyReason == nil, "完好的盘用查找方式打开也一样")
        let size = try sectors(url)
        try healthy.repairInterruptedWrite()
        expect(try sectors(url) == size, "完好的盘不需要修复，也不写盘")
        try v.add(from: big, to: "/big.bin")
        v.device.close()
        let c = try cut(url, at: size + 5_000, name: "recover-guard-cut.img")
        let r = try UDFVolume.recover(try medium.open(c))
        defer { r.device.close() }
        expectThrows({ try r.add(from: old, to: "/x.bin") }, "修复前不能写入")
        expect(try !r.check().isClean, "检查光盘应报告中断")
        do { _ = try UDFVolume.recover(try medium.open(c), isCancelled: { true }); expect(false, "应取消") }
        catch { expect(error is UDFCancelled, "\(error)") }
        // An image that may not be written: the files can still be read, the repair says why not.
        let ro = try UDFVolume.recover(ImageDevice(url: c, writable: false))
        expect(try names(ro) == ["old.bin"])
        expectThrows({ try ro.repairInterruptedWrite() })
        expect(try names(ro) == ["old.bin"] && ro.interruption != nil)
    }

    test("断电：文件里存着别的光盘镜像时，不会误用镜像里的目录") {
        let medium = media[0]
        let inner = try writeOnceImage("recover-inner.img", volumeName: "INNER")
        let i = try UDFVolume.open(try medium.open(inner))
        try i.add(from: folder, to: "/wrong")
        i.device.close()
        let url = try writeOnceImage("recover-outer.img")
        let v = try UDFVolume.open(try medium.open(url))
        try v.add(from: old, to: "/old.bin")
        let start = try sectors(url)
        // The interrupted file ends with several copies of the inner disc.
        let many = work.appendingPathComponent("recover-many.bin")
        try (Data(bigData.prefix(9 * 1024 * 1024)) + (0 ..< 4).reduce(Data()) { d, _ in d + (try! Data(contentsOf: inner)) }).write(to: many)
        try v.add(from: many, to: "/many.bin")
        v.device.close()
        let c = try cut(url, at: try sectors(url) - 40, name: "recover-outer-cut.img")
        expect(try sectors(c) - start > 4_200)
        try checkRecovered(c, medium, ["old.bin"], "镜像文件")
    }

    test("断电：盘尾的目录入口完好但内容不对，继续往回找更早的一份") {
        let medium = media[0]
        let url = try writeOnceImage("recover-badtable.img")
        let v = try UDFVolume.open(try medium.open(url))
        try v.add(from: old, to: "/old.bin")
        let vat = Int(v.vatLocation!)
        v.device.close()
        let good = [UInt8](try Data(contentsOf: url).subdata(in: vat * 2048 ..< (vat + 1) * 2048))
        let tag = Tag.parse(good)!
        let data = tag.identifier == TagID.fileEntry.rawValue ? 176 + Int(good.u32(168)) : 216 + Int(good.u32(208))
        expect(Int(good.u16(data)) >= 152, "目录应直接放在入口扇区里")
        let header = Int(good.u16(data))
        // A table with an impossible header, and one that points past the end of the disc.
        for (what, change) in [("表头", { (b: inout [UInt8]) in b.put16(data, 10) }),
                               ("指向盘外", { (b: inout [UInt8]) in b.put32(data + header, 0x00FF_0000) })] {
            var bad = good
            change(&bad)
            let end = try sectors(url), at = (end + 15) / 16 * 16 + 15
            Tag.write(into: &bad, id: TagID(rawValue: tag.identifier)!, version: tag.version, serial: tag.serial,
                      location: tag.location + UInt32(at - vat), length: 16 + Int(tag.crcLength))
            let c = try cut(url, at: end, name: "recover-badtable-cut.img")
            let h = try FileHandle(forUpdating: c)
            try h.seek(toOffset: UInt64(at * 2048))
            try h.write(contentsOf: Data(bad))
            try h.close()
            expectThrows({ _ = try UDFVolume.open(try medium.open(c)) }, "\(what)：照常打开应报错")
            try checkRecovered(c, medium, ["old.bin"], what)
        }
    }

    test("断电：盘尾有读不出的区域，光驱需要先修复轨道") {
        let medium = media[0]
        let url = try writeOnceImage("recover-damaged.img")
        let v = try UDFVolume.open(try medium.open(url))
        try v.add(from: old, to: "/old.bin")
        let start = try sectors(url)
        try v.add(from: big, to: "/big.bin")
        v.device.close()
        for needsCommand in [false, true] {
            let c = try cut(url, at: start + 5_024, name: "recover-damaged-cut.img")
            let drive = InterruptedDrive(try medium.open(c), unreadable: UInt32(start + 4_960) ..< UInt32(start + 5_024), needsCommand: needsCommand)
            defer { drive.close() }
            do { _ = try UDFVolume.open(drive); expect(false, "应提示写入中断") } catch { expect(error is MissingVATError, "\(error)") }
            drive.failures = 0
            let r = try UDFVolume.recover(drive)
            expect(try names(r) == ["old.bin"] && r.readFile("/old.bin") == Array(oldData))
            expect(drive.failures < 60, "读不出的区域不能反复重试：\(drive.failures)")
            expect(drive.repairs == 0, "查找时不能动光盘")
            try r.repairInterruptedWrite()
            expect(drive.repairs == (needsCommand ? 1 : 0))
            expect(r.readOnlyReason == nil, r.readOnlyReason ?? "")
            try r.add(from: folder, to: "/after")
            expect(try UDFVolume.open(drive).list("/").count == 2)
        }
    }

    test("找不到任何完好目录时说明原因，不会当成空盘") {
        let url = try writeOnceImage("recover-none.img")
        let device = try media[0].open(url)
        let vat = Int(try UDFVolume.open(device).vatLocation!)
        device.close()
        let c = try cut(url, at: vat, name: "recover-none-cut.img")
        let h = try FileHandle(forUpdating: c)
        try h.seekToEnd()
        try h.write(contentsOf: Data(repeating: 0x5A, count: 6_000 * 2048))
        try h.close()
        do { _ = try UDFVolume.recover(try media[0].open(c)); expect(false, "不应找到目录") }
        catch { expect(!(error is MissingVATError) && !(error is NotUDFError), "\(error)") }
    }
}

/// A drive whose disc lost power while being written: the end of the track can't be read, and with
/// `needsCommand` the drive reports no writable address until told to repair the track.
final class InterruptedDrive: SectorDevice {
    let image: ImageDevice
    let unreadable: Range<UInt32>
    var needsCommand: Bool
    var failures = 0
    var repairs = 0
    init(_ image: ImageDevice, unreadable: Range<UInt32>, needsCommand: Bool) { self.image = image; self.unreadable = unreadable; self.needsCommand = needsCommand }
    var label: String { image.label }
    var sectorSize: Int { image.sectorSize }
    var sectorCount: UInt32 { image.sectorCount }
    var readOnlyReason: String? { needsCommand ? "Interrupted" : nil }
    var packetSectors: Int { 1 }
    var packetBase: UInt32 { 0 }
    var isSequential: Bool { !needsCommand }
    var lastRecordedSector: UInt32 { image.lastRecordedSector }
    var appendAlignment: Int { image.appendAlignment }
    var appendableSectors: UInt32 { image.appendableSectors }
    func nextWritableAddress() throws -> UInt32 {
        guard !needsCommand else { throw UDFError("No writable address") }
        return try image.nextWritableAddress()
    }
    func readSectors(_ lba: UInt32, count: Int) throws -> [UInt8] {
        guard !unreadable.overlaps(lba ..< lba + UInt32(count)) else { failures += 1; throw UDFError("Medium error") }
        return try image.readSectors(lba, count: count)
    }
    func writeSectors(_ lba: UInt32, _ data: [UInt8]) throws { try image.writeSectors(lba, data) }
    func synchronize() throws { try image.synchronize() }
    func repairRecording() throws { if needsCommand { needsCommand = false; repairs += 1 } }
    func close() { image.close() }
}
