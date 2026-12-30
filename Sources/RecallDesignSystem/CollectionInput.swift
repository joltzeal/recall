import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecallContracts

private struct ExternalCollectionDrop: DropDelegate {
    @Binding var targeted: Bool
    let accept: ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: ["local.recall.collection-stack", "local.recall.kanban-card"])
    }

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard validateDrop(info: info) else { return false }
        return accept(info.itemProviders(for: CollectionIntake.types))
    }
}

extension View {
    func collectionDrop(_ targeted: Binding<Bool>, accept: @escaping ([NSItemProvider]) -> Bool) -> some View {
        onDrop(of: CollectionIntake.types, delegate: ExternalCollectionDrop(targeted: targeted, accept: accept))
    }
}

enum CollectionFilename {
    // Names can also come from older records or from another platform's full path.
    static func leaf(_ value: String?) -> String? {
        guard let name = value?.components(separatedBy: CharacterSet(charactersIn: "/\\")).last else { return nil }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.utf8.contains(0) else { return nil }
        return name
    }

    static func sourceName(_ address: String?) -> String? {
        guard let address, let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme),
              !url.hasDirectoryPath else { return nil }
        return leaf(url.lastPathComponent)
    }

    private static func format(_ name: String) -> UTType? {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? nil : UTType(filenameExtension: ext)
    }

    static func matches(_ name: String, type: UTType) -> Bool {
        guard let declared = format(name) else { return false }
        return declared.conforms(to: type) || type.conforms(to: declared)
    }

    static func attachment(type: UTType, suggested: String?, sources: [String], fallback: String) -> String {
        let suffix = type.preferredFilenameExtension ?? "bin"
        if let suggested {
            return (suggested as NSString).pathExtension.isEmpty ? suggested + "." + suffix : suggested
        }
        if let name = sources.first(where: { matches($0, type: type) }) { return name }
        // A browser can offer only a re-encoded copy of the original image.
        if type.conforms(to: .image), let image = sources.first(where: { format($0)?.conforms(to: .image) == true }) {
            return (image as NSString).deletingPathExtension + "." + suffix
        }
        return fallback + "." + suffix
    }
}

@MainActor
enum CollectionIntake {
    nonisolated static let types: [UTType] = [.fileURL, .image, .pdf, .url, .plainText, .text, .data]

    static func files(multiple: Bool) -> [CollectionInput] {
        RecallFilePanel.open(.filesAndDirectories, prompt: multiple ? L10n.text("收藏") : L10n.text("选择"), multiple: multiple)
            .map(CollectionInput.file)
    }

