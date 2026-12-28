import AppKit
import Foundation
import GRDB
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallPlatform
import CryptoKit
@testable import RecallDesignSystem
@testable import RecallShell

private let vaultPIN = "031897"

private struct TestBiometrics: VaultBiometrics {
    let key: SymmetricKey
    var canceled = false
    var available = true

    func protect(_ secret: SymmetricKey, header: Data) throws -> Data {
        if canceled { throw CancellationError() }
        return try secret.withUnsafeBytes { bytes in
            try #require(AES.GCM.seal(Data(bytes), using: key, authenticating: header).combined)
        }
    }

    func recover(_ data: Data, header: Data) throws -> SymmetricKey {
        if canceled { throw CancellationError() }
        let box = try AES.GCM.SealedBox(combined: data)
        return try SymmetricKey(data: AES.GCM.open(box, using: key, authenticating: header))
    }
}

@Test func vaultPINAndBiometricAccessChanges() async throws {
    for value in ["123", "abcdef", "001 23", "123456789", "１２３４"] { #expect(!VaultPIN.valid(value)) }
    let key = SymmetricKey(size: .bits256)
    let storage = try Storage(file: nil, migrations: [])
    let vault = LocalVault(storage: storage, biometrics: TestBiometrics(key: key))
    let canceled = LocalVault(storage: storage, biometrics: TestBiometrics(key: key, canceled: true))
    let created = try await vault.create(pin: "0012", backup: nil)
    let item = sampleCredential([])
    let saved = try await created.writer.save([item], revision: created.revision)
    #expect(try await !vault.touchIDEnabled())
    let enrolled = try await saved.writer.configure(pin: nil, touchID: true, revision: saved.revision)
    #expect(try await vault.touchIDEnabled())
    let before = try await enrolled.writer.backup(revision: enrolled.revision)
    await #expect(throws: WorkspaceError.self) { try await canceled.unlockWithTouchID() }
    let fallback = try await canceled.unlock(pin: "0012")
    await #expect(throws: WorkspaceError.self) {
        try await fallback.writer.configure(pin: "2222", touchID: true, revision: fallback.revision)
    }
    let byTouch = try await vault.unlockWithTouchID()
    #expect(byTouch.items.first?.id == item.id)
    let changed = try await byTouch.writer.configure(pin: "12345678", touchID: true, revision: byTouch.revision)
    await #expect(throws: WorkspaceError.self) { try await vault.unlock(pin: "0012") }
    #expect(try await vault.unlock(pin: "12345678").items == byTouch.items)
    #expect(try await vault.unlockWithTouchID().items == byTouch.items)
    #expect(try await vault.readBackup(before, pin: "0012") == byTouch.items)
    _ = try await changed.writer.configure(pin: nil, touchID: false, revision: changed.revision)
    await #expect(throws: WorkspaceError.self) { try await vault.unlockWithTouchID() }
    #expect(try await !vault.touchIDEnabled())
    #expect(try await vault.unlock(pin: "12345678").items == byTouch.items)
}

private func sampleCredential(_ projects: Set<UUID>) -> Credential {
    var item = Credential(kind: .api, projects: projects)
    item.name = "示例服务商"
    item.tags = "计算 个人"
    item.fields[0].variable = "TEST_TOKEN"
    item.fields[0].value = "synthetic-private-credential-9175"
    item.note = "私有说明"
    return item
}

