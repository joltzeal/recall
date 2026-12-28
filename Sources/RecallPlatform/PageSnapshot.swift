import Foundation
import WebKit
import RecallContracts

/// Route desktop styles and images through the same public HTTPS checks as the page.
/// WebKit has no direct network access to the original site.
@MainActor
private final class SnapshotAssets: NSObject, WKURLSchemeHandler {
    static let scheme = "recall-snapshot"
    private let client: PublicReader
    private var remaining = 12
    private var pending = [ObjectIdentifier: Task<Void, Never>]()

    init(client: PublicReader) { self.client = client }

    static func localize(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(?<=[="'(])https://"#, with: scheme + "://", options: .regularExpression)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard remaining > 0, let local = task.request.url,
              var parts = URLComponents(url: local, resolvingAgainstBaseURL: false) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        parts.scheme = "https"
        guard let url = parts.url, PublicReader.allows(url), !CapturedLink.isSiteIcon(url) else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        remaining -= 1
        let id = ObjectIdentifier(task)
        pending[id] = Task {
            defer { pending[id] = nil }
            let response = try? await client.request(url, "text/css, image/*")
            guard !Task.isCancelled else { return }
            guard let response, response.status == 200,
                  response.mime == "text/css" || response.mime.hasPrefix("image/") else {
                task.didFailWithError(URLError(.badServerResponse))
                return
            }
            var data = response.data
            if response.mime == "text/css", let css = String(data: data, encoding: .utf8) {
                data = Data(Self.localize(css).utf8)
            }
            task.didReceive(URLResponse(url: local, mimeType: response.mime,
                                        expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        pending.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    func cancel() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }
}

@MainActor
private final class SnapshotNavigation: NSObject, WKNavigationDelegate {
    let baseURL: URL
    var started = false
    var committed = false
    var finished = false
    var failed = false

    init(baseURL: URL) { self.baseURL = baseURL }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let initial = !started && action.targetFrame?.isMainFrame == true &&
            (action.request.url == baseURL || action.request.url?.absoluteString == "about:blank")
        if initial { started = true }
        decisionHandler(initial ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed = true
    }
}

enum PageSnapshot {
    @MainActor static func render(_ html: String, baseURL: URL, client: PublicReader) async -> CollectionPreview? {
        guard !Task.isCancelled, PublicReader.allows(baseURL),
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = SnapshotAssets.scheme
        parts.fragment = nil
        guard let local = parts.url else { return nil }
        let assets = SnapshotAssets(client: client)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(assets, forURLScheme: SnapshotAssets.scheme)
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let navigation = SnapshotNavigation(baseURL: local)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        view.navigationDelegate = navigation
        defer {
            view.stopLoading()
            assets.cancel()
        }
        let policy = """
            <!doctype html><meta http-equiv="Content-Security-Policy"
            content="default-src 'none'; style-src 'unsafe-inline' \(SnapshotAssets.scheme):;
            img-src data: \(SnapshotAssets.scheme):; base-uri 'none'; form-action 'none'">
            <meta http-equiv="x-dns-prefetch-control" content="off">
            """
        view.loadHTMLString(policy + SnapshotAssets.localize(html), baseURL: local)
        for _ in 0..<80 {
            if navigation.finished || navigation.failed || Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard navigation.committed, !navigation.failed, !Task.isCancelled else { return nil }
        let options = WKSnapshotConfiguration()
        options.snapshotWidth = 640
        guard let snapshot = try? await view.takeSnapshot(configuration: options),
              !Task.isCancelled, let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil),
              hasContent(image) else { return nil }
        return CollectionThumbnail.encode(image)
    }

    // Script-only sites can finish loading with a completely blank viewport.
    private static func hasContent(_ image: CGImage) -> Bool {
        guard let context = CGContext(data: nil, width: 80, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        for y in 0..<context.height {
            let row = pixels.advanced(by: y * context.bytesPerRow / 4)
            for x in 0..<context.width where row[x] != pixels[0] { return true }
        }
        return false
    }
}
