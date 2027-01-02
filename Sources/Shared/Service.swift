import CFNetwork
import CryptoKit
import Darwin
import Foundation
import Network

struct ExitAnswer: Decodable, Equatable, Sendable {
    let ok: Bool
    let ours: Bool?
    let via: String?
    let cc: String?
    let ip: String?

    var code: String? {
        guard let via, via.range(of: "^[a-zA-Z0-9_-]{1,32}$", options: .regularExpression) != nil else { return nil }
        return via
    }
    var country: String? {
        guard let cc, cc.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else { return nil }
        return cc
    }
    var displayIP: String? {
        guard let ip else { return nil }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return inet_pton(AF_INET, ip, &ipv4) == 1 || inet_pton(AF_INET6, ip, &ipv6) == 1 ? ip : nil
    }

    func matches(_ location: Location, requireAmelia: Bool = true) -> Bool {
        guard ok, ours != nil, displayIP != nil else { return false }
        if !requireAmelia { return true }
        guard ours == true else { return false }
        // A numbered profile can share an exit with another entry. Expose both identities.
        if let country, let expectedCountry = location.country { return country == expectedCountry }
        return code != nil || country != nil
    }

    func sameExit(as other: ExitAnswer) -> Bool {
        if let code, let otherCode = other.code { return code == otherCode && country == other.country }
        return displayIP != nil && displayIP == other.displayIP
    }
}

enum HTTPRoute: Sendable {
    case direct, system, proxy(Int)
}

