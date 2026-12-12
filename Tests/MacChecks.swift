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
            quarantine: [:], hints: nil, preferred: nil, now: stamp)
        expect(ordered.first == second, "auto pick by most recent ping")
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
        for location in subscription.locations {
            let probe = try unusedLoopbackPort()
            let config = try CoreConfiguration.make(location: location, port: nil, probe: probe, profile: subscription.routes,
                settings: RoutingSettings(mode: .russianDirect, personal: ["example.net": .direct]), geo: true, vpn: false)
            let process = try launch(engine, bundle: bundle, command: "check", config: config)
            process.0.waitUntilExit()
            expect(process.0.terminationStatus == 0, "native engine accepts generated \(location.kind.rawValue) config")
        }
        try await loopback(engine, bundle: bundle)
        try await checkHTTPSProxy()
        print("PASS subscription, routing, redaction, REALITY/XHTTP, Hysteria2, HTTP proxy, HTTPS CONNECT and EOF")
    }

    static func appReleases() throws {
        func row(_ tag: String, draft: Bool = false, vpn: Bool = false, state: String = "uploaded") -> [String: Any] {
            let version = tag.dropFirst()
            let suffix = vpn ? "-vpn" : ""
            return ["tag_name": tag, "draft": draft, "assets": [
                ["name": "Amelia.Net-\(version)-macOS-universal\(suffix).dmg", "state": state]
            ]]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            row("v1.9.9"), row("v1.10.0"), row("v2.0.0", draft: true),
            row("v3.0.0", vpn: true), row("v4.0.0", state: "open"), row("v7.0.0/delete")
        ])
        let proxy = try AppRelease.latest(in: data, current: "1.9.0", vpn: false)
        expect(proxy?.version == "1.10.0", "preview checks ignore drafts and unfinished assets and compare numeric versions")
        expect(proxy?.page.path.hasSuffix("/v1.10.0") == true, "preview opens the known official release")
        let vpn = try AppRelease.latest(in: data, current: "1.9.0", vpn: true)
        expect(vpn?.version == "3.0.0", "VPN updates stay on the matching distribution")
        let current = try AppRelease.latest(in: data, current: "1.10.0", vpn: false)
        expect(current == nil, "the release checker does not offer a downgrade or reinstall")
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
        if command == "check" { try input.fileHandleForWriting.close() }
        return (process, input, output)
    }

    static func loopback(_ engine: URL, bundle: URL) async throws {
        let listener = try loopbackListener()
        let queue = DispatchQueue(label: "amelia.test.loopback")
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let response = Data("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 7\r\n\r\nfixture".utf8)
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
        let (process, stdin, stdout) = try launch(engine, bundle: bundle, command: "session",
                                                  config: JSONSerialization.data(withJSONObject: config))
        defer { if process.isRunning { process.terminate() } }
        let byte = try stdout.fileHandleForReading.read(upToCount: 1)
        expect(byte == Data([1]), "core signals listener readiness")
        let url = URL(string: "http://fixture.example.invalid/")!
        let (body, response) = try await AmeliaService.request(url, route: .proxy(proxy), timeout: 5)
        expect(body == Data("fixture".utf8), "request passed through Xray (HTTP \(response.statusCode))")
        try stdin.fileHandleForWriting.close()
        for _ in 0..<40 {
            if !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        expect(!process.isRunning, "core exits when stdin closes")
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
