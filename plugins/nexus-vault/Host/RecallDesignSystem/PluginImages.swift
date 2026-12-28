import AppKit
import SwiftUI
import RecallContracts

/// One cache per open plugin page, shared by library, list and detail views.
@MainActor final class PluginImages {
    private let cache = NSCache<NSString, CGImage>()
    private var queue = [String]()
    private var running = [String: Task<Void, Never>]()
    private var listeners = [String: [UUID: CheckedContinuation<CGImage?, Never>]]()

    init() {
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 96
    }

    func cached(_ path: String) -> CGImage? { cache.object(forKey: path as NSString) }

    func load(_ path: String, host: any PluginHosting, plugin: InstalledPlugin) async -> CGImage? {
        if let image = cached(path) { return image }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if listeners[path] == nil { queue.append(path) }
                listeners[path, default: [:]][id] = continuation
                start(host, plugin)
            }
        } onCancel: {
            Task { @MainActor in
                self.listeners[path]?.removeValue(forKey: id)?.resume(returning: nil)
                if self.listeners[path]?.isEmpty == true {
                    self.listeners[path] = nil
                    self.queue.removeAll { $0 == path }
                    self.running.removeValue(forKey: path)?.cancel()
                    self.start(host, plugin)
                }
            }
        }
    }

    private func start(_ host: any PluginHosting, _ plugin: InstalledPlugin) {
        while running.count < 6, let path = queue.first {
            queue.removeFirst()
            running[path] = Task {
                let data = try? await host.thumbnail(plugin, path: path)
                guard !Task.isCancelled else { return }
                let image = await Self.decode(data)
                guard !Task.isCancelled else { return }
                if let image {
                    cache.setObject(image, forKey: path as NSString, cost: image.bytesPerRow * image.height)
                }
                running[path] = nil
                let waiting = listeners.removeValue(forKey: path) ?? [:]
                for continuation in waiting.values { continuation.resume(returning: image) }
                start(host, plugin)
            }
        }
    }

    nonisolated static func decode(_ data: Data?) async -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let kind = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "public.tiff", "com.microsoft.bmp", "public.heic", "public.heif", "public.avif",
               "org.webmproject.webp", "com.compuserve.gif"].contains(kind),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height), width * height <= 64_000_000
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440
        ] as CFDictionary)
    }
}

struct PluginArtwork: View {
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let path: String
    var fallback = ""
    var fit = false
    var reportFailure = false
    @State private var result: CGImage?
    @State private var finished = false

    var body: some View {
        Color.clear.overlay {
            if let image = result ?? images.cached(path) {
                Image(decorative: image, scale: 1).resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill).transition(.opacity)
            } else if reportFailure {
                if finished || path.isEmpty {
                    RecallLabel(L10n.text("图片加载失败"), symbol: "photo.badge.exclamationmark")
                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                } else {
                    RecallLoading(L10n.text("正在加载图片")).controlSize(.mini)
                }
            }
        }
        .clipped()
        .recallAnimation(Motion.change, value: finished)
        .task(id: [path, fallback]) {
            result = nil
            finished = false
            guard !path.isEmpty else { return }
            var image = await images.load(path, host: host, plugin: plugin)
            if image == nil, !Task.isCancelled, !fallback.isEmpty, path != fallback {
                image = await images.load(fallback, host: host, plugin: plugin)
            }
            guard !Task.isCancelled else { return }
            result = image
            finished = true
        }
        .accessibilityHidden(!reportFailure)
    }
}
