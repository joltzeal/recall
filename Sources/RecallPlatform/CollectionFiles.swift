import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import CryptoKit
import RecallContracts

enum CollectionThumbnail {
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(source)
    }

    static func decode(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func encode(_ image: CGImage) -> CollectionPreview? {
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { return nil }
        return CollectionPreview(data: bytes as Data, aspect: Double(image.width) / Double(image.height))
    }
}

public struct FileCollectionProvider: CollectionMediaAnalyzing {
    private let settings: @Sendable () -> CollectionProcessingOptions
    public var options: CollectionProcessingOptions { settings() }

    public init(settings: @escaping @Sendable () -> CollectionProcessingOptions = { CollectionProcessingOptions() }) {
        self.settings = settings
    }

    public func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
        switch input {
        case .text: return nil
        case .data(let bytes, let name):
            return try await analyze(.bytes(bytes), name: (name as NSString).lastPathComponent)
        case .file(var url):
            guard url.isFileURL else { throw WorkspaceError.invalid(L10n.text("请选择本地文件。")) }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            url.removeAllCachedResourceValues()
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey,
                                                       .isSymbolicLinkKey, .contentModificationDateKey])
            guard info.isSymbolicLink != true else { throw WorkspaceError.invalid(L10n.text("请拖入链接指向的原文件。")) }
            if info.isDirectory == true {
                let reference = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                     relativeTo: nil)
                return CollectionMaterial(fields: ["collectionKind": CollectionKind.folder.rawValue,
                                                   "assetName": url.lastPathComponent], original: .bytes(reference))
            }
            guard info.isRegularFile == true, let size = info.fileSize else {
                throw WorkspaceError.invalid(L10n.text("无法读取这个文件。"))
            }
            let original = CollectionOriginal.file(url, size: size, modified: info.contentModificationDate)
            return try await analyze(original, name: url.lastPathComponent)
        }
    }

    private static func kind(_ name: String) -> CollectionKind {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return .file }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .content) { return .document }
        return .file
    }

    private func analyze(_ original: CollectionOriginal, name: String) async throws -> CollectionMaterial {
        let settings = options
        var kind = Self.kind(name)
        var fields = ["assetName": name, "mediaVersion": "1"]
        // A completed probe can legitimately produce no text, color or frame.
        if kind == .pdf && settings.pdf { fields["pdfTextDone"] = "1" }
        if kind == .video && settings.video { fields["videoFrameDone"] = "1" }
        if settings.duplicates { fields["assetHash"] = try Self.digest(original) }
        try Task.checkCancellation()
        var preview: CollectionPreview?
        var text = ""
        let size: Int
        switch original {
        case .file(_, let count, _): size = count
        case .bytes(let bytes): size = bytes.count
        }
        fields["assetSize"] = String(size)
        if kind == .video || kind == .audio {
            let result = try await CollectionMedia.inspect(original, name: name, video: kind == .video, settings: settings)
            fields.merge(result.fields) { _, new in new }
            preview = result.preview
        } else if kind == .pdf {
            let pdf: PDFDocument?
            switch original {
            case .file(let url, _, _): pdf = PDFDocument(url: url)
            case .bytes(let bytes): pdf = PDFDocument(data: bytes)
            }
            if let pdf, !pdf.isLocked {
                if let first = pdf.page(at: 0) {
                    let thumbnail = first.thumbnail(of: CGSize(width: 720, height: 900), for: .cropBox)
                    if let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        preview = CollectionThumbnail.encode(image)
                    }
                }
                if settings.pdf {
                    for index in 0..<min(pdf.pageCount, 100) {
                        try Task.checkCancellation()
                        if let page = pdf.page(at: index)?.string, !page.isEmpty {
                            text += String(page.prefix(48_000)) + "\n"
                        }
                        if text.utf8.count >= 48_000 { break }
                    }
                }
            }
        } else if (kind == .image || kind == .file), let source = Self.imageSource(original),
                  let image = CollectionThumbnail.decode(source) {
            kind = .image
            preview = CollectionThumbnail.encode(image)
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let rotated = (5...8).contains(props?[kCGImagePropertyOrientation] as? Int ?? 1)
            if let width = props?[kCGImagePropertyPixelWidth] as? Int,
               let height = props?[kCGImagePropertyPixelHeight] as? Int {
                fields["assetWidth"] = String(rotated ? height : width)
                fields["assetHeight"] = String(rotated ? width : height)
            }
            if settings.colors { fields["assetColors"] = CollectionMedia.palette(image) }
            if preview != nil, settings.ocr || settings.visual { fields["mediaPending"] = "1" }
        } else if kind == .document || kind == .file {
            let sample: Data
            switch original {
            case .bytes(let bytes): sample = bytes.prefix(256 * 1024)
            case .file(let url, _, _):
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                sample = try handle.read(upToCount: 256 * 1024) ?? Data()
            }
            if !sample.contains(0), !sample.isEmpty {
                let string = String(decoding: sample, as: UTF8.self)
                if !string.dropLast().contains("\u{fffd}") {
                    text = string
                    kind = .document
                }
            }
        }
        try Task.checkCancellation()
        if settings.colors, kind == .image || (kind == .video && settings.video) {
            fields["paletteDone"] = "1"
        }
        if !text.isEmpty { fields["assetText"] = ContextManager.fit(text, bytes: 48_000) }
        fields["collectionKind"] = kind.rawValue
        return CollectionMaterial(fields: fields, original: original, preview: preview)
    }

    private static func imageSource(_ original: CollectionOriginal) -> CGImageSource? {
        switch original {
        case .file(let url, _, _): CGImageSourceCreateWithURL(url as CFURL, nil)
        case .bytes(let data): CGImageSourceCreateWithData(data as CFData, nil)
        }
    }

    private static func digest(_ original: CollectionOriginal) throws -> String {
        var hash = SHA256()
        let chunkSize = 1024 * 1024
        switch original {
        case .bytes(let data):
            for start in stride(from: data.startIndex, to: data.endIndex, by: chunkSize) {
                try Task.checkCancellation()
                hash.update(data: data[start..<min(start + chunkSize, data.endIndex)])
            }
        case .file(let url, let size, _):
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var remaining = size
            while remaining > 0 {
                try Task.checkCancellation()
                guard let bytes = try handle.read(upToCount: min(chunkSize, remaining)), !bytes.isEmpty else {
                    throw WorkspaceError.conflict
                }
                hash.update(data: bytes)
                remaining -= bytes.count
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
