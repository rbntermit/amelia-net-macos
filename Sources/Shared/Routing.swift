import Darwin
import Foundation

enum RoutingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case recommended = "Рекомендуемый", russianDirect = "Российские сайты напрямую", all = "Всё через Amelia"
    var id: String { rawValue }
    var title: String { self == .russianDirect ? "Российские сайты и IP напрямую" : rawValue }
}

enum SiteRoute: String, CaseIterable, Identifiable, Codable, Sendable {
    case direct = "Напрямую", tunneled = "Через Amelia"
    var id: String { rawValue }
}

struct RoutingSettings: Codable, Equatable, Sendable {
    var mode: RoutingMode = .russianDirect
    var personal = [String: SiteRoute]()
}

func siteDomain(_ input: String) -> String? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let address = text.contains("://") ? text : "https://" + text
    guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          var host = url.host?.lowercased() else { return nil }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    if host.hasSuffix(".") { host.removeLast() }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard host.utf8.count <= 253, labels.count > 1, let last = labels.last,
          last.rangeOfCharacter(from: .letters) != nil,
          labels.allSatisfy({ $0.range(of: "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$",
                                       options: .regularExpression) != nil }) else { return nil }
    return host
}

enum CoreConfiguration {
    static let mtu = 1400
    static let dns = "198.18.0.1"
    private static let google = ["google.com", "googleapis.com", "gstatic.com", "googleusercontent.com",
                                 "googlevideo.com", "youtube.com", "youtu.be", "ytimg.com", "ggpht.com", "youtube-nocookie.com"]
    private static let direct = ["kinopoisk.ru", "max.ru", "oneme.ru", "okcdn.ru",
                                 "vk-analytics.ru", "mobileproxy.passport.yandex.net", "notes.ameliajustamelia.net"]
    private static let local = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8",
                                "169.254.0.0/16", "224.0.0.0/4", "255.255.255.255", "::1", "fc00::/7", "fe80::/10"]

    static func make(location: Location, port: Int?, probe: Int, profile: RouteProfile?,
                     settings: RoutingSettings, geo: Bool, vpn: Bool) throws -> Data {
        var graph = try ProfileConfig(data: location.outbound)
        let directTag = try graph.helperTag("direct")
        let dnsTag = try graph.helperTag("dns")
        func http(_ tag: String, _ port: Int) -> [String: Any] {
            ["tag": tag, "listen": "127.0.0.1", "port": port, "protocol": "http"]
        }
        func field(_ tag: String, _ key: String, _ values: [String]) -> [String: Any] {
            ["type": "field", "outboundTag": tag == "direct" ? directTag : graph.primary, key: values]
        }
        var rules = [field("amelia", "inboundTag", ["probe"])]
        var inbounds = [http("probe", probe)]
        if let port { inbounds.append(http("web", port)) }
        var outbounds = graph.outbounds + [["protocol": "freedom", "tag": directTag]]
        if vpn {
            let sniffing: [String: Any] = ["enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true]
            inbounds.append(["tag": "packet", "protocol": "tun", "settings": ["mtu": mtu],
                             "sniffing": sniffing])
            outbounds.append(["protocol": "dns", "tag": dnsTag])
            rules.append(["type": "field", "inboundTag": ["packet"], "port": 53, "outboundTag": dnsTag])
        }
        func domains(_ tag: String, _ values: [String]) {
            if !values.isEmpty { rules.append(field(tag, "domain", values)) }
        }
        func ips(_ tag: String, _ values: [String]) {
            if !values.isEmpty { rules.append(field(tag, "ip", values)) }
        }
        let useGeo = settings.mode == .russianDirect && geo
        let routes = profile ?? RouteProfile()
        domains("amelia", Contract.exitHosts.map { "full:" + $0 })
        domains("direct", Contract.siteHosts.map { "full:" + $0 })
        for domain in settings.personal.keys.sorted(by: { ($0.count, $0) > ($1.count, $1) }) {
            let tag = settings.personal[domain] == .direct ? "direct" : "amelia"
            domains(tag, ["domain:" + domain])
        }
        ips("direct", local)
        if settings.mode != .all {
            domains("amelia", google.map { "domain:" + $0 } + routes.proxySites.compactMap { matcher($0, geo: false) })
            ips("amelia", routes.proxyIP.compactMap { ipMatcher($0, geo: false) })
            domains("direct", direct.map { "domain:" + $0 } + routes.directSites.compactMap { matcher($0, geo: useGeo) }
                    + (useGeo ? ["geosite:category-ru"] : []))
            ips("direct", routes.directIP.compactMap { ipMatcher($0, geo: useGeo) } + (useGeo ? ["geoip:ru"] : []))
        }
        var routing = graph.routing
        if let original = routing["rules"] as? [[String: Any]] { rules.append(contentsOf: original) }
        let fallback = graph.outbounds.first?["tag"] as? String ?? graph.primary
        if graph.groups[fallback] != nil {
            rules.append(["type": "field", "network": "tcp,udp", "outboundTag": fallback])
        }
        if routing["domainStrategy"] == nil {
            let needsIP = useGeo || !routes.proxyIP.isEmpty || !routes.directIP.isEmpty
            routing["domainStrategy"] = needsIP ? "IPOnDemand" : "AsIs"
        }
        routing["rules"] = rules.map(graph.apply)
        let config: [String: Any] = [
            "log": ["loglevel": "none"], "inbounds": inbounds, "outbounds": outbounds,
            "dns": graph.dns ?? ["hosts": ["dns.adguard-dns.com": "94.140.14.14"],
                    "servers": ["https://dns.adguard-dns.com/dns-query"], "queryStrategy": "UseIP"],
            "routing": routing
        ]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func matcher(_ value: String, geo: Bool) -> String? {
        if value.lowercased() == "geosite:category-ru" { return geo ? value : nil }
        if value.hasPrefix("regexp:") || value.hasPrefix("keyword:") { return value }
        for prefix in ["full:", "domain:"] where value.hasPrefix(prefix) {
            return siteDomain(String(value.dropFirst(prefix.count))).map { prefix + $0 }
        }
        return siteDomain(value).map { "domain:" + $0 }
    }

    private static func ipMatcher(_ value: String, geo: Bool) -> String? {
        if value.lowercased() == "geoip:ru" { return geo ? value : nil }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard let address = parts.first, parts.count <= 2 else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        let bits: Int
        if inet_pton(AF_INET, String(address), &v4) == 1 { bits = 32 }
        else if inet_pton(AF_INET6, String(address), &v6) == 1 { bits = 128 }
        else { return nil }
        if parts.count == 2, Int(parts[1]).map({ (0...bits).contains($0) }) != true { return nil }
        return value
    }
}

enum SwitchMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case always = "Всегда", automatic = "Только при автовыборе", off = "Выключено"
    var id: String { rawValue }
    func allows(manual: Bool, locked: Bool) -> Bool {
        !locked && (self == .always || (self == .automatic && !manual))
    }
}

