import CryptoKit
import Foundation

enum Contract {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.7"
    static let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 8
    static let xray = "26.12.31"
    static let mirrors = [
        "msk1.ameliajustamelia.com", "msk2.ameliajustamelia.com", "spb1.ameliajustamelia.com",
        "sub.ameliajustamelia.com", "sub.ameliajustamelia.net"
    ]
    static let exitHosts = Array(mirrors.suffix(2))
    static let siteHosts = [mirrors[1], mirrors[0], mirrors[2]]
    static let postHosts = Array(mirrors.prefix(4))
    static let health = ["https://www.gstatic.com/generate_204", "https://cp.cloudflare.com/generate_204"]
    static let directHealth = ["https://ya.ru/", "https://www.gstatic.com/generate_204"]
    static let fallbackHealth = "https://api.telegram.org/"

    static func url(_ host: String, _ path: String) -> URL {
        URL(string: "https://\(host):9443\(path)")!
    }

    static func bot(_ action: String) -> URL {
        URL(string: "https://t.me/amelianet_bot?start=\(action)")!
    }
}

enum AmeliaError: Error, LocalizedError, Equatable {
    case noAutomaticLocation
    case invalidKey, unknownKey, invalidProfiles, subscription, keychain, missingCore, core, proxyPermission
    case proxyRecovery, proxyBusy, proxyNotEffective, proxyNeedsUser, vpnUnavailable, vpnPermission, verification, request

    var errorDescription: String? {
        switch self {
        case .noAutomaticLocation: "Нет локаций для автоподключения. Откройте «Локации» и выберите сервер вручную."
        case .invalidKey: "Введите ключ, ссылку подписки или ссылку amelia://key/…"
        case .unknownKey: "Зеркала не нашли этот ключ. Проверьте его или уточните срок подписки."
        case .invalidProfiles: "Поддерживаемые профили VLESS, SOCKS и Hysteria2 в подписке не найдены."
        case .subscription: "Не удалось получить подписку с зеркал Amelia."
        case .keychain: "Связка ключей macOS недоступна. Разблокируйте её и повторите."
        case .missingCore: "В сборке отсутствует ядро Amelia."
        case .core: "Ядро не запустилось или остановилось."
        case .proxyPermission: "macOS не разрешила изменить системный прокси."
        case .proxyRecovery: "Не удалось восстановить системный прокси. Повторите восстановление в настройках."
        case .proxyBusy: "Другое окно Amelia уже управляет системным прокси."
        case .proxyNotEffective: "macOS не применила прокси Amelia к текущей сети."
        case .proxyNeedsUser: "Нажмите «Подключить», чтобы снова разрешить изменение системного прокси."
        case .vpnUnavailable: "В эту сборку не включено подписанное расширение VPN."
        case .vpnPermission: "Разрешите системное расширение и конфигурацию VPN в настройках macOS."
        case .verification: "Amelia не смогла подтвердить выход через выбранную локацию."
        case .request: "Сервис сейчас не ответил. Повторите попытку."
        }
    }
}

func base64Text(_ value: String) -> String? {
    var text = value.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    text += String(repeating: "=", count: (4 - text.count % 4) % 4)
    return Data(base64Encoded: text).flatMap { String(data: $0, encoding: .utf8) }
}

func safeLabel(_ text: String, limit: Int = 100) -> String {
    let clean = text.unicodeScalars.filter { scalar in
        !CharacterSet.controlCharacters.contains(scalar)
            && !(0x202A...0x202E).contains(scalar.value)
            && !(0x2066...0x2069).contains(scalar.value)
    }
    return String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespacesAndNewlines)
        .prefix(limit).description
}

func parseKey(_ input: String) -> String? {
    var key = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if key.utf8.count <= 128, let content = base64Text(key)?.trimmingCharacters(in: .whitespacesAndNewlines),
       content.contains("://") || content.hasPrefix("{") || content.hasPrefix("[") { return nil }
    if let url = URLComponents(string: key), let scheme = url.scheme?.lowercased() {
        let path = url.percentEncodedPath.split(separator: "/")
        if scheme == "amelia", url.host?.lowercased() == "key", path.count == 1 {
            key = String(path[0])
        } else if ["https", "http"].contains(scheme), path.count == 2, path[0] == "sub" {
            key = String(path[1])
        } else { return nil }
    }
    key = key.removingPercentEncoding ?? key
    return key.range(of: "^[A-Za-z0-9_-]{4,128}$", options: .regularExpression) == nil ? nil : key
}

enum ProfileKind: String, Codable, Sendable {
    case reality = "VLESS / REALITY"
    case vless = "VLESS"
    case socks = "SOCKS5"
    case hysteria = "Hysteria2"
}

