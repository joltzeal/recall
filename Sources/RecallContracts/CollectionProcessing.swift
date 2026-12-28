import Foundation

public struct CollectionProcessingOptions: Sendable, Equatable {
    public enum Key {
        public static let ocr = "recall.collections.ocr"
        public static let visual = "recall.collections.visual"
        public static let colors = "recall.collections.colors"
        public static let video = "recall.collections.video"
        public static let pdf = "recall.collections.pdf"
        public static let paused = "recall.collections.paused"
        public static let duplicates = "recall.collections.detectDuplicates"
    }

    public var ocr = true
    public var visual = false
    public var colors = true
    public var video = true
    public var pdf = true
    public var paused = false
    public var duplicates = true

    public init() {}

    public static func stored() -> Self {
        let defaults = UserDefaults.standard
        var value = Self()
        value.ocr = defaults.object(forKey: Key.ocr) as? Bool ?? true
        value.visual = defaults.bool(forKey: Key.visual)
        value.colors = defaults.object(forKey: Key.colors) as? Bool ?? true
        value.video = defaults.object(forKey: Key.video) as? Bool ?? true
        value.pdf = defaults.object(forKey: Key.pdf) as? Bool ?? true
        value.paused = defaults.bool(forKey: Key.paused)
        value.duplicates = defaults.object(forKey: Key.duplicates) as? Bool ?? true
        return value
    }
}

public protocol CollectionMediaAnalyzing: CollectionProvider {
    var options: CollectionProcessingOptions { get }
    func recognize(_ preview: Data, ocr: Bool, visual: Bool) async throws -> Values
}