struct SupportReply: Decodable, Identifiable, Sendable {
    let id: String
    let ts: Double
    let d: String
    let x: String
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum AmeliaService {
    static func request(_ url: URL, route: HTTPRoute = .direct, timeout: Double = 6, maxBytes: Int = 262_144,
                        method: String = "GET", json: [String: Any]? = nil,
                        manual: Bool = false, prefixOnly: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = timeout
        settings.timeoutIntervalForResource = timeout
        settings.httpCookieStorage = nil
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.waitsForConnectivity = false
        let disabled: [String: Any] = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                       "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        switch route {
        case .direct: settings.connectionProxyDictionary = disabled
        case .system: break
        case .proxy(let port):
            if #available(macOS 14, *) {
                guard let number = UInt16(exactly: port), let proxyPort = NWEndpoint.Port(rawValue: number) else {
                    throw AmeliaError.request
                }
                let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: proxyPort)
                settings.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
            } else {
                settings.connectionProxyDictionary = disabled.merging([
                    "HTTPEnable": 1, "HTTPSEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPSProxy": "127.0.0.1",
                    "HTTPPort": port, "HTTPSPort": port, "ExcludeSimpleHostnames": 0, "ExceptionsList": []
                ]) { _, new in new }
            }
        }
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = json == nil ? method : "POST"
        if let host = url.host, Contract.mirrors.contains(host) {
            request.setValue("AmeliaMac/\(Contract.version) Xray/\(Contract.xray) Pick/\(manual ? "manual" : "auto")",
                             forHTTPHeaderField: "User-Agent")
        }
        if let json {
            let body = try JSONSerialization.data(withJSONObject: json)
            guard body.count <= 65_536 else { throw AmeliaError.request }
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse,
              prefixOnly || method == "HEAD" || response.expectedContentLength <= maxBytes else { throw AmeliaError.request }
        var body = Data()
        if maxBytes > 0 && method != "HEAD" {
            for try await byte in bytes {
                if prefixOnly && body.count == maxBytes { break }
                guard body.count < maxBytes else { throw AmeliaError.request }
                body.append(byte)
            }
        }
        return (body, response)
    }

    static func restrictedNetwork(mirror: String?) async -> Bool {
        let local = ["https://ya.ru", "https://www.gosuslugi.ru", "https://vk.com"]
        var external = ["https://www.google.com/generate_204", "https://1.1.1.1/cdn-cgi/trace"]
        if let mirror, Contract.mirrors.contains(mirror) { external.append(Contract.url(mirror, "/").absoluteString) }
        guard await reachable(local, route: .direct, timeout: 4, anyResponse: true) != nil else { return false }
        return await reachable(external, route: .direct, timeout: 4, anyResponse: true) == nil
    }

    static func resolves() async -> Bool {
        await Task.detached(priority: .utility) {
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(Contract.mirrors[0], nil, nil, &result)
            if let result { freeaddrinfo(result) }
            return status == 0
        }.value
    }

    static func subscriptionMirrors(_ last: String?) -> [String] {
        var list = Contract.mirrors
        if let last, let index = list.firstIndex(of: last) {
            list.remove(at: index)
            list.insert(last, at: 0)
        }
        return list
    }

    static func subscription(key: String, previous: Subscription?, proxy: Int?, recovery: Bool = false,
                             manual: Bool = false) async throws -> Subscription {
        let mirrors = subscriptionMirrors(previous?.mirror)
        let routes: [HTTPRoute] = proxy.map { [.proxy($0), .direct] } ?? [.direct]
        var notFound = false
        let deadline = recovery ? Date().addingTimeInterval(22) : .distantFuture
        for route in routes {
            for mirror in mirrors {
                try Task.checkCancellation()
                let timeout = min(recovery ? 4 : 9, deadline.timeIntervalSinceNow)
                guard timeout > 0 else { throw AmeliaError.subscription }
                guard let (data, response) = try? await request(Contract.url(mirror, "/sub/" + key), route: route,
                                                                timeout: timeout, manual: manual) else { continue }
                if response.statusCode == 404 { notFound = true }
                guard (200...299).contains(response.statusCode),
                      var fresh = try? Subscription.parse(data: data, key: key, response: response, mirror: mirror) else { continue }
                fresh.routes = fresh.routes ?? previous?.routes
                guard let first = fresh.validationSample,
                      (try? await CoreCheck.validate(first, routes: fresh.routes, settings: RoutingSettings())) != nil else { continue }
                return fresh
            }
        }
        throw notFound ? AmeliaError.unknownKey : AmeliaError.subscription
    }

    static func responseTime(route: HTTPRoute, timeout: Double = 6) async -> Int? {
        if let time = await reachable(Contract.health, route: route, timeout: timeout, anyResponse: false) { return time }
        guard !Task.isCancelled else { return nil }
        return await reachable([Contract.fallbackHealth], route: route, timeout: timeout, anyResponse: true)
    }

    static func reachable(_ urls: [String], route: HTTPRoute, timeout: Double, anyResponse: Bool) async -> Int? {
        await withTaskGroup(of: Int?.self) { group in
            for url in urls {
                group.addTask {
                    let start = ContinuousClock.now
                    guard let url = URL(string: url),
                          let (_, response) = try? await request(url, route: route, timeout: timeout, maxBytes: 262_144,
                                                                 method: anyResponse ? "HEAD" : "GET"),
                          anyResponse || response.statusCode == 204 else { return nil }
                    let elapsed = start.duration(to: .now).components
                    return max(1, Int(elapsed.attoseconds / 1_000_000_000_000_000) + Int(elapsed.seconds) * 1000)
                }
            }
            for await answer in group {
                if let answer { group.cancelAll(); return answer }
            }
            return nil
        }
    }

    static func exit(route: HTTPRoute, direct: Bool = false) async -> ExitAnswer? {
        let hosts = direct ? Contract.exitHosts + Array(Contract.mirrors.prefix(3)) : Contract.exitHosts
        return await withTaskGroup(of: ExitAnswer?.self) { group in
            for host in hosts {
                group.addTask {
                    guard let (body, res) = try? await request(Contract.url(host, "/app/whoami"), route: route,
                                                               timeout: 8, maxBytes: 16_384), res.statusCode == 200,
                          let answer = try? JSONDecoder().decode(ExitAnswer.self, from: body), answer.ok,
                          answer.ours != nil, answer.displayIP != nil else { return nil }
                    return answer
                }
            }
            for await answer in group {
                if let answer { group.cancelAll(); return answer }
            }
            return nil
        }
    }

    static func hints() async -> OperatorHints? {
        for host in Contract.postHosts {
            guard !Task.isCancelled else { return nil }
            if let (body, res) = try? await request(Contract.url(host, "/app/hints"), timeout: 3, maxBytes: 65_536),
               res.statusCode == 200, let value = try? JSONDecoder().decode(OperatorHints.self, from: body) { return value }
        }
        return nil
    }

    static func cabinet(key: String, payment: Bool) async throws -> URL {
        struct Token: Decodable { let ok: Bool; let t: String; let me: String; let buy: String }
        let deadline = Date().addingTimeInterval(5)
        for host in Contract.siteHosts {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            guard let (body, res) = try? await request(Contract.url(host, "/app/site-token"), timeout: min(2, remaining),
                                                       maxBytes: 16_384, json: ["key": key]), res.statusCode == 200,
                  let token = try? JSONDecoder().decode(Token.self, from: body), token.ok,
                  token.t.range(of: #"^t\.[A-Za-z0-9._~-]+$"#, options: .regularExpression) != nil,
                  token.me == "/me/\(token.t)", token.buy == "/buy?sid=\(token.t)" else { continue }
            return Contract.url(host, payment ? token.buy : token.me)
        }
        throw AmeliaError.request
    }

    static func post(_ path: String, body: [String: Any], proxy: Int?, siteCheck: Bool = false, manual: Bool = false) async throws -> Data {
        let via = proxy.map(HTTPRoute.proxy)
        let routes: [HTTPRoute] = siteCheck ? [via, .direct].compactMap { $0 } : [.direct, via].compactMap { $0 }
        for route in routes {
            for host in siteCheck ? Contract.exitHosts : Contract.postHosts {
                try Task.checkCancellation()
                var payload = body
                if path == "/app/report" {
                    if case .proxy = route { payload["path"] = "tunnel" }
                    else { payload["path"] = "direct" }
                }
                do {
                    let (data, res) = try await request(Contract.url(host, path), route: route, timeout: 5,
                                                        maxBytes: 65_536, json: payload, manual: manual)
                    if (200...299).contains(res.statusCode) { return data }
                    if path != "/app/support/thread" || [400, 429].contains(res.statusCode) { throw AmeliaError.request }
                } catch let error as URLError where [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
                    continue
                } catch {
                    // An unanswered POST may already have reached support.
                    if path != "/app/support/thread" { throw error }
                }
            }
        }
        throw AmeliaError.request
    }

    static func thread(key: String, proxy: Int?) async throws -> [SupportReply] {
        struct Thread: Decodable { let ok: Bool; let items: [SupportReply] }
        let hash = SHA256.hash(data: Data(("amelia-support:" + key).utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        let data = try await post("/app/support/thread", body: ["h": hash], proxy: proxy)
        let response = try JSONDecoder().decode(Thread.self, from: data)
        guard response.ok else { throw AmeliaError.request }
        return response.items
    }
}