struct Location: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let host: String
    let port: Int
    let kind: ProfileKind
    // Kept in Keychain together with the subscription.
    let outbound: Data

    // Never trust a cached classification. Recompute from the original profile on import and decode.
    private enum CodingKeys: String, CodingKey { case id, name, host, port, kind, outbound }
    fileprivate var resolvedRole: ProfileRole?

    init(id: String, name: String, host: String, port: Int, kind: ProfileKind, outbound: Data) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.kind = kind
        self.outbound = outbound
    }

    var role: ProfileRole {
        resolvedRole ?? ProfileRole.classify(host: host, port: port, name: name, outbound: outbound, amelia: false)
    }
    var automatic: Bool { role == .ordinary }
    var reserve: Bool { role == .telegram }
    var moscow: Bool { role == .moscow }
    var country: String? {
        if moscow { return "RU" }
        let flags = ["🇳🇱": "NL", "🇫🇮": "FI", "🇸🇪": "SE", "🇰🇿": "KZ", "🇷🇺": "RU",
                     "🇩🇪": "DE", "🇫🇷": "FR", "🇵🇱": "PL", "🇬🇧": "GB", "🇺🇸": "US", "🇹🇷": "TR"]
        // The Russian flag and the word Moscow can describe the entry, not the exit.
        if let match = flags.first(where: { $0.value != "RU" && name.contains($0.key) }) { return match.value }
        let countries = ["финлянд": "FI", "швеци": "SE", "нидерланд": "NL", "казахстан": "KZ",
                         "finland": "FI", "sweden": "SE", "netherlands": "NL", "kazakhstan": "KZ"]
        if let country = countries.first(where: { name.localizedCaseInsensitiveContains($0.key) }) { return country.value }
        return name.contains("🇷🇺") ? "RU" : nil
    }
    var flag: String {
        guard let country else { return reserve ? "🆘" : "🌐" }
        return String(String.UnicodeScalarView(country.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }))
    }
    var title: String {
        name.replacingOccurrences(of: "[🇦-🇿]{2}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "🆘", with: "").trimmingCharacters(in: .whitespaces)
    }
}

struct RouteProfile: Codable, Equatable, Sendable {
    var proxySites = [String]()
    var proxyIP = [String]()
    var directSites = [String]()
    var directIP = [String]()

    static func parse(_ header: String?) -> Self? {
        guard var text = header, text.utf8.count <= 65_536 else { return nil }
        for prefix in ["happ://routing/onadd/", "happ://routing/add/"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if !text.hasPrefix("{") { text = base64Text(text) ?? "" }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        let keys = ["proxysites", "proxyip", "directsites", "directip"]
        var lists = [String: [String]]()
        for (key, value) in object where keys.contains(key.lowercased()) {
            if let items = value as? [String] {
                lists[key.lowercased()] = Array(items.filter { !$0.isEmpty && $0.utf8.count <= 256 }.prefix(1000))
            }
        }
        guard !lists.isEmpty else { return nil }
        return Self(proxySites: lists["proxysites"] ?? [], proxyIP: lists["proxyip"] ?? [],
                    directSites: lists["directsites"] ?? [], directIP: lists["directip"] ?? [])
    }
}

struct Subscription: Codable, Sendable {
    let key: String?
    let title: String?
    let expires: Date?
    let fetched: Date
    let interval: TimeInterval
    let mirror: String?
    private(set) var locations: [Location]
    var used: Int64? = nil
    var quota: Int64? = nil
    var announcement: String? = nil
    var routes: RouteProfile?
    var expired: Bool { expires.map { $0 <= Date() } ?? false }

    // Import validates syntax with the offline "check" command, even for a manual-only list.
    var validationSample: Location? { locations.first(where: \.automatic) ?? locations.last }

    private mutating func arrangeLocations() {
        let amelia = key != nil || mirror.map(ProfileRole.isAmelia) == true
        var ordinary = [Location](), moscow = [Location](), telegram = [Location]()
        for var row in locations {
            let role = ProfileRole.classify(host: row.host, port: row.port, name: row.name,
                                            outbound: row.outbound, amelia: amelia)
            row.resolvedRole = role
            switch role {
            case .ordinary: ordinary.append(row)
            case .moscow: moscow.append(row)
            case .telegram: telegram.append(row)
            }
        }
        locations = ordinary + moscow + telegram
    }

