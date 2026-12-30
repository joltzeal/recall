import Foundation
import RecallContracts

enum RepositoryContent {
    static func description(_ value: String, path: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("Contribute to \(path) development by creating an account on GitHub") { return "" }
        if let suffix = text.range(of: " - GitHub - \(path):", options: .caseInsensitive) {
            text = String(text[..<suffix.lowerBound])
        }
        for suffix in [" - GitHub - \(path)", " - \(path)", " · GitHub"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
        }
        return text
    }

    // Ignore legacy fetched bodies on read. A subsequent save will reindex the record.
    static func adaptLegacySource(_ fields: inout Values) {
        guard let address = fields["sourceURL"], let url = URL(string: address),
              let path = CapturedLink.repository(url) else { return }
        fields["sourceText"] = nil
        if fields["meta.warning"]?.contains("README") == true { fields["meta.warning"] = nil }
        if fields["sourceBy"] == "网页" && fields["meta.repository"] == nil {
            fields["sourceTitle"] = path
            fields["meta.repository"] = path
            fields["sourceDescription"] = description(fields["sourceDescription"] ?? "", path: path)
        }
    }

    private struct Tree: Decodable {
        let tree: [File]
        let truncated: Bool?
        let sha: String?
    }

    private enum Role: Int {
        case entry, source, manifest, other
    }

    private struct File: Decodable {
        let path: String
        let type: String
        let mode: String
        let size: Int?
        let sha: String

        private static let excluded: Set<Substring> = [
            "vendor", "node_modules", "dist", "build", "third_party", "tests", "test",
            "fixtures", "examples", "docs", "generated"
        ]
        private static let manifests: Set<Substring> = [
            "package.swift", "package.json", "cargo.toml", "pyproject.toml", "go.mod", "pom.xml",
            "pubspec.yaml", "build.gradle.kts", "cmakelists.txt"
        ]
        private static let extensions: Set<Substring> = [
            "swift", "m", "mm", "go", "rs", "c", "cpp", "cc", "h", "hpp", "py",
            "js", "ts", "jsx", "tsx", "mjs", "vue", "java", "kt", "cs", "rb", "php", "dart", "lua", "ex",
            "scala", "zig", "sh", "r", "jl", "hs", "clj", "svelte", "html", "sql"
        ]

        var role: Role? {
            guard type == "blob", ["100644", "100755"].contains(mode), (1...262_144).contains(size ?? 0),
                  path.utf8.count <= 240, !path.contains(where: \.isNewline),
                  sha.count == 40, sha.allSatisfy(\.isHexDigit) else { return nil }
            let parts = path.lowercased().split(separator: "/")
            guard let name = parts.last, !parts.contains(where: { $0.hasPrefix(".") || Self.excluded.contains($0) }),
                  !name.contains(".min."), !name.hasPrefix("readme") else { return nil }
            if Self.manifests.contains(name) { return .manifest }
            guard let dot = name.lastIndex(of: "."), Self.extensions.contains(name[name.index(after: dot)...]) else { return nil }
            let stem = name[..<dot]
            guard !stem.hasSuffix("_test"), !stem.hasSuffix(".test"), !stem.hasSuffix(".spec") else { return nil }
            if ["main", "index", "lib", "app", "cli", "server", "__main__"].contains(stem) { return .entry }
            return parts.contains("src") || parts.contains("sources") ? .source : .other
        }

        func excerpt(api: URL, client: PublicReader, limit: Int) async -> String? {
            let url = api.appending(path: "blobs/" + sha)
            guard let blob = try? await client.request(url, "application/vnd.github.raw+json"),
                  blob.status == 200, !blob.data.contains(0),
                  let code = String(data: blob.data, encoding: .utf8) else { return nil }
            let lines = code.split(whereSeparator: \.isNewline).drop { line in
                let trimmed = line.drop(while: \.isWhitespace)
                return trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*")
            }
            guard let start = lines.first?.startIndex else { return nil }
            return path + "\n" + ContextManager.fit(String(code[start...]), bytes: limit)
        }
    }

