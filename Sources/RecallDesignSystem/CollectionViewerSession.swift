import Foundation
import RecallContracts

struct CollectionViewerLayout: Equatable {
    static let headerHeight: CGFloat = 54
    static let filmstripHeight: CGFloat = 76

    let aspect: CGFloat?
    let hasFilmstrip: Bool

    // Before attachment any visible workspace can own the sheet. Once attached
    // the only candidate is the actual parent, even if another window is key.
    static func availableSize(for parents: [(content: CGSize, screen: CGSize?)]) -> CGSize {
        var available: CGSize?
        for (content, screen) in parents where content.width > 0 && content.height > 0 {
            let limit = available ?? content
            let visible = screen ?? content
            available = CGSize(
                width: min(content.width, visible.width, limit.width),
                height: min(content.height, visible.height, limit.height)
            )
        }
        // Allow for the title bar at the workspace's minimum 760 × 540 frame.
        return available ?? CGSize(width: 760, height: 480)
    }

    func size(in available: CGSize) -> CGSize {
        let height = floor(available.height * 0.88)
        let availableWidth = floor(available.width * 0.9)
        let mediaHeight = max(0, height - Self.headerHeight - (hasFilmstrip ? Self.filmstripHeight : 0))
        // Leave room for the controls on narrow images and for a readable article without a known ratio.
        let width = aspect.map { (mediaHeight * $0).rounded() }
            ?? ControlMetrics.readingWidth + 2 * ControlMetrics.readingGap
        return CGSize(width: min(availableWidth, max(360, width)), height: height)
    }
}

/// Keep a frozen browse order while the library refreshes in the background.
struct CollectionViewerSession {
    private(set) var rows: [WorkspaceRecord]
    private(set) var index: Int
    private var measuredAspects: [RecordID: CGFloat] = [:]

    init(rows: [WorkspaceRecord], start: RecordID) {
        self.rows = rows
        index = rows.firstIndex { $0.id == start } ?? 0
    }

    var current: WorkspaceRecord? { rows.indices.contains(index) ? rows[index] : nil }
    var name: String { rows.first?.values["stackName"] ?? "" }

    // Browsing order is frozen, but tags, annotations and web jobs can change any member.
    mutating func refresh(from library: [WorkspaceRecord], detail: WorkspaceRecord?) {
        let ids = Set(rows.map(\.id))
        var latest = [RecordID: WorkspaceRecord]()
        for row in library where ids.contains(row.id) { latest[row.id] = row }
        if let detail, detail.revision > (latest[detail.id]?.revision ?? -1) { latest[detail.id] = detail }
        for index in rows.indices {
            let snapshot = rows[index]
            if let row = latest[snapshot.id], row.revision > snapshot.revision {
                rows[index] = row
            }
        }
    }
    func caption(for row: WorkspaceRecord) -> String {
        guard !name.isEmpty else { return row.collectionCaption }
        let title = row.displayCollectionTitle
        if name == title { return row.title == title ? row.collectionCaption : row.title }
        if row.title == title || row.title == name { return name }
        return name + " · " + row.title
    }

    var layout: CollectionViewerLayout {
        let aspect: CGFloat?
        if let current, [.image, .video, .pdf].contains(current.collectionKind) {
            aspect = current.collectionAspect ?? measuredAspects[current.id]
        } else {
            aspect = nil
        }
        return CollectionViewerLayout(aspect: aspect, hasFilmstrip: rows.count > 1)
    }

    mutating func measured(_ size: CGSize, for id: RecordID) {
        guard current?.id == id, size.width > 0, size.height > 0 else { return }
        let aspect = size.width / size.height
        guard aspect.isFinite, aspect > 0, measuredAspects[id] != aspect else { return }
        measuredAspects[id] = aspect
    }

    func isCompleteStack(in library: [WorkspaceRecord]) -> Bool {
        guard rows.count > 1, let stack = rows.first?.values["stackID"], !stack.isEmpty,
              rows.allSatisfy({ $0.values["stackID"] == stack }) else { return false }
        let members = library.filter { $0.values["stackID"] == stack }
        return members.count == rows.count && Set(members.map(\.id)) == Set(rows.map(\.id))
    }

    mutating func select(_ id: RecordID) {
        if let next = rows.firstIndex(where: { $0.id == id }) { index = next }
    }

    mutating func advance(_ direction: Int) {
        guard rows.count > 1 else { return }
        index = (index + rows.count + direction % rows.count) % rows.count
    }

    func moving(_ id: RecordID, to target: Int) -> [WorkspaceRecord]? {
        guard rows.indices.contains(target), let from = rows.firstIndex(where: { $0.id == id }),
              from != target else { return nil }
        var result = rows
        let row = result.remove(at: from)
        result.insert(row, at: target)
        return result
    }

    mutating func accept(_ saved: [WorkspaceRecord]) {
        let selected = current?.id
        rows = saved
        index = rows.firstIndex { $0.id == selected } ?? max(0, min(index, rows.count - 1))
    }
}

/// Ownership lasts as long as a native preview uses its exported original.
final class CollectionViewerFile: Sendable {
    let url: URL
    private let directory: URL

    init(name: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "RecallPreview-" + UUID().uuidString, directoryHint: .isDirectory)
        let suffix = (name as NSString).pathExtension
        let valid = !suffix.isEmpty && suffix.count <= 32 && suffix.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber)
        }
        url = directory.appending(path: valid ? "preview." + suffix : "preview")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    static func load(_ row: WorkspaceRecord, reader: any CollectionReading) async throws -> CollectionViewerFile {
        try Task.checkCancellation()
        guard let name = row.values["assetName"], row.collectionKind != .folder else {
            throw WorkspaceError.unavailable
        }
        let file = try CollectionViewerFile(name: name)
        try await reader.export(row.id, to: file.url)
        try Task.checkCancellation()
        return file
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
