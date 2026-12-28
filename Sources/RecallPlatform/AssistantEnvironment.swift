import Foundation
import RecallContracts

package enum AssistantEnvironment {
    package static var disabledTools: Set<String> {
        guard let data = UserDefaults.standard.data(forKey: "recall.plugins.disabled") else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    package static func diskSpace() throws -> String {
        let values = try URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityKey, .volumeTotalCapacityKey
        ])
        guard let available = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity else {
            throw WorkspaceError.invalid(L10n.text("无法读取系统盘容量。"))
        }
        let free = ByteCountFormatter.string(fromByteCount: Int64(available), countStyle: .file)
        let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return "可用 \(free) · 总容量 \(size)"
    }
}
