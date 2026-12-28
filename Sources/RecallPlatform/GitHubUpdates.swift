import Foundation
import CryptoKit
import RecallContracts

package struct GitHubUpdates: UpdateServing {
    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    package let repository: String
    package let currentVersion: String

    package init?(bundle: Bundle) {
        self.init(repository: bundle.object(forInfoDictionaryKey: "RecallUpdateRepository") as? String,
                  version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    init?(repository: String?, version: String?) {
        guard let repository, repository.wholeMatch(of: /[a-zA-Z0-9-]+\/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*/) != nil,
              let version, Self.components(version) != nil else { return nil }
        self.repository = repository
        currentVersion = version
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }

    private static func filename(_ version: String) -> String {
        #if arch(arm64)
        "Recall-\(version)-macOS-arm64.dmg"
        #else
        "Recall-\(version)-macOS-x86_64.dmg"
        #endif
    }

    func parse(_ data: Data) throws -> AppUpdate? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = String(release.tag_name.dropFirst())
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
              let latest = Self.components(version), let installed = Self.components(currentVersion) else {
            throw WorkspaceError.unavailable
        }
        guard installed.lexicographicallyPrecedes(latest) else { return nil }
        guard let asset = release.assets.first(where: { $0.name == Self.filename(version) }),
              (1...512 * 1024 * 1024).contains(asset.size),
              let digest = asset.digest, digest.wholeMatch(of: /sha256:[a-f0-9]{64}/) != nil else {
            throw WorkspaceError.unavailable
        }
        return AppUpdate(version: version, filename: asset.name, digest: digest, size: asset.size)
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }

    package func check() async throws -> AppUpdate? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw WorkspaceError.unavailable
        }
        let client = session()
        defer { client.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await client.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else {
            throw WorkspaceError.unavailable
        }
        return try parse(data)
    }

    package func install(_ update: AppUpdate,
                         progress: @MainActor @Sendable (UpdateStage) throws -> Void,
                         relaunch: @MainActor @Sendable (URL) async throws -> Void) async throws {
        let installer = try AppInstallation(target: Bundle.main.bundleURL, source: self)
        let scratch = try PluginArchive.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let image = scratch.appending(path: "update.dmg")
        try await download(update, to: image)
        try Task.checkCancellation()
        try await progress(.verifying)
        try await installer.install(image: image, version: update.version, progress: progress, relaunch: relaunch)
    }

    private func download(_ update: AppUpdate, to destination: URL) async throws {
        // Derive the asset URL from the same repository used for the version check.
        guard let latest = Self.components(update.version), let current = Self.components(currentVersion),
              current.lexicographicallyPrecedes(latest), update.filename == Self.filename(update.version),
              let url = URL(string: "https://github.com/\(repository)/releases/download/v\(update.version)/\(update.filename)") else {
            throw WorkspaceError.unavailable
        }
        let client = session()
        defer { client.invalidateAndCancel() }
        let (file, response) = try await client.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              let host = response.url?.host, host == "github.com" || host.hasSuffix(".githubusercontent.com") else {
            throw WorkspaceError.unavailable
        }
        try Self.save(file, update: update, to: destination)
    }

    static func save(_ file: URL, update: AppUpdate, to destination: URL) throws {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count == update.size else { throw WorkspaceError.unavailable }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard update.digest == "sha256:" + digest else { throw WorkspaceError.unavailable }
        try Task.checkCancellation()
        try bytes.write(to: destination, options: .atomic)
    }
}
