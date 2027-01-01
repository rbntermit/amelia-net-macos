import Darwin
import Foundation
import Network

private func expect(_ success: @autoclosure () -> Bool, _ message: String) {
    guard success() else {
        FileHandle.standardError.write(Data(("FAIL " + message + "\n").utf8))
        Darwin.exit(1)
    }
}

@main
@MainActor
struct MacChecks {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { Darwin.exit(64) }
        let bundle = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let engine = bundle.appendingPathComponent("Contents/MacOS/amelia-core")
        let reality = "vless://00000000-0000-4000-8000-000000000001@edge.example.invalid:443?security=reality"
            + "&type=xhttp&sni=front.example.invalid&pbk=AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0123&mode=auto#%D0%A8%D0%B2%D0%B5%D1%86%D0%B8%D1%8F%201"
        let hy2 = "hysteria2://fixture-password@relay.example.invalid:443?sni=relay.example.invalid&obfs=salamander"
            + "&obfs-password=fixture-obfs#%D0%9A%D0%B0%D0%B7%D0%B0%D1%85%D1%81%D1%82%D0%B0%D0%BD%202"
        let headers = HTTPURLResponse(url: URL(string: "https://example.invalid/sub/demo")!, statusCode: 200,
            httpVersion: nil, headerFields: ["Profile-Title": "Amelia",
                "Subscription-Userinfo": "upload=1; download=2; expire=1900000000",
                "Profile-Update-Interval": "8",
                "routing": "happ://routing/onadd/" + Data(#"{"DirectSites":["example.ru"]}"#.utf8).base64EncodedString()])!
        let base64 = Data((reality + "\n" + hy2 + "\n" + reality).utf8).base64EncodedData()
        let subscription = try Subscription.parse(data: base64, key: "demo", response: headers)
        expect(subscription.locations.count == 2, "base64 subscription and profile deduplication")
        expect(subscription.expires?.timeIntervalSince1970 == 1900000000, "expiry header")
        expect(subscription.interval == 28800, "refresh interval")
        expect(subscription.routes?.directSites == ["example.ru"], "routing header")
        expect(parseKey("amelia://key/synthetic_key") == "synthetic_key", "deep link")
        expect(parseKey("https://example.invalid/sub/synthetic_key?source=test") == "synthetic_key", "subscription URL import")
        expect(parseKey("amelia://settings/synthetic_key") == nil, "invalid deeplink rejected")
        expect(siteDomain("https://www.example.ru/path") == "example.ru", "domain normalization")
        expect(siteDomain("127.0.0.1") == nil, "invalid site rule")
        let stamp = Date()
        let first = subscription.locations[0]
        let second = subscription.locations[1]
        let ordered = LocationOrder.order([first, second], after: nil, expired: false,
            measurements: [first.id: Measurement(at: stamp, milliseconds: 85),
                           second.id: Measurement(at: stamp, milliseconds: 42)],
            quarantine: [:], hints: nil, preferred: nil, best: true, now: stamp)
        expect(ordered.first == second, "best uses recent ping")
        expect(LocationOrder.order([first, second], after: first, expired: false, measurements: [:],
            quarantine: [:], hints: nil, preferred: nil) == [second], "failover rotates in subscription order")
        expect(!SwitchMode.automatic.allows(manual: true, locked: false), "manual switch policy")
        let cleaned = CleanText.report("demo 192.0.2.20 vless://fixture user@example.invalid", key: "demo", limit: 500)
        expect(!cleaned.contains("demo") && !cleaned.contains("192.0.2.20") &&
            !cleaned.contains("vless://") && !cleaned.contains("user@"), "report redaction")
        let wrongExit = ExitAnswer(ok: true, ours: true, via: "nl1", cc: "NL", ip: "192.0.2.1")
        expect(!wrongExit.matches(second), "different exit country rejected")
        expect(!ExitAnswer(ok: true, ours: false, via: nil, cc: "KZ", ip: "192.0.2.1").matches(second), "direct exit rejected")
        var permission = ProxyPermissionAttempt()
        expect(!permission.consume(), "automatic start cannot request system permission")
        permission.begin()
        expect(permission.consume(), "user start can request system permission")
        expect(!permission.consume(), "failover cannot repeat the permission request")
        permission.begin()
        permission.clear()
        expect(!permission.consume(), "disconnect cancels unused permission")
        let target = URL(string: "https://fixture.example.invalid/")!
        let installed: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 42137]
        expect(SystemProxy.publishedPort(for: target, settings: installed as CFDictionary) == 42137, "effective HTTPS setting selected")
        let bypass = installed.merging(["ExceptionsList": ["fixture.example.invalid"]]) { _, new in new }
        expect(SystemProxy.publishedPort(for: target, settings: bypass as CFDictionary) == nil, "proxy exceptions are honored")
        try appReleases()
        expect(subscription.used == 3, "usage")
        expect(siteDomain("https://name:password@www.Example.ru.:443/p?a=b") == "example.ru", "strip private URL components")
        expect(siteDomain("https://пример.рф/") == "xn--e1afmkfd.xn--p1ai", "IDN")
        expect(AmeliaService.subscriptionMirrors(Contract.mirrors[4]) == [Contract.mirrors[4]] + Array(Contract.mirrors.prefix(4)), "mirror order")
        expect(SiteResult.label(302) == SiteResult.label(404) && SiteResult.label(403) != SiteResult.label(404)
            && SiteResult.label(429) != SiteResult.label(403) && SiteResult.label(503) != SiteResult.label(204), "service outcomes")
        expect(!SiteResult.gemini("forbidden") && SiteResult.gemini("not available in your country"), "explicit country signal")
        expect(LocationOrder.order([first, second], after: nil, expired: false,
            measurements: [second.id: Measurement(at: stamp, milliseconds: 1)], quarantine: [:],
            hints: nil, preferred: second.id).first == first, "auto preserves subscription order")
        let additional = try migration()
        try speedChecks()
        for location in subscription.locations + additional {
            let probe = try unusedLoopbackPort()
            let config = try CoreConfiguration.make(location: location, port: nil, probe: probe, profile: subscription.routes,
                settings: RoutingSettings(mode: .russianDirect, personal: ["example.net": .direct]), geo: true, vpn: false)
            let process = try launch(engine, bundle: bundle, command: "check", config: config)
            process.0.waitUntilExit()
            expect(process.0.terminationStatus == 0, "native engine accepts generated \(location.kind.rawValue) config")
        }
        try routeChecks(engine, bundle: bundle, location: first)
        try await loopback(engine, bundle: bundle)
        try await checkHTTPSProxy()
        print("PASS subscription, routing, redaction, REALITY/XHTTP, Hysteria2, DNS, personal rules, HTTP proxy, HTTPS CONNECT, ping, EOF and reconnect")
    }

    static func speedChecks() throws {
        let data = Data("""
        socks://127.0.0.1:23341#Twin
        socks://127.0.0.1:23342#Twin
        socks://127.0.0.1:23343#Third
        socks://127.0.0.1:23344#%D0%A2%D0%BE%D0%BB%D1%8C%D0%BA%D0%BE%20Telegram
        """.utf8)
        let rows = try Subscription.parse(data: data, key: nil).locations
        expect(rows.count == 4 && rows[0].name == rows[1].name && rows[0].id != rows[1].id, "distinct identical names")
        let original = rows.map(\.id)
        let current = rows[1]
        let revision = UUID()
        var plan = SpeedPlan(.compare, locations: rows + [rows[0]], revision: revision)
        expect(plan.targets == Array(original.prefix(3)) && plan.total == 30, "deduplication and Telegram reserve")
        plan.mode = .quick
        expect(plan.total == 6, "quick cap")
        expect(plan.valid(current: revision, busy: false, online: true), "current plan")
        expect(!plan.valid(current: revision, busy: true, online: true), "busy or cleaning")
        expect(!plan.valid(current: revision, busy: false, online: false), "offline")
        for _ in ["B", "A", "replacement", "edited profiles"] {
            expect(!plan.valid(current: UUID(), busy: false, online: true), "stale confirmation")
        }
        let stamp = Date()
        let value = SpeedValue(mbps: 20, time: stamp)
        var round = SpeedRound(targets: plan.targets, mode: .quick)
        round.outcomes[original[0]] = .value(value)
        round.outcomes[original[1]] = .failed
        round.stopped = true
        expect(round.remaining == [original[2]] && round.retry.isEmpty, "interrupted queue")
        let resume = SpeedPlan(.resume, locations: rows.filter { round.remaining.contains($0.id) }, revision: revision, mode: round.mode)
        expect(resume.total == 2 && resume.targets == [original[2]], "confirm remaining only")
        round.stopped = false
        round.outcomes[original[2]] = .value(SpeedValue(mbps: 18, time: stamp))
        expect(round.retry == [original[1]] && round.ranked(at: stamp).map(\.id) == [original[0], original[2]], "rank and retry")
        expect(round.ranked(at: stamp.addingTimeInterval(86400)).isEmpty, "24 hour expiration")
        plan.selected = []
        expect(!plan.valid(current: revision, busy: false, online: true), "empty")
        expect(SpeedPlan(.compare, locations: [rows[3]], revision: revision).targets.isEmpty, "reserve only")
        expect(current == rows[1] && original == rows.map(\.id), "model inputs unmodified")
    }

    static func migration() throws -> [Location] {
        let legacy = Data("""
        {"remarks":"Example","outbounds":[
          {"tag":"edge","protocol":"vless","settings":{"vnext":[
            {"address":"127.0.0.1","port":24001,"users":[
              {"id":"00000000-0000-4000-8000-000000000001","encryption":"none"},
              {"id":"00000000-0000-4000-8000-000000000002","encryption":"none"}]},
            {"address":"::1","port":24002,"users":[{"id":"00000000-0000-4000-8000-000000000003","encryption":"none"}]}]}},
          {"tag":"backup","protocol":"socks","settings":{"servers":[{"address":"127.0.0.1","port":24003,
            "users":[{"user":"test","pass":"fixture"}]}]}}],
          "routing":{"rules":[{"type":"field","domain":["domain:example.invalid"],"outboundTag":"edge"}]}}
        """.utf8)
        let row = try Subscription.parse(data: legacy.base64EncodedData(), key: nil).locations[0]
        let graph = try ProfileConfig(data: row.outbound)
        expect(graph.outbounds.compactMap { $0["tag"] as? String } == ["edge","edge-2","edge-3","backup"], "preserved tags and order")
        expect(graph.speedOutbound == nil && graph.groups["edge"] != nil, "no ambiguous speed route")
        let bytes = try CoreConfiguration.make(location: row, port: nil, probe: 2000, profile: nil,
            settings: RoutingSettings(mode: .all), geo: false, vpn: false)
        let text = String(decoding: bytes, as: UTF8.self)
        expect(!text.contains("vnext") && text.contains("roundRobin") && text.contains("balancerTag")
            && text.contains("example.invalid") && text.contains("fixture"), "flat outbound migration and rule")
        let collision = String(decoding: legacy, as: UTF8.self).replacingOccurrences(of: "backup", with: "edge-other")
        let unrelated = try ProfileConfig(data: Data(collision.utf8))
        expect(unrelated.groups["edge"] == nil, "prefix collision")
        let vision = "vless://00000000-0000-4000-8000-000000000001@edge.example.invalid:443?security=tls&flow=xtls-rprx-vision"
        return [row, try Subscription.parse(data: Data(vision.utf8), key: nil).locations[0]]
    }

    static func appReleases() throws {
        for vpn in [false, true] {
            let suffix = vpn ? "-vpn" : ""
            let signature = Data(repeating: 0, count: 64).base64EncodedString()
            let feed = """
            <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
            <enclosure url="\(AppRelease.base)Amelia.Net-1.2.3-macOS-universal\(suffix).dmg" length="12" sparkle:edSignature="\(signature)"/>
            </item></channel></rss>
            """
            // Structural fixture only. It must never enter a signed installation path.
            try AppRelease.validate(Data(feed.utf8), vpn: vpn)
            expect((try? AppRelease.validate(Data(feed.utf8), vpn: !vpn)) == nil, "wrong channel")
            for other in ["http://example.invalid/", "https://github.com/", AppRelease.base + "../", "https://sub.ameliajustamelia.com@other.invalid/"] {
                let bad = feed.replacingOccurrences(of: AppRelease.base, with: other)
                expect((try? AppRelease.validate(Data(bad.utf8), vpn: vpn)) == nil, "untrusted feed")
            }
        }
    }

    static func launch(_ engine: URL, bundle: URL, command: String, config: Data) throws -> (Process, Pipe, Pipe) {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = engine
        process.arguments = [command]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["XRAY_LOCATION_ASSET": bundle.appendingPathComponent("Contents/Resources/geo").path]
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: config + Data([10]))
        if command == "check" || command == "route" { try input.fileHandleForWriting.close() }
        return (process, input, output)
    }

