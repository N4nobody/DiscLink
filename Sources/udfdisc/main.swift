// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UDFKit

let usage = L("""
用法：udfdisc <命令> [选项] ...

  drives                         列出光驱
  eject drive:N                  推出光盘（没有光盘时打开托盘）
  info  <目标>                   显示光盘信息
  ls    <目标> [路径]            列出文件夹
  get   <目标> <光盘路径> <本地路径>   复制到本机
  put   <目标> <本地路径> <光盘路径>   复制到光盘（--overwrite 覆盖同名）
  mkdir <目标> <光盘路径>        新建文件夹
  rename <目标> <光盘路径> <新名字>   重命名文件或文件夹
  rm    <目标> <光盘路径>        删除文件或文件夹
  check <目标>                   检查光盘文件系统是否一致
  fix-vat <目标>                 一次性写入盘：在末尾按对齐重新写一份 VAT（不改动文件）
  repair <目标>                  一次性写入盘：写入中断（断电、拔线）后，找回之前的文件并让光盘恢复可用
  format <目标> <名字>           把空白盘格式化成 Windows“类似于 USB 闪存驱动器”的格式。目标是镜像时新建这个文件
                                 光驱里的盘要加 --yes 确认；CD-R、DVD±R 只能格式化一次
                                 --erase 也接受有内容的可擦写盘，盘上的东西会全部丢失
                                 --size N 新镜像的容量（MB，默认 700）

<目标> 是光盘镜像文件路径，或 drive:1、drive:2 ...（见 drives）
镜像选项：--packet N 模拟 N 块一包的包写入  --strict 不对齐的写入直接报错
          --sequential 模拟 CD-R/DVD-R（只能在末尾追加）  --link N 每次写入后跳过 N 个扇区（模拟 CD-R 链接块）
          --align N 刷新时把最后一组补满 N 个扇区（模拟 DVD-R 的 16 扇区 ECC 块）
--recover 配合 info、ls、get、check、stat：写入中断的盘打不开时，往回查找上一份完好的目录（只读取，不写盘）
""", """
Usage: udfdisc <command> [options] ...

  drives                         List optical drives
  eject drive:N                  Eject the disc (opens the tray when empty)
  info  <target>                 Show information about the disc
  ls    <target> [path]          List a folder
  get   <target> <disc path> <local path>   Copy to this Mac
  put   <target> <local path> <disc path>   Copy to the disc (--overwrite replaces same name)
  mkdir <target> <disc path>     Create a folder
  rename <target> <disc path> <new name>   Rename a file or folder
  rm    <target> <disc path>     Delete a file or folder
  check <target>                 Check that the disc's file system is consistent
  fix-vat <target>               Write-once discs: record the VAT again, aligned, at the end (files unchanged)
  repair <target>                Write-once discs: after an interrupted write (power failure, unplugged drive),
                                 find the earlier files and make the disc usable again
  format <target> <name>         Format a blank disc the way Windows does with “Like a USB flash drive”. For an image, creates the file
                                 Needs --yes for a disc in a drive; CD-R and DVD±R can be formatted only once
                                 --erase also takes a rewritable disc with contents, all of which are lost
                                 --size N  capacity of a new image (MB, default 700)

<target> is a disc image path, or drive:1, drive:2 ... (see drives)
Image options: --packet N  simulate packet writing with N blocks per packet   --strict  fail unaligned writes
               --sequential  simulate CD-R/DVD-R (append only)   --link N  skip N sectors after each write (CD-R link blocks)
               --align N  pad the last unit to N sectors on flush (DVD-R 16-sector ECC block)
--recover with info, ls, get, check, stat: when a disc won't open after an interrupted write, search back for the
               last intact file table (reads only, never writes)
""")

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i ... i + 1)
    return v
}

let overwrite = flag("--overwrite")
let strict = flag("--strict")
let recovering = flag("--recover")
let packet = Int(option("--packet") ?? "1") ?? 1
let sequential = flag("--sequential")
let linkBlocks = Int(option("--link") ?? "0") ?? 0
let alignBlocks = Int(option("--align") ?? "1") ?? 1
let erase = flag("--erase")
let confirmed = flag("--yes")
let sizeMB = Int(option("--size") ?? "700") ?? 700
guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()

func drive(_ t: String) throws -> DriveInfo {
    let drives = OpticalDrive.list()
    guard let n = Int(t.dropFirst(6)), n >= 1, n <= drives.count else { throw UDFError(L("没有这台光驱：\(t)", "No such drive: \(t)")) }
    return drives[n - 1]
}

func openTarget(_ t: String, write: Bool) throws -> UDFVolume {
    if t.hasPrefix("drive:") { return try open(OpticalDrive(drive(t), allowWrite: write)) }
    let dev = try ImageDevice(url: URL(fileURLWithPath: t), writable: write, simulatePacket: packet, strictPackets: strict,
                          sequential: sequential, linkBlocks: linkBlocks, appendAlignment: alignBlocks)
    return try open(dev)
}

/// Overwrites the line it wrote before, in a terminal only.
func showProgress(_ text: String) {
    if isatty(2) == 1 { FileHandle.standardError.write(Data("\r\(text) ".utf8)) }
}

