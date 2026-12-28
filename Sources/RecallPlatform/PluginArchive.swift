import Foundation
import CryptoKit
import RecallContracts

/// Only exact reviewed releases have a host capability adapter.
struct PluginArchive {
    private static let hostReleases: [String: HostPlugin] = [
        "b24c9d42aa2f8ac3ba2a7a931d945d07038967ed7f5f36c3d23973bb05e52af0": .credentials,
        "6ebef3833ae7679ba528696035ee63969f55ef18d327338c9da77ea2452b02f8": .sites
    ]
    private static let releases = [
        "b98e154106a20dd68f6b631f161895c0f0f99a81bb9e880e49a593f45a5a5acc": "0.12.0",
        "0f0b0a7c077482f284a79f0a435844514cd5a17189d1f8b81f033cca6ed35493": "0.11.0",
        "9e17ced239edb53783ee7801b3a6669b865bf561124c1a7e27c4b2b81223eb9d": "0.10.0",
        "c53d9fe1348075e38265c19eee5b3f0e8a17218e2338999231144988021b169a": "0.9.0",
        "19ad61ee0b865b45c6843a9254b076823108cbe8f076541b7688b64a146ae7b8": "0.8.0",
        "ba9e719c4ee2b2aa447702661cec68b6d19ade5159266afc645a5930dabe16be": "0.7.0",
        "a95407ca257b32ce9c5d5d766d87f02a43d15056d9f04bcbe228ddc5e0421ccc": "0.6.0"
    ]

    let package: PluginPackage
    let executable: Data?

    static func read(_ url: URL) throws -> PluginPackage {
        guard url.isFileURL, url.pathExtension.lowercased() == "recallplugin" else {
            throw WorkspaceError.invalid(L10n.text("请选择 .recallplugin 插件文件。"))
        }
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw WorkspaceError.invalid(L10n.text("请选择普通插件包文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 10 * 1024 * 1024 + 1) ?? Data()
        return try Self(data).package
    }

    init(_ data: Data) throws {
        guard data.count <= 10 * 1024 * 1024 else { throw WorkspaceError.invalid(L10n.text("插件文件超过 10 MiB。")) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let service = Self.hostReleases[digest] {
            let manifest = try PluginManifest(data: data)
            guard manifest.hostPlugin == service else { throw WorkspaceError.unavailable }
            package = PluginPackage(manifest: manifest, archive: data)
            executable = nil
            return
        }
        guard let version = Self.releases[digest] else {
            throw WorkspaceError.invalid(L10n.text("包指纹未通过验证。请选择已支持的原始发行包。"))
        }
        #if !arch(arm64)
        throw WorkspaceError.invalid(L10n.text("此版本需要 Apple 芯片。"))
        #else
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appending(path: "package.zip")
        try data.write(to: archive)
        // Read two known members into memory. Never use ZIP paths as filesystem destinations.
        let manifest = try PluginManifest(data: Self.run("/usr/bin/unzip", ["-p", archive.path, "recall.plugin.json"]))
        guard manifest.id == "dev.ameno.nexus-vault", manifest.version == version,
              manifest.major == 2, manifest.entry == "bin/nexus-vault" else { throw WorkspaceError.unavailable }
        let bytes = try Self.run("/usr/bin/unzip", ["-p", archive.path, manifest.entry])
        executable = bytes
        let binary = try Self.write(bytes, in: folder)
        _ = try Self.run("/usr/bin/codesign", ["--verify", "--strict", binary.path])
        package = PluginPackage(manifest: manifest, archive: data)
        #endif
    }

    static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func write(_ data: Data, in folder: URL) throws -> URL {
        let binary = folder.appending(path: "plugin")
        try data.write(to: binary, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: binary.path)
        return binary
    }

    private static func run(_ command: String, _ arguments: [String]) throws -> Data {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: command)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.environment = ["LANG": "en_US.UTF-8"]
        try task.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw WorkspaceError.invalid(L10n.text("插件包解压或签名验证失败。")) }
        return data
    }
}
