// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Blank discs: what they are, and having the drive format rewritable ones (MMC-5, 6.5 and 6.24).
extension OpticalDrive {
    private struct FormatCommand {
        var type: UInt8
        /// Meaning depends on the type.
        var parameter: UInt32 = 0
        /// The drive says it's done as soon as the disc can be used, and goes on by itself.
        var continuesInBackground = false
    }

    public var managesDefects: Bool { mediaProfile == 0x12 || mediaProfile == 0x43 }

    public func blankDisc() -> BlankDisc? {
        switch mediaProfile {
        case 0x09, 0x11, 0x15, 0x1B, 0x2B:   // CD-R, DVD-R, DVD+R, also with two layers
            guard isBlank else { return nil }
            return BlankDisc(profile: profileName, capacity: UInt64(blankSectors) * 2048, isRewritable: false, needsLongFormat: false)
        case let p where Self.rewritableProfiles.contains(p):
            guard isBlank || looksEmpty(readRecorded) else { return nil }
            return BlankDisc(profile: [0x13, 0x14].contains(mediaProfile) ? "DVD-RW" : profileName, capacity: UInt64(isBlank ? blankSectors : sectorCount) * 2048,
                             isRewritable: true, needsLongFormat: formatCommand != nil)
        default: return nil
        }
    }

    /// nil where nothing was ever recorded.
    private func readRecorded(_ s: UInt32) throws -> [UInt8]? {
        do { return try execPatiently([0x28, 0, UInt8(s >> 24), UInt8(s >> 16 & 0xFF), UInt8(s >> 8 & 0xFF), UInt8(s & 0xFF), 0, 0, 1, 0], in: 2048) }
        catch let e as Sense where e.key == 8 { return nil }    // BLANK CHECK
    }

    public func prepareForFormatting(progress: (Double) -> Void) throws {
        guard appendingAllowed else { throw UDFError(L("以只读方式打开", "Opened read-only")) }
        guard Self.rewritableProfiles.contains(mediaProfile) else {
            guard blankDisc() != nil else { throw UDFError(L("这种盘（\(profileName)）不能在这里格式化", "This kind of disc (\(profileName)) can't be formatted here")) }
            return try startWriteOnce()
        }
        if let command = formatCommand {
            if mediaProfile == 0x0A { try usePacketsOnCD() }
            try format(with: command, progress: progress)
            try probe(allowWrite: true)       // DVD-RW now counts as another kind of disc, and there is a capacity
        }
        if let r = readOnlyReason { throw UDFError(r) }
    }

    /// What the drive has to do before every sector can be written; nil if they all can already.
    private var formatCommand: FormatCommand? {
        switch mediaProfile {
        case 0x0A:
            // Already in the packets UDF needs, over the whole disc?
            if !isBlank, packetSectors == 32, packetBase == 0 { return nil }
            return FormatCommand(type: 0x10, parameter: 32)
        case 0x14: return FormatCommand(type: 0x00, parameter: 2048)
        case 0x13: return discStatus == 1 ? FormatCommand(type: 0x00, parameter: 2048) : nil   // 1: only quick-formatted
        case 0x1A, 0x2A: return isBlank || backgroundFormat != 3 ? FormatCommand(type: 0x26, continuesInBackground: true) : nil
        case 0x12, 0x43: return isBlank ? FormatCommand(type: 0x00, parameter: 2048) : nil
        default: return nil
        }
    }

    /// READ FORMAT CAPACITIES: the current or possible size of the medium, then the formats the drive offers for it.
    func formatCapacities() -> [(blocks: UInt32, type: UInt8, parameter: UInt32)] {
        guard let d = try? execRetrying([0x23, 0, 0, 0, 0, 0, 0, 0, 252, 0], in: 252) else { return [] }
        return stride(from: 4, to: min(4 + Int(d[3]), d.count - 7), by: 8).enumerated().map { i, o in
            (d.be32(o), i == 0 ? d[o + 4] & 0x03 : d[o + 4] >> 2, d.be32(o + 4) & 0xFF_FFFF)
        }
    }

    /// FORMAT UNIT, then waits until the drive has finished with the whole disc.
    private func format(with command: FormatCommand, progress: (Double) -> Void) throws {
        guard let size = formatCapacities().dropFirst().first(where: { $0.type == command.type }) else {
            throw UDFError(L("这台光驱不能格式化这种盘（\(profileName)）", "This drive can't format this kind of disc (\(profileName))"))
        }
        // Header: return at once (Immed) instead of when it's done. Then the one format wanted.
        let n = size.blocks, p = command.parameter
        let list: [UInt8] = [0, 0x02, 0, 8,
                             UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF),
                             command.type << 2, UInt8(p >> 16 & 0xFF), UInt8(p >> 8 & 0xFF), UInt8(p & 0xFF)]
        progress(0)
        _ = try execRetrying([0x04, 0x11, 0, 0, 0, 0], out: list, timeout: 300_000)
        let started = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - started < 4 * 3600 {
            if pollInterval > 0 { Thread.sleep(forTimeInterval: pollInterval) }
            let sense = try exec([0x03, 0, 0, 0, 18, 0], in: 18)           // REQUEST SENSE
            if sense[15] & 0x80 != 0 { progress(Double(sense.be16(16)) / 65536) }
            let key = sense[2] & 0x0F
            if key == 3 || key == 4 { throw UDFError(Self.describe(Sense(key: key, asc: sense[12], ascq: sense[13]))) }
            do {
                try exec([0x00, 0, 0, 0, 0, 0])                            // TEST UNIT READY
                guard command.continuesInBackground else { progress(1); return }
                switch try exec([0x51, 0, 0, 0, 0, 0, 0, 0, 34, 0], in: 34)[7] & 0x03 {
                case 2: break
                case 3: progress(1); return
                default: throw UDFError(L("光驱没有完成格式化就停下了", "The drive stopped before it had finished formatting"))
                }
            } catch let s as Sense {
                // Not ready while formatting; a changed medium is announced once.
                guard (s.key == 2 && s.asc == 0x04) || s.key == 6 else { throw UDFError(Self.describe(s)) }
            }
        }
        throw UDFError(L("光驱格式化用时太久，没有等到它完成", "The drive is taking too long to format the disc"))
    }
}
