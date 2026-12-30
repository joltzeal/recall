import SwiftUI
import RecallContracts

enum CollectionPanel: Identifiable {
    case rules(WorkspaceRecord?)
    case viewer([WorkspaceRecord], RecordID)
    case ai([WorkspaceRecord])
    case web
    case filing(FilingPage)
    case webFailures
    case webAnalysis([WorkspaceRecord])
    case research(WorkspaceRecord)
    case history(WorkspaceRecord)

    var id: String {
        switch self {
        case .rules: "rules"
        case .viewer: "viewer"
        case .ai: "ai"
        case .web: "web"
        case .filing: "filing"
        case .webFailures: "webFailures"
        case .webAnalysis: "webAnalysis"
        case .research: "research"
        case .history: "history"
        }
    }
}

struct CollectionPanelContent: View {
    let panel: CollectionPanel
    let model: Workbench

    var body: some View {
        switch panel {
        case .rules(let sample): CollectionRulesView(model: model, sample: sample, close: close)
        case .viewer(let rows, let start): CollectionViewer(model: model, rows: rows, start: start, close: close)
        case .web: WebWorkView(model: model)
        case .filing(let page): FilingPanel(model: model, page: page)
        case .webFailures: WebWorkView(model: model, filter: .failed)
        case .webAnalysis(let rows): WebAnalysisReview(model: model, rows: rows)
        case .research(let row): WebResearchView(model: model, row: row)
        case .history(let project): ProjectHistoryMatch(model: model, project: project)
        case .ai(let rows): CollectionAIView(model: model, rows: rows, close: close)
        }
    }

    private func close() { model.collectionPanel = nil }
}
