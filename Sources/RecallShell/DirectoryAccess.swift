import AppKit
import RecallContracts

enum DirectoryAccess {
    static func resolve(_ path: String) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0) else {
            throw WorkspaceError.invalid(L10n.text("请选择本地文件夹。"))
        }
        let manager = FileManager.default
        var directory: ObjCBool = false
        guard manager.fileExists(atPath: expanded, isDirectory: &directory), directory.boolValue,
              manager.isReadableFile(atPath: expanded), manager.isExecutableFile(atPath: expanded) else {
            throw WorkspaceError.invalid(L10n.text("目录不可用。请检查磁盘连接和访问权限，或重新选择目录。"))
        }
        return expanded
    }

    @MainActor static func open(_ path: String) async throws {
        let directory = try await Task.detached(priority: .userInitiated) { try resolve(path) }.value
        try Task.checkCancellation()
        guard NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory) else {
            throw WorkspaceError.invalid(L10n.text("Finder 打开失败，请重试。"))
        }
    }
}

extension DirectoryAccess {
    @MainActor static func openProject(_ path: String, with target: ProjectApplication) async throws {
        let directory = try await Task.detached(priority: .userInitiated) { try resolve(path) }.value
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try Task.checkCancellation()
        if let application = applicationURL(target) {
            if target == .antigravityHome {
                _ = try await NSWorkspace.shared.openApplication(at: application, configuration: .init())
            } else if target == .antigravity {
                let item = try await Task.detached(priority: .userInitiated) {
                    try AntigravityProject.link(for: folder)
                }.value
                try Task.checkCancellation()
                try await open(item, with: application)
            } else {
                try await open(folder, with: application)
            }
            return
        }
        guard let binary = commandURL(target),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw WorkspaceError.invalid(L10n.text("未找到可用的%@，请选择其他应用。", "\(target.name)"))
        }
        // Terminal needs a file to open an interactive CLI. Its contents are generated
        // from fixed launch options and separately quoted paths, never project text.
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".command")
        let script = terminalScript(directory: directory, binary: binary, recall: Bundle.main.executableURL)
        guard FileManager.default.createFile(atPath: file.path, contents: Data(script.utf8),
                                              attributes: [.posixPermissions: 0o700]) else {
            throw WorkspaceError.invalid(L10n.text("无法准备终端窗口。"))
        }
        do { try await open(file, with: terminal) }
        catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    @MainActor private static func open(_ item: URL, with application: URL) async throws {
        do {
            _ = try await NSWorkspace.shared.open([item], withApplicationAt: application,
                                                  configuration: NSWorkspace.OpenConfiguration())
        } catch {
            throw WorkspaceError.invalid(L10n.text("应用未能打开项目，请检查目录和应用权限。"))
        }
    }

    @MainActor static func applicationURL(_ target: ProjectApplication) -> URL? {
        var candidates = [URL]()
        if let identifier = target.bundleID {
            candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).compactMap(\.bundleURL)
            if let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                candidates.append(registered)
            }
        }
        let roots = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
        return applicationURL(target, candidates: candidates, roots: roots)
    }

    static func applicationURL(_ target: ProjectApplication, candidates: [URL], roots: [URL]) -> URL? {
        let names: [String]
        switch target {
        case .selected(let url):
            guard url.isFileURL, url.pathExtension.lowercased() == "app", Bundle(url: url)?.executableURL != nil else { return nil }
            return url
        case .codexCLI, .agy: return nil
        case .codex: names = ["Codex", "ChatGPT"]
        case .antigravity, .antigravityHome: names = ["Antigravity"]
        case .dsh: names = ["DSH", "DSH Desktop", "DeepSeek Harness"]
        default: names = [target.name]
        }
        let installed = roots.flatMap { root in names.map { root.appending(path: $0 + ".app") } }
        return (candidates + installed).first { url in
            guard let bundle = Bundle(url: url), let binary = bundle.executableURL,
                  FileManager.default.isExecutableFile(atPath: binary.path) else { return false }
            return target.bundleID == nil || bundle.bundleIdentifier == target.bundleID
        }
    }

    private static func commandURL(_ target: ProjectApplication) -> URL? {
        guard let command = target.command else { return nil }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var roots = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }
        roots += [".local/bin", "Library/pnpm/bin", "Library/pnpm", ".volta/bin", ".bun/bin", ".npm-global/bin"]
            .map { home.appending(path: $0) }
        // A Finder-launched app does not inherit the interactive Node version.
        let versions = home.appending(path: ".nvm/versions/node")
        if let children = try? fm.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil) {
            roots += children.filter { $0.lastPathComponent.hasPrefix("v") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
                .map { $0.appending(path: "bin") }
        }
        return roots.map { $0.appending(path: command) }.first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func terminalScript(directory: String, binary: URL, recall: URL?) -> String {
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let parent = binary.deletingLastPathComponent().path
        let bin = recall.map { "export RECALL_BIN=" + quote($0.path) } ?? ""
        return """
            #!/bin/zsh -f
            /usr/bin/unlink "$0"
            export PATH=\(quote(parent)):/opt/homebrew/bin:/usr/local/bin:$PATH
            \(bin)
            builtin cd -- \(quote(directory)) || exit 1
            exec \(quote(binary.path))

            """
    }
}