@Test func vaultReopenProjectsSearchAndRecovery() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "vault.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "研发计划"]))
    let other = try await workspace.save(Draft(new: "projects", values: ["name": "工具站"]))
    let vault = try #require(workspace.makeVault?())
    #expect(try await !vault.exists())
    let initial = try await vault.create(pin: vaultPIN, backup: nil)
    let item = sampleCredential([project.id.key, other.id.key])
    let saved = try await initial.writer.save([item], revision: initial.revision)
    let backup = try await saved.writer.backup(revision: saved.revision)
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    let local = try #require(reopened.makeVault?())
    #expect(try await local.exists())
    let snapshot = try await local.unlock(pin: vaultPIN)
    let entry = try #require(snapshot.items.first)
    #expect(entry.projects == item.projects)
    #expect(entry.primary?.value == item.primary?.value)
    #expect(entry.matches("研发 服务 计算", projectNames: [project.id.key: project.title]))
    #expect(!entry.matches("synthetic-private", projectNames: [:]))
    #expect(!entry.matches("私有说明", projectNames: [:]))
    let disk = try Data(contentsOf: file)
    for needle in [item.name, item.fields[0].value, item.note, vaultPIN, item.fields[0].variable] {
        #expect(disk.range(of: Data(needle.utf8)) == nil)
        #expect(backup.range(of: Data(needle.utf8)) == nil)
        #expect(try await reopened.search(needle).isEmpty)
        #expect(try await reopened.collaborationSources(matching: needle).isEmpty)
    }
    let fresh = LocalVault(storage: try Storage(file: nil, migrations: []))
    await #expect(throws: WorkspaceError.self) { try await fresh.create(pin: "765432", backup: backup) }
    #expect(try await !fresh.exists())
    var altered = backup
    altered[altered.count - 1] ^= 1
    let damaged = altered
    await #expect(throws: WorkspaceError.self) { try await fresh.create(pin: vaultPIN, backup: damaged) }
    #expect(try await !fresh.exists())
    let restored = try await fresh.create(pin: vaultPIN, backup: backup)
    #expect(restored.items == snapshot.items)
    #expect(try await fresh.readBackup(backup, pin: vaultPIN) == restored.items)
    await #expect(throws: WorkspaceError.conflict) { try await fresh.create(pin: vaultPIN, backup: nil) }
    await #expect(throws: WorkspaceError.self) { try await local.unlock(pin: "012345") }
}

@Test func vaultConflictsAbortAndDelete() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let vault = LocalVault(storage: storage)
    await #expect(throws: WorkspaceError.self) { try await vault.create(pin: "short", backup: nil) }
    let first = try await vault.create(pin: vaultPIN, backup: nil)
    let second = try await vault.unlock(pin: vaultPIN)
    let item = sampleCredential([])
    let updated = try await first.writer.save([item], revision: first.revision)
    await #expect(throws: WorkspaceError.conflict) { try await second.writer.save([], revision: second.revision) }
    await #expect(throws: WorkspaceError.conflict) { try await first.writer.backup(revision: first.revision) }
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER vault_test BEFORE UPDATE ON vault_credentials
            BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await updated.writer.save([], revision: updated.revision) }
    let unchanged = try await vault.unlock(pin: vaultPIN)
    #expect(unchanged.items.map(\.id) == [item.id])
    #expect(unchanged.revision == updated.revision)
    try await storage.write { db in try db.execute(sql: "DROP TRIGGER vault_test") }
    _ = try await updated.writer.save([], revision: updated.revision)
    #expect(try await vault.unlock(pin: vaultPIN).items.isEmpty)
}

@Test func vaultEnvironmentParsingAndConflicts() throws {
    let input = "# synthetic\r\nexport TEST_TOKEN=\"new=value#test\"\r\nEMPTY=\r\nTEXT='测试\n下一行'\nRAW=x=y # comment\n"
    let fields = try VaultEnvironment.parse(input)
    #expect(fields.map(\.value) == ["new=value#test", "", "测试\n下一行", "x=y"])
    let roundtrip = try VaultEnvironment.parse(VaultEnvironment.block(fields))
    #expect(roundtrip.map(\.value) == fields.map(\.value))
    for broken in ["EMPTY=\nEMPTY=2", "=test", "A='open", "bad key=value", "A=\"ok\" trailing"] {
        #expect(throws: WorkspaceError.self) { try VaultEnvironment.parse(broken) }
    }
    let project = UUID()
    let item = sampleCredential([project, UUID()])
    var plan = VaultImport(fields: fields, items: [item], projects: [project], environment: "")
    #expect(plan.rows[0].choice == .skip)
    #expect(try plan.changes(in: [item], group: "").count == 3)
    plan.rows[0].choice = .replace
    let changes = try plan.changes(in: [item], group: "开发")
    #expect(changes.count == 2)
    #expect(changes.first?.fields.first?.value == "new=value#test")
    #expect(changes.first?.projects == item.projects)
    #expect(changes.last?.fields.count == 3)
    #expect(changes.last?.projects == [project])
    #expect(VaultImport(fields: fields, items: [item], projects: [project], environment: "生产").rows[0].choice == .add)
    #expect(throws: WorkspaceError.self) { try VaultEnvironment.block([fields[0], fields[0]]) }
    for item in changes { try item.validate() }
}

