import Darwin
import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallNotes

private struct LegacyExtraction {
    let title: String
    let summary: String
    let lines: [String]
}

/// The implementation before this work order, returning its line buffer so a
/// test can account for the full working set that was live during extraction.
private func legacyWorkingSet(title rawTitle: String, body: String) throws -> LegacyExtraction {
    let lines = body.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard let first = lines.first else { throw WorkspaceError.invalid("请填写笔记内容。") }
    let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let summary = title.isEmpty ? lines.dropFirst().first ?? "" : first
    return LegacyExtraction(title: title.isEmpty ? String(first.prefix(80)) : title,
                            summary: String(summary.prefix(160)), lines: lines)
}

private func liveAllocationDelta<T>(_ work: () -> T) -> (value: T, bytes: Int) {
    var before = malloc_statistics_t()
    malloc_zone_statistics(malloc_default_zone(), &before)
    let value = work()
    var after = malloc_statistics_t()
    malloc_zone_statistics(malloc_default_zone(), &after)
    withExtendedLifetime(value) {}
    return (value, Int(after.size_in_use) - Int(before.size_in_use))
}

private func legacyPeak(title: String, body: String) throws -> (result: (title: String, summary: String), bytes: Int) {
    let measured = liveAllocationDelta {
        try! legacyWorkingSet(title: title, body: body)
    }
    let result = (measured.value.title, measured.value.summary)
    withExtendedLifetime(measured) {}
    return (result, max(0, measured.bytes))
}

func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "RecallNotesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: "notes.sqlite")
}

@Suite(.serialized)
struct NotesBehaviorTests {
    @Test func derivesTitleAndPreviewAcrossScriptsAndLineBreaks() async throws {
        let module = Notes.module
        #expect(module.id.value == "notes")
        let storage = try Storage(file: nil, migrations: module.migrations)
        let feature = try module.make(Services(storage: storage))
        let workspace = try Workspace([feature])

        let title80 = String(repeating: "汉", count: 78) + "🙂🙂"
        let preview160 = String(repeating: "文", count: 155) + String(repeating: "👩‍💻", count: 5)
        #expect(title80.count == 80)
        #expect(preview160.count == 160)
        let body = "\r\n \t \r\n  \(title80) \t\r\n\r\n  \(preview160) \r\n第三行不能进入预览"
        let legacy = try legacyWorkingSet(title: "", body: body)

        var draft = feature.draft(text: body)
        draft.values.removeValue(forKey: "title")
        let saved = try await workspace.save(draft)
        #expect(saved.title == title80)
        #expect(saved.title.count == 80)
        #expect(saved.subtitle == preview160)
        #expect(saved.subtitle.count == 160)
        #expect(saved.values["body"] == body)
        #expect(saved.title == legacy.title)
        #expect(saved.subtitle == legacy.summary)
        #expect(try await feature.reader.list(query: "第三行").map(\.id) == [saved.id])
    }

    @Test func explicitTitleUsesFirstValidBodyLineAndWhitespaceTitleFallsBack() async throws {
        let module = Notes.module
        let storage = try Storage(file: nil, migrations: module.migrations)
        let feature = try module.make(Services(storage: storage))
        let workspace = try Workspace([feature])
        let body = "\n\t  第一行正文 \r\n第二行仅供预览\n"

        var explicit = feature.draft(text: body)
        explicit.values["title"] = "  显式标题 😀 \n"
        let named = try await workspace.save(explicit)
        #expect(named.title == "显式标题 😀")
        #expect(named.subtitle == "第一行正文")
        #expect(named.values["body"] == body)
        #expect(named.values["title"] == "  显式标题 😀 \n")

        var blankTitle = Draft(editing: named)
        blankTitle.values["title"] = " \t\n"
        blankTitle.values["body"] = body
        let fallback = try await workspace.save(blankTitle)
        #expect(fallback.title == "第一行正文")
        #expect(fallback.subtitle == "第二行仅供预览")
        #expect(fallback.values["body"] == body)

        var single = feature.draft(text: "\r\n  只有一条有效行🙂  \r\n\r\n")
        single.values["title"] = ""
        let withoutSecond = try await workspace.save(single)
        #expect(withoutSecond.title == "只有一条有效行🙂")
        #expect(withoutSecond.subtitle == "")
        #expect(withoutSecond.values["body"] == "\r\n  只有一条有效行🙂  \r\n\r\n")
    }

