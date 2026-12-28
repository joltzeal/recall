import Darwin
import Foundation
import Network
import RecallContracts

enum WebAddress: Hashable {
    case internet, virtual, restricted

    static func resolve(_ host: String) throws -> Set<Self> {
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &first) == 0, let first else {
            throw WorkspaceError.invalid(L10n.text("域名解析失败，请检查 DNS 设置。"))
        }
        defer { freeaddrinfo(first) }
        var result = Set<Self>()
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let item = current?.pointee {
            result.insert(classify(item))
            current = item.ai_next
        }
        return result
    }

    private static func classify(_ item: addrinfo) -> Self {
        guard let address = item.ai_addr else { return .restricted }
        switch item.ai_family {
        case AF_INET:
            let ip = UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian
            let a = ip >> 24
            let b = (ip >> 16) & 255
            if a == 198 && (18...19).contains(b) { return .virtual }
            if a == 0 || a == 10 || a == 127 || a >= 224 ||
                (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254) ||
                (a == 172 && (16...31).contains(b)) || (a == 192 && (b == 168 || b == 0)) {
                return .restricted
            }
            return .internet
        case AF_INET6:
            let ip = UnsafeRawPointer(address).load(as: sockaddr_in6.self).sin6_addr
            return withUnsafeBytes(of: ip) { $0[0] & 0xe0 == 0x20 ? .internet : .restricted }
        default:
            return .restricted
        }
    }

    static func configure(_ config: URLSessionConfiguration, for url: URL,
                          settings: CFDictionary? = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
                          resolveHost: (String) throws -> Set<Self> = resolve) throws {
        guard PublicReader.allows(url), let host = url.host else {
            throw WorkspaceError.invalid(L10n.text("仅支持可访问的公开 HTTPS 地址。"))
        }
        // A local CONNECT proxy resolves the destination. Local DNS may return
        // a synthetic address or fail altogether even when the tunnel works.
        if let settings, let endpoint = localTunnel(for: url, settings: settings) {
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
            proxy.allowFailover = false
            config.proxyConfigurations = [proxy]
            return
        }
        let addresses = try resolveHost(host)
        if addresses == [.virtual] {
            throw WorkspaceError.invalid(L10n.text("DNS 返回虚拟地址，请启用本机 HTTPS 代理并检查代理例外。"))
        }
        guard addresses == [.internet] else {
            throw WorkspaceError.invalid(L10n.text("域名解析到受限网络或混合地址，已停止读取。"))
        }
    }

    private static func localTunnel(for url: URL, settings: CFDictionary) -> NWEndpoint? {
        guard let routes = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let route = routes.first,
              route[kCFProxyTypeKey as String] as? String == kCFProxyTypeHTTPS as String,
              let host = route[kCFProxyHostNameKey as String] as? String,
              ["127.0.0.1", "::1", "localhost"].contains(host.lowercased()),
              let number = route[kCFProxyPortNumberKey as String] as? UInt16, number > 0,
              let port = NWEndpoint.Port(rawValue: number) else { return nil }
        return .hostPort(host: host == "::1" ? "::1" : "127.0.0.1", port: port)
    }
}