@MainActor @Test func vaultDeskLockAndClipboardGuard() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = VaultClipboard(board)
    try clipboard.put("synthetic")
    #expect(VaultClipboard.protected(board))
    #expect(CollectionIntake.clipboard(board).isEmpty)
    board.clearContents()
    board.setString("new text", forType: .string)
    clipboard.clear()
    #expect(board.string(forType: .string) == "new text")
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "测试项目"]))
    let service = try #require(workspace.makeVault?())
    let desk = VaultDesk(vault: service, projects: workspace.feature(.projects)?.reader, clipboard: clipboard)
    desk.present(project: project.id.key)
    while desk.busy { await Task.yield() }
    desk.enter(pin: vaultPIN, backup: nil)
    while desk.busy { await Task.yield() }
    #expect(desk.unlocked)
    #expect(desk.projects[project.id.key] == project.title)
    let item = sampleCredential([project.id.key])
    desk.edit(item)
    while desk.busy { await Task.yield() }
    #expect(desk.project == project.id.key)
    #expect(desk.visible.count == 1)
    desk.search = "测试项目"
    #expect(desk.visible.count == 1)
    desk.project = UUID()
    #expect(desk.visible.isEmpty)
    let extra = try #require(desk.project)
    desk.link(item, to: extra)
    while desk.busy { await Task.yield() }
    #expect(desk.visible.first?.projects == [project.id.key, extra])
    var changed = try #require(desk.visible.first)
    changed.fields[0].value = "rotated-sample"
    changed.expires = Calendar.current.date(byAdding: .day, value: 3, to: Date())
    changed.favorite = true
    desk.edit(changed)
    while desk.busy { await Task.yield() }
    desk.project = project.id.key
    desk.filter = .expiring
    #expect(desk.visible.first?.primary?.value == "rotated-sample")
    desk.filter = .favorites
    #expect(desk.visible.count == 1)
    desk.filter = .expired
    #expect(desk.visible.isEmpty)
    try clipboard.put("synthetic")
    desk.lock()
    #expect(!desk.unlocked && desk.items.isEmpty && desk.search.isEmpty)
    #expect(!VaultClipboard.protected(board))
    desk.enter(pin: vaultPIN, backup: nil)
    desk.lock()
    await Task.yield()
    #expect(!desk.unlocked)
    #expect(GlobalShortcut.credentialsKey("K") != nil)
    #expect(GlobalShortcut.credentialsKey("") == nil)
}

@MainActor @Test func vaultCanceledEnrollmentKeepsNewPINAndSeparateLegacyData() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let legacy = Data("legacy-opaque-blob".utf8)
    try await storage.write { db in
        try db.execute(sql: "INSERT INTO vault_book (singleton, revision, sealed) VALUES (1, 1, ?)",
                       arguments: [legacy])
    }
    let canceled = TestBiometrics(key: SymmetricKey(size: .bits256), canceled: true)
    let vault = LocalVault(storage: storage, biometrics: canceled)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let desk = VaultDesk(vault: vault, projects: nil, clipboard: VaultClipboard(board))
    desk.present(project: nil)
    while desk.busy { await Task.yield() }
    #expect(desk.exists == false && desk.touchIDAvailable)
    desk.enter(pin: vaultPIN, backup: nil, enroll: true)
    while desk.busy { await Task.yield() }
    #expect(desk.unlocked && !desk.touchIDEnabled)
    #expect(desk.message?.contains((AppLanguage.current == .english ? "PIN created" : "已创建 PIN")) == true)
    desk.lock()
    desk.enter(pin: vaultPIN, backup: nil)
    while desk.busy { await Task.yield() }
    #expect(desk.unlocked && desk.message == nil)
    let preserved = try await storage.read { db in
        try Data.fetchOne(db, sql: "SELECT sealed FROM vault_book")
    }
    #expect(preserved == legacy)
}

