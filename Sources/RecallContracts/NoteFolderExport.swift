import Foundation

package extension Workspace {
    func exportNoteFolder(_ folder: NoteFolder, into parent: URL) async throws -> Int {
        guard parent.isFileURL, let notes = feature(.notes), let archive = noteArchive else {
            throw WorkspaceError.unavailable
        }
        let rows = try await notes.reader.list(query: "").filter { $0.noteFolderID == folder.id }
        guard try await noteFolders().contains(folder) else { throw WorkspaceError.conflict }

        let manager = FileManager.default
        let staging = parent.appendingPathComponent(".recall-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for row in rows {
            try Task.checkCancellation()
            try await exportNote(row, archive: archive, into: staging)
        }
        try Task.checkCancellation()
        let destination = availableURL(in: parent, name: folder.name, suffix: "")
        try manager.moveItem(at: staging, to: destination)
        return rows.count
    }
}

private func exportNote(_ row: WorkspaceRecord, archive: any NoteArchive, into directory: URL) async throws {
    var body = row.values["body"] ?? ""
    let assets = directory.appendingPathComponent("assets", isDirectory: true)
    let keys = NoteFile.keys(in: body)
    if !keys.isEmpty || row.imageID != nil {
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    }
    for key in keys {
        try Task.checkCancellation()
        let reference = "(\(NoteFile.scheme):\(key))"
        guard body.contains(reference) else { continue }
        let file = try await archive.file(for: row.id, key: key)
        let ext = (file.name as NSString).pathExtension
        let safe = ext.count <= 16 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let suffix = safe && !ext.isEmpty ? "." + ext : ""
        let url = availableURL(in: assets, name: key, suffix: suffix)
        try file.data.write(to: url, options: .withoutOverwriting)
        body = body.replacingOccurrences(of: reference, with: "(assets/\(url.lastPathComponent))")
    }
    if let image = row.imageID {
        let data = try await archive.image(for: row.id, key: image)
        let url = assets.appendingPathComponent(image.uuidString + ".png")
        try data.write(to: url, options: .withoutOverwriting)
        if !body.isEmpty { body += "\n\n" }
        body += "![\(L10n.text("截图"))](assets/\(url.lastPathComponent))"
    }
    let url = availableURL(in: directory, name: row.title, suffix: ".md")
    try Data(body.utf8).write(to: url, options: .withoutOverwriting)
}

private func availableURL(in directory: URL, name: String, suffix: String) -> URL {
    let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
    let clean = name.components(separatedBy: invalid).joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var stem = ""
    for character in clean {
        guard stem.utf8.count + character.utf8.count <= 180 else { break }
        stem.append(character)
    }
    if stem.isEmpty { stem = L10n.text("未命名") }
    var url = directory.appendingPathComponent(stem + suffix)
    var index = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = directory.appendingPathComponent("\(stem) \(index)\(suffix)")
        index += 1
    }
    return url
}
