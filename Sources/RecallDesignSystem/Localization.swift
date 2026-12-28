import RecallContracts

// Keep controls independent of business imports.
typealias L10n = RecallContracts.L10n
typealias AppLanguage = RecallContracts.AppLanguage

extension RawRepresentable where RawValue == String {
    var localizedLabel: String { L10n.text(rawValue) }
}

extension PluginManifest {
    var displayName: String { hostPlugin == nil ? name : L10n.text(name) }
}

extension Feature {
    var createTitle: String {
        switch layout {
        case .projects: L10n.text("新建项目")
        case .tasks: L10n.text("新建待办")
        case .notes: L10n.text("新建笔记")
        case .bookmarks: L10n.text("新建收藏")
        default: L10n.text("新建%@", label)
        }
    }

    var editTitle: String {
        switch layout {
        case .projects: L10n.text("编辑项目")
        case .tasks: L10n.text("编辑待办")
        case .notes: L10n.text("编辑笔记")
        case .bookmarks: L10n.text("编辑收藏")
        default: L10n.text("编辑%@", label)
        }
    }
}
