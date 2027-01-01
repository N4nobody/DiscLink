// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import UDFKit

/// Names that work on Windows, and renaming on every kind of disc.
@MainActor
func runNameTests() async {
    test("Windows 文件名：认出不能用的名字") {
        let fine = ["readme.txt", "说明 文档.txt", ".hidden", "a.b.c", "COM", "COM0", "COM10", "CONSOLE.txt", "my con.txt", "a-b_c", "é", "😀",
                    " leading space", String(repeating: "x", count: 254), String(repeating: "字", count: 127)]
        for name in fine { expect(DiscName.problem(in: name) == nil, "\(name.prefix(20)) 应该可以用") }
        let broken: [(String, DiscName.Problem)] = [
            ("", .empty), ("a:b?.txt", .characters(":?")), ("x<y>|\"*\\/", .characters("\\/*\"<>|")), ("a\nb", .controlCharacter), ("Icon\r", .controlCharacter),
            ("end.", .ending), ("end ", .ending), (".", .ending), ("..", .ending), ("CON", .reserved("CON")), ("nul.txt", .reserved("nul")),
            ("Aux.tar.gz", .reserved("Aux")), ("lpt9", .reserved("lpt9")), ("COM¹.log", .reserved("COM¹")), ("con .txt", .reserved("con")),
            (String(repeating: "x", count: 255), .tooLong), (String(repeating: "字", count: 128), .tooLong)]
        for (name, problem) in broken { expect(DiscName.problem(in: name) == problem, "\(name.prefix(20))：\(String(describing: DiscName.problem(in: name)))") }
    }

    test("Windows 文件名：建议的名字总能用，能用的名字不改") {
        let cases = ["10:30 what?.txt": "10-30 what_.txt", "a/b\\c|d": "a-b-c-d", "say \"hi\" <now>*": "say 'hi' (now)_", "end. . ": "end", "...": "_", "": "_",
                     "CON": "CON_", "nul.tar.gz": "nul_.tar.gz", "con .txt": "con_ .txt", "Icon\r": "Icon", "COM1.": "COM1_", "ok.txt": "ok.txt"]
        for (name, better) in cases { expect(DiscName.fixed(name) == better, "\(name) → \(DiscName.fixed(name))") }
        for name in cases.keys + [String(repeating: "x", count: 300) + ".txt", String(repeating: "字. ", count: 90), "a." + String(repeating: "y", count: 400),
                                  "CON." + String(repeating: "字", count: 200), String(repeating: "👨‍👩‍👧", count: 60), "?" + String(repeating: "é", count: 260)] {
            for folder in [false, true] {
                let better = DiscName.fixed(name, isDirectory: folder)
                expect(DiscName.problem(in: better) == nil, "\(name.prefix(20)) → \(better.prefix(20))")
                expect(DiscName.fixed(better, isDirectory: folder) == better, "再改一次应该不变")
            }
        }
        expect(DiscName.fixed(String(repeating: "x", count: 300) + ".txt").hasSuffix("x.txt"), "缩短时保留扩展名")
        expect(DiscName.fixed(String(repeating: "x", count: 300) + ".txt").count == 254)
    }

    test("文件名：拆开的重音和韩文字母合成一个字符再写入") {
        expect(CS0.encode("cafe\u{301}") == CS0.encode("café") && CS0.encode("cafe\u{301}").count == 5)
        expect(CS0.encode("\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF}") == [16, 0xD5, 0x5C, 0xAE, 0x00])   // 한글
    }

    for (kind, packet) in [("DVD-RAM", 1), ("DVD-RW", 16), ("CD-RW", 32)] {
        test("重命名：\(kind) 上改文件和文件夹，内容、编号和空间都不变") {
            let url = work.appendingPathComponent("rename-\(packet).img")
            let v = try UDFVolume.open({ let d = try ImageDevice.blank(at: url, sectors: 20_000, packet: packet, strictPackets: true); try DiscFormat.format(d, name: "RENAME"); return d }())
            try exerciseRename(v, url: url) { try UDFVolume.open(ImageDevice(url: url, writable: $0, simulatePacket: packet, strictPackets: true)) }
        }
    }
    for (kind, link, align) in [("DVD-R", 16, 16), ("CD-R", 7, 1)] {
        test("重命名：\(kind) 上只追加目录，不重写文件数据") {
            let url = try writeOnceImage("rename-\(kind).img")
            func open(_ writable: Bool) throws -> UDFVolume {
                try UDFVolume.open(ImageDevice(url: url, writable: writable, sequential: true, linkBlocks: link, appendAlignment: align, capacityMB: 64))
            }
            let v = try open(true)
            try exerciseRename(v, url: url, reopen: open)
            // A 2 MB file costs no more than an empty one.
            let w = try open(true)
            try w.add(from: pattern("rename-large.bin", 2_000_000), to: "/large.bin")
            let end = try w.device.nextWritableAddress(), extents = try w.resolve("/large.bin").fe.extents.map(\.location)
            try w.rename("/large.bin", to: "大文件.bin")
            expect(try w.device.nextWritableAddress() - end < 100, "只应追加目录和 VAT")
            expect(try w.resolve("/大文件.bin").fe.extents.map(\.location) == extents)
            w.device.close()
        }
    }

    test("重命名：快写满的一次性盘，要么先拒绝，要么完整写完") {
        let original = try writeOnceImage("rename-full.img")
        let setup = try UDFVolume.open(ImageDevice(url: original, writable: true, sequential: true, linkBlocks: 16, appendAlignment: 16, capacityMB: 64))
        let folder = work.appendingPathComponent("rename-full")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0 ..< 150 { try Data("\(i)".utf8).write(to: folder.appendingPathComponent("item \(i).txt")) }
        try setup.add(from: folder, to: "/many")
        setup.device.close()
        let before = try Data(contentsOf: original)
        for (link, align) in [(16, 16), (7, 1)] {
            var refused = 0, written = 0
            for remaining in stride(from: 0, through: 700, by: 35) {
                let url = work.appendingPathComponent("rename-full-copy.img")
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.copyItem(at: original, to: url)
                let device = CapacityLimitedImage(try ImageDevice(url: url, writable: true, sequential: true, linkBlocks: link, appendAlignment: align, capacityMB: 64), remaining: UInt32(remaining))
                let v = try UDFVolume.open(device)
                do {
                    try v.rename("/many/item 77.txt", to: "renamed.txt")
                    written += 1
                    expect(try v.readFile("/many/renamed.txt") == Array("77".utf8) && !v.exists("/many/item 77.txt"))
                } catch {
                    refused += 1
                    expect(try device.writeAttempts == 0 && Data(contentsOf: url) == before, "剩 \(remaining) 个扇区：拒绝时不能写盘（\(error)）")
                }
                device.close()
            }
            expect(refused > 0 && written > 0, "两种情况都要覆盖到：拒绝 \(refused)，写完 \(written)")
        }
    }

    test("重命名：Windows 不能用的名字给出建议，已有的照样能改好") {
        let url = blankFile("rename-odd.img", sectors: 20_000)
        try run("/sbin/newfs_udf", ["-b", "2048", "-r", "2.01", "-v", "ODD", url.path])
        let v = try UDFVolume.open(ImageDevice(url: url, writable: true))
        let source = try pattern("odd.bin", 3000)
        try v.add(from: source, to: "/a:b?.bin")      // an explicit name from a Mac is kept
        try v.add(from: source, to: "/fine.bin")
        for name in ["CON", "x|y", "end.", "a\u{7}b", "", "..", String(repeating: "字", count: 128)] {
            expectThrows({ try v.rename("/fine.bin", to: name) }, "名字 \(name.prefix(10))")
            if !name.isEmpty, name != ".." { expectThrows({ try v.makeDirectory("/" + name) }, "文件夹 \(name.prefix(10))") }
        }
        do { try v.rename("/fine.bin", to: "x|y") } catch { expect(error.localizedDescription.contains("x-y"), "说明里要有建议的名字") }
        let notes = try v.check().notes.joined(separator: "\n")
        expect(notes.contains("/a:b?.bin") && !notes.contains("fine"), "检查光盘时列出不能用的名字")
        try v.rename("/a:b?.bin", to: DiscName.fixed("a:b?.bin"))
        expect(try v.verify("/a-b_.bin", against: source))
        let report = try v.check()
        expect(report.isClean && !report.notes.contains { $0.contains("Windows") })
    }

    let name = "导入计划：把 Windows 不能用的名字改好，或者照原样保留"
    guard isMine() else { return }
    current = name
    let before = failed.count
    do { try await exerciseNameFixing() } catch { failed.append("\(name)：\(error)") }
    if failed.count == before { passed += 1; print("  ✓ \(name)") } else { print("  ✗ \(name)") }
}

