import CryptoKit
import Foundation

// Only import the outbound graph and its routing. Listeners, log paths, API and
// process settings are always owned by the application, including on migration.
struct ProfileConfig {
    typealias Object = [String: Any]
    var outbounds: [Object] = []
    var routing: Object = [:]
    var dns: Object?
    var groups: [String: String] = [:]
    var primary: String
    var reserved = Set<String>()

    mutating func unique(_ base: String) -> String {
        var tag = base
        var n = 1
        while !reserved.insert(tag).inserted { n += 1; tag = "\(base)-\(n)" }
        return tag
    }

    mutating func helperTag(_ name: String) throws -> String {
        if !groups.keys.contains(where: { name.hasPrefix($0) }) { return unique(name) }
        // A short legacy selector like "d" must not include our freedom outbound.
        for first in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-" {
            let alternative = String(first) + "." + name
            if !groups.keys.contains(where: { alternative.hasPrefix($0) }) { return unique(alternative) }
        }
        throw AmeliaError.invalidProfiles
    }

    init(_ object: Object) throws {
        let source = object["outbounds"] as? [Object] ?? [object]
        guard !source.isEmpty, source.count <= 256, Self.safe(object) else { throw AmeliaError.invalidProfiles }
        dns = object["dns"] as? Object
        routing = object["routing"] as? Object ?? [:]
        var balancers = routing["balancers"] as? [Object] ?? []
        primary = ""
        for item in source {
            if let tag = item["tag"] as? String, !tag.isEmpty {
                guard reserved.insert(tag).inserted else { throw AmeliaError.invalidProfiles }
            }
        }
        let originals = reserved
        for item in balancers { if let tag = item["tag"] as? String { reserved.insert(tag) } }
        for var item in source {
            let tag: String
            if let original = item["tag"] as? String, !original.isEmpty { tag = original }
            else { tag = try helperTag("amelia") }
            item["tag"] = tag
            guard let proto = item["protocol"] as? String,
                  ["vless", "hysteria", "socks", "freedom", "blackhole", "dns"].contains(proto) else {
                throw AmeliaError.invalidProfiles
            }
            if primary.isEmpty && ["vless", "socks", "hysteria"].contains(proto) { primary = tag }
            var settings = item["settings"] as? Object ?? [:]
            let key = proto == "vless" ? "vnext" : "servers"
            guard ["vless", "socks"].contains(proto), let list = settings.removeValue(forKey: key) else {
                outbounds.append(item)
                continue
            }
            guard let servers = list as? [Object], !servers.isEmpty else { throw AmeliaError.invalidProfiles }
            var count = 0
            for var server in servers {
                let users = server.removeValue(forKey: "users") as? [Object] ?? []
                guard !users.isEmpty || proto == "socks" else { throw AmeliaError.invalidProfiles }
                for user in users.isEmpty ? [Object()] : users {
                    var flat = settings.merging(server) { _, rhs in rhs }
                    flat.merge(user) { _, rhs in rhs }
                    item["settings"] = flat
                    if count > 0 { item["tag"] = unique("\(tag)-\(count + 1)") }
                    outbounds.append(item)
                    count += 1
                    guard outbounds.count <= 512 else { throw AmeliaError.invalidProfiles }
                }
            }
            // Xray selectors match prefixes. Never capture an unrelated outbound.
            if count > 1, routing["script"] == nil, !originals.contains(where: { $0 != tag && $0.hasPrefix(tag) }) {
                let group = unique("rr-" + tag)
                groups[tag] = group
                balancers.append(["tag": group, "selector": [tag], "strategy": ["type": "roundRobin"]])
            }
        }
        guard !primary.isEmpty else { throw AmeliaError.invalidProfiles }
        if !balancers.isEmpty { routing["balancers"] = balancers }
    }

    private static func safe(_ value: Any) -> Bool {
        if let dict = value as? Object {
            return dict.allSatisfy { key, nested in
                !["certificatefile", "keyfile", "masterkeylog", "echconfiglistfile", "echkeyfile", "unix",
                  "webhook", "sendthrough", "interface", "proxyprotocol"].contains(key.lowercased()) && safe(nested)
            }
        }
        if let list = value as? [Any] { return list.allSatisfy(safe) }
        if let string = value as? String { return !string.lowercased().hasPrefix("ext:") }
        return true
    }

    init(data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object else { throw AmeliaError.invalidProfiles }
        try self.init(object)
    }

    var speedOutbound: Object? {
        guard outbounds.count == 1, let first = outbounds.first, first["proxySettings"] == nil else { return nil }
        if let stream = first["streamSettings"] as? Object {
            if let sock = stream["sockopt"] as? Object, sock["dialerProxy"] != nil { return nil }
            let xhttp = stream["xhttpSettings"] as? Object
            let extra = xhttp?["extra"] as? Object
            if xhttp?["downloadSettings"] != nil || extra?["downloadSettings"] != nil { return nil }
        }
        return first
    }

    func apply(_ rule: Object) -> Object {
        guard let tag = rule["outboundTag"] as? String, let group = groups[tag], rule["balancerTag"] == nil else { return rule }
        var copy = rule
        copy.removeValue(forKey: "outboundTag")
        copy["balancerTag"] = group
        return copy
    }

    static func parse(_ object: Object) throws -> Location {
        let config = try ProfileConfig(object)
        guard let target = config.outbounds.first(where: { $0["tag"] as? String == config.primary }),
              let fields = target["settings"] as? Object, let host = fields["address"] as? String,
              !host.isEmpty, let port = fields["port"] as? Int, (1...65535).contains(port) else {
            throw AmeliaError.invalidProfiles
        }
        let kind: ProfileKind
        switch target["protocol"] as? String {
        case "socks": kind = .socks
        case "hysteria": kind = .hysteria
        default: kind = (target["streamSettings"] as? Object)?["security"] as? String == "reality" ? .reality : .vless
        }
        let name = safeLabel(object["remarks"] as? String ?? object["name"] as? String ?? config.primary)
        let data = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Location(id: id, name: name, host: host, port: port, kind: kind, outbound: data)
    }
}
