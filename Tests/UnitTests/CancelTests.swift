// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import UDFKit

/// Stopping a long operation part-way. The disc images are disposable; the write-once ones
/// behave like a CD-R (link blocks after every packet) and a DVD-R (16-sector ECC blocks).
@MainActor
func runCancelTests() async {
    func isCancellation(_ body: () throws -> Void) -> Bool {
        do { try body(); return false } catch { return error is UDFCancelled }
    }
    let small = work.appendingPathComponent("cancel-small.txt")
    let big = work.appendingPathComponent("cancel-big.bin")
    let bigData = Data((0 ..< 6 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 11) })
    try? Data("already on the disc".utf8).write(to: small)
    try? bigData.write(to: big)

    func rewritableImage(_ name: String) throws -> URL {
        let url = blankFile(name, sectors: 8_000)
        try run("/sbin/newfs_udf", ["-r", "2.01", "-v", "CANCEL", url.path])
        return url
    }
    let media: [(String, () throws -> (URL, () throws -> ImageDevice))] = [
        ("DVD-R", { let u = try writeOnceImage("cancel-dvdr.img"); return (u, { try ImageDevice(url: u, writable: true, sequential: true, linkBlocks: 16, appendAlignment: 16, capacityMB: 64) }) }),
        ("CD-R", { let u = try writeOnceImage("cancel-cdr.img"); return (u, { try ImageDevice(url: u, writable: true, sequential: true, linkBlocks: 7, capacityMB: 64) }) }),
        ("DVD+RW", { let u = try rewritableImage("cancel-rw.img"); return (u, { try ImageDevice(url: u, writable: true, simulatePacket: 16) }) }),
    ]
    for (name, make) in media {
        test("取消写入（\(name)）：回到写入前的状态，旧文件完好，之后还能正常写入") {
            let (_, open) = try make()
            let device = try open()
            let v = try UDFVolume.open(device)
            try v.add(from: small, to: "/old.txt")
            let free = v.freeBytes
            var written: UInt64 = 0
            v.isCancelled = { written >= 2 * 1024 * 1024 }
            expect(isCancellation { try v.add(from: big, to: "/big.bin") { written = $0 } }, "应以取消结束")
            expect(written < UInt64(bigData.count), "应在写完之前停下：\(written)")
            v.isCancelled = nil
            expect(try v.list("/").map(\.name) == ["old.txt"])
            expect(v.readOnlyReason == nil)
            if !v.isWriteOnce { expect(v.freeBytes == free, "可擦写盘的空间应全部归还") }
            device.close()

            let again = try UDFVolume.open(try open())
            defer { again.device.close() }
            expect(try again.list("/").map(\.name) == ["old.txt"], "重新打开后仍是写入前的目录")
            expect(try again.readFile("/old.txt") == Array("already on the disc".utf8))
            expect(try again.check().isClean, "\(try again.check().problems)")
            try again.add(from: big, to: "/big.bin")
            expect(try again.verify("/big.bin", against: big))
            expect(try again.check().isClean)
        }
    }

    test("取消导出：不留下半个文件，也不动本地已有的文件") {
        let v = try UDFVolume.open(ImageDevice(url: try rewritableImage("cancel-export.img"), writable: true))
        defer { v.device.close() }
        try v.add(from: big, to: "/big.bin")
        let folder = work.appendingPathComponent("cancel-export-out")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("big.bin")
        try Data("mine".utf8).write(to: target)
        var read: UInt64 = 0
        v.isCancelled = { read >= 1024 * 1024 }
        expect(isCancellation { try v.export("/big.bin", to: target) { read = $0 } })
        read = 0
        let entry = try v.list("/")[0]
        expect(isCancellation { try v.exportSafely(entry, to: folder.appendingPathComponent("other.bin"), progress: { read = $0 }) })
        v.isCancelled = nil
        expect(try Data(contentsOf: target) == Data("mine".utf8))
        expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["big.bin"], "不留暂存文件")
        // The same call without a cancellation reports every byte.
        try v.exportSafely(entry, to: folder.appendingPathComponent("other.bin"), progress: { read = $0 })
        expect(read == UInt64(bigData.count) && FileManager.default.contentsEqual(atPath: big.path, andPath: folder.appendingPathComponent("other.bin").path))
    }

    test("取消检查光盘：立即结束，不当成光盘有问题") {
        let v = try UDFVolume.open(ImageDevice(url: try rewritableImage("cancel-check.img"), writable: true))
        defer { v.device.close() }
        try v.add(from: small, to: "/a.txt")
        v.isCancelled = { true }
        expect(isCancellation { _ = try v.check() })
        v.isCancelled = nil
        expect(try v.check().isClean)
    }

    test("不是 UDF 的光盘：报专门的错误，App 才能给出对的提示") {
        let url = blankFile("not-udf.iso", sectors: 1_000)
        do { _ = try UDFVolume.open(ImageDevice(url: url, writable: false)); expect(false, "空白镜像不应能打开") }
        catch { expect(error is NotUDFError, "\(error)") }
    }

    let name = "导入：校验进度等于写入的字节数，核对文件名时可以取消"
    guard isMine() else { return }
    current = name
    let before = failed.count
    do {
        let v = try UDFVolume.open(ImageDevice(url: try rewritableImage("cancel-verify.img"), writable: true))
        defer { v.device.close() }
        let folder = work.appendingPathComponent("cancel-import")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("空文件夹"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: big, to: folder.appendingPathComponent("big.bin"))
        try FileManager.default.copyItem(at: small, to: folder.appendingPathComponent("small.txt"))
        let groups = try await DiscImportPlanner.plan([folder], into: "", list: v.list) { _ in .cancel } ?? []
        for group in groups {
            try v.applyImport(group)
            var reports: [UInt64] = []
            expect(try v.verifyImport(group) { reports.append($0) })
            expect(reports.last == group.byteCount && zip(reports, reports.dropFirst()).allSatisfy { $0 <= $1 }, "\(reports.last ?? 0)")
        }
        let planning = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DiscImportPlanner.plan([folder], into: "", list: { _ in [] }) { _ in .cancel } == nil
        }
        let nothingPlanned = try await planning.value
        expect(nothingPlanned, "取消后不产生写入计划")
    } catch { failed.append("\(name)：意外错误 \(error)") }
    if failed.count == before { passed += 1; print("  ✓ \(name)") } else { print("  ✗ \(name)") }
}
