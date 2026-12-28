import Foundation
import WebKit
import RecallContracts

/// Serve preview assets through the same credential-free HTTPS reader as the page.
@MainActor
private final class SnapshotAssets: NSObject, WKURLSchemeHandler {
    static let scheme = "recall-snapshot"
    private let client: PublicReader
    private let dynamic: Bool
    private var remaining: Int
    private var pending = [ObjectIdentifier: Task<Void, Never>]()
    var idle: Bool { pending.isEmpty }
    private(set) var loadedScript = false

    init(client: PublicReader, dynamic: Bool) {
        self.client = client
        self.dynamic = dynamic
        remaining = dynamic ? 32 : 12
    }

    private func accepts(_ mime: String) -> Bool {
        if mime == "text/css" || mime.hasPrefix("image/") { return true }
        return dynamic && ["text/javascript", "application/javascript", "application/json",
                           "application/x-javascript", "font/woff", "font/woff2"].contains(mime)
    }

    static func localize(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(?<=[="'(])https://"#, with: scheme + "://", options: .regularExpression)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard remaining > 0, task.request.httpMethod == "GET", let local = task.request.url,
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
            let accept = dynamic ? "text/css, image/*, application/javascript, text/javascript, application/json, font/*" : "text/css, image/*"
            let response = try? await client.request(url, accept)
            guard !Task.isCancelled else { return }
            guard let response, response.status == 200, accepts(response.mime) else {
                task.didFailWithError(URLError(.badServerResponse))
                return
            }
            var data = response.data
            if response.mime.contains("javascript") { loadedScript = true }
            if response.mime == "text/css", let css = String(data: data, encoding: .utf8) {
                data = Data(Self.localize(css).utf8)
            }
            guard let headers = HTTPURLResponse(url: local, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": response.mime, "Access-Control-Allow-Origin": "*",
                               "X-Content-Type-Options": "nosniff"]) else {
                task.didFailWithError(URLError(.badServerResponse))
                return
            }
            task.didReceive(headers)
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed = true
    }
}

enum PageSnapshot {
    @MainActor static func render(_ html: String, baseURL: URL, client: PublicReader,
                                  scripted: Bool = false, dynamic: Bool = false, inlineScript: Bool = false) async -> CollectionPreview? {
        guard !Task.isCancelled, PublicReader.allows(baseURL),
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = SnapshotAssets.scheme
        parts.fragment = nil
        guard let local = parts.url else { return nil }
        let assets = SnapshotAssets(client: client, dynamic: dynamic)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(assets, forURLScheme: SnapshotAssets.scheme)
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.defaultWebpagePreferences.allowsContentJavaScript = dynamic
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let navigation = SnapshotNavigation(baseURL: local)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        view.navigationDelegate = navigation
        defer {
            view.stopLoading()
            assets.cancel()
        }
        let scheme = SnapshotAssets.scheme
        let scripts = dynamic ? "script-src 'unsafe-inline' \(scheme):; connect-src \(scheme):; font-src data: \(scheme):; worker-src 'none';" : ""
        let policy = """
            <!doctype html><meta http-equiv="Content-Security-Policy"
            content="default-src 'none'; \(scripts) style-src 'unsafe-inline' \(scheme):;
            img-src data: \(scheme):; base-uri 'none'; form-action 'none'">
            <meta http-equiv="x-dns-prefetch-control" content="off">
            """
        view.loadHTMLString(policy + SnapshotAssets.localize(html), baseURL: local)
        let options = WKSnapshotConfiguration()
        options.snapshotWidth = 640
        var previous = [UInt32]()
        var stableFrames = 0
        var lastFrame: CGImage?
        // Count render opportunities, so other main-actor work cannot consume the entire budget.
        for attempt in 0..<(dynamic ? 34 : 50) {
            if Task.isCancelled || navigation.failed { return nil }
            try? await Task.sleep(for: .milliseconds(dynamic ? 300 : 120))
            guard navigation.finished, assets.idle, !Task.isCancelled else {
                previous = []
                lastFrame = nil
                continue
            }
            if dynamic && !inlineScript && !assets.loadedScript { return nil }
            guard let snapshot = try? await view.takeSnapshot(configuration: options),
                  let frame = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let pixels = sample(frame, requireBody: scripted || dynamic) else {
                lastFrame = nil
                previous = []
                if !dynamic { return nil }
                continue
            }
            lastFrame = frame
            if !dynamic { break }
            // A finished navigation can still be showing the app's loading shell.
            let changes = zip(previous, pixels).count { $0 != $1 }
            stableFrames = previous.isEmpty || changes > pixels.count / 50 ? 0 : stableFrames + 1
            previous = pixels
            if attempt >= 6, stableFrames >= 3 { break }
        }
        guard !Task.isCancelled, !navigation.failed, let lastFrame else { return nil }
        return CollectionThumbnail.encode(lastFrame)
    }

    // Ignore a lone spinner or a header above an empty viewport.
    private static func sample(_ image: CGImage, requireBody: Bool) -> [UInt32]? {
        guard let context = CGContext(data: nil, width: 80, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        var sample = [UInt32]()
        var frequencies = [UInt32: Int]()
        for y in 0..<context.height {
            let row = pixels.advanced(by: y * context.bytesPerRow / 4)
            for x in 0..<context.width {
                sample.append(row[x])
                if (6..<44).contains(y) { frequencies[row[x], default: 0] += 1 }
            }
        }
        if requireBody {
            guard let largest = frequencies.values.max(), 38 * context.width - largest >= 48 else { return nil }
        } else if !sample.contains(where: { $0 != pixels[0] }) { return nil }
        return sample
    }
}