private func pattern(_ name: String, _ size: Int) throws -> URL {
    let url = work.appendingPathComponent(name)
    try Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }).write(to: url)
    return url
}

private func exerciseRename(_ v: UDFVolume, url: URL, reopen: (Bool) throws -> UDFVolume) throws {
    let file = try pattern("rename.bin", 50_000)
    let folder = work.appendingPathComponent("rename-folder")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
    for i in 0 ..< 120 { try Data("file \(i)".utf8).write(to: folder.appendingPathComponent("entry number \(i).txt")) }
    try Data("inner".utf8).write(to: folder.appendingPathComponent("inner/deep.txt"))
    try v.add(from: file, to: "/report.bin")
    try v.add(from: folder, to: "/folder")
    try v.add(from: file, to: "/other.bin")

    func state(_ v: UDFVolume, _ path: String) throws -> [UInt64] { let fe = try v.resolve(path).fe; return [fe.uniqueID, fe.infoLength, UInt64(fe.linkCount)] }
    let report = try state(v, "/report.bin"), inner = try state(v, "/folder/inner"), modified = try v.resolve("/report.bin").fe.modified
    let free = v.bitmap?.freeCount, count = try v.list("/").count

    try v.rename("/report.bin", to: "年度报告 2026.bin")
    try v.rename("/folder", to: "Folder")                                  // upper and lower case only
    try v.rename("/Folder/inner", to: "里面")
    for i in [0, 59, 119] { try v.rename("/Folder/entry number \(i).txt", to: String(repeating: "长", count: 100) + "\(i).txt") }   // the entry grows
    try v.rename("/Folder/entry number 60.txt", to: "s")                    // and shrinks
    expect(v.bitmap?.freeCount == free || abs((v.bitmap?.freeCount ?? 0) - (free ?? 0)) <= 2, "除了目录变长，不占空间")

    let location = v.vatLocation, bytes = try Data(contentsOf: url)
    expectThrows({ try v.rename("/other.bin", to: "FOLDER") }, "只差大小写也算重名")
    expectThrows({ try v.rename("/other.bin", to: "年度报告 2026.BIN") }, "重名")
    expectThrows({ try v.rename("/missing", to: "x") }, "找不到")
    expectThrows({ try v.rename("/", to: "x") }, "最上层没有名字")
    expectThrows({ try v.rename("/other.bin", to: "a/b") }, "不能带路径")
    try v.rename("/other.bin", to: "other.bin")
    expect(try v.vatLocation == location && Data(contentsOf: url) == bytes, "没有改动或被拒绝时不写盘")
    v.device.close()

    let again = try reopen(false)
    expect(try again.list("/").map(\.name) == ["Folder", "other.bin", "年度报告 2026.bin"] && again.list("/").count == count)
    expect(try again.verify("/年度报告 2026.bin", against: file) && again.verify("/other.bin", against: file))
    expect(try state(again, "/年度报告 2026.bin") == report && state(again, "/Folder/里面") == inner, "编号、大小、链接数不变")
    expect(try again.resolve("/年度报告 2026.bin").fe.modified == modified, "文件自己的修改时间不变")
    expect(try again.readFile("/Folder/里面/deep.txt") == Array("inner".utf8))
    let names = Set(try again.list("/Folder").map(\.name))
    expect(names.count == 121 && names.contains("s") && names.contains(String(repeating: "长", count: 100) + "59.txt") && !names.contains("entry number 59.txt"))
    for i in [0, 59, 119] { expect(try again.readFile("/Folder/" + String(repeating: "长", count: 100) + "\(i).txt") == Array("file \(i)".utf8)) }
    let check = try again.check()
    expect(check.isClean, check.problems.joined(separator: "；"))
    expectThrows({ try again.rename("/other.bin", to: "x") }, "只读打开时不能改")
    again.device.close()

    // The disc can be written to afterwards, and the old names are free again.
    let more = try reopen(true)
    try more.add(from: file, to: "/report.bin")
    try more.remove("/Folder/s")
    expect(try more.check().isClean && more.exists("/report.bin"))
    more.device.close()
}

