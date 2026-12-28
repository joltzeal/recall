import Foundation

struct Magnet {
    let address: String
    let name: String

    init?(_ raw: String) {
        let hash: String
        if raw.lowercased().hasPrefix("magnet:?") {
            guard let items = URLComponents(string: raw)?.queryItems,
                  let xt = items.first(where: {
                      $0.name == "xt" && $0.value?.lowercased().hasPrefix("urn:btih:") == true
                  })?.value else { return nil }
            hash = String(xt.dropFirst("urn:btih:".count))
            name = items.first { $0.name == "dn" }?.value ?? ""
        } else {
            guard raw.utf8.count == 40 else { return nil }
            hash = raw
            name = ""
        }
        let pattern = #"^(?:[A-Fa-f0-9]{40}|[A-Za-z2-7]{32})\z"#
        guard hash.range(of: pattern, options: .regularExpression) != nil else { return nil }
        address = "magnet:?xt=urn:btih:" + hash.uppercased()
    }
}

func isDriveShare(_ url: URL) -> Bool {
    guard var host = url.host?.lowercased() else { return false }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    let hosts = ["pan.baidu.com", "115cdn.com", "pan.quark.cn", "drive.uc.cn", "pan.xunlei.com", "mypikpak.com"]
    guard hosts.contains(host) || host.range(of: #"^123[0-9]{3}\.com$"#, options: .regularExpression) != nil else {
        return false
    }
    let segments = url.path.split(separator: "/").dropLast()
    return segments.contains("s") || segments.contains("share")
}

// A service response can include a drive code in the URL even when capture used a secret field.
func displayAddress(_ raw: String) -> String {
    if let magnet = Magnet(raw) { return magnet.address }
    guard let url = webURL(raw), isDriveShare(url),
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = parts.percentEncodedQueryItems else { return raw }
    let filtered = items.filter { item in
        let key = (item.name.removingPercentEncoding ?? item.name).lowercased()
        return !["pwd", "password", "passcode"].contains(key)
    }
    guard filtered.count != items.count else { return raw }
    parts.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
    return parts.string ?? ""
}
