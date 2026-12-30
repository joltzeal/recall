import Foundation
import Darwin
import RecallContracts

/// Only the user-facing setup action writes a workspace configuration. The
/// callback can check it again when a client is still using cached hooks.
package actor ProjectHookFiles: ProjectHookConfiguring {
    private let binary: URL
    private let invalid = WorkspaceError.invalid(L10n.text("无法安全更新 hooks.json，请检查文件格式、符号链接和目录权限。"))
    private typealias Object = [String: Any]

    package init(binary: URL) { self.binary = binary }

    package func state(_ client: ProjectHookClient, at root: String, project: UUID) throws -> ProjectHookState {
        let folder = try directory(client, root: root, create: false)
        guard folder >= 0 else { return .absent }
        defer { close(folder) }
        guard let data = try readConfig(folder) else { return .absent }
        let original = try parse(data)
        let removed = try merging(original, client: client, project: project, enabled: false)
        if NSDictionary(dictionary: original).isEqual(to: removed) { return .absent }
        let updated = try merging(original, client: client, project: project, enabled: true)
        if NSDictionary(dictionary: original).isEqual(to: updated) { return .installed }
        if client == .codex {
            let legacy = try merging(original, client: client, project: project, enabled: true, legacy: true)
            if NSDictionary(dictionary: original).isEqual(to: legacy) { return .legacy }
        }
        return .outdated
    }

    package func set(_ client: ProjectHookClient, at root: String, project: UUID, enabled: Bool) throws {
        let folder = try directory(client, root: root, create: enabled)
        guard folder >= 0 else { return }
        defer { close(folder) }
        guard flock(folder, LOCK_EX | LOCK_NB) == 0 else { throw WorkspaceError.conflict }
        let previous = try readConfig(folder)
        let original = try previous.map(parse) ?? [:]
        let updated = try merging(original, client: client, project: project, enabled: enabled)
        guard !NSDictionary(dictionary: original).isEqual(to: updated) else { return }
        var data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        guard data.count <= 1_048_576 else { throw invalid }
        let temp = ".recall-" + UUID().uuidString
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw invalid }
        defer { unlinkat(folder, temp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard try readConfig(folder) == previous else { throw WorkspaceError.conflict }
        let flags = previous == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(folder, temp, folder, "hooks.json", flags) == 0 else { throw invalid }
    }

    private func directory(_ client: ProjectHookClient, root: String, create: Bool) throws -> Int32 {
        guard let path = ProjectLocation.canonical(root) else { throw invalid }
        let parent = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw invalid }
        defer { close(parent) }
        if create, mkdirat(parent, client.directory, 0o700) != 0, errno != EEXIST { throw invalid }
        let folder = openat(parent, client.directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if folder < 0, errno != ENOENT || create { throw invalid }
        return folder
    }

    private func readConfig(_ folder: Int32) throws -> Data? {
        let fd = openat(folder, "hooks.json", O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= 1_048_576 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try file.read(upToCount: 1_048_577), data.count == info.st_size else { throw invalid }
        return data
    }

    private func parse(_ data: Data) throws -> Object {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? Object else { throw invalid }
        return object
    }

    private func merging(_ original: Object, client: ProjectHookClient, project: UUID, enabled: Bool,
                         legacy: Bool = false) throws -> Object {
        var result = original
        let suffix = " --project-hook \(client.rawValue) \(project.uuidString)"
        let handler: Object = ["type": "command", "command": binary.quotedExecutable + suffix, "timeout": 15]
        let key = client == .codex ? "hooks" : "recall-" + project.uuidString
        guard var events = (original[key] ?? Object()) as? Object else { throw invalid }
        for event in client.events {
            guard var handlers = (events[event] ?? [Object]()) as? [Object] else { throw invalid }
            let grouped = client == .codex || event == "PostToolUse"
            let owned = handlers.indices.filter { index in
                let entry = handlers[index]
                let items = grouped ? entry["hooks"] as? [Object] : [entry]
                guard let items, items.count == 1, let command = items.first?["command"] as? String else { return false }
                return command.hasPrefix("'/") && command.hasSuffix("'" + suffix)
            }
            let install = enabled && !(legacy && event == "PermissionRequest")
            guard install || !owned.isEmpty else { continue }
            for index in owned.reversed() { handlers.remove(at: index) }
            if install {
                var entry: Object = grouped ? ["hooks": [handler]] : handler
                if event == "PostToolUse" { entry["matcher"] = client.editTools.joined(separator: "|") }
                handlers.insert(entry, at: owned.first ?? handlers.count)
            }
            events[event] = handlers.isEmpty ? nil : handlers
        }
        if original[key] != nil || enabled {
            result[key] = events.isEmpty && client == .antigravity ? nil : events
        }
        return result
    }
}
