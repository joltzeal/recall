import Foundation

public enum ProjectStage: String, CaseIterable, Sendable {
    case planned = "准备中"
    case active = "进行中"
    case paused = "暂停中"
    case completed = "已完成"

    public init(values: Values) {
        self = values["projectStage"].flatMap(Self.init(rawValue:)) ??
            (values["active"] == "1" ? .active : .paused)
    }
}

public extension WorkspaceRecord {
    var projectStage: ProjectStage { ProjectStage(values: values) }

    func changingProjectStage(to stage: ProjectStage) -> Draft {
        var draft = Draft(editing: self)
        draft.values["projectStage"] = stage.rawValue
        draft.values["active"] = stage == .active ? "1" : "0"
        if stage != projectStage { draft.values["boardOrder"] = nil }
        return draft
    }

    // Legacy cards have stable, distinct keys even before their first move.
    var boardOrder: String {
        if let order = values["boardOrder"], !order.isEmpty { return order }
        return "M" + id.key.uuidString.replacingOccurrences(of: "-", with: "") + "M"
    }
}

public enum BoardOrder {
    /// ASCII fractional keys leave room on both sides. Only the moving card needs a write.
    public static func between(_ previous: WorkspaceRecord?, _ next: WorkspaceRecord?) throws -> String {
        try validate(previous?.boardOrder)
        try validate(next?.boardOrder)
        let left = Array((previous?.boardOrder ?? "").utf8)
        let right = Array((next?.boardOrder ?? "").utf8)
        guard right.isEmpty || left.lexicographicallyPrecedes(right) else { throw WorkspaceError.conflict }
        var prefix = [UInt8]()
        var upperBounded = !right.isEmpty
        for index in 0..<1024 {
            let low = index < left.count ? left[index] : 48
            let high = upperBounded && index < right.count ? right[index] : 90
            if high > low + 1 {
                prefix.append(low + (high - low) / 2)
                // Distinguish simultaneous drops into the same gap.
                return String(decoding: prefix, as: UTF8.self) + UUID().uuidString.replacingOccurrences(of: "-", with: "") + "M"
            }
            prefix.append(low)
            if low < high { upperBounded = false }
        }
        throw WorkspaceError.invalid(L10n.text("卡片排序过于密集，请换一个位置。"))
    }

    public static func validate(_ order: String?) throws {
        guard let order else { return }
        guard order.utf8.count <= 1100, order.last == "M", order.utf8.allSatisfy({ (48...90).contains($0) }) else {
            throw WorkspaceError.invalid(L10n.text("卡片顺序无效。"))
        }
    }
}

public struct BoardEvent: Sendable, Equatable {
    public let date: Date
    public let text: String

    public init(date: Date, text: String) {
        self.date = date
        self.text = text
    }
}

public protocol BoardEventReading: RecordReader {
    func events(for project: UUID, limit: Int) async throws -> [BoardEvent]
}
