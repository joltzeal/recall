import Foundation

public enum FeatureLayout: Hashable, Sendable {
    case list, today, inbox, plan, projects, tasks, notes, bookmarks, board, tools

    public var captureLabel: String? {
        switch self {
        case .tasks: L10n.text("任务")
        case .notes: L10n.text("笔记")
        case .bookmarks: L10n.text("收藏")
        default: nil
        }
    }
}

public enum Stage: String, CaseIterable, Sendable {
    case waiting = "待办"
    case active = "进行中"
    case review = "待检查"
    case completed = "已完成"

    package var localizedLabel: String {
        self == .waiting ? L10n.text("待办状态") : L10n.text(rawValue)
    }
}

public enum TaskDayGroup: Sendable, Hashable {
    case overdue, today, other

    public init(day: String, stage: Stage, today: String) {
        if day == today {
            self = .today
        } else if !day.isEmpty && day < today && stage != .completed {
            self = .overdue
        } else {
            self = .other
        }
    }
}

public enum LocalDay {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    public static func key(_ date: Date = Date()) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard key.count == 10, parts.count == 3, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]),
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              self.key(date) == key else { return nil }
        return date
    }
}

public extension WorkspaceRecord {
    var projectID: UUID? { UUID(uuidString: values["projectID"] ?? "") }
    var stage: Stage { Stage(rawValue: values["stage"] ?? "") ?? .waiting }
    var day: String { values["day"] ?? "" }
    var taskStartDay: String {
        guard let start = values["startDay"], !start.isEmpty, start <= day else { return day }
        return start
    }

    func scheduled(on date: String) -> Bool {
        !day.isEmpty && taskStartDay <= date && date <= day
    }

    var taskProgress: Int? {
        switch stage {
        case .waiting: 0
        case .active, .review: values["progress"].flatMap(Int.init)
        case .completed: 100
        }
    }

    func dayGroup(on today: String) -> TaskDayGroup {
        TaskDayGroup(day: day, stage: stage, today: today)
    }

    var pinned: Bool { values["pinned"] == "1" }
    var active: Bool { values["active"] == "1" }
    var tool: String { values["tool"] ?? "" }

    func changingStage(to stage: Stage) -> Draft {
        var edit = Draft(editing: self)
        if self.stage != stage {
            edit.values["boardOrder"] = nil
            edit.values["completedBy"] = nil
        }
        edit.values["stage"] = stage.rawValue
        return edit
    }
}

public extension Feature {
    func draft(text: String = "", project: UUID? = nil, day: String? = nil) -> Draft {
        var values = Values()
        if let project { values["projectID"] = project.uuidString }
        switch layout {
        case .tasks:
            values["title"] = text
            values["day"] = day ?? LocalDay.key()
            values["stage"] = Stage.waiting.rawValue
        case .notes:
            values["body"] = text
            values["kind"] = NoteKind.quick.rawValue
        case .bookmarks:
            if let link = CapturedLink(text) {
                values.merge(link.fields(original: text)) { _, new in new }
            } else { values["url"] = text }
        case .projects:
            values["name"] = text
            values["active"] = "1"
        default: break
        }
        return Draft(new: id, values: values)
    }
}

public extension Workspace {
    func feature(_ layout: FeatureLayout) -> Feature? {
        features.first { $0.layout == layout }
    }

    func capture(_ text: String, kind: FeatureLayout) throws -> Draft {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, kind.captureLabel != nil, let source = feature(kind) else {
            throw WorkspaceError.invalid(L10n.text("请输入内容。"))
        }
        return source.draft(text: kind == .tasks ? trimmed : text)
    }
}