    static func routeChecks(_ engine: URL, bundle: URL, location: Location) throws {
        let settings = RoutingSettings(mode: .recommended, personal: [
            "example.invalid": .direct, "inside.example.invalid": .tunneled
        ])
        let profile = RouteProfile(directIP: ["192.0.2.0/24"])
        let hosts = ["dns.test.invalid": "192.0.2.10", "remote.test.invalid": "203.0.113.9",
                     "sub.example.invalid": "203.0.113.10", "deep.inside.example.invalid": "203.0.113.11"]
        for vpn in [false, true] {
            let config = try CoreConfiguration.make(location: location, port: nil, probe: 2000,
                profile: profile, settings: settings, geo: false, vpn: vpn)
            var doc = try JSONSerialization.jsonObject(with: config) as! [String: Any]
            doc["dns"] = ["hosts": hosts, "servers": ["127.0.0.1"]] as [String: Any]
            doc["ingress"] = vpn ? "packet" : "web"
            for (host, want) in [("sub.example.invalid", "direct"), ("deep.inside.example.invalid", "proxy"),
                                 ("dns.test.invalid", "direct"), ("remote.test.invalid", "proxy")] {
                doc["site"] = host
                let (process, _, output) = try launch(engine, bundle: bundle, command: "route",
                    config: JSONSerialization.data(withJSONObject: doc))
                process.waitUntilExit()
                let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                expect(process.terminationStatus == 0 && result == want, "route \(host) → \(want), got \(result)")
            }
        }
    }

