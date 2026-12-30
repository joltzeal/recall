import AppKit
import RecallContracts

/// The cover always belongs to the matches. Keep the total for "3 / 100" without
/// exposing filtered-out records to batch edits, exports or model requests.
struct CollectionGroup: Identifiable {
    let members: [WorkspaceRecord]
    let total: Int
    var folder: String?

    var id: RecordID { cover.id }
    var cover: WorkspaceRecord { members[0] }
    var partial: Bool { members.count != total }
    var stacked: Bool { folder == nil && total > 1 }
    var isImageAlbum: Bool { stacked && !partial && members.allSatisfy { $0.collectionKind == .image } }
    var stackID: String? { stacked ? cover.values["stackID"] : nil }
    var countLabel: String { partial ? L10n.text("命中 %@ / %@ 项", "\(members.count)", "\(total)") : L10n.text("共 %@ 项", "\(total)") }
    var title: String {
        if let folder { return String(folder.split(separator: "/").last ?? "") }
        if stacked, let name = cover.values["stackName"],
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return cover.displayCollectionTitle
    }

    private enum Key: Hashable {
        case folder(String)
        case stack(String)
        case single(Int)
    }

    static func make(_ visible: [WorkspaceRecord], all: [WorkspaceRecord],
                     browsing parent: String? = nil) -> [CollectionGroup] {
        var counts = [String: Int]()
        for row in all {
            if let key = row.values["stackID"] { counts[key, default: 0] += 1 }
        }
        var order = [Key]()
        var groups = [Key: [WorkspaceRecord]]()
        for (index, row) in visible.enumerated() {
            let key: Key
            if let parent, let path = row.values["collectionFolder"],
               let child = CollectionFolder.child(in: parent, path: path) {
                key = .folder(child)
            } else if let stack = row.values["stackID"] {
                key = .stack(stack)
            } else {
                order.append(.single(index))
                continue
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(row)
        }
        return order.compactMap { key in
            if case .single(let index) = key { return CollectionGroup(members: [visible[index]], total: 1) }
            guard let rows = groups[key] else { return nil }
            if case .folder(let path) = key {
                return CollectionGroup(members: rows, total: rows.count, folder: path)
            }
            guard case .stack(let stack) = key else { return nil }
            let ordered = rows.sorted { left, right in
                let a = Int(left.value("stackOrder")) ?? 0
                let b = Int(right.value("stackOrder")) ?? 0
                return a == b ? left.id.key.uuidString < right.id.key.uuidString : a < b
            }
            return CollectionGroup(members: ordered, total: counts[stack] ?? ordered.count)
        }
    }
}

enum CollectionFolder {
    static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    static func child(in parent: String, path: String) -> String? {
        let prefix = parent.isEmpty ? "" : parent + "/"
        let path = CollectionFilters.path(path)
        guard path.hasPrefix(prefix), let name = path.dropFirst(prefix.count).split(separator: "/").first else {
            return nil
        }
        return prefix + name
    }

    private static func children(in parent: String, all: [WorkspaceRecord]) -> Set<String> {
        Set(all.compactMap { row in
            row.values["collectionFolder"].flatMap { child(in: parent, path: $0) }
        })
    }

    static func destination(for target: CollectionGroup, all: [WorkspaceRecord]) -> String {
        if let folder = target.folder { return folder }
        let parent = CollectionFilters.path(target.cover.value("collectionFolder"))
        let existing = children(in: parent, all: all)
        let title = target.isImageAlbum ? target.title.replacingOccurrences(of: "/", with: "·") : L10n.text("新建文件夹")
        let base = (parent.isEmpty ? "" : parent + "/") + title
        var path = base
        var suffix = 2
        while existing.contains(path) {
            path = base + " \(suffix)"
            suffix += 1
        }
        return path
    }

    static func drop(_ moving: [WorkspaceRecord], onto target: CollectionGroup, path: String) -> [Draft] {
        let existing = Set(target.members.map(\.id))
        let incoming = moving.filter { !existing.contains($0.id) }
        guard !incoming.isEmpty else { return [] }
        let rows = target.folder == nil ? target.members + incoming : incoming
        return CollectionChange.folder(path).drafts(rows)
    }

    static func newPath(parent: String, name input: String, all: [WorkspaceRecord]) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else {
            throw WorkspaceError.invalid(L10n.text("请输入不含斜杠的文件夹名称。"))
        }
        let next = parent.isEmpty ? name : parent + "/" + name
        guard !children(in: parent, all: all).contains(next) else {
            throw WorkspaceError.invalid(L10n.text("已存在同名文件夹。"))
        }
        return next
    }

