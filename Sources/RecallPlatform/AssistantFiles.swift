import CryptoKit
import Darwin
import Foundation
import RecallContracts

package struct AssistantFiles: Sendable {
    private let moveToTrash: @Sendable (URL) throws -> Void

    package init(moveToTrash: @escaping @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) {
        self.moveToTrash = moveToTrash
    }

    private static let scopes = [
        "caches": "Library/Caches", "logs": "Library/Logs", "downloads": "Downloads",
        "documents": "Documents", "desktop": "Desktop", "movies": "Movies",
        "pictures": "Pictures", "music": "Music", "applications": "/Applications", "system": "/System/Library"
    ]
    package static var locations: String { scopes.keys.sorted().joined(separator: ", ") }

    static func root(_ scope: String, selected: URL?, references: [String: BotFile]) throws -> URL {
        if let selected, selected.isFileURL {
            // Foundation can shorten the system's /private/var and /private/tmp aliases.
            // Expand only those aliases before enforcing O_NOFOLLOW_ANY.
            let path = selected.standardizedFileURL.path
            let alias = path == "/var" || path == "/tmp" || path.hasPrefix("/var/") || path.hasPrefix("/tmp/")
            let base = URL(fileURLWithPath: alias ? "/private" + path : path, isDirectory: true)
            if scope == "selected" { return base }
            guard let file = references[scope], file.folder, fresh(file),
                  file.url.path.hasPrefix(base.path + "/") else {
                throw WorkspaceError.invalid(L10n.text("请使用 selected 或选择范围内的目录编号。"))
            }
            return file.url
        }
        if let path = scopes[scope] {
            return path.hasPrefix("/") ? URL(fileURLWithPath: path)
                : FileManager.default.homeDirectoryForCurrentUser.appending(path: path)
        }
        if let file = references[scope], file.folder, fresh(file) { return file.url }
        throw WorkspaceError.invalid(L10n.text("目录编号已失效或范围不可用。请从可用位置重新列出目录。"))
    }

    private static func fresh(_ file: BotFile) -> Bool {
        (0...1800).contains(Date().timeIntervalSince(file.observed))
    }

    static func writable(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path + "/"
        let path = url.path
        if path.hasPrefix(home) {
            let relative = path.dropFirst(home.count)
            if relative.hasPrefix("Library/") {
                return relative.hasPrefix("Library/Caches/") || relative.hasPrefix("Library/Logs/")
            }
            return !relative.hasPrefix(".") && relative.contains("/")
        }
        return path.hasPrefix("/Volumes/") || path.hasPrefix("/private/var/folders/") || path.hasPrefix("/private/tmp/")
    }

    package static func inspect(scope: String, selected: URL?, references: [String: BotFile],
                                order: String, recursive: Bool, offset: Int, match: String? = nil) async throws -> (String, [BotFile]) {
        let url = try root(scope, selected: selected, references: references)
        let directory = try openDirectory(url)
        defer { close(directory) }
        var budget = Budget()
        var info = stat()
        guard fstat(directory, &info) == 0 else { throw WorkspaceError.unavailable }
        let names = try budget.names(directory)
        var files = [BotFile]()
        var partial = false
        for name in names {
            try Task.checkCancellation()
            if budget.exhausted { partial = true; break }
            if let match, !match.isEmpty, !name.localizedStandardContains(match) { continue }
            let target = url.appending(path: name, directoryHint: .notDirectory)
            if let file = try snapshot(target, parent: directory, device: info.st_dev,
                                       recursive: recursive, budget: &budget) {
                files.append(file)
            } else { partial = true }
        }
        try Task.checkCancellation()
        files.sort { lhs, rhs in
            switch order {
            case "oldest": return lhs.modified < rhs.modified
            case "newest": return lhs.modified > rhs.modified
            default: return lhs.bytes > rhs.bytes
            }
        }
        let page = Array(files.dropFirst(offset).prefix(16))
        let total = files.reduce(Int64(0)) { $0 + $1.bytes }
        var receipt = "统计 \(files.count) 项 · \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        if partial || files.contains(where: { !$0.complete }) { receipt += " · 部分统计，含未展开、跳过或无法访问的项目" }
        if offset + page.count < files.count { receipt += " · 下一页 offset=\(offset + page.count)" }
        return (receipt, page)
    }

    static func openDirectory(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceError.invalid(L10n.text("无法访问目录，可能缺少权限、路径已变化或含符号链接。")) }
        return fd
    }

    private struct Budget {
        let deadline = ContinuousClock.now + .seconds(7)
        var remaining = 100_000
        var exhausted: Bool { remaining <= 0 || ContinuousClock.now >= deadline }

        mutating func names(_ fd: Int32) throws -> [String] {
            let copy = dup(fd)
            guard copy >= 0 else { throw WorkspaceError.unavailable }
            guard let stream = fdopendir(copy) else { close(copy); throw WorkspaceError.unavailable }
            defer { closedir(stream) }
            var names = [String]()
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw WorkspaceError.unavailable }
                    return names.sorted()
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
                }
                guard let name, names.count < 50_000, .now < deadline else {
                    throw WorkspaceError.invalid(L10n.text("目录过大或包含无法识别的条目，请缩小范围。"))
                }
                if name != "." && name != ".." { names.append(name) }
            }
        }
    }

    private struct Measurement {
        var bytes: Int64 = 0
        var complete = true
        var owned = true
        var digest = SHA256()
        var latest = Date.distantPast
        var types = [String: Int]()

        mutating func visit(_ name: String, parent: Int32, device: dev_t, depth: Int,
                            budget: inout Budget) throws -> Bool? {
            try Task.checkCancellation()
            var info = stat()
            guard !budget.exhausted, fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == device else { return nil }
            let folder = info.st_mode & S_IFMT == S_IFDIR
            guard folder || info.st_mode & S_IFMT == S_IFREG else { return nil }
            budget.remaining -= 1
            owned = owned && info.st_uid == getuid() && (folder || info.st_nlink == 1)
            bytes += info.st_blocks * 512
            latest = max(latest, Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
            let stamp = "\(name.utf8.count):\(name):\(info.st_dev):\(info.st_ino):\(info.st_size):"
                + "\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec):\(info.st_mode)\0"
            digest.update(data: Data(stamp.utf8))
            guard folder else {
                let kind = AssistantFiles.category((name as NSString).pathExtension)
                types[kind, default: 0] += 1
                return false
            }
            guard depth > 0 else { complete = false; return true }
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { complete = false; return true }
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == device,
                  let children = try? budget.names(fd) else {
                complete = false
                return true
            }
            for child in children {
                if budget.exhausted { complete = false; break }
                if try visit(child, parent: fd, device: device, depth: depth - 1, budget: &budget) == nil {
                    complete = false
                }
            }
            digest.update(data: Data([0]))
            return true
        }
    }

    private static func snapshot(_ url: URL, parent: Int32, device: dev_t,
                                 recursive: Bool, budget: inout Budget) throws -> BotFile? {
        var measurement = Measurement()
        guard let folder = try measurement.visit(url.lastPathComponent, parent: parent, device: device,
                                                 depth: recursive ? 48 : 0, budget: &budget) else { return nil }
        let eligible = measurement.owned && measurement.complete && writable(url)
        let stamp = eligible ? Data(measurement.digest.finalize()).base64EncodedString() : nil
        let contents = measurement.types.sorted { $0.value > $1.value }.prefix(3)
            .map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        let kind = folder ? (contents.isEmpty ? "目录" : "目录（\(contents)）") : category(url.pathExtension)
        return BotFile(url: url, kind: kind, bytes: measurement.bytes,
                       modified: measurement.latest, folder: folder, complete: measurement.complete, stamp: stamp)
    }

    private static func category(_ ext: String) -> String {
        switch ext.lowercased() {
        case "dmg", "pkg", "iso": "安装介质"
        case "zip", "gz", "tgz", "tar", "rar", "7z": "压缩包"
        case "log", "ips", "crash": "日志"
        case "tmp", "temp", "cache": "临时文件"
        case "mp4", "mov", "mkv", "mp3", "wav": "影音"
        case "png", "jpg", "jpeg", "heic", "gif": "图片"
        case "pdf", "txt", "docx", "pages", "md": "文档"
        default: "文件"
        }
    }

    package static func candidate(_ ref: String, in references: [String: BotFile]) throws -> BotFile {
        guard let file = references[ref], file.stamp != nil, fresh(file) else {
            throw WorkspaceError.invalid(L10n.text("该项目只读、未完整统计或编号已过期。请重新递归统计，勿猜测编号。"))
        }
        return file
    }

    static func checkedParent(_ file: BotFile) throws -> Int32 {
        let parent = try Self.openDirectory(file.url.deletingLastPathComponent())
        var validated = false
        defer { if !validated { close(parent) } }
        var info = stat()
        var budget = Budget()
        guard Self.fresh(file), let stamp = file.stamp, fstat(parent, &info) == 0,
              let current = try Self.snapshot(file.url, parent: parent, device: info.st_dev,
                                         recursive: true, budget: &budget),
              current.stamp == stamp, current.bytes == file.bytes else {
            throw WorkspaceError.invalid(L10n.text("项目已变化、已移动或超过 30 分钟，请重新检查。"))
        }
        try Task.checkCancellation()
        validated = true
        return parent
    }

    package func trash(_ file: BotFile) throws {
        let parent = try Self.checkedParent(file)
        defer { close(parent) }
        do { try moveToTrash(file.url) }
        catch { throw WorkspaceError.invalid(L10n.text("未能移入废纸篓，请检查目录权限和文件使用状态。")) }
    }
}