    private static func localFile(_ value: String?, allowPath: Bool = false) -> URL? {
        guard let value else { return nil }
        if allowPath && value.hasPrefix("/") { return URL(fileURLWithPath: value) }
        guard value.lowercased().hasPrefix("file:") else { return nil }
        // Some providers send an unescaped file path in URL.dataRepresentation.
        // Decode it as a path so a literal percent cannot double-escape the next delimiter.
        if value.hasPrefix("file:///"), URL(string: value, encodingInvalidCharacters: false) == nil {
            return URL(fileURLWithPath: String(value.dropFirst("file://".count)))
        }
        let escaped = value.replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: "?", with: "%3F")
        return URL(string: escaped)
    }

    private static func transferURL(_ data: Data, type: UTType) -> URL? {
        let string = String(data: data, encoding: .utf8)
        return localFile(string, allowPath: type.conforms(to: .fileURL))
            ?? URL(dataRepresentation: data, relativeTo: nil)
    }

    static func clipboard(_ board: NSPasteboard = .general) -> [CollectionInput] {
        guard !VaultClipboard.protected(board) else { return [] }
        let items = board.pasteboardItems ?? []
        // Older Finder writers put the whole selection in a single property list.
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if !items.contains(where: { $0.types.contains(.fileURL) }),
           let paths = board.propertyList(forType: filenames) as? [String] {
            let files = paths.filter { $0.hasPrefix("/") }.map { CollectionInput.file(URL(fileURLWithPath: $0)) }
            if !files.isEmpty { return files }
        }
        return items.compactMap { item in
            if let file = localFile(item.string(forType: .fileURL), allowPath: true) { return .file(file) }
            let address = item.string(forType: .URL)
            if let file = localFile(address) { return .file(file) }
            let string = item.string(forType: .string)
            let sources = [
                CollectionFilename.sourceName(address), CollectionFilename.sourceName(string),
                CollectionFilename.leaf(item.string(forType: .init("public.url-name")))
            ].compactMap { $0 }
            var media = item.types.compactMap { UTType($0.rawValue) }.filter {
                $0.conforms(to: .image) || $0 == .pdf
            }
            if let index = media.firstIndex(where: { type in sources.contains { CollectionFilename.matches($0, type: type) } }) {
                media.swapAt(0, index)
            }
            for format in media {
                if let data = item.data(forType: .init(format.identifier)) {
                    let name = CollectionFilename.attachment(type: format, suggested: nil,
                                                             sources: sources, fallback: L10n.text("剪贴板"))
                    return .data(data, name: name)
                }
            }
            if let text = address ?? string { return .text(text) }
            if let rtf = item.data(forType: .rtf),
               let string = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string { return .text(string) }
            for type in item.types {
                if let format = UTType(type.rawValue), format.conforms(to: .data),
                   format.preferredFilenameExtension != nil, let data = item.data(forType: type) {
                    let name = CollectionFilename.attachment(type: format, suggested: nil,
                                                             sources: sources, fallback: L10n.text("剪贴板"))
                    return .data(data, name: name)
                }
            }
            return nil
        }
    }

    // Start each transfer before the drop handler returns, even during a batch import.
    static func receive(_ provider: NSItemProvider) -> @MainActor () async throws -> CollectionInput {
        let offered = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let suggested = CollectionFilename.sourceName(provider.suggestedName) ?? CollectionFilename.leaf(provider.suggestedName)
        let media = offered.filter { $0.conforms(to: .image) || $0 == .pdf }
        let preferred = suggested.flatMap { name in media.first { CollectionFilename.matches(name, type: $0) } }
        guard let type = offered.first(where: { $0.conforms(to: .fileURL) }) ?? preferred
                ?? types.compactMap({ desired in offered.first { $0.conforms(to: desired) } }).first else {
            return { throw WorkspaceError.unavailable }
        }
        // Browsers offer a URL alongside image bytes. Only a local URL supersedes the image.
        let link = offered.first { $0.conforms(to: .url) } ?? offered.first { $0.conforms(to: .plainText) }
        let metadata = media.contains(type) ? link : nil
        let address = metadata.map { dataTransfer(provider, type: $0) }
        let binary = !type.conforms(to: .url) && !type.conforms(to: .plainText) && type != .text
        let useFile = binary && suggested == nil && address == nil
        let transfer = useFile ? fileTransfer(provider, type: type) : dataTransfer(provider, type: type)
        return {
            var urlIterator = address?.makeAsyncIterator()
            let info = await urlIterator?.next()
            let url = info.flatMap { transferURL($0.data, type: .url) }
            if metadata?.conforms(to: .url) == true, let url, url.isFileURL { return .file(url) }
            var iterator = transfer.makeAsyncIterator()
            var payload = await iterator.next()
            if payload == nil && useFile {
                var fallback = dataTransfer(provider, type: type).makeAsyncIterator()
                payload = await fallback.next()
            }
            guard let payload else { throw WorkspaceError.unavailable }
            let sources = [CollectionFilename.sourceName(url?.absoluteString), payload.name].compactMap { $0 }
            return decode(payload.data, type: type, suggestedName: suggested, sources: sources)
        }
    }

    private typealias Payload = (data: Data, name: String?)

    private static func dataTransfer(_ provider: NSItemProvider, type: UTType) -> AsyncStream<Payload> {
        AsyncStream { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { bytes, _ in
                if let bytes { continuation.yield((bytes, nil)) }
                continuation.finish()
            }
        }
    }

    private static func fileTransfer(_ provider: NSItemProvider, type: UTType) -> AsyncStream<Payload> {
        AsyncStream { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                defer { continuation.finish() }
                // The provider owns this temporary URL only for the duration of the callback.
                guard let url, url.isFileURL,
                      let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let data = try? Data(contentsOf: url) else { return }
                let stem = url.deletingPathExtension().lastPathComponent
                let temporary = UUID(uuidString: stem) != nil || stem.hasPrefix("NSItemProvider")
                continuation.yield((data, temporary ? nil : CollectionFilename.leaf(url.lastPathComponent)))
            }
        }
    }

    private static func decode(_ data: Data, type: UTType, suggestedName: String?, sources: [String]) -> CollectionInput {
        if type.conforms(to: .url), let url = transferURL(data, type: type) {
            return url.isFileURL ? .file(url) : .text(url.absoluteString)
        }
        if type.conforms(to: .plainText) || type == .text {
            let encoding: String.Encoding = type == .utf16PlainText || type == .utf16ExternalPlainText ? .utf16 : .utf8
            if let text = String(data: data, encoding: encoding) { return .text(text) }
        }
        let name = CollectionFilename.attachment(type: type, suggested: suggestedName, sources: sources,
                                                 fallback: type.conforms(to: .image) ? L10n.text("图片") : L10n.text("附件"))
        return .data(data, name: name)
    }
}

