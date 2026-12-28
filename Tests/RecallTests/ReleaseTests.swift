import Foundation
import Testing
import RecallContracts
@testable import RecallPlatform

@Test func languageSelectionPreservesDataAndSubstitutesOnlyOnce() {
    #expect(AppLanguage.resolve(nil, preferred: ["fr", "zh-Hans-CN"]) == .chinese)
    #expect(AppLanguage.resolve("en", preferred: ["zh"]) == .english)
    #expect(AppLanguage.resolve("zh-Hans", preferred: ["en"]) == .chinese)
    #expect(AppLanguage.resolve("missing", preferred: ["fr"]) == .english)
    #expect(L10n.text("保存", language: .english) == "Save")
    #expect(L10n.text("保存", language: .chinese) == "保存")
    #expect(L10n.text("已选 %@ / %@", "100% @ %@", "2", language: .english) == "Selected 100% @ %@ / 2")
    #expect(L10n.text("未登记的键", language: .english) == "未登记的键")
    #expect(L10n.text(Stage.active.rawValue, language: .english) == "In progress")
    #expect(Stage.active.rawValue == "进行中")
}

@Test func languageChangesKeepCredentialFieldIdentity() throws {
    var item = Credential(kind: .login)
    let usernameField = item.fields.first(where: \.isUsername)
    let user = try #require(usernameField)
    #expect(user.name == "用户名")
    #expect(user.displayName == (AppLanguage.current == .english ? "Username" : "用户名"))
    #expect(item.matches("用户名", projectNames: [:]))
    #expect(item.matches("Login", projectNames: [:]))
    item.fields.append(CredentialField("客户编号", .text))
    #expect(item.fields.last?.displayName == "客户编号")
    let restored = try JSONDecoder().decode(Credential.self, from: JSONEncoder().encode(item))
    let restoredUser = restored.fields.first(where: \.isUsername)
    #expect(restoredUser?.id == user.id)
}

private let sampleDigest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

private func release(_ tag: String, prerelease: Bool = false, draft: Bool = false,
                     digest: String = sampleDigest, suffix: String = "dmg") -> Data {
    #if arch(arm64)
    let arch = "arm64"
    #else
    let arch = "x86_64"
    #endif
    return Data("""
        {"tag_name":"\(tag)","draft":\(draft),"prerelease":\(prerelease),"assets":[
          {"name":"unrelated","size":10},
          {"name":"Recall-\(tag.dropFirst())-macOS-\(arch).\(suffix)","size":3,"digest":"\(digest)"}
        ]}
        """.utf8)
}

@Test func releaseSelectionChecksVersionsAndAssets() throws {
    #expect(GitHubUpdates(repository: nil, version: "0.9.2") == nil)
    #expect(GitHubUpdates(repository: "owner/recall", version: "0.9") == nil)
    for name in ["", "../repo", "owner/../repo", "owner/repo?token", "https://example.org"] {
        #expect(GitHubUpdates(repository: name, version: "1.2.3") == nil)
    }
    let service = try #require(GitHubUpdates(repository: "owner/recall", version: "0.9.2"))
    #expect(try service.parse(release("v0.9.2")) == nil)
    #expect(try service.parse(release("v0.8.99")) == nil)
    #expect(try service.parse(release("v0.10.0"))?.version == "0.10.0")
    for invalid in [release("v1.0.0", prerelease: true), release("v1.0.0", draft: true),
                    release("1.2.3"), release("v1.2"), release("v1.2.3-rc"), release("v01.2.3"),
                    release("v1.0.0", digest: "sha256:123"), release("v1.0.0", suffix: "zip"),
                    release("v1.0.0", digest: "sha256:" + String(repeating: "g", count: 64))] {
        #expect(throws: WorkspaceError.self) { try service.parse(invalid) }
    }
}

@Test func failedUpdateVerificationPreservesDestination() throws {
    let service = try #require(GitHubUpdates(repository: "owner/recall", version: "1.0.0"))
    let update = try #require(try service.parse(release("v1.0.1")))
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "download")
    let destination = folder.appending(path: update.filename)
    try Data("original".utf8).write(to: destination)
    for invalid in ["a", "bad"] {
        try Data(invalid.utf8).write(to: file)
        #expect(throws: WorkspaceError.self) { try GitHubUpdates.save(file, update: update, to: destination) }
        #expect(try Data(contentsOf: destination) == Data("original".utf8))
    }
    try Data("abc".utf8).write(to: file)
    try GitHubUpdates.save(file, update: update, to: destination)
    #expect(try Data(contentsOf: destination) == Data("abc".utf8))
}
