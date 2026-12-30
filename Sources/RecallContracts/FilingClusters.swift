import Foundation

enum FilingClusters {
    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot()
        guard length.isFinite && length > 0 else { return [] }
        return vector.map { $0 / length }
    }

    static func similarity(_ left: [Float], _ right: [Float]) -> Float {
        guard left.count == right.count else { return 0 }
        var score: Float = 0
        for index in left.indices { score += left[index] * right[index] }
        return score
    }

    // Average linkage on normalized sentence embeddings. Missing vectors stay independent
    // and are still included in the language model's cross-language grouping pass.
    static func group(_ vectors: [[Float]]) throws -> [[Int]] {
        var members = vectors.indices.map { [$0] }
        var similarity = Array(repeating: Array(repeating: Float.zero, count: vectors.count), count: vectors.count)
        for i in vectors.indices where !vectors[i].isEmpty {
            for j in 0..<i where vectors[i].count == vectors[j].count {
                let value = Self.similarity(vectors[i], vectors[j])
                similarity[i][j] = value
                similarity[j][i] = value
            }
        }
        while true {
            try Task.checkCancellation()
            var best: Float = 0.66
            var match: (Int, Int)?
            for i in members.indices where !members[i].isEmpty {
                for j in 0..<i where !members[j].isEmpty && similarity[i][j] > best {
                    best = similarity[i][j]
                    match = (j, i)
                }
            }
            guard let (a, b) = match else { break }
            let weight = Float(members[a].count) / Float(members[a].count + members[b].count)
            for i in members.indices where i != a && i != b {
                let combined = similarity[i][a] * weight + similarity[i][b] * (1 - weight)
                similarity[i][a] = combined
                similarity[a][i] = combined
            }
            members[a] += members[b]
            members[b] = []
        }
        return members.filter { !$0.isEmpty }
    }
}

extension FilingPlanner {
    private struct Match {
        let name: String
        let score: Double
        let review: Bool
    }

    private func match(_ candidates: [String: Double]) -> Match? {
        let sorted = candidates.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let best = sorted.first, best.value >= 0.60 else { return nil }
        let margin = best.value - (sorted.dropFirst().first?.value ?? 0)
        return Match(name: best.key, score: best.value,
                     review: best.value < policy.filing.strength.threshold || margin < 0.10)
    }

    func suggestions(rows: [WorkspaceRecord], topics: [Topic], scores: [UUID: [String: Double]],
                     existing: Set<String>, automatic: Set<UUID>?, plan: inout FilingPlan) -> [FilingSuggestion] {
        let stacks = Dictionary(grouping: rows.filter { $0.values["stackID"] != nil }) { $0.values["stackID"] }
        var visited = Set<UUID>()
        var grouped = [String: [FilingSuggestion.Item]]()
        for row in rows where row.filingPath.isEmpty && !visited.contains(row.id.key) {
            let members = stacks[row.values["stackID"]] ?? [row]
            visited.formUnion(members.map(\.id.key))
            let matches = members.compactMap { match(scores[$0.id.key] ?? [:]) }
            guard matches.count == members.count, let first = matches.first else {
                if members.count > 1 { plan.skippedStacks += 1 }
                continue
            }
            if matches.allSatisfy({ $0.name == first.name }) {
                let review = matches.contains(where: \.review)
                grouped[first.name, default: []].append(.init(rows: members, score: matches.map(\.score).min() ?? 0,
                                                               review: review, split: false, selected: !review))
            } else {
                // Only explicit per-member choices in review may separate an existing stack.
                for (member, result) in zip(members, matches) {
                    grouped[result.name, default: []].append(.init(rows: [member], score: result.score,
                                                                   review: true, split: true, selected: false))
                }
            }
        }
        return topics.compactMap { topic in
            guard var items = grouped[topic.name] else { return nil }
            if let automatic {
                if existing.contains(topic.name) {
                    items = items.filter { $0.rows.contains { automatic.contains($0.id.key) } }
                } else if !items.contains(where: { $0.selected && $0.rows.contains { automatic.contains($0.id.key) } }) {
                    for index in items.indices { items[index].selected = false }
                }
            }
            guard !items.isEmpty else { return nil }
            if !existing.contains(topic.name) {
                guard items.count >= 2 || items.contains(where: \.split) else { return nil }
                if items.count(where: \.selected) < max(2, policy.filing.minimum) {
                    for index in items.indices { items[index].selected = false }
                }
            }
            return FilingSuggestion(name: topic.name, detail: topic.detail, items: items)
        }.sorted { $0.items.count > $1.items.count }
    }
}
