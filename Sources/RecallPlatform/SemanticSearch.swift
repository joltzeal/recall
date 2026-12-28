import Foundation
import GRDB
import NaturalLanguage
import RecallContracts

public actor SystemEmbedding: LocalEmbedding {
    public init() {}

    public nonisolated var version: String {
        let zh = NLEmbedding.currentSentenceEmbeddingRevision(for: .simplifiedChinese)
        let en = NLEmbedding.currentSentenceEmbeddingRevision(for: .english)
        return "sentence-v3-zh\(zh)-en\(en)"
    }

    private lazy var chinese = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
    private lazy var english = NLEmbedding.sentenceEmbedding(for: .english)

    public func vector(for text: String) -> [Float]? {
        let sample = String(text.prefix(512))
        let language = NLLanguageRecognizer.dominantLanguage(for: sample)
        let useChinese = language == .simplifiedChinese || language == .traditionalChinese
        let model = useChinese ? chinese : english
        guard let vector = model?.vector(for: sample) else { return nil }
        return vector.map(Float.init)
    }
}

extension LocalKnowledge {
    private struct Pending: Sendable {
        let id: Int64
        let revision: Int
        let text: String
    }

    private static func unit(_ vector: [Float]?) -> [Float]? {
        guard let vector else { return nil }
        let length = vector.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot()
        guard length.isFinite, length > 0 else { return nil }
        return vector.map { $0 / length }
    }

    func queryVector(_ query: String, project: UUID?) async throws -> [Float]? {
        guard let embedding, let vector = Self.unit(try await embedding.vector(for: query)) else { return nil }
        let version = embedding.version
        var cursor: Int64 = 0
        while true {
            try Task.checkCancellation()
            let start = cursor
            let rows = try await storage.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT d.rowid, d.revision, d.sample
                    FROM knowledge_documents d LEFT JOIN knowledge_vectors v ON d.rowid = v.document
                    WHERE d.rowid > ? AND (v.model IS NULL OR v.model != ?) AND (d.scope IS NULL OR d.scope = ?)
                    ORDER BY d.rowid LIMIT 64
                    """, arguments: [start, version, project?.uuidString]).map { row in
                    Pending(id: row["rowid"], revision: row["revision"], text: row["sample"])
                }
            }
            guard let last = rows.last else { return vector }
            cursor = last.id
            var batch = [(Pending, Data)]()
            for row in rows {
                try Task.checkCancellation()
                if let values = Self.unit(try await embedding.vector(for: row.text)) {
                    batch.append((row, values.withUnsafeBytes { Data($0) }))
                }
            }
            // Embedding runs outside the write transaction. An edit invalidates this batch's old snapshot.
            try await storage.write { [batch] db in
                try Task.checkCancellation()
                for (row, data) in batch {
                    try db.execute(sql: """
                        INSERT OR REPLACE INTO knowledge_vectors(document, model, vector)
                        SELECT rowid, ?, ? FROM knowledge_documents WHERE rowid = ? AND revision = ?
                        """, arguments: [version, data, row.id, row.revision])
                }
            }
        }
    }

    static func nearest(_ db: Database, vector: [Float], model: String, filter: String,
                        project: UUID?, excluding: RecordID?, limit: Int) throws -> [CollaborationSource] {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT v.document, v.vector FROM knowledge_vectors v JOIN knowledge_documents d ON d.rowid = v.document
            WHERE v.model = ? AND \(filter) ORDER BY v.document
            """, arguments: [model, project?.uuidString, excluding?.feature.value ?? "", excluding?.key.uuidString ?? ""])
        var hits = [(id: Int64, score: Float)]()
        while let row = try rows.next() {
            try Task.checkCancellation()
            let data: Data = row["vector"]
            guard data.count == vector.count * MemoryLayout<Float>.stride else { continue }
            let score = data.withUnsafeBytes { bytes in
                var sum: Float = 0
                for index in vector.indices {
                    sum += vector[index] * bytes.loadUnaligned(fromByteOffset: index * MemoryLayout<Float>.stride, as: Float.self)
                }
                return sum
            }
            if score >= 0.55 { hits.append((row["document"], score)) }
        }
        // Short queries can give unrelated sentences a high baseline cosine. Keep close neighbors only.
        guard let best = hits.map(\.score).max() else { return [] }
        let nearest = hits.filter { $0.score >= best - 0.015 }.sorted { $0.score > $1.score }
        return try nearest.prefix(min(limit, 20)).compactMap { hit in
            try Row.fetchOne(db, sql: "SELECT * FROM knowledge_documents WHERE rowid = ?", arguments: [hit.id]).map(source)
        }
    }
}
