import CFNetwork
import Darwin
import Foundation
import Security
import SystemConfiguration

// Each operation holds the SystemConfiguration lock. The journal is durable before commit.
// The watcher receives only an authorization reference and lease ID through its stdin.
enum SystemProxy {
    private struct Service: Codable {
        let id: String
        let previous: Data
        let enabled: Bool
    }

    private struct Lease: Codable {
        let id: UUID
        let port: Int
        let services: [Service]
    }

    private static let journal = LocalStorage.directory.appendingPathComponent("proxy-lease.plist")
    static var needsRecovery: Bool { FileManager.default.fileExists(atPath: journal.path) }

    static func publishedPort(for url: URL, settings: CFDictionary?) -> Int? {
        guard let settings,
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let first = proxies.first,
              let type = first[kCFProxyTypeKey as String] as? String,
              [kCFProxyTypeHTTP as String, kCFProxyTypeHTTPS as String].contains(type),
              first[kCFProxyHostNameKey as String] as? String == "127.0.0.1" else { return nil }
        return first[kCFProxyPortNumberKey as String] as? Int
    }

    static func isPublished(port: Int) -> Bool {
        let url = Contract.url(Contract.exitHosts[0], "/app/whoami")
        return publishedPort(for: url, settings: SCDynamicStoreCopyProxies(nil)) == port
    }

    static func authorization() throws -> AuthorizationRef {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else {
            throw AmeliaError.proxyPermission
        }
        let result = "system.services.systemconfiguration.network".withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(reference, &rights, nil, [.extendRights, .interactionAllowed, .preAuthorize], nil)
            }
        }
        guard result == errAuthorizationSuccess else {
            AuthorizationFree(reference, [])
            throw AmeliaError.proxyPermission
        }
        return reference
    }

    private static func withPreferences<T>(_ auth: AuthorizationRef, perform: (SCPreferences) throws -> T) throws -> T {
        guard let preferences = SCPreferencesCreateWithAuthorization(nil, "Amelia.Net" as CFString, nil, auth),
              SCPreferencesLock(preferences, true) else { throw AmeliaError.proxyPermission }
        defer { SCPreferencesUnlock(preferences) }
        SCPreferencesSynchronize(preferences)
        return try perform(preferences)
    }

    private static func installed(_ port: Int) -> [String: Any] {
        ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port, "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1",
         "HTTPSPort": port, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
         "ExcludeSimpleHostnames": 0, "ExceptionsList": [String]()]
    }

    static func acquire(id: UUID, port: Int, auth: AuthorizationRef) throws {
        try withPreferences(auth) { preferences in
            guard !needsRecovery else { throw AmeliaError.proxyBusy }
            guard let set = SCNetworkSetCopyCurrent(preferences),
                  let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else {
                throw AmeliaError.proxyPermission
            }
            let values = installed(port)
            var entries = [Service]()
            for service in services where SCNetworkServiceGetEnabled(service) {
                guard let identifier = SCNetworkServiceGetServiceID(service),
                      let proxy = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else { continue }
                let current = SCNetworkProtocolGetConfiguration(proxy) as? [String: Any] ?? [:]
                let prior = current.filter { values[$0.key] != nil }
                let snapshot = try PropertyListSerialization.data(fromPropertyList: prior, format: .binary, options: 0)
                entries.append(Service(id: identifier as String, previous: snapshot, enabled: SCNetworkProtocolGetEnabled(proxy)))
                let amended = current.merging(values) { _, value in value }
                guard SCNetworkProtocolSetConfiguration(proxy, amended as CFDictionary),
                      SCNetworkProtocolSetEnabled(proxy, true) else { throw AmeliaError.proxyPermission }
            }
            guard !entries.isEmpty else { throw AmeliaError.proxyPermission }
            let lease = Lease(id: id, port: port, services: entries)
            try LocalStorage.write(PropertyListEncoder().encode(lease), to: journal)
            guard SCPreferencesCommitChanges(preferences), SCPreferencesApplyChanges(preferences) else {
                throw AmeliaError.proxyPermission
            }
        }
    }

    static func restore(id: UUID? = nil, auth: AuthorizationRef) throws {
        guard needsRecovery else { return }
        try withPreferences(auth) { preferences in
            guard needsRecovery else { return }
            let lease = try PropertyListDecoder().decode(Lease.self, from: Data(contentsOf: journal))
            guard id == nil || id == lease.id else { return }
            let ours = installed(lease.port)
            for entry in lease.services {
                guard let service = SCNetworkServiceCopy(preferences, entry.id as CFString),
                      let proxy = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
                      var current = SCNetworkProtocolGetConfiguration(proxy) as? [String: Any] else { continue }
                let ownHTTP = (current["HTTPProxy"] as? String) == "127.0.0.1" && (current["HTTPPort"] as? Int) == lease.port
                let ownHTTPS = (current["HTTPSProxy"] as? String) == "127.0.0.1" && (current["HTTPSPort"] as? Int) == lease.port
                guard ownHTTP || ownHTTPS else { continue }
                let previous = try PropertyListSerialization.propertyList(from: entry.previous, options: [], format: nil)
                    as? [String: Any] ?? [:]
                for (key, value) in ours {
                    if key.hasPrefix("HTTPS"), !ownHTTPS { continue }
                    if (key == "HTTPProxy" || key == "HTTPPort" || key == "HTTPEnable"), !ownHTTP { continue }
                    guard let present = current[key] as? NSObject, present.isEqual(value) else { continue }
                    current[key] = previous[key]
                }
                guard SCNetworkProtocolSetConfiguration(proxy, current.isEmpty ? nil : current as CFDictionary),
                      SCNetworkProtocolSetEnabled(proxy, entry.enabled || (ownHTTP != ownHTTPS)) else {
                    throw AmeliaError.proxyRecovery
                }
            }
            guard SCPreferencesCommitChanges(preferences), SCPreferencesApplyChanges(preferences) else {
                throw AmeliaError.proxyRecovery
            }
            try FileManager.default.removeItem(at: journal)
        }
    }
}