    static func rename(_ group: CollectionGroup, to input: String, all: [WorkspaceRecord]) throws -> [Draft] {
        guard let path = group.folder else { throw WorkspaceError.unavailable }
        let next = try newPath(parent: parent(of: path), name: input, all: all)
        return group.members.map { row in
            var draft = Draft(editing: row)
            draft.folderRename = (path, next)
            let original = CollectionFilters.path(row.value("collectionFolder"))
            draft.values["collectionFolder"] = next + original.dropFirst(path.count)
            return draft
        }
    }
}

enum CollectionChange {
    case editTags(add: [String], remove: Set<String>)
    case folder(String)
    case project(UUID?)
    case rating(Int)
    case unstack

    static func tags(_ input: String, remove: Bool) -> Self {
        let words = NoteTags.parse(input)
        return .editTags(add: remove ? [] : words, remove: remove ? Set(words.map { $0.lowercased() }) : [])
    }

    func drafts(_ rows: [WorkspaceRecord]) -> [Draft] {
        rows.compactMap { row in
            var draft = Draft(editing: row)
            switch self {
            case .editTags(let add, let remove):
                let actual = row.collectionTags
                let existing = Set(actual.map { $0.lowercased() })
                let adding = add.filter { !existing.contains($0.lowercased()) }
                let hiding = actual.filter { remove.contains($0.lowercased()) }
                guard !adding.isEmpty || !hiding.isEmpty else { return nil }
                let targets = Set((adding + hiding).map { $0.lowercased() })
                let tags = row.tags.filter { !targets.contains($0.lowercased()) } + adding
                let hidden = NoteTags.parse(row.value("excludedTags")).filter {
                    !targets.contains($0.lowercased())
                } + hiding
                draft.values["tags"] = tags.isEmpty ? nil : tags.joined(separator: " ")
                draft.values["excludedTags"] = hidden.isEmpty ? nil : hidden.joined(separator: " ")
            case .folder(let name):
                let path = name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.joined(separator: "/")
                draft.values["collectionFolder"] = path.isEmpty ? nil : path
            case .project(let id):
                draft.values["projectID"] = id?.uuidString
            case .rating(let number):
                draft.values["rating"] = number == 0 ? nil : String(number)
            case .unstack:
                for key in ["stackID", "stackName", "stackOrder"] { draft.values[key] = nil }
            }
            return draft
        }
    }
}

extension Workbench {
    @discardableResult
    func applyCollectionEdits(_ drafts: [Draft]) async throws -> [WorkspaceRecord] {
        guard !drafts.isEmpty, let reader = workspace.collectionReader else { throw WorkspaceError.unavailable }
        let originals = try await reader.records(keys: Set(drafts.map(\.id.key)))
        let before = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        let saved = try await workspace.organizeCollection(drafts)
        collectionUndo = zip(drafts, saved).compactMap { pending, updated in
            guard let prior = before[updated.id] else { return nil }
            var undo = Draft(editing: updated)
            if let rename = pending.folderRename { undo.folderRename = (rename.to, rename.from) }
            for key in Set(prior.values.keys).union(pending.values.keys) where prior.values[key] != pending.values[key] {
                undo.values[key] = prior.values[key]
            }
            return undo
        }
        reflectEdits(saved)
        return saved
    }

    // The next keystroke can arrive before the full library reload completes.
    private func reflectEdits(_ saved: [WorkspaceRecord]) {
        let replacements = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        if let id = current?.id, let updated = replacements[id] { current = updated }
        if active?.layout == .bookmarks, !rows.isEmpty {
            rows = rows.map { replacements[$0.id] ?? $0 }
        }
        refresh()
    }

    @discardableResult
    func updateStack(_ members: [WorkspaceRecord], name: String,
                     removing: Set<RecordID> = []) async throws -> [WorkspaceRecord] {
        let remaining = members.filter { !removing.contains($0.id) }
        let prior = members.first?.values["stackID"]
        let same = members.allSatisfy { $0.values["stackID"] == prior }
        let id = same ? prior ?? UUID().uuidString : UUID().uuidString
        let label = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        var drafts = CollectionChange.unstack.drafts(members)
        if remaining.count > 1 {
            var position = 0
            for index in drafts.indices where !removing.contains(drafts[index].id) {
                drafts[index].values["stackID"] = id
                drafts[index].values["stackName"] = label.isEmpty ? nil : label
                drafts[index].values["stackOrder"] = String(position)
                position += 1
            }
        }
        return try await applyCollectionEdits(drafts).filter { !removing.contains($0.id) }
    }