struct CollectionBatch: Sendable {
    static let stackingKey = "recall.collections.autoStack"
    let id = UUID().uuidString
    let date = Date()
    let stack: String?
    let folder: String?

    init(count: Int, autoStack: Bool, folder: String? = nil) {
        stack = count > 1 && autoStack ? UUID().uuidString : nil
        self.folder = folder
    }

    func stamp(_ draft: inout Draft, position: Int) {
        draft.values["batchID"] = id
        draft.values["batchDate"] = String(date.timeIntervalSince1970)
        draft.values["collectionFolder"] = folder
        if let stack {
            draft.values["stackID"] = stack
            draft.values["stackOrder"] = String(position)
        }
    }
}

@MainActor @Observable
final class CollectionImporter {
    private(set) var pending = 0
    private(set) var failure: String?
    var recentWeb: RecordID?
    private(set) var duplicate: WorkspaceRecord?
    private(set) var duplicates = 0
    private struct Retry {
        let source: CollectionInput
        let batch: CollectionBatch
        let index: Int
    }
    private var retries = [Retry]()
    private var hasPendingMedia = false
    private var imported = 0
    var hasResult: Bool { failure != nil || duplicate != nil || duplicates > 0 }
    var failed: [CollectionInput] { retries.map(\.source) }

    func clear() {
        failure = nil
        retries.removeAll()
        duplicate = nil
        duplicates = 0
    }

    func submit(_ inputs: [CollectionInput], model: Workbench) {
        guard !inputs.isEmpty else {
            model.notice = L10n.text("剪贴板中没有可收藏的内容。")
            return
        }
        run(inputs.count, model: model) { inputs[$0] }
    }

    func retry(model: Workbench) {
        let items = retries
        clear()
        run(items.count, model: model, retry: items) { items[$0].source }
    }

    func drop(_ providers: [NSItemProvider], model: Workbench) {
        let transfers = providers.map(CollectionIntake.receive)
        run(transfers.count, model: model) { try await transfers[$0]() }
    }

    private func run(_ count: Int, model: Workbench, retry: [Retry] = [],
                     input: @escaping @MainActor (Int) async throws -> CollectionInput) {
        if pending == 0 && retries.isEmpty { clear() }
        recentWeb = nil
        pending += count
        let automatic = UserDefaults.standard.object(forKey: CollectionBatch.stackingKey) as? Bool ?? true
        let folder = model.route.collectionFilters.folder
        let batch = CollectionBatch(count: count, autoStack: automatic, folder: folder)
        Task {
            await model.workspace.intelligence.beginImport()
            var saved = 0
            var hashes = Set(model.rows.compactMap { $0.values["assetHash"] })
            var lastRefresh = ContinuousClock.now
            for index in 0..<count {
                defer { pending -= 1 }
                var source: Retry?
                do {
                    let item = try await input(index)
                    let entry = retry.isEmpty ? Retry(source: item, batch: batch, index: index) : retry[index]
                    source = entry
                    var draft = try await model.workspace.collectionDraft(item)
                    entry.batch.stamp(&draft, position: entry.index)
                    let row = try await model.workspace.save(draft)
                    if count == 1, row.webResource != nil { recentWeb = row.id }
                    if let hash = row.values["assetHash"], !hashes.insert(hash).inserted { duplicates += 1 }
                    if row.values["mediaPending"] != nil { hasPendingMedia = true }
                    saved += 1
                    if saved == 1 || lastRefresh.duration(to: .now) > .milliseconds(400) {
                        model.refresh()
                        lastRefresh = .now
                    }
                } catch let match as DuplicateBookmark {
                    duplicate = match.existing
                } catch {
                    if let source { retries.append(source) }
                    failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("无法导入，请检查文件是否可读。")
                }
            }
            await model.workspace.intelligence.finishImport()
            if saved > 0 { model.refresh() }
            imported += saved
            guard pending == 0 else { return }
            if failure != nil {
                model.notice = L10n.text("导入遇到问题，请查看导入结果")
            } else if duplicates > 0 {
                model.notice = L10n.text("已收藏 %@ 项，其中 %@ 项重复", "\(imported)", "\(duplicates)")
            } else if duplicate != nil {
                model.notice = L10n.text("链接已收藏，可从导入结果打开")
            } else if imported > 0 {
                model.notice = imported == 1 ? L10n.text("已收藏") : L10n.text("已收藏 %@ 项", "\(imported)")
            }
            imported = 0
            if hasPendingMedia {
                hasPendingMedia = false
                await model.workspace.processing.start()
            }
        }
    }
}
