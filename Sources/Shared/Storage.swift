import Darwin
import Foundation
import Security

enum SecureSubscription {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.ameliajustamelia.macos.subscription",
        kSecAttrAccount as String: "current",
        kSecAttrSynchronizable as String: false
    ]

    static func load() throws -> Subscription? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data,
              let value = try? JSONDecoder().decode(Subscription.self, from: data) else {
            throw AmeliaError.keychain
        }
        return value
    }

    static func save(_ subscription: Subscription) throws {
        let data = try JSONEncoder().encode(subscription)
        let value = [kSecValueData as String: data]
        var result = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(value) { _, last in last } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw AmeliaError.keychain }
    }

    static func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw AmeliaError.keychain }
    }
}

enum LocalStorage {
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Amelia.Net", isDirectory: true)
    }

    static func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    static func write(_ data: Data, to file: URL) throws {
        try prepare()
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("geo", isDirectory: true) }
    static var assets: URL? {
        guard let name = UserDefaults.standard.string(forKey: "geoActive"), name.hasPrefix("geo-"),
              UUID(uuidString: String(name.dropFirst(4))) != nil else { return bundled }
        let folder = directory.appendingPathComponent(name)
        return ["geoip.dat", "geosite.dat"].allSatisfy {
            FileManager.default.isReadableFile(atPath: folder.appendingPathComponent($0).path)
        } ? folder : bundled
    }
    static var geoAvailable: Bool {
        guard let assets else { return false }
        return ["geoip.dat", "geosite.dat"].allSatisfy {
            FileManager.default.isReadableFile(atPath: assets.appendingPathComponent($0).path)
        }
    }
}

enum CleanText {
    static func report(_ value: String, key: String?, limit: Int) -> String {
        var text = value
        if let key, !key.isEmpty {
            text = text.replacingOccurrences(of: key, with: "[скрыто]")
        }
        let secrets = [
            #"(?i)\b(?:vless|hysteria2|hy2|vmess|trojan|ss|amelia|https?|tg|socks5?)://[^\s<>]+"#,
            #"(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b"#,
            #"(?i)\b[0-9a-f]{16,}\b"#,
            #"(?i)(?:\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b|(?<!\w)(?:[0-9a-f]{0,4}:){2,}[0-9a-f:.]{0,20})"#,
            #"(?i)\b(?:password|passwd|authorization|token|key|sid)\s*[:=]\s*\S+"#,
            #"(?i)\bt\.[a-z0-9._~-]+\b"#,
            #"(?i)\b(?:ssid|wifi|wi-fi|пароль|ключ)\s*[:=]\s*[^\r\n]+"#,
            #"(?i)\b[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}\b"#
        ]
        for pattern in secrets {
            text = text.replacingOccurrences(of: pattern, with: "[скрыто]", options: .regularExpression)
        }
        return String(text.prefix(limit))
    }
}