@Test func vaultLegacyWorkspaceAddsOnlyEncryptedTable() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "legacy.sqlite")
    let original = try Composition.assemble(Composition.builtins, file: file)
    let project = try await original.save(Draft(new: "projects", values: ["name": "测试历史项目"]))
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: "DROP TABLE vault_credentials")
        try db.execute(sql: "DROP TABLE vault_book")
        try db.execute(sql: "DELETE FROM recall_schema WHERE name IN (?, ?)", arguments: ["vault.001", "vault.002"])
    }
    let upgraded = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await upgraded.search("测试历史项目").map(\.id) == [project.id])
    let vault = try #require(upgraded.makeVault?())
    #expect(try await !vault.exists())
    let versions = try await db.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM recall_schema WHERE name IN (?, ?)",
                         arguments: ["vault.001", "vault.002"])
    }
    #expect(versions == 2)
}

@MainActor @Test func vaultMainContentAndEditorViews() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let service = try #require(workspace.makeVault?())
    let model = Workbench(workspace)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let desk = VaultDesk(vault: service, projects: nil, clipboard: VaultClipboard(board))
    model.openCredentials(desk, project: nil)
    #expect(model.activePluginID == VaultDesk.pluginID)
    #expect(model.overlay == nil && desk.isPresented)
    while desk.busy { await Task.yield() }
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let host = NSHostingView(rootView: CredentialsView(desk: desk, metrics: metrics).recallAppearance())
    let size = CGSize(width: metrics.mainWidth, height: metrics.size.height)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    desk.enter(pin: vaultPIN, backup: nil)
    while desk.busy { await Task.yield() }
    desk.edit(sampleCredential([]))
    while desk.busy { await Task.yield() }
    host.layoutSubtreeIfNeeded()
    for kind in CredentialKind.allCases {
        desk.editing = Credential(kind: kind)
        host.layoutSubtreeIfNeeded()
        #expect(host.frame.size.width <= size.width)
        #expect(host.frame.size.height <= size.height)
        desk.editing = nil
        host.layoutSubtreeIfNeeded()
    }
    desk.importing = true
    host.layoutSubtreeIfNeeded()
    desk.lock()
    host.layoutSubtreeIfNeeded()
    #expect(!desk.unlocked && desk.browsing)
    desk.back()
    #expect(model.activePluginID == nil && !desk.isPresented)
    let owner = try #require(workspace.feature(.projects))
    let project = UUID()
    model.openCredentials(desk, project: project)
    while desk.busy { await Task.yield() }
    #expect(desk.project == project)
    desk.openProject(project)
    #expect(model.route.detail == RecordID(owner.id, key: project))
    #expect(model.credentialPage == nil)
    model.openCredentials(desk, project: project)
    model.select(owner, grouped: false)
    #expect(model.activePluginID == nil && !desk.isPresented)
}

