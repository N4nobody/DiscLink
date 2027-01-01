// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

extension UDFVolume {
    /// Names supplied by disc metadata must remain a single local path component.
    public static func isSafeExportName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    private static func posixError() -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func invalidExportName(_ name: String) -> UDFError {
        UDFError(L("无法安全导出这个文件名：\(name)", "This file name cannot be exported safely: \(name)"))
    }

    /// Reads and stages a complete file or directory tree from the disc into `item`
    /// without touching the final destination.
    func stageExport(_ fe: FileEntry, into item: URL,
                     isCancelled: () -> Bool = { false },
                     progress: ((UInt64) -> Void)? = nil) throws {
        func checkCancellation() throws {
            try checkCancelled()
            if isCancelled() { throw UDFError(L("导出已取消，原光盘可能已关闭或更换", "Export cancelled; the original disc may have been closed or changed")) }
        }

        var activeDirectories = Set<LBAddr>()
        var totalDone: UInt64 = 0

        func copy(_ fe: FileEntry, to target: URL, depth: Int) throws {
            try checkCancellation()
            if fe.isDirectory {
                guard depth < 256, activeDirectories.insert(fe.addr).inserted else {
                    throw UDFError(L("目录结构循环或层级过深，无法导出", "The folder structure contains a cycle or is too deep to export"))
                }
                defer { activeDirectories.remove(fe.addr) }
                guard mkdir(target.path, 0o755) == 0 else { throw Self.posixError() }
                for fid in try readFIDs(fe) where !fid.isDeleted && !fid.isParent {
                    try checkCancellation()
                    let name = fid.name
                    guard Self.isSafeExportName(name) else { throw Self.invalidExportName(name) }
                    let child = try loadFileEntry(fid.icbAddr)
                    guard child.isDirectory == fid.isDirectory else {
                        throw UDFError(L("目录中的项目类型不一致：\(name)", "An item in the folder has an inconsistent type: \(name)"))
                    }
                    try copy(child, to: target.appendingPathComponent(name, isDirectory: child.isDirectory), depth: depth + 1)
                }
            } else {
                let descriptor = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
                guard descriptor >= 0 else { throw Self.posixError() }
                let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? handle.close() }
                try readData(fe) { bytes in
                    try checkCancellation()
                    try handle.write(contentsOf: Data(bytes))
                    totalDone += UInt64(bytes.count)
                    progress?(totalDone)
                }
                try handle.synchronize()
                try handle.close()
            }
            if let modified = fe.modified {
                try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
            }
        }

