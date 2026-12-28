import SwiftUI
import RecallContracts

struct ColorPreference: DynamicProperty {
    static let key = "recall.appearance.preset"
    @AppStorage(Self.key) var id = ColorPreset.graphite.id
    var preset: ColorPreset { .selected(id) }
    var selection: Binding<String> {
        Binding(get: { preset.id }, set: { id = $0 })
    }
}

/// Entry filters are applied only when navigating to a list. Back navigation restores its exact route.
struct ModuleFilter {
    let key: String
    let choices: [(value: PageTab, title: String)]

    init?(_ layout: FeatureLayout) {
        switch layout {
        case .projects:
            key = "recall.projects.filter"
            choices = [(.all, L10n.text("全部")), (.active, L10n.text("进行中")), (.paused, L10n.text("暂停中")), (.planned, L10n.text("准备中")), (.finished, L10n.text("已完成"))]
        case .tasks:
            key = "recall.tasks.filter"
            choices = [(.all, L10n.text("全部")), (.pending, L10n.text("未完成")), (.completed, L10n.text("已完成"))]
        case .notes:
            key = "recall.notes.filter"
            choices = [(.all, L10n.text("全部笔记")), (.pinned, L10n.text("仅看置顶"))]
        default:
            return nil
        }
    }

    func tab(for value: String?) -> PageTab {
        choices.first { $0.value.rawValue == value }?.value ?? .all
    }
}

struct WorkspacePreferences {
    static let startupKey = "recall.startup.feature"
    static let sidebarTitleKey = "recall.sidebar.title"

    static func sidebarTitle(_ value: String) -> String {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? L10n.text("工作台") : String(title.prefix(5))
    }

    static let countsKey = "recall.sidebar.counts"
    static let soundsKey = "recall.feedback.sounds"
    let defaults: UserDefaults

    func startup(in workspace: Workspace) -> Feature? {
        guard let id = defaults.string(forKey: Self.startupKey), !id.isEmpty else { return nil }
        return workspace[FeatureID(id)]
    }

    func tab(for layout: FeatureLayout) -> PageTab {
        guard let filter = ModuleFilter(layout) else { return .all }
        return filter.tab(for: defaults.string(forKey: filter.key))
    }
}

struct ListPreferences: DynamicProperty {
    @AppStorage("recall.today.completed") var showCompleted = true
    @AppStorage("recall.today.projects") var showProjects = true
    @AppStorage("recall.plan.reverse") var reverseDays = false
    @AppStorage("recall.plan.unscheduledFirst") var unscheduledFirst = false
    @AppStorage("recall.inbox.byType") var groupByType = false
    @AppStorage("recall.inbox.oldestFirst") var oldestFirst = false
    @AppStorage("recall.projects.lastFirst") var lastFirst = false
    @AppStorage("recall.tasks.showProject") var showTaskProject = true
    @AppStorage("recall.agents.showSources") var showAgentSources = true

    func planDays(_ days: Dictionary<String, [WorkspaceRecord]>.Keys) -> [String] {
        days.sorted { left, right in
            if left.isEmpty != right.isEmpty { return left.isEmpty == unscheduledFirst }
            return reverseDays ? left > right : left < right
        }
    }

    func inbox(_ rows: [WorkspaceRecord], type: FeatureID? = nil) -> [WorkspaceRecord] {
        let matches = rows.filter { type == nil || $0.id.feature == type }
        return matches.sorted {
            let left = $0.updated ?? .distantPast
            let right = $1.updated ?? .distantPast
            return oldestFirst ? left < right : left > right
        }
    }
}
