import Foundation
import Darwin
import RecallContracts

/// The sandbox can request session operations, but never sees the cookie or a filesystem path.
struct PluginProfile: Codable, Sendable {
    let generation: UUID
    let server: String
    let account: String
    let name: String
    let value: String
    let expires: Date
    let cache: Data
    let revision: Int

    init?(server: String, account: String, session: URLSession, cache: Data, revision: Int) {
        guard let origin = URL(string: server),
              let cookies = session.configuration.httpCookieStorage?.cookies(for: origin),
              let token = cookies.first(where: {
                  Self.valid($0.name) && $0.isSecure && $0.isHTTPOnly && !$0.isSessionOnly
                  && $0.path == "/" && !$0.value.isEmpty && ($0.expiresDate ?? .distantPast) > Date()
              }), let expires = token.expiresDate else { return nil }
        generation = UUID()
        self.server = server
        self.account = account
        name = token.name
        value = token.value
        self.expires = expires
        self.cache = cache
        self.revision = revision
    }

    private static func valid(_ name: String) -> Bool {
        ["__Secure-better-auth.session_token", "better-auth.session_token"].contains(name)
    }

    func restore(into session: URLSession, server: String) -> Bool {
        guard self.server == server, expires > Date(), Self.valid(name), !account.isEmpty,
              let url = URL(string: server), let host = url.host,
              let storage = session.configuration.httpCookieStorage,
              let cookie = HTTPCookie(properties: [
                  .name: name, .value: value, .domain: host, .path: "/", .secure: "TRUE",
                  .expires: expires, HTTPCookiePropertyKey("HttpOnly"): "TRUE"
              ]) else { return false }
        storage.setCookie(cookie)
        return true
    }

    static func read(_ url: URL) throws -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw WorkspaceError.unavailable
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_size <= 1024 * 1024 else { throw WorkspaceError.invalid(L10n.text("插件私有数据权限或大小异常。")) }
        return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func write(_ url: URL) throws {
        let temp = url.deletingLastPathComponent().appending(path: UUID().uuidString)
        let data = try PropertyListEncoder().encode(self)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkspaceError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); try? FileManager.default.removeItem(at: temp) }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard rename(temp.path, url.path) == 0 else { throw WorkspaceError.unavailable }
    }
}