    static func loopback(_ engine: URL, bundle: URL) async throws {
        let listener = try loopbackListener()
        let queue = DispatchQueue(label: "amelia.test.loopback")
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 10, maximumLength: 4096) { data, _, _, _ in
                let ping = String(decoding: data ?? Data(), as: UTF8.self).contains("/ping ")
                let response = ping ? Data("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8)
                    : Data("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 7\r\n\r\nfixture".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let origin = try await start(listener, queue: queue)
        let local = URL(string: "http://127.0.0.1:\(origin)/")!
        let (direct, directResponse) = try await AmeliaService.request(local, route: .direct, timeout: 5)
        expect(direct == Data("fixture".utf8), "loopback origin responded (HTTP \(directResponse.statusCode))")
        let proxy = try unusedLoopbackPort()
        let config: [String: Any] = [
            "log": ["loglevel": "none"],
            "inbounds": [["listen": "127.0.0.1", "port": proxy, "protocol": "http"]],
            "outbounds": [["protocol": "freedom", "settings": ["redirect": "127.0.0.1:\(origin)"]]]
        ]
        let invalid = await AmeliaService.reachable([local.absoluteString], route: .direct, timeout: 5, anyResponse: false)
        expect(invalid == nil, "HTTP 200 is not a 204 ping")
        // Bind the same port again to verify shutdown and reconnection.
        for _ in 0..<2 {
            let (process, stdin, stdout) = try launch(engine, bundle: bundle, command: "session",
                                                      config: JSONSerialization.data(withJSONObject: config))
            defer { if process.isRunning { process.terminate() } }
            let byte = try stdout.fileHandleForReading.read(upToCount: 1)
            expect(byte == Data([1]), "core signals listener readiness")
            let url = URL(string: "http://fixture.example.invalid/")!
            let (body, response) = try await AmeliaService.request(url, route: .proxy(proxy), timeout: 5)
            expect(body == Data("fixture".utf8), "request passed through Xray (HTTP \(response.statusCode))")
            let ping = await AmeliaService.reachable(["http://fixture.example.invalid/ping"],
                route: .proxy(proxy), timeout: 5, anyResponse: false)
            expect((ping ?? 0) > 0, "HTTP 204 ping via core")
            try stdin.fileHandleForWriting.close()
            for _ in 0..<40 {
                if !process.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            expect(!process.isRunning && process.terminationStatus == 0, "core exits when stdin closes")
        }
    }

    static func checkHTTPSProxy() async throws {
        actor Capture {
            private(set) var connect = false
            func record(_ bytes: Data?) {
                let text = bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if text.hasPrefix("CONNECT fixture.example.invalid:443 ") { connect = true }
            }
        }
        let captured = Capture()
        let listener = try loopbackListener()
        let queue = DispatchQueue(label: "amelia.test.connect")
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 45, maximumLength: 4096) { bytes, _, _, _ in
                Task {
                    await captured.record(bytes)
                    let refused = Data("HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
                    connection.send(content: refused, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        let port = try await start(listener, queue: queue)
        _ = try? await AmeliaService.request(URL(string: "https://fixture.example.invalid/")!,
                                             route: .proxy(Int(port)), timeout: 5)
        let didConnect = await captured.connect
        expect(didConnect, "URLSession sends an HTTPS CONNECT to the configured proxy")
    }

    static func loopbackListener() throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return try NWListener(using: parameters)
    }

    static func start(_ listener: NWListener, queue: DispatchQueue) async throws -> UInt16 {
        listener.start(queue: queue)
        for _ in 0..<80 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw AmeliaError.request
    }
}
