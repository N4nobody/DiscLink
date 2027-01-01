// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Names that work on Windows too. A disc can hold others and macOS doesn't mind them, but
/// Windows may show such a file under another name or fail to open it.
public enum DiscName {
    public enum Problem: Equatable, Sendable {
        case empty
        /// The characters that aren't allowed, each once.
        case characters(String)
        case controlCharacter
        /// A dot or a space at the end.
        case ending
        /// CON, LPT1 and so on, also with an extension.
        case reserved(String)
        case tooLong

        public var explanation: String {
            switch self {
            case .empty: return L("名字不能为空。", "The name can't be empty.")
            case .characters(let c):
                let list = c.map(String.init).joined(separator: " ")
                return L("Windows 的文件名里不能有这些符号：\(list)", "File names on Windows can't contain these characters: \(list)")
            case .controlCharacter: return L("名字里有换行之类看不见的字符，Windows 不接受。", "The name contains an invisible character, such as a line break, that Windows doesn't accept.")
            case .ending: return L("Windows 的文件名不能以句点或空格结尾。", "File names on Windows can't end with a period or a space.")
            case .reserved(let name): return L("“\(name)”是 Windows 留给设备用的名字，不能当文件名。", "Windows reserves “\(name)” for a device, so it can't be a file name.")
            case .tooLong: return L("名字太长，光盘存不下。", "The name is too long for the disc.")
            }
        }
    }

    /// A name takes up to 255 bytes: 254 Latin characters, or 127 once there is any other.
    static func fits(_ name: String) -> Bool { CS0.encode(name).count <= 255 }

    static let forbidden = "\\/:*?\"<>|"

    public static func problem(in name: String) -> Problem? {
        if name.isEmpty { return .empty }
        let scalars = name.unicodeScalars
        let found = forbidden.unicodeScalars.filter(scalars.contains)
        if !found.isEmpty { return .characters(String(String.UnicodeScalarView(found))) }
        if scalars.contains(where: { $0.value < 0x20 }) { return .controlCharacter }
        if endsBadly(name) { return .ending }
        if let device = device(in: name) { return .reserved(device) }
        return fits(name) ? nil : .tooLong
    }

    /// The closest name that works: `10:30 what?.txt` becomes `10-30 what_.txt`.
    public static func fixed(_ name: String, isDirectory: Bool = false) -> String {
        var scalars = String.UnicodeScalarView()
        for s in name.unicodeScalars where s.value >= 0x20 {
            switch s {
            case ":", "/", "\\", "|": scalars.append("-")
            case "\"": scalars.append("'")
            case "<": scalars.append("(")
            case ">": scalars.append(")")
            case "*", "?": scalars.append("_")
            default: scalars.append(s)
            }
        }
        var out = trimmed(String(scalars))
        if let device = device(in: out) { out = device + "_" + out.dropFirst(device.count) }
        if !fits(out) {
            let (stem, ending) = split(out, isDirectory: isDirectory)
            out = trimmed(joined(stem, "", ending))
        }
        return out.isEmpty ? "_" : out
    }

    /// Two names that Windows and macOS take for the same one.
    public static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// What the Finder keeps in folders for itself. Of no use on a disc, and Windows would show it.
    static func isFinderFile(_ name: String) -> Bool { name == ".DS_Store" || name == "Icon\r" }

    /// The name and its extension with the dot. A folder's dots are part of its name.
    public static func split(_ name: String, isDirectory: Bool) -> (stem: String, ending: String) {
        let ext = isDirectory ? "" : (name as NSString).pathExtension
        return ext.isEmpty ? (name, "") : ((name as NSString).deletingPathExtension, "." + ext)
    }

    /// Puts a name together, shortening the stem, and if need be the ending, until it fits.
    static func joined(_ stem: String, _ suffix: String, _ ending: String) -> String {
        var stem = stem, ending = ending
        while stem.count > 1 && !fits(stem + suffix + ending) { stem.removeLast() }
        while !ending.isEmpty && !fits(stem + suffix + ending) { ending.removeLast() }
        return fits(stem + suffix + ending) ? stem + suffix + ending : suffix + ending
    }

    private static func endsBadly(_ name: String) -> Bool { name.last == "." || name.last == " " }

    private static func trimmed(_ name: String) -> String {
        var name = name
        while endsBadly(name) { name.removeLast() }
        return name
    }

    /// Windows looks only at what is before the first dot, without the spaces at its end.
    private static func device(in name: String) -> String? {
        var base = String(name.prefix { $0 != "." })
        while base.last == " " { base.removeLast() }
        let upper = base.uppercased()
        if ["CON", "PRN", "AUX", "NUL"].contains(upper) { return base }
        let numbered = upper.count == 4 && (upper.hasPrefix("COM") || upper.hasPrefix("LPT")) && "123456789¹²³".contains(upper.last!)
        return numbered ? base : nil
    }
}

/// Something to be added whose name doesn't work on Windows.
public struct UnusableName: Identifiable, Sendable {
    public var id: URL { source }
    public let source: URL
    public let problem: DiscName.Problem
    public let suggestion: String
    /// As the Finder shows it: a slash there is a colon in the file system.
    public var name: String { source.lastPathComponent.replacingOccurrences(of: ":", with: "/") }
}

extension DiscImportPlanner {
    /// Looks through `sources`, folders with everything in them, for names that don't work on Windows.
    public static func unusableNames(in sources: [URL]) throws -> [UnusableName] {
        var found: [UnusableName] = []
        func look(_ url: URL, _ isDirectory: Bool) {
            let name = url.lastPathComponent
            guard !DiscName.isFinderFile(name), let problem = DiscName.problem(in: name) else { return }
            found.append(UnusableName(source: url, problem: problem, suggestion: DiscName.fixed(name, isDirectory: isDirectory)))
        }
        func isDirectory(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for source in sources {
            let folder = isDirectory(source)
            look(source, folder)
            guard folder else { continue }
            let all = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey])
            while let url = all?.nextObject() as? URL {
                try Task.checkCancellation()
                look(url, isDirectory(url))
            }
        }
        return found.sorted { $0.source.path.localizedStandardCompare($1.source.path) == .orderedAscending }
    }
}