@Test func vaultLockedCaptureSurvivesRestartAndMergeRollback() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "capture.sqlite")
    let storage = try Storage(file: file, migrations: [])
    let vault = LocalVault(storage: storage)
    let initial = try await vault.create(pin: vaultPIN, backup: nil)
    let item = sampleCredential([UUID()])
    let other = sampleCredential([])
    async let first: Void = vault.capture(item)
    async let second: Void = vault.capture(other)
    _ = try await (first, second)
    let reopened = LocalVault(storage: try Storage(file: file, migrations: []))
    await #expect(throws: WorkspaceError.self) { try await reopened.unlock(pin: "1234") }
    let pending = try await storage.read { db in try Data.fetchAll(db, sql: "SELECT ciphertext FROM vault_pending") }
    #expect(pending.count == 2)
    for needle in [item.name, item.fields[0].value, item.note, item.fields[0].variable] {
        #expect(pending.allSatisfy { $0.range(of: Data(needle.utf8)) == nil })
    }
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER vault_test_merge BEFORE UPDATE ON vault_credentials
            BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await reopened.unlock(pin: vaultPIN) }
    try await storage.write { db in
        try db.execute(sql: "DROP TRIGGER vault_test_merge")
    }
    let result = try await reopened.unlock(pin: vaultPIN)
    #expect(result.revision == initial.revision + 1)
    #expect(result.pendingCount == 0)
    #expect(Set(result.items.map(\.id)) == [item.id, other.id])
    #expect(result.items.first { $0.id == item.id } == item)
    await #expect(throws: WorkspaceError.conflict) {
        try await initial.writer.save([], revision: initial.revision)
    }
    let rotated = try await result.writer.configure(pin: "0202", touchID: false, revision: result.revision)
    try await vault.capture(sampleCredential([]))
    let latest = try await vault.unlock(pin: "0202")
    #expect(latest.items.count == 3 && latest.revision == rotated.revision + 1)
    #expect(try await reopened.unlock(pin: "0202").revision == latest.revision)
    let count = try await storage.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM vault_pending") }
    #expect(count == 0)
}

@MainActor @Test func vaultAutoTouchIDAndProjectCapture() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let key = SymmetricKey(size: .bits256)
    let vault = LocalVault(storage: storage, biometrics: TestBiometrics(key: key))
    let created = try await vault.create(pin: vaultPIN, backup: nil)
    _ = try await created.writer.configure(pin: nil, touchID: true, revision: created.revision)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let project = UUID()
    let item = sampleCredential([project])
    let failed = LocalVault(storage: storage, biometrics: TestBiometrics(key: key, canceled: true))
    let fallback = VaultDesk(vault: failed, projects: nil, clipboard: VaultClipboard(board))
    try await fallback.capture(item)
    #expect(!fallback.unlocked && fallback.related(to: project).isEmpty)
    fallback.present(project: project)
    while fallback.busy { await Task.yield() }
    #expect(!fallback.unlocked && fallback.message?.contains("PIN") == true)
    fallback.enter(pin: vaultPIN, backup: nil)
    while fallback.busy { await Task.yield() }
    #expect(fallback.unlocked && fallback.related(to: project) == [item])
    fallback.lock()
    let desk = VaultDesk(vault: vault, projects: nil, clipboard: VaultClipboard(board))
    let extra = sampleCredential([])
    try await desk.capture(extra)
    desk.present(project: project, selecting: item.id)
    while desk.busy { await Task.yield() }
    #expect(desk.unlocked && desk.items.count == 2)
    #expect(desk.visible == [item] && desk.selected == item.id)
    try await desk.capture(sampleCredential([project]))
    #expect(desk.related(to: project).count == 2)
    desk.present(project: project, creating: true)
    while desk.busy { await Task.yield() }
    #expect(desk.editing?.projects == [project])
    desk.lock()
    #expect(desk.related(to: project).isEmpty)
    #expect(GlobalShortcut.credentialsKey("Y") == GlobalShortcut.Command.newCredential.key)
    #expect(GlobalShortcut.credentialsKey("Y") != GlobalShortcut.credentialsKey("K"))
}