    static func parse(data: Data, key: String?, response: HTTPURLResponse? = nil, mirror: String? = nil) throws -> Self {
        guard data.count <= 262_144, let input = String(data: data, encoding: .utf8) else {
            throw AmeliaError.invalidProfiles
        }
        var body = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if !body.contains("://"), !body.hasPrefix("{"), !body.hasPrefix("[") {
            body = base64Text(body)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let rows: [Location]
        if body.hasPrefix("{") || body.hasPrefix("[") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else { throw AmeliaError.invalidProfiles }
            let objects = json as? [ProfileConfig.Object] ?? (json as? ProfileConfig.Object).map { [$0] } ?? []
            rows = try objects.map(ProfileConfig.parse)
        } else {
            rows = body.split(whereSeparator: \.isNewline).prefix(600)
                .compactMap { parseProfile(String($0).trimmingCharacters(in: .whitespaces)) }
        }
        var seen = Set<Data>()
        let counts = Dictionary(grouping: rows, by: \.id).mapValues { Set($0.map(\.outbound)).count }
        let locations = rows.compactMap { row -> Location? in
            let identity = Data(row.id.utf8) + row.outbound
            guard seen.insert(identity).inserted else { return nil }
            if counts[row.id] == 1 { return row }
            let id = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
            return Location(id: id, name: row.name, host: row.host, port: row.port, kind: row.kind, outbound: row.outbound)
        }.prefix(300)
        guard !locations.isEmpty else { throw AmeliaError.invalidProfiles }
        let info = response?.value(forHTTPHeaderField: "Subscription-Userinfo") ?? ""
        func counter(_ name: String) -> Int64? {
            for field in info.split(separator: ";") {
                let parts = field.split(separator: "=", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name,
                   let n = Int64(parts[1].trimmingCharacters(in: .whitespaces)), n >= 0 { return n }
            }
            return nil
        }
        let upload = counter("upload"), download = counter("download")
        let bytes = (upload ?? 0).addingReportingOverflow(download ?? 0)
        let used = bytes.overflow || (upload == nil && download == nil) ? nil : bytes.partialValue
        let news = response?.value(forHTTPHeaderField: "announce").flatMap { raw in
            raw.lowercased().hasPrefix("base64:") ? base64Text(String(raw.dropFirst(7))) : raw
        }
        let expiry = info.split(separator: ";").compactMap { field -> Double? in
            let pair = field.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "expire",
                  let seconds = Double(pair[1].trimmingCharacters(in: .whitespaces)), seconds > 0,
                  seconds < 253402300800 else { return nil }
            return seconds
        }.first
        let title = response?.value(forHTTPHeaderField: "Profile-Title").flatMap { raw -> String? in
            let text = raw.lowercased().hasPrefix("base64:") ? base64Text(String(raw.dropFirst(7))) : raw
            return text.map { safeLabel($0) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let hours = Int(response?.value(forHTTPHeaderField: "Profile-Update-Interval") ?? "") ?? 12
        var subscription = Self(key: key, title: title, expires: expiry.map(Date.init(timeIntervalSince1970:)),
            fetched: Date(), interval: Double(max(1, min(hours, 168))) * 3600, mirror: mirror,
            locations: Array(locations), used: used, quota: counter("total"),
            announcement: news.map { safeLabel($0, limit: 500) },
            routes: RouteProfile.parse(response?.value(forHTTPHeaderField: "routing")))
        subscription.arrangeLocations()
        return subscription
    }
}

extension Subscription {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: try values.decodeIfPresent(String.self, forKey: .key),
                  title: try values.decodeIfPresent(String.self, forKey: .title),
                  expires: try values.decodeIfPresent(Date.self, forKey: .expires),
                  fetched: try values.decode(Date.self, forKey: .fetched),
                  interval: try values.decode(TimeInterval.self, forKey: .interval),
                  mirror: try values.decodeIfPresent(String.self, forKey: .mirror),
                  locations: try values.decode([Location].self, forKey: .locations),
                  used: try values.decodeIfPresent(Int64.self, forKey: .used),
                  quota: try values.decodeIfPresent(Int64.self, forKey: .quota),
                  announcement: try values.decodeIfPresent(String.self, forKey: .announcement),
                  routes: try values.decodeIfPresent(RouteProfile.self, forKey: .routes))
        arrangeLocations()
    }
}

func parseProfile(_ line: String) -> Location? {
    guard line.utf8.count <= 8192, let uri = URLComponents(string: line),
          let scheme = uri.scheme?.lowercased(), ["vless", "hysteria2", "hy2", "socks", "socks5"].contains(scheme),
          let rawHost = uri.host, !rawHost.isEmpty, let port = uri.port, (1...65535).contains(port),
          uri.user?.isEmpty == false || scheme.hasPrefix("socks") else { return nil }
    let user = uri.user ?? ""
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let secret = uri.password.map { user + ":" + $0 } ?? user
    let query = Dictionary((uri.queryItems ?? []).compactMap { item in
        item.value.map { (item.name.lowercased(), $0) }
    }, uniquingKeysWith: { _, last in last })
    let security = query["security"] ?? (scheme == "vless" || scheme.hasPrefix("socks") ? "none" : "tls")
    let sni = query["sni"] ?? host
    let fp = query["fp"] ?? "chrome"
    var stream: [String: Any] = ["security": security]
    if security == "tls" {
        var tls: [String: Any] = ["serverName": sni]
        if let alpn = query["alpn"], !alpn.isEmpty { tls["alpn"] = alpn.split(separator: ",").map(String.init) }
        let pin = query["pinsha256"]
        if let pin, !pin.isEmpty { tls["pinnedPeerCertSha256"] = pin }
        if query["insecure"] == "1", pin?.isEmpty != false { return nil }
        if scheme == "vless" { tls["fingerprint"] = fp }
        stream["tlsSettings"] = tls
    }
    let kind: ProfileKind
    let settings: [String: Any]
    if scheme.hasPrefix("socks") {
        guard security == "none" || security == "tls" else { return nil }
        kind = .socks
        var fields: [String: Any] = ["address": host, "port": port]
        if !user.isEmpty {
            let pair = (uri.password == nil ? base64Text(user) ?? "" : secret).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            fields["user"] = String(pair[0])
            fields["pass"] = String(pair[1])
        }
        settings = fields
    } else if scheme == "vless" {
        if security == "reality" {
            guard let publicKey = query["pbk"], !publicKey.isEmpty else { return nil }
            var reality = ["serverName": sni, "fingerprint": fp, "password": publicKey,
                           "shortId": query["sid"] ?? "", "spiderX": query["spx"] ?? ""]
            if let verify = query["pqv"], !verify.isEmpty { reality["mldsa65Verify"] = verify }
            stream["realitySettings"] = reality
        } else if security != "tls" && security != "none" { return nil }
        let path = query["path"] ?? "/"
        let headerHost = query["host"] ?? ""
        switch query["type"] ?? "tcp" {
        case "tcp", "raw":
            stream["network"] = "raw"
            switch query["headertype"] ?? "none" {
            case "http":
                stream["rawSettings"] = ["header": ["type": "http", "request":
                    ["path": [path], "headers": ["Host": headerHost.components(separatedBy: ",")]]]]
            case "none": break
            default: return nil
            }
        case "xhttp", "splithttp":
            stream["network"] = "xhttp"
            var xhttp: [String: Any] = ["path": path, "host": headerHost, "mode": query["mode"] ?? "auto"]
            if let extra = query["extra"], !extra.isEmpty {
                guard let object = try? JSONSerialization.jsonObject(with: Data(extra.utf8)),
                      object is [String: Any] else { return nil }
                xhttp["extra"] = object
            }
            stream["xhttpSettings"] = xhttp
        case "ws", "httpupgrade":
            let transport = query["type"] ?? "ws"
            stream["network"] = transport
            stream[transport + "Settings"] = ["path": path, "host": headerHost]
        case "grpc":
            stream["network"] = "grpc"
            stream["grpcSettings"] = ["serviceName": query["servicename"] ?? "",
                                      "authority": query["authority"] ?? "", "multiMode": query["mode"] == "multi"]
        default: return nil
        }
        kind = security == "reality" ? .reality : .vless
        let credentials = ["id": secret, "encryption": query["encryption"] ?? "none", "flow": query["flow"] ?? ""]
        var flat: [String: Any] = ["address": host, "port": port]
        for (key, value) in credentials { flat[key] = value }
        settings = flat
    } else {
        guard security == "tls" else { return nil }
        stream["network"] = "hysteria"
        stream["hysteriaSettings"] = ["version": 2, "auth": secret] as [String: Any]
        var mask = [String: Any]()
        if let password = query["obfs-password"], !password.isEmpty {
            guard (query["obfs"] ?? "salamander") == "salamander" else { return nil }
            mask["udp"] = [["type": "salamander", "settings": ["password": password]] as [String: Any]]
        } else if let obfs = query["obfs"], !obfs.isEmpty { return nil }
        if let ports = query["mport"], !ports.isEmpty {
            mask["quicParams"] = ["udpHop": ["ports": ports, "interval": "30"]]
        }
        if !mask.isEmpty { stream["finalmask"] = mask }
        kind = .hysteria
        settings = ["version": 2, "address": host, "port": port]
    }
    let object: [String: Any] = ["tag": "amelia", "protocol": kind == .socks ? "socks" : (scheme == "vless" ? "vless" : "hysteria"),
                                 "settings": settings, "streamSettings": stream]
    guard let outbound = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { return nil }
    let name = safeLabel(uri.fragment ?? "")
    let identity = Data("\(scheme)|\(host)|\(port)|\(name)|\(query["type"] ?? "")".utf8)
    let id = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    return Location(id: id, name: name.isEmpty ? "Локация Amelia" : name, host: host, port: port,
                    kind: kind, outbound: outbound)
}