func open(_ device: SectorDevice) throws -> UDFVolume {
    guard recovering || command == "repair" else {
        do { return try UDFVolume.open(device) } catch let e as MissingVATError {
            throw UDFError(e.localizedDescription + "\n" + L("可以加 --recover 往回查找之前的文件，或用 repair 命令修复。", "Add --recover to search back for the earlier files, or use the repair command."))
        }
    }
    var shown = -1
    return try UDFVolume.recover(device, progress: { done, total in
        let percent = Int(done * 100 / max(total, 1))
        guard percent != shown else { return }
        shown = percent
        showProgress(L("正在查找 \(percent)%", "Searching \(percent)%"))
    })
}

let dateFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()

/// "until 2026-12-22 17:21", for discs opened from an older file table.
func describe(_ i: UDFVolume.Interruption) -> String {
    let when = i.lastGoodWrite.map(dateFormat.string(from:)) ?? L("未知时间", "an unknown time")
    return L("上次写入没有完成；文件截至 \(when)，之后有 \(size(i.unfinishedBytes)) 没写完的数据", "The last write didn't finish; files are shown as of \(when), followed by \(size(i.unfinishedBytes)) of unfinished data")
}

func size(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

// Falling asleep in the middle of a long write would cut it off.
let keepingAwake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Working with a disc")

do {
    switch command {
    case "drives":
        let d = OpticalDrive.list()
        if d.isEmpty { print(L("没有找到光驱", "No optical drive found")) }
        for (i, x) in d.enumerated() { print("drive:\(i + 1)  \(x.displayName)  \(x.bsdName.isEmpty ? L("（无盘）", "(no disc)") : "/dev/" + x.bsdName)  [service 0x\(String(x.registryID, radix: 16)), drive 0x\(String(x.stableID, radix: 16))]") }

    case "info":
        guard args.count == 1 else { fail(usage) }
        let v = try openTarget(args[0], write: true)
        print(L("卷名：\(v.volumeName)", "Volume: \(v.volumeName)"))
        print(L("UDF 版本：\(v.revisionString)", "UDF revision: \(v.revisionString)"))
        print(L("布局：\(v.layoutDescription)", "Layout: \(v.layoutDescription)"))
        print(L("容量：\(size(v.totalBytes))，可用：\(size(v.freeBytes))", "Capacity: \(size(v.totalBytes)), available: \(size(v.freeBytes))"))
        if let d = v.device as? OpticalDrive {
            print(L("盘型：\(d.profileName)，每包 \(d.packetSectors) 扇区", "Disc: \(d.profileName), \(d.packetSectors) sectors per packet"))
            if let t = d.trackSummary { print(t) }
        }
        if let at = v.vatLocation { print(L("VAT 位置：扇区 \(at)", "VAT location: sector \(at)")) }
        if let r = v.readOnlyReason { print(L("写入：不可用（\(r)）", "Writing: not available (\(r))")) } else { print(L("写入：可用", "Writing: available")) }
        if let i = v.interruption { print(L("注意：\(describe(i))。可用 repair 命令修复", "Note: \(describe(i)). The repair command fixes this")) }
        for w in v.warnings { print(L("注意：\(w)", "Note: \(w)")) }

    case "ls":
        guard args.count >= 1 else { fail(usage) }
        let v = try openTarget(args[0], write: false)
        for e in try v.list(args.count > 1 ? args[1] : "/") {
            let when = e.modified.map(dateFormat.string(from:)) ?? "                "
            print("\(e.isDirectory ? "d" : "-") \(String(repeating: " ", count: max(0, 10 - String(e.size).count)))\(e.size)  \(when)  \(e.name)")
        }

    case "get":
        guard args.count == 3 else { fail(usage) }
        let v = try openTarget(args[0], write: false)
        try v.export(args[1], to: URL(fileURLWithPath: args[2]))

    case "put":
        guard args.count == 3 else { fail(usage) }
        let v = try openTarget(args[0], write: true)
        let src = URL(fileURLWithPath: args[1])
        // The item itself is called what the disc path says.
        var odd = try DiscImportPlanner.unusableNames(in: [src]).filter { $0.source != src }.map(\.source.lastPathComponent)
        let target = (args[2] as NSString).lastPathComponent
        if DiscName.problem(in: target) != nil { odd.insert(target, at: 0) }
        if !odd.isEmpty {
            FileHandle.standardError.write(Data((L("注意：\(odd.count) 个名字在 Windows 上不能用：", "Note: \(odd.count) names don't work on Windows: ") + odd.prefix(5).joined(separator: L("、", ", ")) + (odd.count > 5 ? " …" : "") + "\n").utf8))
        }
        try v.add(from: src, to: args[2], overwrite: overwrite)
        guard try v.verify(args[2], against: src) else { fail(L("校验失败：光盘上的内容和原文件不一致", "Verification failed: what's on the disc differs from the original file")) }
        print(L("已写入并校验：\(args[2])  剩余 \(size(v.freeBytes))", "Written and verified: \(args[2])  \(size(v.freeBytes)) left"))

    case "check":
        guard args.count == 1 else { fail(usage) }
        let r = try openTarget(args[0], write: false).check()
        print(L("\(r.files) 个文件，\(r.directories) 个文件夹", "\(r.files) files, \(r.directories) folders"))
        for n in r.notes { print(L("说明：\(n)", "Note: \(n)")) }
        for p in r.problems { print(L("问题：\(p)", "Problem: \(p)")) }
        print(r.isClean ? L("检查通过", "No problems found") : L("发现 \(r.problems.count) 个问题", "\(r.problems.count) problems found"))
        if !r.isClean { exit(2) }

    case "stat":
        guard args.count == 2 else { fail(usage) }
        print(try openTarget(args[0], write: false).debugDescription(of: args[1]), terminator: "")

    case "fix-vat":
        guard args.count == 1 else { fail(usage) }
        let v = try openTarget(args[0], write: true)
        try v.rewriteVAT()
        print(L("已在光盘末尾重新写入 VAT（扇区 \(v.vatLocation ?? 0)）", "VAT recorded again at the end of the disc (sector \(v.vatLocation ?? 0))"))

    case "repair":
        guard args.count == 1 else { fail(usage) }
        let v = try openTarget(args[0], write: true)
        guard v.isWriteOnce else { throw UDFError(L("这不是一次性写入盘，不需要这样修复", "This isn't a write-once disc; it doesn't need this repair")) }
        guard let i = v.interruption else { print(L("这张盘的上次写入是完整的，不需要修复", "The last write to this disc finished; nothing to repair")); break }
        print(describe(i))
        try v.repairInterruptedWrite()
        print(L("已修复：目录重新写在光盘末尾（扇区 \(v.vatLocation ?? 0)）。没写完的文件请重新添加", "Repaired: the file table was recorded again at the end of the disc (sector \(v.vatLocation ?? 0)). Add the unfinished files again"))

    case "format":
        guard args.count == 2 else { fail(usage) }
        let name = try DiscFormat.checkedName(args[1])
        let device: SectorDevice
        if args[0].hasPrefix("drive:") {
            device = try OpticalDrive(drive(args[0]), allowWrite: true)
            let blank = device.blankDisc()
            guard blank != nil || erase else { throw UDFError(L("这张盘不是空白的，没有动它。可擦写盘可以加 --erase，盘上的东西会全部丢失", "This disc isn't blank; it was left alone. A rewritable disc can be formatted with --erase, which destroys everything on it")) }
            if let blank {
                print(L("空白盘：\(blank.profile)，\(size(blank.capacity))", "Blank disc: \(blank.profile), \(size(blank.capacity))"))
                if !blank.isRewritable { print(L("这种盘只能写一次，格式化后不能还原成空白盘", "This kind of disc is write-once: after formatting it can't be made blank again")) }
                if blank.needsLongFormat { print(L("光驱要先处理整张盘，可能要十几分钟到一小时，中途不能停", "The drive has to go over the whole disc first. That can take from a few minutes up to an hour and can't be stopped")) }
            }
            guard confirmed else { fail(L("确定要格式化的话，请加上 --yes 再运行一次", "To go ahead, run this again with --yes")) }
        } else {
            device = try ImageDevice.blank(at: URL(fileURLWithPath: args[0]), sectors: UInt32(clamping: sizeMB * 512), packet: packet, strictPackets: strict,
                                           sequential: sequential, linkBlocks: linkBlocks, appendAlignment: alignBlocks)
        }
        var shown = -1
        try DiscFormat.format(device, name: name, erase: erase) { done in
            let percent = Int(done * 100)
            guard percent != shown else { return }
            shown = percent
            showProgress(L("光驱正在格式化 \(percent)%", "The drive is formatting \(percent)%"))
        }
        let v = try UDFVolume.open(device)
        print(L("已格式化：\(v.volumeName)，可用 \(size(v.freeBytes))", "Formatted: \(v.volumeName), \(size(v.freeBytes)) available"))
        print(L("布局：\(v.layoutDescription)", "Layout: \(v.layoutDescription)"))

    case "sector":   // troubleshooting: what a physical sector holds
        guard args.count == 2, let lba = UInt32(args[1]) else { fail(usage) }
        let v = try openTarget(args[0], write: false)
        let b = try v.device.readSectors(lba, count: 1)
        print(v.describeSector(b, at: lba))

    case "eject":
        guard args.count == 1, args[0].hasPrefix("drive:") else { fail(usage) }
        try OpticalDrive.eject(drive(args[0]))
        print(L("已推出", "Ejected"))

    case "mkdir":
        guard args.count == 2 else { fail(usage) }
        try openTarget(args[0], write: true).makeDirectory(args[1])

    case "rename":
        guard args.count == 3 else { fail(usage) }
        try openTarget(args[0], write: true).rename(args[1], to: args[2])

    case "rm":
        guard args.count == 2 else { fail(usage) }
        try openTarget(args[0], write: true).remove(args[1])

    default:
        fail(usage)
    }
} catch {
    fail(L("错误：\(error.localizedDescription)", "Error: \(error.localizedDescription)"))
}