struct ProxyPermissionAttempt {
    private var allowed = false

    mutating func begin() { allowed = true }
    mutating func clear() { allowed = false }

    mutating func consume() -> Bool {
        defer { allowed = false }
        return allowed
    }
}

final class ProxyLease {
    private final class Authorization {
        let value: AuthorizationRef
        init() throws { value = try SystemProxy.authorization() }
        deinit { AuthorizationFree(value, []) }
    }

    private let id = UUID()
    private let authorization: Authorization
    private let watcher = Process()
    private let lifetime = Pipe()
    let port: Int

    init(port: Int) throws {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "amelia-proxy-watchdog") else {
            throw AmeliaError.missingCore
        }
        self.port = port
        authorization = try Authorization()
        let auth = authorization.value
        do {
            var external = AuthorizationExternalForm()
            guard AuthorizationMakeExternalForm(auth, &external) == errAuthorizationSuccess else {
                throw AmeliaError.proxyPermission
            }
            watcher.executableURL = helper
            watcher.arguments = [id.uuidString]
            watcher.standardInput = lifetime
            watcher.standardOutput = FileHandle.nullDevice
            watcher.standardError = FileHandle.nullDevice
            try watcher.run()
            try withUnsafeBytes(of: &external) { try lifetime.fileHandleForWriting.write(contentsOf: Data($0)) }
            try SystemProxy.acquire(id: id, port: port, auth: auth)
        } catch {
            try? SystemProxy.restore(id: id, auth: auth)
            try? lifetime.fileHandleForWriting.close()
            throw error
        }
    }

    func restore() throws {
        try SystemProxy.restore(id: id, auth: authorization.value)
        try? lifetime.fileHandleForWriting.close()
    }

    deinit {
        try? lifetime.fileHandleForWriting.close()
    }
}
