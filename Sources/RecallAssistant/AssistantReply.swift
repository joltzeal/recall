import Foundation
import RecallContracts

extension Assignment {
    var usesStatusMarkers: Bool {
        run.executionMode != .chat || run.automatic || !job.stopWhen.isEmpty
    }
}

struct AssistantReply {
    var question = false
    var important = false
    var achieved = false
    let text: String

    init(_ answer: String, streaming: Bool = false, parseStatus: Bool = true) {
        guard parseStatus else {
            text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        let markers = ["[需要你]", "[重要]", "[已达成]"]
        var fence: String?
        var lines = answer.components(separatedBy: "\n")
        for index in lines.indices {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if let current = fence {
                if line.hasPrefix(current) { fence = nil }
                continue
            }
            if line.hasPrefix("~~~") || line.hasPrefix("```") {
                fence = String(line.prefix(3))
                continue
            }
            guard !lines[index].hasPrefix("    "), !lines[index].hasPrefix("\t") else { continue }
            if streaming && index == lines.count - 1 && markers.contains(where: { $0.hasPrefix(line) }) {
                lines[index] = ""
                continue
            }
            guard let marker = markers.first(where: { line.hasPrefix($0) }) else { continue }
            let rest = line.dropFirst(marker.count)
            guard !rest.hasPrefix("("), !rest.hasPrefix(":"), !rest.hasPrefix("[") else { continue }
            switch marker {
            case "[需要你]": question = true
            case "[重要]": important = true
            default:
                // Only the original leading stop signal may pause a schedule.
                guard index == 0 else { continue }
                achieved = true
            }
            lines[index] = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension BotRun {
    // Older rows kept protocol tokens in the visible answer. Leave stored records intact.
    func presented(in book: BotBook) -> BotRun {
        guard steps == nil, !advisory, status == .done || status == .question,
              !book.jobs.contains(where: { $0.id == job && $0.reminder }), result.contains("[") else { return self }
        let reply = AssistantReply(result)
        var row = self
        if reply.question { row.status = .question }
        if !reply.text.isEmpty { row.result = reply.text }
        return row
    }
}