@MainActor
private func exerciseNameFixing() async throws {
    let fm = FileManager.default
    let root = work.appendingPathComponent("odd-names")
    func file(_ path: String, _ content: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }
    let first = try file("10:30.txt", "colon"), second = try file("10|30.txt", "bar"), plain = try file("plain.txt", "plain")
    _ = try file("what?/CON.txt", "device")
    _ = try file("what?/fine.txt", "fine")
    _ = try file("what?/Icon\r", "")
    _ = try file("what?/.DS_Store", "finder")
    let folder = root.appendingPathComponent("what?")
    let sources = [first, second, plain, folder]

    let odd = try DiscImportPlanner.unusableNames(in: sources)
    expect(Dictionary(uniqueKeysWithValues: odd.map { ($0.name, $0.suggestion) }) == ["10/30.txt": "10-30.txt", "10|30.txt": "10-30.txt", "what?": "what_", "CON.txt": "CON_.txt"],
           "\(odd.map(\.name))")
    expect(try DiscImportPlanner.unusableNames(in: [plain]).isEmpty)
    let search = Task { try DiscImportPlanner.unusableNames(in: [folder]) }
    search.cancel()
    do { _ = try await search.value; expect(false, "查找可以取消") } catch { expect(error is CancellationError) }

    let url = try writeOnceImage("odd-names.img")
    let v = try UDFVolume.open(ImageDevice(url: url, writable: true, sequential: true, linkBlocks: 16, appendAlignment: 16, capacityMB: 64))
    let fixed = try await DiscImportPlanner.plan(sources, into: "", fixNames: true, list: v.list) { _ in expect(false, "改名造成的重名不用问"); return .cancel } ?? []
    for group in fixed { try v.applyImport(group); expect(try v.verifyImport(group)) }
    expect(try Set(v.list("/").map(\.name)) == ["10-30.txt", "10-30 2.txt", "plain.txt", "what_"])
    expect(try v.readFile("10-30.txt") == Array("colon".utf8) && v.readFile("10-30 2.txt") == Array("bar".utf8))
    expect(try v.list("what_").map(\.name) == ["CON_.txt", "fine.txt"], "访达自己的文件不拷贝")

    // Adding it again meets the fixed name on the disc, which is a question for the user.
    var asked: [String] = []
    let again = try await DiscImportPlanner.plan([first], into: "", fixNames: true, list: v.list) { asked.append($0.path); return .replace } ?? []
    expect(asked == ["10-30.txt"] && again.first?.target == "10-30.txt")

    try v.makeDirectory("kept")
    let kept = try await DiscImportPlanner.plan(sources, into: "kept", list: v.list) { _ in .cancel } ?? []
    for group in kept { try v.applyImport(group); expect(try v.verifyImport(group)) }
    expect(try Set(v.list("kept").map(\.name)) == ["10:30.txt", "10|30.txt", "plain.txt", "what?"])
    expect(try v.check().isClean)
    v.device.close()
}
