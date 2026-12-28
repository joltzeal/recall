import Foundation
import RecallContracts
import RecallPlatform

public enum Today {
    public static let module = Module(id: "today", dependencies: ["tasks", "projects"]) { services in
        let reader = try Aggregate(services, sources: ["tasks", "projects"]) { rows in
            let today = LocalDay.key()
            return rows.filter { row in
                if row.id.feature == "projects" { return row.active }
                return row.dayGroup(on: today) != .other
            }
        }
        return Feature(id: "today", title: L10n.text("今天"), symbol: .today,
                       reader: reader, searchable: false, layout: .today)
    }

    private static let sources: [FeatureID] = ["projects", "tasks", "notes", "bookmarks"]
    public static let board = Module(id: "board", dependencies: sources) { services in
        let reader = try Aggregate(services, sources: sources)
        return Feature(id: "board", title: L10n.text("看板"), symbol: .grid,
                       reader: reader, searchable: false, layout: .board)
    }
}