/// The stored original is immutable. Each derived update still uses the owner's revision check.
public actor CollectionProcessing {
    public struct Status: Sendable, Equatable {
        public var running = false
        public var paused = false
        public var remaining = 0
        public var completed = 0
        public var limited = 0
        public var failed = 0

        public init() {}
    }

    private let reader: (any CollectionReading)?
    private let writer: (any RecordWriter)?
    private let media: (any CollectionMediaAnalyzing)?
    private let intelligence: CollectionIntelligence?
    private var worker: Task<Void, Never>?
    private var rescan = false
    private var backfill = false
    private var observers = [UUID: AsyncStream<Status>.Continuation]()
    public private(set) var status = Status()

    public init(owner: Feature?, media: (any CollectionMediaAnalyzing)?) {
        self.init(owner: owner, media: media, intelligence: nil)
    }

    init(owner: Feature?, media: (any CollectionMediaAnalyzing)?, intelligence: CollectionIntelligence?) {
        self.intelligence = intelligence
        reader = owner?.reader as? any CollectionReading
        writer = owner?.writer
        self.media = media
        status.paused = media?.options.paused ?? false
    }

    public func changes() -> AsyncStream<Status> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Status>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield(status)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func notify() {
        for continuation in observers.values { continuation.yield(status) }
    }

    public func pause() {
        status.paused = true
        worker?.cancel()
        notify()
    }

    public func resume() {
        status.paused = false
        start()
    }

    public func start(backfill: Bool = false) {
        self.backfill = self.backfill || backfill
        guard !status.paused, let reader, let media, writer != nil else { return }
        rescan = true
        guard worker == nil else { return }
        status = Status()
        status.running = true
        notify()
        worker = Task(priority: .utility) { await drain(reader, media) }
    }

    public func waitUntilIdle() async {
        while let worker { await worker.value }
    }

    private func drain(_ reader: any CollectionReading, _ media: any CollectionMediaAnalyzing) async {
        while rescan && !Task.isCancelled {
            rescan = false
            let includeOld = backfill
            backfill = false
            do {
                let options = media.options
                let work = try await reader.list(query: "").reversed().filter {
                    Self.needsProcessing($0, options, backfill: includeOld)
                }.map(\.id)
                status.remaining = work.count
                notify()
                for id in work {
                    try Task.checkCancellation()
                    do {
                        if let current = try await reader.records(keys: [id.key]).first,
                           Self.needsProcessing(current, media.options, backfill: includeOld) {
                            let saved = try await process(current, rebuild: includeOld && Self.missingMetadata(current, media.options))
                            if saved.values["ocrFallback"] != nil { status.limited += 1 }
                            status.completed += 1
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { status.failed += 1 }
                    status.remaining -= 1
                    notify()
                }
            } catch is CancellationError { backfill = backfill || includeOld }
            catch { status.failed += 1 }
        }
        worker = nil
        status.running = false
        notify()
        if rescan && !status.paused { start() }
    }

    private static func supported(_ row: WorkspaceRecord) -> Bool {
        row.values["assetName"] != nil && row.values["url"] == nil &&
            ![.folder, .text, .web, .repository].contains(row.collectionKind)
    }

    private static func missingMetadata(_ row: WorkspaceRecord, _ options: CollectionProcessingOptions) -> Bool {
        let fields = row.values
        if fields["mediaVersion"] != "1" || (options.duplicates && fields["assetHash"] == nil) { return true }
        switch row.collectionKind {
        case .image: return options.colors && fields["paletteDone"] == nil
        case .video:
            return options.video && (fields["videoFrameDone"] == nil || (options.colors && fields["paletteDone"] == nil))
        case .pdf: return options.pdf && fields["pdfTextDone"] == nil
        default: return false
        }
    }

    private static func needsProcessing(_ row: WorkspaceRecord, _ options: CollectionProcessingOptions,
                                        backfill: Bool) -> Bool {
        guard supported(row) else { return false }
        if backfill && missingMetadata(row, options) { return true }
        guard row.collectionKind == .image, row.values["previewAspect"] != nil,
              row.values["mediaPending"] != nil || backfill else { return false }
        return (options.ocr && row.values["ocrDone"] == nil) ||
               (options.visual && row.values["visualDone"] == nil)
    }

    @discardableResult
    public func rebuild(_ records: [WorkspaceRecord]) async throws -> [WorkspaceRecord] {
        guard let reader else { throw WorkspaceError.unavailable }
        var result = [WorkspaceRecord]()
        var seen = Set<RecordID>()
        for row in records where Self.supported(row) && seen.insert(row.id).inserted {
            try Task.checkCancellation()
            guard let current = try await reader.records(keys: [row.id.key]).first,
                  current.id == row.id, current.revision == row.revision else { throw WorkspaceError.conflict }
            result.append(try await process(current, rebuild: true, previewOnly: true))
        }
        return result
    }

    private func process(_ row: WorkspaceRecord, rebuild: Bool, previewOnly: Bool = false) async throws -> WorkspaceRecord {
        guard let reader, let writer, let media else { throw WorkspaceError.unavailable }
        var draft = Draft(editing: row)
        draft.preservesUpdateDate = true
        if rebuild {
            let material = try await regenerate(row, reader: reader, media: media)
            for (key, value) in material.fields where key != "collectionKind" && key != "assetName" {
                draft.values[key] = value
            }
            draft.preview = material.preview
        }
        if row.collectionKind == .image, draft.preview != nil || row.values["previewAspect"] != nil {
            let options = media.options
            let ocr = options.ocr && draft.values["ocrDone"] == nil
            let visual = options.visual && draft.values["visualDone"] == nil
            if !ocr && !visual {
                draft.values["mediaPending"] = nil
            } else if previewOnly {
                draft.values["mediaPending"] = "1"
            } else {
                var data = draft.preview?.data
                if data == nil { data = try await reader.preview(for: row.id) }
                guard let data else { throw WorkspaceError.unavailable }
                try Task.checkCancellation()
                let results = try await media.recognize(data, ocr: ocr, visual: visual)
                if ocr {
                    if let text = results["assetText"] { draft.values["assetText"] = text }
                    draft.values["ocrFallback"] = results["ocrFallback"]
                    draft.values["ocrDone"] = results["ocrFallback"] == nil ? "1" : nil
                }
                if visual {
                    if let tags = results["visualTags"], !tags.isEmpty { draft.values["visualTags"] = tags }
                    draft.values["visualDone"] = "1"
                }
                draft.values["mediaPending"] = nil
            }
        }
        try Task.checkCancellation()
        guard draft.values != row.values || draft.preview != nil else { return row }
        let saved = try await writer.save(draft)
        if row.values["mediaPending"] != nil, saved.values["mediaPending"] == nil {
            await intelligence?.start()
        }
        return saved
    }

    private func regenerate(_ row: WorkspaceRecord, reader: any CollectionReading,
                            media: any CollectionMediaAnalyzing) async throws -> CollectionMaterial {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = (row.values["assetName"] ?? "") as NSString
        let file = directory.appending(path: "asset").appendingPathExtension(name.pathExtension)
        try await reader.export(row.id, to: file)
        try Task.checkCancellation()
        guard let material = try await media.resolve(.file(file)) else { throw WorkspaceError.unavailable }
        if let previous = row.values["assetHash"], let current = material.fields["assetHash"], previous != current {
            throw WorkspaceError.conflict
        }
        return material
    }
}
