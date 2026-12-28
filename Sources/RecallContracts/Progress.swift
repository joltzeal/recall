import Foundation

public struct ProgressEntry: Identifiable, Sendable, Equatable {
    public let id: Int
    public let recorded: Date
    public let last: String
    public let next: String

    public init(revision: Int, recorded: Date, last: String, next: String) {
        self.id = revision
        self.recorded = recorded
        self.last = last
        self.next = next
    }
}

public protocol ProgressReading: RecordReader {
    func history(for id: RecordID, limit: Int) async throws -> [ProgressEntry]
}
