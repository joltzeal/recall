import AVFoundation
import Foundation
import RecallContracts
import Vision

enum CollectionMedia {
    static func inspect(_ original: CollectionOriginal, name: String, video: Bool,
                        settings: CollectionProcessingOptions) async throws -> CollectionMaterial {
        switch original {
        case .file(let url, _, _):
            return await inspect(url, video: video, settings: settings)
        case .bytes(let data):
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                .appendingPathExtension((name as NSString).pathExtension)
            try data.write(to: file, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: file) }
            return await inspect(file, video: video, settings: settings)
        }
    }

    private static func inspect(_ file: URL, video: Bool, settings: CollectionProcessingOptions) async -> CollectionMaterial {
        let asset = AVURLAsset(url: file, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false
        ])
        var result = CollectionMaterial(fields: [:])
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds >= 0 {
            result.fields["assetDuration"] = String(seconds)
        }
        guard video, !Task.isCancelled,
              let track = try? await asset.loadTracks(withMediaType: .video).first else { return result }
        if let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let bounds = CGRect(origin: .zero, size: size).applying(transform)
            if let width = Int(exactly: bounds.width.rounded()), let height = Int(exactly: bounds.height.rounded()),
               width > 0, height > 0 {
                result.fields["assetWidth"] = String(width)
                result.fields["assetHeight"] = String(height)
            }
        }
        guard settings.video, !Task.isCancelled else { return result }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        if let frame = try? await generator.image(at: .zero).image {
            result.preview = CollectionThumbnail.encode(frame)
            if settings.colors { result.fields["assetColors"] = palette(frame) }
        }
        return result
    }

    /// Count quantized sRGB buckets in a small sample, then return their true average colors.
    static func palette(_ image: CGImage) -> String? {
        let side = 48
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space, bitmapInfo: format),
              let data = context.data else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        struct Bucket {
            var count = 0
            var red = 0
            var green = 0
            var blue = 0
        }
        var buckets = [Int: Bucket]()
        withExtendedLifetime(context) {
            for i in stride(from: 0, to: side * side * 4, by: 4) {
                let alpha = Int(bytes[i + 3])
                guard alpha >= 96 else { continue }
                let red = min(255, Int(bytes[i]) * 255 / alpha)
                let green = min(255, Int(bytes[i + 1]) * 255 / alpha)
                let blue = min(255, Int(bytes[i + 2]) * 255 / alpha)
                let key = (red >> 5) * 64 + (green >> 5) * 8 + (blue >> 5)
                var bucket = buckets[key] ?? Bucket()
                bucket.count += 1
                bucket.red += red
                bucket.green += green
                bucket.blue += blue
                buckets[key] = bucket
            }
        }
        let ranked = buckets.sorted { lhs, rhs in
            if lhs.value.count == rhs.value.count { return lhs.key < rhs.key }
            return lhs.value.count > rhs.value.count
        }
        guard !ranked.isEmpty else { return nil }
        return ranked.prefix(5).map { _, item in
            String(format: "#%02X%02X%02X", item.red / item.count, item.green / item.count, item.blue / item.count)
        }.joined(separator: " ")
    }
}

extension FileCollectionProvider {
    public func recognize(_ preview: Data, ocr: Bool, visual: Bool) async throws -> Values {
        try Task.checkCancellation()
        guard let image = CollectionThumbnail.decode(preview) else { throw WorkspaceError.unavailable }
        let handler = VNImageRequestHandler(cgImage: image)
        var fields = Values()
        if ocr {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = AppLanguage.current.recognitionLanguages
            let observations: [VNRecognizedTextObservation]
            do {
                try handler.perform([request])
                observations = request.results ?? []
            } catch {
                try Task.checkCancellation()
                // Fast recognition supports fewer languages. Keep the full pass eligible for backfill.
                let fallback = VNRecognizeTextRequest()
                fallback.recognitionLevel = .fast
                let available = try fallback.supportedRecognitionLanguages()
                fallback.recognitionLanguages = request.recognitionLanguages.filter(available.contains)
                guard !fallback.recognitionLanguages.isEmpty else { throw error }
                try VNImageRequestHandler(cgImage: image).perform([fallback])
                observations = fallback.results ?? []
                fields["ocrFallback"] = "1"
            }
            let text = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            if !text.isEmpty { fields["assetText"] = ContextManager.fit(text, bytes: 48_000) }
        }
        try Task.checkCancellation()
        if visual {
            let request = VNClassifyImageRequest()
            try handler.perform([request])
            fields["visualTags"] = (request.results ?? []).filter { $0.confidence >= 0.35 }.prefix(4)
                .map { $0.identifier.replacingOccurrences(of: " ", with: "-") }.joined(separator: " ")
        }
        return fields
    }
}