struct Measurement: Sendable {
    let at: Date
    let milliseconds: Int?
}

struct OperatorHints: Decodable, Sendable {
    struct Endpoint: Decodable, Sendable {
        let host: String
        let port: Int
        let ok: Int?
        func matches(_ location: Location) -> Bool { host.caseInsensitiveCompare(location.host) == .orderedSame && port == location.port }
    }
    let asn: Int?
    let bad: [Endpoint]?
    let good: [Endpoint]?
    let allowlist: Bool?
}

enum LocationOrder {
    static func candidates(_ locations: [Location], expired: Bool) -> [Location] {
        locations.filter { expired || (!$0.reserve && !$0.moscow) }
    }

    static func order(_ locations: [Location], after: Location?, expired: Bool,
                      measurements: [String: Measurement], quarantine: [String: Date],
                      hints: OperatorHints?, preferred: String?, best: Bool = false, now: Date = Date()) -> [Location] {
        var source = locations
        if let after, let index = locations.firstIndex(where: { $0.id == after.id }) {
            source = Array(locations.dropFirst(index + 1)) + Array(locations.prefix(index))
        }
        func score(_ location: Location) -> (Int, Int, Int) {
            guard !location.reserve else { return (7, 0, 0) }
            guard !location.moscow else { return (6, 0, 0) }
            let last = measurements[location.id].flatMap { (0...900).contains(now.timeIntervalSince($0.at)) ? $0 : nil }
            let blocked = hints?.bad?.contains { $0.matches(location) } == true && last?.milliseconds == nil
            let failed = last != nil && last?.milliseconds == nil
            let quarantined = quarantine[location.id].map { $0 > now } == true
            if after != nil {
                if quarantined || failed { return (2, 0, 0) }
                return (blocked ? 1 : 0, 0, 0)
            }
            if quarantined { return (5, 0, 0) }
            if failed { return (4, 0, 0) }
            if blocked { return (3, 0, 0) }
            if !best { return (0, 0, 0) }
            if let good = hints?.good?.first(where: { $0.matches(location) }) {
                return (0, -(good.ok ?? 0), last?.milliseconds ?? Int.max)
            }
            if let ms = last?.milliseconds { return (1, ms, 0) }
            return (2, location.id == preferred ? 0 : 1, 0)
        }
        return candidates(source, expired: expired).enumerated().sorted { lhs, rhs in
            let a = score(lhs.element)
            let b = score(rhs.element)
            return a == b ? lhs.offset < rhs.offset : a < b
        }.map(\.element)
    }
}
