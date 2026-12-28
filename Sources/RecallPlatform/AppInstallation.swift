import Darwin
import Foundation
import Security
import RecallContracts

struct AppInstallation: Sendable {
    private let target: URL
    private let source: GitHubUpdates
    private let original: ino_t

    init(target: URL, source: GitHubUpdates) throws {
        let target = target.resolvingSymlinksInPath()
        guard target.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path),
              let original = Self.inode(target),
              Self.matches(target, version: source.currentVersion, repository: source.repository) else {
            throw UpdateError.location
        }
        self.target = target
        self.source = source
        self.original = original
    }

    private static func inode(_ url: URL) -> ino_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return info.st_ino
    }

    // Read the file directly. Bundle caches the metadata at the installed URL across a swap.
    private static func matches(_ app: URL, version: String, repository: String) -> Bool {
        let url = app.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return info["CFBundleIdentifier"] as? String == "local.recall.workspace"
            && info["CFBundleExecutable"] as? String == "Recall"
            && info["CFBundlePackageType"] as? String == "APPL"
            && info["CFBundleShortVersionString"] as? String == version
            && info["RecallUpdateRepository"] as? String == repository
    }

    private func validate(_ app: URL, version: String) throws {
        #if arch(arm64)
        let architecture = NSBundleExecutableArchitectureARM64
        #else
        let architecture = NSBundleExecutableArchitectureX86_64
        #endif
        guard Self.inode(app) != nil,
              let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey])
        else { throw UpdateError.invalidPackage }
        for case let item as URL in files {
            guard try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw UpdateError.invalidPackage
            }
        }
        guard Self.matches(app, version: version, repository: source.repository),
              FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/MacOS/Recall").path),
              Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: architecture)) == true
        else { throw UpdateError.invalidPackage }

        // Ad-hoc signatures have a per-build designated requirement. For an identity-signed
        // installation also require the replacement to satisfy the existing signing identity.
        var installed: SecStaticCode?
        var candidate: SecStaticCode?
        var signing: CFDictionary?
        guard SecStaticCodeCreateWithPath(target as CFURL, [], &installed) == errSecSuccess, let installed,
              SecCodeCopySigningInformation(installed, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
              let flags = (signing as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32,
              SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess, let candidate
        else { throw UpdateError.invalidPackage }
        var requirement: SecRequirement?
        if !SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) {
            guard SecCodeCopyDesignatedRequirement(installed, [], &requirement) == errSecSuccess,
                  requirement != nil else { throw UpdateError.invalidPackage }
        }
        let checks = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(candidate, checks, requirement) == errSecSuccess else {
            throw UpdateError.invalidPackage
        }
    }

    private static func diskImage(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.invalidPackage }
    }

    private func extract(_ image: URL, to staged: URL) throws {
        let mount = try PluginArchive.scratch()
        defer { _ = rmdir(mount.path) }
        try Self.diskImage(["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        defer {
            do { try Self.diskImage(["detach", mount.path]) }
            catch { try? Self.diskImage(["detach", "-force", mount.path]) }
        }
        let app = mount.appending(path: "Recall.app")
        guard Self.inode(app) != nil else { throw UpdateError.invalidPackage }
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: app, to: staged)
    }

    func install(image: URL, version: String,
                 progress: @MainActor @Sendable (UpdateStage) throws -> Void,
                 relaunch: @MainActor @Sendable (URL) async throws -> Void) async throws {
        let parent = target.deletingLastPathComponent()
        let stage = parent.appending(path: ".Recall-update-" + UUID().uuidString)
        guard mkdir(stage.path, 0o700) == 0 else { throw UpdateError.location }
        var cleanup = true
        defer { if cleanup { try? FileManager.default.removeItem(at: stage) } }
        let staged = stage.appending(path: "Recall.app")
        try extract(image, to: staged)
        try Task.checkCancellation()
        try validate(staged, version: version)
        let lock = open(target.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard lock >= 0 else { throw UpdateError.location }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0, Self.inode(target) == original,
              Self.matches(target, version: source.currentVersion, repository: source.repository),
              let replacement = Self.inode(staged) else { throw UpdateError.location }
        try Task.checkCancellation()
        try await progress(.restarting)
        guard renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateError.location }
        do {
            try await relaunch(target)
        } catch {
            // Never discard the previous installation if another process changed either path.
            guard Self.inode(target) == replacement, Self.inode(staged) == original,
                  renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                cleanup = false
                throw UpdateError.recovery
            }
            throw error
        }
    }
}
