import Darwin
import Foundation
import RecallContracts

extension AssistantFiles {
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "log", "yaml", "yml", "xml", "srt", "vtt"
    ]

    private static func identity(_ fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw WorkspaceError.unavailable }
        return "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
    }

    package static func identity(_ folder: URL) throws -> String {
        let directory = try root("selected", selected: folder, references: [:])
        let fd = try openDirectory(directory)
        defer { close(fd) }
        return try identity(fd)
    }

    package static func authorizedRoot(_ run: BotRun) throws -> URL {
        guard let folder = run.localFolder, let grant = run.folderIdentity,
              run.executionMode != .chat, try identity(folder) == grant else {
            throw WorkspaceError.invalid(L10n.text("请选择本次操作的文件夹，确认该目录仍可访问。"))
        }
        return try root("selected", selected: folder, references: [:])
    }

    private static func source(_ ref: String?, root: URL, references: [String: BotFile]) throws -> BotFile {
        let file = try candidate(ref ?? "", in: references)
        guard file.url.path.hasPrefix(root.path + "/") else { throw WorkspaceError.conflict }
        return file
    }

    package static func commandInput(_ ref: String, run: BotRun, references: [String: BotFile]) throws -> FileHandle {
        guard run.sharesText else { throw WorkspaceError.invalid(L10n.text("需授权本轮使用文本片段。")) }
        let file = try source(ref, root: authorizedRoot(run), references: references)
        let handle = try readable(file, limit: 8_388_608)
        _ = try validatedText(handle, file: file, limit: 8_388_608)
        try handle.seek(toOffset: 0)
        return handle
    }

    private static func readable(_ file: BotFile, limit: Int) throws -> FileHandle {
        guard !file.folder, textExtensions.contains(file.url.pathExtension.lowercased()) else {
            throw WorkspaceError.invalid(L10n.text("请选择支持的纯文本文件。"))
        }
        let parent = try checkedParent(file)
        defer { close(parent) }
        let fd = openat(parent, file.url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceError.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              info.st_nlink == 1, info.st_uid == getuid() else {
            throw WorkspaceError.invalid(L10n.text("文件超出读取上限或访问受限。"))
        }
        return handle
    }

    private static func text(_ file: BotFile, limit: Int = 8_388_608) throws -> String {
        try validatedText(readable(file, limit: limit), file: file, limit: limit)
    }

    private static func validatedText(_ handle: FileHandle, file: BotFile, limit: Int) throws -> String {
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit, !bytes.contains(0), let value = String(data: bytes, encoding: .utf8) else {
            throw WorkspaceError.invalid(L10n.text("文件已变化或不是 UTF-8 纯文本。"))
        }
        close(try checkedParent(file))
        return value
    }

    package static func prepare(_ op: BotFileOperation, fields: Values, run: BotRun,
                                references: [String: BotFile], proposals: [BotTool]) async throws -> BotTool {
        try Task.checkCancellation()
        let base = try authorizedRoot(run)
        var tool = BotTool(.file(op, fields))
        let file = op.creates ? nil : try source(fields["ref"], root: base, references: references)
        if let file { tool.files = [file] }
        if op.writes {
            guard run.executionMode.allowsProposals else { throw WorkspaceError.conflict }
            tool.change = try proposal(op, fields: fields, base: base, file: file, run: run, proposals: proposals)
            return tool
        }
        guard let file, run.sharesText else { throw WorkspaceError.invalid(L10n.text("请授权本次向模型发送文本片段。")) }
        let value = try text(file)
        if op == .compare {
            let other = try source(fields["other"], root: base, references: references)
            let second = try text(other)
            tool.files = [file, other]
            if value.utf8.elementsEqual(second.utf8) {
                tool.receipt = "两个文本文件完全相同。"
            } else {
                let left = value.components(separatedBy: "\n")
                let right = second.components(separatedBy: "\n")
                let first = zip(left, right).prefix { $0.utf8.elementsEqual($1.utf8) }.count
                let a = left.dropFirst(first).first ?? "（结束）"
                let b = right.dropFirst(first).first ?? "（结束）"
                tool.receipt = "共 \(left.count) 和 \(right.count) 行，第 \(first + 1) 行开始不同。\n− \(a.prefix(900))\n+ \(b.prefix(900))"
            }
        } else {
            let query = op == .search ? fields["query"] : nil
            guard let start = Int(fields["start"] ?? "1"), start > 0,
                  let count = Int(fields["limit"] ?? "80"), (1...200).contains(count),
                  query?.isEmpty != true else { throw WorkspaceError.invalid(L10n.text("请检查起始行、行数和检索词。")) }
            var lines = [String]()
            var size = 0
            var number = 0
            value.enumerateLines { line, stop in
                number += 1
                if Task.isCancelled { stop = true; return }
                if number < start { return }
                if let query, !line.localizedStandardContains(query) { return }
                if size >= 9000 || lines.count == count {
                    lines.append("下一页 start=\(number)")
                    stop = true
                    return
                }
                let row = "\(number) " + line.prefix(1200) + (line.count > 1200 ? "…（行已截断）" : "")
                lines.append(row)
                size += row.utf8.count
            }
            try Task.checkCancellation()
            tool.receipt = lines.isEmpty ? "该范围没有匹配的文字。" : lines.joined(separator: "\n")
        }
        tool.state = .completed
        return tool
    }

    private static func proposal(_ op: BotFileOperation, fields: Values, base: URL, file: BotFile?,
                                 run: BotRun, proposals: [BotTool]) throws -> BotFileChange {
        let destination: URL
        var original: String?
        var updated: String?
        if op == .edit {
            guard run.sharesText, let file, let old = fields["old"], !old.isEmpty, let new = fields["new"],
                  !new.contains("\0"), !old.utf8.elementsEqual(new.utf8) else {
                throw WorkspaceError.invalid(L10n.text("授权正文后提供唯一原文和替换文字。"))
            }
            let current = try text(file, limit: 98_304)
            guard let range = current.range(of: old, options: .literal),
                  current.range(of: old, options: [.literal, .backwards]) == range else {
                throw WorkspaceError.invalid(L10n.text("原文缺失或出现多次。请读取文件并扩大定位片段。"))
            }
            destination = file.url
            original = current
            updated = current.replacingCharacters(in: range, with: new)
        } else {
            let path = fields["path"] ?? ""
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, path.utf8.count <= 800, parts.count <= 24,
                  !path.contains("\\"), !path.contains(":"),
                  path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                  parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else {
                throw WorkspaceError.invalid(L10n.text("目标须为所选目录内的可见相对路径。"))
            }
            destination = base.appending(path: path, directoryHint: .notDirectory)
            guard destination.path == base.path + "/" + path, writable(destination) else {
                throw WorkspaceError.invalid(L10n.text("目标位置超出授权范围。"))
            }
            if op == .write {
                guard let body = fields["content"], !body.contains("\0"), body.utf8.count <= 48_000,
                      textExtensions.contains(destination.pathExtension.lowercased()) else {
                    throw WorkspaceError.invalid(L10n.text("新建文件须为 48 KB 以内的纯文本。"))
                }
                updated = body
            }
            if let file {
                guard !(file.folder && op == .copy),
                      !destination.path.hasPrefix(file.url.path + "/") else {
                    throw WorkspaceError.invalid(L10n.text("仅可复制普通文件，目录不能移入自身。"))
                }
            }
            var info = stat()
            guard lstat(destination.path, &info) != 0, errno == ENOENT else {
                throw WorkspaceError.invalid(L10n.text("目标已存在或不可访问，请更换目标。"))
            }
        }
        guard !proposals.contains(where: { $0.state == .pending && $0.change?.target.path == destination.path }) else {
            throw WorkspaceError.invalid(L10n.text("相同目标已有提案。"))
        }
        let parent = destination.deletingLastPathComponent()
        let dependency = proposals.first {
            guard case .file(.directory, _) = $0.action else { return false }
            return $0.state == .pending && $0.change?.target.path == parent.path
        }
        let key = dependency == nil ? try identity(parent) : ""
        return BotFileChange(target: destination, parentIdentity: key, parentProposal: dependency?.id,
                             original: original, updated: updated)
    }

    /// Validate the persisted proposal again inside the confirmation transaction.
    package static func apply(_ item: BotTool, in run: BotRun) throws -> String? {
        let base = try authorizedRoot(run)
        guard run.executionMode.allowsProposals, let change = item.change, case .file(let op, _) = item.action,
              change.target.path.hasPrefix(base.path + "/"), writable(change.target) else {
            throw WorkspaceError.conflict
        }
        let parent = try openDirectory(change.target.deletingLastPathComponent())
        defer { close(parent) }
        let key = try identity(parent)
        if let dependency = change.parentProposal {
            guard run.toolCards.contains(where: {
                $0.id == dependency && $0.state == .completed && $0.directoryIdentity == key
            }) else { throw WorkspaceError.invalid(L10n.text("请先确认创建目标文件夹。")) }
        } else if key != change.parentIdentity { throw WorkspaceError.conflict }

        let name = change.target.lastPathComponent
        let file = item.files?.first
        let source = try file.map { try checkedParent($0) }
        defer { if let source { close(source) } }
        try Task.checkCancellation()
        switch op {
        case .directory:
            guard mkdirat(parent, name, 0o700) == 0 else { throw WorkspaceError.conflict }
            return try identity(change.target)
        case .move:
            guard let file, let source,
                  renameatx_np(source, file.url.lastPathComponent, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                throw WorkspaceError.invalid(L10n.text("无法移动，请检查目标是否存在以及是否在同一卷。"))
            }
        case .write, .edit, .copy:
            try install(change, file: file, source: source, parent: parent)
        default: throw WorkspaceError.conflict
        }
        return nil
    }

    private static func install(_ change: BotFileChange, file: BotFile?, source: Int32?, parent: Int32) throws {
        let name = change.target.lastPathComponent
        let temp = ".recall-" + UUID().uuidString
        let fd = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkspaceError.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var cleanup = true
        defer { if cleanup { unlinkat(parent, temp, 0) } }
        if let updated = change.updated {
            try handle.write(contentsOf: Data(updated.utf8))
        } else if let file, let source, !file.folder {
            let input = openat(source, file.url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard input >= 0 else { throw WorkspaceError.conflict }
            defer { close(input) }
            var info = stat()
            guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= 256 * 1024 * 1024, fcopyfile(input, fd, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                throw WorkspaceError.invalid(L10n.text("复制失败，单文件上限 256 MB。"))
            }
            close(try checkedParent(file))
        } else { throw WorkspaceError.conflict }
        try handle.synchronize()
        try Task.checkCancellation()
        if let original = change.original, let file {
            guard try text(file, limit: 98_304).utf8.elementsEqual(original.utf8) else { throw WorkspaceError.conflict }
            var before = stat()
            guard fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW) == 0,
                  fchmod(fd, before.st_mode & 0o777) == 0,
                  renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 else { throw WorkspaceError.conflict }
            // Verify the displaced entry before releasing it, including a last-moment replacement.
            var displaced = stat()
            guard fstatat(parent, temp, &displaced, AT_SYMLINK_NOFOLLOW) == 0,
                  displaced.st_ino == before.st_ino, displaced.st_size == before.st_size,
                  displaced.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  displaced.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
                cleanup = renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0
                throw WorkspaceError.conflict
            }
        } else if renameatx_np(parent, temp, parent, name, UInt32(RENAME_EXCL)) != 0 {
            throw WorkspaceError.invalid(L10n.text("目标已存在或无法写入。"))
        }
    }
}
