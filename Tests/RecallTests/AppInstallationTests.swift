import Foundation
import Testing
import RecallContracts
@testable import RecallPlatform

private func tool(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}

private func fixture(in folder: URL, version: String) throws -> URL {
    let app = folder.appending(path: "Recall.app")
    let macOS = app.appending(path: "Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    let info = [
        "CFBundleIdentifier": "local.recall.workspace", "CFBundleExecutable": "Recall",
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
        "CFBundleVersion": "1", "RecallUpdateRepository": "owner/recall"
    ]
    let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try plist.write(to: app.appending(path: "Contents/Info.plist"))
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appending(path: "Recall"))
    try tool("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    return app
}

@Test func updateInstallationChecksPackageAndRestoresOriginalOnLaunchFailure() async throws {
    let folder = try PluginArchive.scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try #require(GitHubUpdates(repository: "owner/recall", version: "1.0.0"))
    let target = try fixture(in: folder, version: source.currentVersion)
    let disk = folder.appending(path: "disk")
    let candidate = try fixture(in: disk, version: "1.0.1")
    let image = folder.appending(path: "Update.dmg")
    try tool("/usr/bin/hdiutil", ["create", "-volname", "RecallTest", "-srcfolder", disk.path, "-format", "UDZO", image.path])
    let installer = try AppInstallation(target: target, source: source)
    let original = try Data(contentsOf: target.appending(path: "Contents/Info.plist"))
    let updated = try Data(contentsOf: candidate.appending(path: "Contents/Info.plist"))
    try await #require(throws: UpdateError.invalidPackage) {
        try await installer.install(image: image, version: "1.0.2", progress: { _ in }) { _ in
            Issue.record("Mismatched version launched")
        }
    }
    try await #require(throws: CancellationError.self) {
        try await installer.install(image: image, version: "1.0.1", progress: { _ in throw CancellationError() }) { _ in
            Issue.record("Cancelled installation launched")
        }
    }
    try await #require(throws: UpdateError.restart) {
        try await installer.install(image: image, version: "1.0.1", progress: { _ in }) { url in
            #expect(try Data(contentsOf: url.appending(path: "Contents/Info.plist")) == updated)
            throw UpdateError.restart
        }
    }
    #expect(try Data(contentsOf: target.appending(path: "Contents/Info.plist")) == original)
    let damaged = folder.appending(path: "Damaged.dmg")
    try Data("damaged".utf8).write(to: candidate.appending(path: "Contents/_CodeSignature/CodeResources"))
    try tool("/usr/bin/hdiutil", ["create", "-volname", "RecallTest", "-srcfolder", disk.path, "-format", "UDZO", damaged.path])
    try await #require(throws: UpdateError.invalidPackage) {
        try await installer.install(image: damaged, version: "1.0.1", progress: { _ in }) { _ in
            Issue.record("Damaged signature accepted")
        }
    }
    #expect(try Data(contentsOf: target.appending(path: "Contents/Info.plist")) == original)
    try await installer.install(image: image, version: "1.0.1", progress: { _ in }) { url in
        #expect(url.path == target.path)
    }
    #expect(try Data(contentsOf: target.appending(path: "Contents/Info.plist")) == updated)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".Recall-update-") })
    #expect(throws: UpdateError.location) { try AppInstallation(target: target, source: source) }
}