    /// Resolve HEAD once. Descendants use the immutable object IDs from their parent.
    static func directory(repository: String, client: PublicReader, treeID: String = "HEAD",
                          path: String = "") async throws -> ContentResource {
        guard let api = URL(string: "https://api.github.com/repos/" + repository + "/git/") else {
            throw WorkspaceError.unavailable
        }
        let response = try await client.request(api.appending(path: "trees/" + treeID), "application/vnd.github+json")
        guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
        let tree = try JSONDecoder().decode(Tree.self, from: response.data)
        try Task.checkCancellation()
        let children = tree.tree.compactMap { entry -> ContentResource.Child? in
            guard entry.sha.count == 40, entry.sha.allSatisfy(\.isHexDigit),
                  !entry.path.contains(where: \.isNewline), !entry.path.contains("/") else { return nil }
            let name = path + entry.path
            if entry.type == "tree", entry.mode == "040000" {
                return ContentResource.Child(name + "/") {
                    try await directory(repository: repository, client: client, treeID: entry.sha, path: name + "/")
                }
            }
            guard entry.type == "blob", ["100644", "100755"].contains(entry.mode),
                  let size = entry.size, size <= 2_097_152 else { return nil }
            return ContentResource.Child(name) {
                let file = try await client.request(api.appending(path: "blobs/" + entry.sha), "application/vnd.github.raw+json")
                guard file.status == 200 else { throw WorkspaceError.webHTTP(file.status) }
                guard !file.data.contains(0), let text = String(data: file.data, encoding: .utf8) else {
                    throw WorkspaceError.invalid(L10n.text("网页没有可读取的文本。"))
                }
                return ContentResource(text: text)
            }
        }
        let partial = tree.truncated == true || children.count != tree.tree.count
        let title = "\(repository)/\(path) · tree \(tree.sha ?? treeID)" + (partial ? " (partial)" : "")
        return ContentResource(text: title, children: children)
    }

    static func codeContext(path: String, client: PublicReader) async throws -> String {
        guard let api = URL(string: "https://api.github.com/repos/" + path + "/git/"),
              let treeURL = URL(string: "trees/HEAD?recursive=1", relativeTo: api)?.absoluteURL else {
            throw WorkspaceError.unavailable
        }
        let response = try await client.request(treeURL, "application/vnd.github+json")
        guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
        let tree = try JSONDecoder().decode(Tree.self, from: response.data)
        let candidates = tree.tree.compactMap { file in file.role.map { (role: $0, file: file) } }
            .sorted { lhs, rhs in
                (lhs.role.rawValue, lhs.file.path.count, lhs.file.path) < (rhs.role.rawValue, rhs.file.path.count, rhs.file.path)
            }
        try Task.checkCancellation()
        guard !candidates.isEmpty else { return "" }
        var selected = Array(candidates.lazy.filter { $0.role != .manifest }.prefix(2))
        if let manifest = candidates.first(where: { $0.role == .manifest }) { selected.append(manifest) }
        let snippets = await withTaskGroup(of: (Int, String)?.self) { group in
            for (index, item) in selected.enumerated() {
                group.addTask {
                    let limit = item.role == .manifest ? 900 : 2000
                    guard let snippet = await item.file.excerpt(api: api, client: client, limit: limit) else { return nil }
                    return (index, snippet)
                }
            }
            var results = [(Int, String)]()
            for await item in group {
                if let item { results.append(item) }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        guard !snippets.isEmpty else { throw WorkspaceError.invalid(L10n.text("暂时无法读取仓库代码，请稍后重试。")) }
        let paths = candidates.prefix(20).map { $0.file.path }.joined(separator: "\n")
        return (["部分文件\n" + ContextManager.fit(paths, bytes: 750)] + snippets).joined(separator: "\n\n")
    }
}