    func editCollection(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch {
                refresh()
                notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("整理失败，请刷新后重试。")
            }
        }
    }

    func changeCollection(_ rows: [WorkspaceRecord], _ change: CollectionChange) {
        editCollection {
            try await self.applyCollectionEdits(change.drafts(rows))
            self.notice = L10n.text("已整理 %@ 项", "\(rows.count)")
        }
    }

    func undoCollectionEdit() {
        let pending = collectionUndo
        editCollection {
            let restored = try await self.workspace.organizeCollection(pending)
            self.collectionUndo = []
            self.reflectEdits(restored)
            self.notice = L10n.text("已撤销上次整理")
        }
    }

    func exportCollection(_ rows: [WorkspaceRecord]) {
        guard let url = RecallFilePanel.open(.directory, prompt: L10n.text("导出到此文件夹"), createDirectories: true).first,
              let reader = workspace.collectionReader else { return }
        editCollection {
            let count = try await CollectionExport.write(rows, reader: reader, to: url)
            self.notice = L10n.text("已导出 %@ 项", "\(count)")
        }
    }
}

enum CollectionExport {
    private struct Filenames {
        let originals: Set<String>
        var nextNumber = [String: Int]()

        init(_ rows: [WorkspaceRecord]) {
            originals = Set(rows.compactMap { row in
                guard row.collectionKind != .folder else { return nil }
                return CollectionFilename.leaf(row.values["assetName"])?.lowercased()
            })
        }

        mutating func destination(_ name: String, in folder: URL, original: Bool = false) -> URL {
            let key = name.lowercased()
            var number = nextNumber[key] ?? 1
            while true {
                let candidate = Self.filename(name, number: number)
                let url = folder.appending(component: candidate, directoryHint: .notDirectory)
                // A generated suffix must not take another original's name later in the batch.
                let reserved = (!original || number > 1) && originals.contains(candidate.lowercased())
                if !reserved && !FileManager.default.fileExists(atPath: url.path) {
                    if original { nextNumber[key] = number + 1 }
                    return url
                }
                number += 1
            }
        }

        private static func filename(_ name: String, number: Int) -> String {
            let suffix = number == 1 ? "" : " (\(number))"
            if suffix.isEmpty && name.utf16.count <= 255 { return name }
            let ext = (name as NSString).pathExtension
            let budget = 255 - suffix.utf16.count
            let ending = ext.isEmpty || ext.utf16.count + 1 >= budget ? "" : "." + ext
            var remaining = budget - ending.utf16.count
            let stem = name.dropLast(ending.count).prefix { character in
                remaining -= character.utf16.count
                return remaining >= 0
            }
            return (stem.isEmpty ? "_" : String(stem)) + suffix + ending
        }
    }

    static func write(_ rows: [WorkspaceRecord], reader: any CollectionReading, to directory: URL) async throws -> Int {
        let manager = FileManager.default
        let folder = directory.appending(path: "Recall-" + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var filenames = Filenames(rows)
        var count = 0
        do {
            for row in rows {
                try Task.checkCancellation()
                let name = CollectionFilename.leaf(row.values["assetName"]) ?? CollectionFilename.leaf(row.title) ?? L10n.text("附件")
                let prefix = String(count + 1) + "-" + String(name.prefix(48))
                if row.collectionKind == .folder || row.values["url"] != nil {
                    let address: String
                    if let link = row.values["url"] { address = link }
                    else { address = try await reader.folder(for: row.id).absoluteString }
                    let data = try PropertyListEncoder().encode(["URL": address])
                    let destination = filenames.destination(prefix + ".webloc", in: folder)
                    try data.write(to: destination, options: .withoutOverwriting)
                } else if row.values["assetName"] == nil, let body = row.values["body"] {
                    let destination = filenames.destination(prefix + ".txt", in: folder)
                    try Data(body.utf8).write(to: destination, options: .withoutOverwriting)
                } else {
                    try await reader.export(row.id, to: filenames.destination(name, in: folder, original: true))
                }
                count += 1
            }
            return count
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}