    @Test func originalBodyAndIndependentSummaryRoundTripVerbatim() async throws {
        let module = Notes.module
        let url = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let line = "  中文长文包含组合字符 e\u{301}、制表符\t与表情 👩‍💻  \r\n"
        let body = "\r\n第一行：中文原文 100% 🙃\r\n\r\n👩‍👩‍👧‍👦 第二行 \"引号\" 与 CRLF\r\n"
            + String(repeating: line, count: 1_048_576 / line.utf8.count + 1)
            + "末尾空行保留\r\n"
        #expect(body.utf8.count > 1_048_576)
        let summary = "独立摘要：🙂 原文之外的文字\r\n不得被标题或预览覆盖"
        let migrations = module.migrations

        var saved: WorkspaceRecord
        do {
            let storage = try Storage(file: url, migrations: migrations)
            let workspace = try indexedNotesWorkspace(storage)
            let feature = try #require(workspace.feature(.notes))
            var draft = feature.draft(text: body)
            draft.values["title"] = ""
            draft.values["summary"] = summary
            saved = try await workspace.save(draft)
            #expect(saved.values["body"] == body)
            #expect(saved.values["summary"] == summary)
            #expect(saved.title == "第一行：中文原文 100% 🙃")
            #expect(saved.subtitle == "👩‍👩‍👧‍👦 第二行 \"引号\" 与 CRLF")
        }

        do {
            let storage = try Storage(file: url, migrations: migrations)
            let workspace = try indexedNotesWorkspace(storage)
            let records = try await workspace.search("末尾空行保留")
            let reopened = try #require(records.first)
            #expect(reopened.id == saved.id)
            #expect(reopened.revision == saved.revision)
            #expect(reopened.title == saved.title)
            #expect(reopened.subtitle == saved.subtitle)
            let original = try #require(reopened.values["body"])
            #expect(original.utf8.elementsEqual(body.utf8))
            #expect(reopened.values["summary"] == summary)
            #expect(try await workspace.search("中文原文").map(\.id) == [saved.id])
            #expect(try await workspace.search("独立摘要").map(\.id) == [saved.id])
            #expect(try await workspace.search("不得被标题").map(\.id) == [saved.id])

            let replacementSummary = "修订摘要🧾\n仍与原文分离"
            var edit = Draft(editing: reopened)
            edit.values["summary"] = replacementSummary
            let updated = try await workspace.save(edit)
            #expect(updated.revision == saved.revision + 1)
            #expect(updated.values["body"] == body)
            #expect(updated.values["summary"] == replacementSummary)
            #expect(updated.title == saved.title)
            #expect(updated.subtitle == saved.subtitle)
        }

        let storage = try Storage(file: url, migrations: migrations)
        let workspace = try indexedNotesWorkspace(storage)
        let final = try #require(try await workspace.search("修订摘要").first)
        let finalBody = try #require(final.values["body"])
        #expect(finalBody.utf8.elementsEqual(body.utf8))
        #expect(final.values["summary"] == "修订摘要🧾\n仍与原文分离")
        #expect(try await workspace.search("独立摘要").isEmpty)
    }

    @Test func emptyOrWhitespaceOnlyBodyIsRejectedWithoutCreatingARecord() async throws {
        let module = Notes.module
        let storage = try Storage(file: nil, migrations: module.migrations)
        let feature = try module.make(Services(storage: storage))
        let workspace = try Workspace([feature])
        let writer = try #require(feature.writer)

        for (index, body) in ["", " \n\t\r\n", "\u{00A0}\u{3000}\n"].enumerated() {
            var draft = feature.draft(text: body)
            draft.values["title"] = index == 0 ? "" : "显式标题"
            draft.values["summary"] = "不应保存"
            await #expect(throws: WorkspaceError.self) { try await workspace.save(draft) }
            await #expect(throws: WorkspaceError.invalid(L10n.text("请填写笔记内容。"))) { try await writer.save(draft) }
        }
        #expect(try await feature.reader.list(query: "").isEmpty)
    }

    @Test func matchesLegacyTrimmingForCombiningAndVariantWhitespace() throws {
        let bodies = [
            " \u{0301}内容\r\n \u{0301}预览",
            "\u{0301} 内容 \r\n\r\n\t\u{20E3}预览 ",
            "内容\u{0301} \n第二行\u{0301} ",
            " \u{FE0F}首行\u{0301}\r\n\u{200B}不裁剪"
        ]
        for body in bodies {
            let legacy = try legacyWorkingSet(title: "", body: body)
            let current = try #require(NoteExcerpt.extract(title: "", body: body))
            #expect(current.title == legacy.title)
            #expect(current.preview == legacy.summary)
        }
    }

    @Test func oneMegabyteExtractionAvoidsWholeBodyLineBuffers() throws {
        let unit = "  中文笔记🙂‍↔️内容 abc 123 多字节原文 "
            + String(repeating: "甲乙丙丁", count: 40) + "  \r\n\r\n"
        let target = 1_048_576
        let count = (target + unit.utf8.count - 1) / unit.utf8.count
        let body = String(repeating: unit, count: count)
        #expect(body.utf8.count >= target)
        #expect(body.contains("\r\n\r\n"))
        #expect(body.contains("🙂‍↔️"))

        // Warm up lazily initialized runtime paths before taking either measurement.
        _ = try legacyWorkingSet(title: "", body: "预热\r\n")
        _ = NoteExcerpt.extract(title: "", body: "预热\r\n")

        let before = try legacyPeak(title: "", body: body)
        let after = liveAllocationDelta {
            NoteExcerpt.extract(title: "", body: body)
        }
        let excerpt = try #require(after.value)
        let optimizedBytes = max(0, after.bytes)

        print("Notes allocation measurement — body: \(body.utf8.count) bytes, legacy working set: \(before.bytes) bytes, current extraction: \(optimizedBytes) bytes")
        #expect(before.result.title == excerpt.title)
        #expect(before.result.summary == excerpt.preview)
        #expect(excerpt.title.count == 80)
        #expect(excerpt.preview.count == 160)
        #expect(before.bytes > 512 * 1024)
        #expect(optimizedBytes < 64 * 1024)
        #expect(optimizedBytes * 8 < before.bytes)
    }
}