        try copy(fe, to: item, depth: 0)
    }

    /// Staging-backed export that atomically replaces an existing regular file (or merges
    /// into an existing folder) only after all disc sectors have been read cleanly.
    func exportAtomically(_ fe: FileEntry, to destination: URL, progress: ((UInt64) -> Void)? = nil) throws {
        guard destination.isFileURL, destination.path.hasPrefix("/") else {
            throw UDFError(L("导出位置不是本地路径", "The export destination is not a local path"))
        }
        let final = destination.standardizedFileURL
        guard Self.isSafeExportName(final.lastPathComponent) else {
            throw Self.invalidExportName(final.lastPathComponent)
        }
        var existing = stat()
        if lstat(final.path, &existing) == 0 {
            let mode = existing.st_mode & S_IFMT
            if mode == S_IFLNK {
                throw UDFError(L("目标位置是符号链接，拒绝覆盖：\(final.path)", "Refusing to overwrite a symbolic link: \(final.path)"))
            }
            if fe.isDirectory && mode != S_IFDIR {
                throw UDFError(L("目标位置已是文件，无法导出文件夹：\(final.path)", "Cannot export a folder over an existing file: \(final.path)"))
            }
            if !fe.isDirectory && mode == S_IFDIR {
                throw UDFError(L("目标位置已是文件夹，无法导出文件：\(final.path)", "Cannot export a file over an existing folder: \(final.path)"))
            }
        } else if errno != ENOENT {
            throw Self.posixError()
        }

        let parentDir = final.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let staging = parentDir.appendingPathComponent(".DiscLink-export-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw Self.posixError() }
        defer { try? FileManager.default.removeItem(at: staging) }
        let item = staging.appendingPathComponent("item", isDirectory: fe.isDirectory)
        try stageExport(fe, into: item, progress: progress)

        func publish(_ source: URL, to target: URL, isDirectory: Bool) throws {
            if !isDirectory {
                var current = stat()
                if lstat(target.path, &current) == 0 {
                    let mode = current.st_mode & S_IFMT
                    guard mode == S_IFREG else {
                        throw UDFError(L("目标位置类型变化，拒绝覆盖：\(target.path)", "The destination changed type and was not overwritten: \(target.path)"))
                    }
                } else if errno != ENOENT {
                    throw Self.posixError()
                }
                guard Darwin.rename(source.path, target.path) == 0 else { throw Self.posixError() }
                return
            }
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == EEXIST else { throw Self.posixError() }
            var current = stat()
            guard lstat(target.path, &current) == 0, (current.st_mode & S_IFMT) == S_IFDIR else {
                throw UDFError(L("目标位置不是文件夹，无法合并导出：\(target.path)", "The destination is not a folder: \(target.path)"))
            }
            let children = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])
            for child in children {
                let isDir = (try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                try publish(child, to: target.appendingPathComponent(child.lastPathComponent, isDirectory: isDir), isDirectory: isDir)
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
               let mtime = attrs[.modificationDate] as? Date {
                try? FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: target.path)
            }
        }

        try publish(item, to: final, isDirectory: fe.isDirectory)
    }

    /// Exports one captured entry without overwriting an existing destination. All
    /// work is staged beside the destination and published only after a complete copy.
    /// The caller must serialize access to this volume, as with the other read APIs.
    public func exportSafely(_ entry: UDFEntry, to destination: URL,
                             isCancelled: () -> Bool = { false },
                             progress: ((UInt64) -> Void)? = nil) throws {
        func checkCancellation() throws {
            try checkCancelled()
            if isCancelled() { throw UDFError(L("导出已取消，原光盘可能已关闭或更换", "Export cancelled; the original disc may have been closed or changed")) }
        }
        func collision() -> UDFError {
            UDFError(L("目标已存在，未覆盖：\(destination.lastPathComponent)", "The destination already exists and was not overwritten: \(destination.lastPathComponent)"))
        }

        try checkCancellation()
        let checkedPath = entry.path.hasPrefix("/") ? String(entry.path.dropFirst()) : entry.path
        let components = checkedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard Self.isSafeExportName(entry.name), components.allSatisfy(Self.isSafeExportName),
              components.last == entry.name else { throw Self.invalidExportName(entry.name) }
        guard destination.isFileURL, destination.path.hasPrefix("/") else {
            throw UDFError(L("导出位置不是本地文件夹", "The export destination is not a local folder"))
        }
        let final = destination.standardizedFileURL
        guard Self.isSafeExportName(final.lastPathComponent) else { throw Self.invalidExportName(final.lastPathComponent) }
        var existing = stat()
        if lstat(final.path, &existing) == 0 { throw collision() }
        guard errno == ENOENT else { throw Self.posixError() }

        let original = try resolve(entry.path).fe
        guard original.addr == entry.icb, original.isDirectory == entry.isDirectory else {
            throw UDFError(L("光盘上的项目已变化，请刷新后重新拖动", "The item on the disc has changed; refresh and drag it again"))
        }
        let staging = final.deletingLastPathComponent()
            .appendingPathComponent(".DiscLink-export-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw Self.posixError() }
        defer { try? FileManager.default.removeItem(at: staging) }
        let item = staging.appendingPathComponent("item", isDirectory: original.isDirectory)

        try stageExport(original, into: item, isCancelled: isCancelled, progress: progress)
        try checkCancellation()
        // RENAME_EXCL makes the no-overwrite guarantee atomic, including a destination
        // created by another application after the initial lstat check.
        guard renamex_np(item.path, final.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw collision() }
            throw Self.posixError()
        }
    }
}
