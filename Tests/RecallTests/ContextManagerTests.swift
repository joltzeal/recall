import Foundation
import RecallComposition
import RecallContracts
import Testing

@Test func assistantExcerptsDeduplicateAndBudgetSelectedText() throws {
    let source = CollaborationSource(id: RecordID("notes"), title: "设计说明",
                                     text: "丢弃的开头" + String(repeating: "长文本\n\\\"", count: 25000) + "灯塔计划交接")
    let other = CollaborationSource(id: RecordID("tasks"), title: "任务", text: "核对结果")
    let excerpts = try ContextManager.excerpts(for: "灯塔计划", from: [source, other, source], maximumBytes: 2048)
    #expect(excerpts.map(\.id) == [source.id, other.id])
    let first = try #require(excerpts.first)
    #expect(first.text.hasPrefix("[1] 设计说明"))
    #expect(first.text.contains("灯塔计划交接"))
    #expect(!first.text.contains("丢弃的开头"))
    #expect(!first.text.contains(source.id.key.uuidString))
    #expect(excerpts.last?.text == "[2] 核对结果")
    #expect(try JSONEncoder().encode(excerpts.map(\.text)).count <= 2048)
    #expect(throws: WorkspaceError.self) {
        try ContextManager.excerpts(for: "灯塔计划", from: [source, other], maximumBytes: 500)
    }
}

@Test func cancelledExcerptSelectionStopsBeforeReadingText() async {
    let source = CollaborationSource(id: RecordID("notes"), title: "示例", text: "资料")
    let operation = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try ContextManager.excerpts(for: "问题", from: [source])
    }
    await #expect(throws: CancellationError.self) { try await operation.value }
}

func archivedTurn() throws -> CollaborationTurn {
    let data = """
    {
      "id": "BF458710-03AC-449A-8DF6-74F9010552B5",
      "question": "整理论文批注", "answer": "结论 [1]",
      "suggestions": [{"label":"记录","tool":"draft.tasks","arguments":{"title":"检查结果"}}],
      "references": [{"id":{"feature":{"value":"notes"},"key":"526EDA5B-024B-4DC4-BF6D-AF17F07BBF32"},"title":"示例"}],
      "contributions": [
        {"role":"甲","task":"检查证据","result":"证据充分","failed":false},
        {"role":"乙","task":"检查格式","result":"子任务失败","failed":true}
      ],
      "destinations": {"0":{"feature":{"value":"tasks"},"key":"DEC5B296-F03E-4AA2-AEC5-5F4F0188598D"}},
      "saved": {"0":"待办"}
    }
    """
    return try JSONDecoder().decode(CollaborationTurn.self, from: Data(data.utf8))
}

@Test func sessionsPersistReferencesConfirmedSavesAndConflicts() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "session.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let archive = try #require(workspace.sessions)
    let turn = try archivedTurn()
    let source = try #require(turn.references.first)
    let destination = try #require(turn.destinations[0])
    let original = AgentSession(turns: [turn])
    let first = try await archive.save(original, for: source.id)
    let restarted = try Composition.assemble(Composition.builtins, file: file)
    let second = try #require(restarted.sessions)
    #expect(try await second.load(for: nil).turns.isEmpty)
    #expect(try await second.load(for: RecordID("tasks", key: source.id.key)).turns.isEmpty)
    let restored = try await second.load(for: source.id)
    let loaded = try #require(restored.turns.first)
    #expect(loaded.id == turn.id)
    #expect(loaded.destinations[0] == destination)
    #expect(loaded.saved[0] == "待办")
    #expect(loaded.references.first?.id == source.id)
    #expect(loaded.contributions.map(\.failed) == [false, true])
    #expect(loaded.suggestions.first?.arguments?["title"] == "检查结果")
    _ = try await second.save(AgentSession(revision: restored.revision), for: source.id)
    await #expect(throws: WorkspaceError.conflict) { try await archive.save(first, for: source.id) }
    await #expect(throws: WorkspaceError.conflict) { try await archive.save(original, for: source.id) }
    #expect(try await archive.load(for: source.id).turns.isEmpty)
}
