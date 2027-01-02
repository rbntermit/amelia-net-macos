import Foundation
import Network

// Local policy only. Aliases are identities from the client contract, never dial targets.
enum ProfileRole: String, Sendable {
    case ordinary, moscow, telegram

    private static func node(_ address: String) -> String? {
        let host = address.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        switch host {
        case "79.137.192.178": return "msk1"
        case "188.120.243.206": return "msk2"
        case "170.168.151.63": return "spb1"
        default:
            if host.contains(":"), let ip = IPv6Address(host) {
                if ip == IPv6Address("2a0a:2b41:7:8f88::") { return "spb1" }
                // IPv4-mapped IPv6 addresses have the prefix ::ffff:0:0/96.
                if ip.rawValue.prefix(12).elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255]) {
                    return node(ip.rawValue.suffix(4).map { String($0) }.joined(separator: "."))
                }
            }
            for suffix in [".ameliajustamelia.com", ".ameliajustamelia.net"] where host.hasSuffix(suffix) {
                return String(host.dropLast(suffix.count))
            }
            return nil
        }
    }

    static func isAmelia(_ host: String) -> Bool { node(host) != nil }

    private static func endpoint(_ host: String, _ port: Int) -> Self? {
        guard let node = node(host) else { return nil }
        switch (node, port) {
        case ("msk1", 2064), ("msk1", 2071): return .moscow
        case ("msk1", 2062), ("msk1", 2072), ("spb1", 8473): return .telegram
        case ("msk2", _), ("spb2", _):
            return [8452, 8459, 8461].contains(port) ? .telegram : nil
        case ("msk1", 2087), ("msk1", 2088): return .ordinary
        default: return nil
        }
    }

    // Also cover legacy vnext/servers lists and additional exits used by a balancer.
    private static func outboundRole(_ data: Data) -> Self? {
        typealias Object = [String: Any]
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
        var first: Self?
        for item in root["outbounds"] as? [Object] ?? [root] {
            guard let proto = item["protocol"] as? String, ["vless", "hysteria", "socks"].contains(proto),
                  let fields = item["settings"] as? Object else { continue }
            let entries = fields[proto == "vless" ? "vnext" : "servers"] as? [Object] ?? [fields]
            for entry in entries {
                guard let host = entry["address"] as? String,
                      let port = entry["port"] as? Int, let role = endpoint(host, port) else { continue }
                if role == .telegram { return role }
                if role == .moscow || first == nil { first = role }
            }
        }
        return first
    }

    static func classify(host: String, port: Int, name: String, outbound: Data, amelia: Bool) -> Self {
        if let role = outboundRole(outbound) ?? endpoint(host, port) { return role }
        guard amelia || isAmelia(host) else { return .ordinary }
        let decoded = (name.removingPercentEncoding ?? name).lowercased()
        let words = decoded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let label = " " + words.joined(separator: " ") + " "
        if label.contains(" только telegram ") || label.contains(" telegram only ") { return .telegram }
        if words.joined(separator: " ").range(of: #"^(москва|moscow)( ?[0-9]+)?$"#,
                                             options: .regularExpression) != nil { return .moscow }
        return .ordinary
    }

    // Require a current app request. System starts and legacy options cannot infer manual intent.
    static func allowsTunnel(config: Data, role: String?, manual: Bool) -> Bool {
        guard let role, let declared = Self(rawValue: role) else { return false }
        return manual || (declared == .ordinary && (outboundRole(config) ?? .ordinary) == .ordinary)
    }
}
