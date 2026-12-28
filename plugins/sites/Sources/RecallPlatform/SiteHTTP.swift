import Foundation
import RecallContracts

public enum SiteHTTP {
    /// Use the first HTTP response, including sign-in redirects. Never follow the redirect or load the page.
    public static func check(_ url: URL) async throws -> SiteResponse {
        let session = PluginHTTP.session()
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        func elapsed() -> Int {
            let time = start.duration(to: .now).components
            return Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        }
        do {
            try Task.checkCancellation()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpShouldHandleCookies = false
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                return SiteResponse(failure: .connection, milliseconds: elapsed())
            }
            return SiteResponse(code: http.statusCode, milliseconds: elapsed())
        } catch {
            try Task.checkCancellation()
            let reason: SiteResponse.Failure
            switch (error as? URLError)?.code {
            case .cancelled: throw CancellationError()
            case .timedOut: reason = .timeout
            case .cannotFindHost, .dnsLookupFailed: reason = .dns
            case .notConnectedToInternet: reason = .offline
            case .appTransportSecurityRequiresSecureConnection: reason = .blocked
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: reason = .tls
            default: reason = .connection
            }
            return SiteResponse(failure: reason, milliseconds: elapsed())
        }
    }
}
