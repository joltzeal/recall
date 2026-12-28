import SwiftUI
import RecallContracts

extension Feature {
    var label: String { title }
    var glyph: String {
        switch layout {
        case .today: "Sun"
        case .inbox: "Inbox"
        case .plan: "CalendarDays"
        case .projects: "Box"
        case .tasks: "CircleCheck"
        case .notes: "FileText"
        case .bookmarks: "Bookmark"
        case .board: "LayoutDashboard"
        case .tools: "Terminal"
        case .list: symbol.rawValue
        }
    }
}

extension WorkspaceRecord {
    var glyph: String {
        let symbols = ["Route", "Feather", "Box"]
        return symbols[Int(id.key.uuid.0) % symbols.count]
    }
    func value(_ key: String) -> String { values[key] ?? "" }
}

struct StageMark: View {
    let stage: Stage
    var body: some View {
        ZStack {
            switch stage {
            case .completed:
                Circle().fill(Palette.accent)
                Glyph("Check", 11).foregroundStyle(Palette.surface).transition(Motion.check)
            case .active:
                Circle().strokeBorder(Palette.gold, lineWidth: 1.7)
                Circle().fill(Palette.gold).frame(width: 8, height: 8).mask(alignment: .trailing) {
                    Rectangle().frame(width: 4)
                }
            case .waiting: Circle().strokeBorder(Palette.muted, lineWidth: 1.7)
            case .review: Circle().strokeBorder(Palette.accent, lineWidth: 3)
            }
        }.frame(width: 14, height: 14)
            .recallAnimation(Motion.selection, value: stage)
            .accessibilityLabel(stage.localizedLabel)
    }
}