@MainActor @Test(.serialized, arguments: ["", "待办草稿"])
func vaultQuickCaptureStartsAtSecretField(previousText: String) async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let service = try #require(workspace.makeVault?())
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let capture = CredentialCapture()
    capture.desk = VaultDesk(vault: service, projects: nil, clipboard: VaultClipboard(board))
    capture.begin()
    _ = try await service.create(pin: vaultPIN, backup: nil)
    var saved = false
    let initial = workspace.feature(.tasks)?.draft(text: previousText)
    let root = QuickCaptureView(workspace: workspace, initial: initial, capture: capture,
                                dismiss: {}, saved: { saved = true }).fixedSize()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(15))
    } while !((window.firstResponder as? NSTextView)?.delegate is NSSecureTextField) && ContinuousClock.now < deadline
    #expect((window.firstResponder as? NSTextView)?.delegate is NSSecureTextField)
    #expect(host.fittingSize.width == 640 && host.fittingSize.height < 540)
    #expect(capture.desk?.unlocked == false)
    let keyField = try #require(window.firstResponder as? NSTextView)
    keyField.insertText("synthetic-key-example", replacementRange: keyField.selectedRange())
    keyField.insertNewline(nil)
    let nameDeadline = ContinuousClock.now + .seconds(1)
    repeat {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
        if let field = window.firstResponder as? NSTextView, !(field.delegate is NSSecureTextField) { break }
    } while ContinuousClock.now < nameDeadline
    let nameField = try #require(window.firstResponder as? NSTextView)
    try #require(!(nameField.delegate is NSSecureTextField))
    nameField.insertText("测试密钥", replacementRange: nameField.selectedRange())
    try await Task.sleep(for: .milliseconds(30))
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    try #require(host.performKeyEquivalent(with: event))
    let saveDeadline = ContinuousClock.now + .seconds(2)
    if previousText.isEmpty {
        while !saved && ContinuousClock.now < saveDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saved)
    } else {
        while (window.firstResponder as? NSTextView)?.string != previousText && ContinuousClock.now < saveDeadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!saved && (window.firstResponder as? NSTextView)?.string == previousText)
    }
    #expect(capture.desk?.unlocked == false)
    let merged = try await service.unlock(pin: vaultPIN)
    #expect(merged.items.first?.name == "测试密钥")
    #expect(merged.items.first?.primary?.value == "synthetic-key-example")
}

@Test func vaultCaptureBeforeFirstSetup() async throws {
    let vault = LocalVault(storage: try Storage(file: nil, migrations: []))
    let item = sampleCredential([])
    if SecureEnclave.isAvailable {
        try await vault.capture(item)
        #expect(try await !vault.exists())
        let first = try await vault.create(pin: vaultPIN, backup: nil)
        #expect(first.items == [item] && first.pendingCount == 0)
    } else {
        await #expect(throws: WorkspaceError.self) { try await vault.capture(item) }
    }
}

@MainActor @Test func vaultProjectWithOnlyCredentials() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "私有项目"]))
    let owner = try #require(workspace.feature(.projects))
    let service = try #require(workspace.makeVault?())
    let model = Workbench(workspace)
    model.showProject(project, tab: .resources)
    await model.load(model.request)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let desk = VaultDesk(vault: service, projects: owner.reader, clipboard: VaultClipboard(board))
    desk.present(project: project.id.key)
    while desk.busy { await Task.yield() }
    desk.enter(pin: vaultPIN, backup: nil)
    while desk.busy { await Task.yield() }
    let item = sampleCredential([project.id.key])
    try await desk.capture(item)
    #expect(model.project?.id == project.id && model.rows.isEmpty)
    #expect(desk.related(to: project.id.key) == [item])
    let metrics = Metrics(size: CGSize(width: 1015, height: 800))
    let page = PageContent(model: model, feature: owner, metrics: metrics)
        .environment(\.credentialDesk, desk).recallAppearance()
    let host = NSHostingView(rootView: page)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.mainWidth, height: 540),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    #expect(host.frame.width <= metrics.mainWidth)
    model.openCredentials(desk, project: project.id.key, selecting: item.id)
    while desk.busy { await Task.yield() }
    #expect(desk.selected == item.id && desk.showingDetail)
    desk.lock()
    #expect(desk.related(to: project.id.key).isEmpty)
}
