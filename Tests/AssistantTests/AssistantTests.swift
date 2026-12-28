import Foundation
import GRDB
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

@Test func durableJobsAndRevisions() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "test.sqlite")
    let first = AssistantStore(storage: try Storage(file: file, migrations: []))
    var book = BotBook()
    let job = BotJob(name: "长期研究")
    book.jobs.append(job)
    try await first.command(.save(book, token: nil), now: .now)
    let send = BotCommand.send(BotRun(job: job.id, text: "检索中文材料"))
    try await first.command(send, now: .now)
    try await first.command(send, now: .now)
    let second = AssistantStore(storage: try Storage(file: file, migrations: []))
    #expect(try await second.history(job: job.id, query: "中文", before: nil).count == 1)
    await #expect(throws: WorkspaceError.conflict) {
        try await second.command(.save(book, token: nil), now: .now)
    }
    #expect(try await second.snapshot().book.jobs.last == job)
}
