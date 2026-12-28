import RecallContracts
import RecallPlatform

public enum Inbox {
    private static let inputs: [FeatureID] = ["tasks", "notes", "bookmarks"]
    public static let module = Module(id: "inbox", dependencies: inputs) { services in
        let reader = try Aggregate(services, sources: inputs) { rows in
            rows.filter { $0.resourceProjects.isEmpty && $0.stage != .completed }
        }
        let counters = try inputs.map { id -> any InboxCounting in
            guard let counter = services.readers[id] as? any InboxCounting else {
                throw WorkspaceError.invalidRegistration(id.value)
            }
            return counter
        }
        return Feature(id: "inbox", title: L10n.text("收集箱"), symbol: .inbox,
                       reader: reader, searchable: false, layout: .inbox) {
            var count = 0
            for counter in counters { count += try await counter.inboxCount() }
            return count
        }
    }
}
