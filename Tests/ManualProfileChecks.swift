import Foundation

// Main-actor calls below are synchronous. Cancel queued starts before yielding,
// without touching Keychain, network services, system settings or user defaults.
@MainActor
enum ManualProfileChecks {
    static func link(_ host: String, _ port: Int, _ name: String) -> String {
        let fragment = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return "vless://00000000-0000-4000-8000-000000000001@\(host):\(port)?security=tls&type=xhttp&path=%2Ffixture#\(fragment)"
    }

    static func cached(_ rows: [Location], expires: Date?) throws -> Subscription {
        let old = Subscription(key: "fixture", title: "Sample", expires: expires, fetched: Date(),
                               interval: 3600, mirror: nil, locations: rows, routes: nil)
        let bytes = try JSONEncoder().encode(old)
        precondition(!String(decoding: bytes, as: UTF8.self).contains("resolvedRole"))
        return try JSONDecoder().decode(Subscription.self, from: bytes)
    }

    static func run() throws {
        let host = "msk1.ameliajustamelia.com"
        let tg = link(host, 2062, "New name")
        let other = link("spb2.ameliajustamelia.net", 8459, "Twin")
        let moscow = link(host, 2071, "Twin")
        var ordinary = ["Швеция 🇸🇪 через Москву", "Казахстан", "Нидерланды", "Финляндия · вход Москва 🇷🇺",
                        "Запасной 🇸🇪 · шифрование", "Резервный 🇸🇪"]
        ordinary += (1...7).map { "Exit \($0)" }
        let links = ordinary.enumerated().map { link(host, 2083 + $0.offset, $0.element) }
        var mixed = links
        mixed.insert(other, at: 0)
        mixed.insert(moscow, at: 4)
        mixed.insert(tg, at: 9)
        let shuffled = [9, 6, 2, 8, 11, 15, 4, 3, 10, 5, 0, 14, 12, 1, 7, 13].map { mixed[$0] }
        for input in [mixed, shuffled, Array(mixed.reversed())] {
            let body = Data(input.joined(separator: "\n").utf8).base64EncodedData()
            let sub = try Subscription.parse(data: body, key: "fixture")
            let original = input.map { parseProfile($0)! }
            let expected = input.filter { links.contains($0) }.map { parseProfile($0)!.id }
            let ordered = sub.locations
            precondition(ordered.count == 16 && expected.count == 13)
            precondition(ordered.prefix(13).map(\.id) == expected)
            precondition(ordered.suffix(3).map(\.role) == [.moscow, .telegram, .telegram])
            precondition(ordered.suffix(2).map(\.port) == original.filter { [2062, 8459].contains($0.port) }.map(\.port))
            for row in ordered {
                precondition(original.contains { $0.id == row.id && $0.outbound == row.outbound && $0.name == row.name })
            }
            let stamp = Date()
            let dates: [Date?] = [stamp.addingTimeInterval(3600), stamp.addingTimeInterval(-3600), nil]
            for date in dates {
                let restored = try cached(original, expires: date)
                precondition(restored.locations == ordered && restored.expires == date)
                precondition(restored.expired == (date.map { $0 < stamp } ?? false))
                let candidates = LocationOrder.candidates(restored.locations)
                precondition(candidates.count == 13 && candidates.map(\.id) == expected)
                let hints = OperatorHints(asn: nil, bad: nil, good: ordered.suffix(3).map {
                    OperatorHints.Endpoint(host: $0.host, port: $0.port, ok: Int.max)
                }, allowlist: true)
                let ping = Dictionary(uniqueKeysWithValues: ordered.map {
                    ($0.id, Measurement(at: stamp, milliseconds: $0.automatic ? 100 : 1))
                })
                for best in [false, true] {
                    let ranked = LocationOrder.order(original, after: nil, measurements: ping, quarantine: [:],
                        hints: hints, preferred: ordered.last!.id, best: best, now: stamp)
                    precondition(ranked.map(\.id) == expected)
                    for failed in ordered {
                        let rest = LocationOrder.order(ordered, after: failed, measurements: ping,
                            quarantine: [:], hints: hints, preferred: failed.id, best: best, now: stamp)
                        precondition(rest.allSatisfy(\.automatic) && !rest.contains(failed))
                        precondition(rest.count == (failed.automatic ? 12 : 13))
                    }
                }
                try modelChecks(restored)
            }
        }
        print("PASS 16 links / 13 automatic, 3 orders, 3 expiry states, legacy cache, hints, ping and failover")
        try endpoints()
        print("PASS manual profiles, endpoint aliases, labels, imported graphs and tunnel admission")
        print("PASS saved choices, launch, menu, best, manual, auto, refresh, network change, wake and empty lists")
    }

    static func endpoints() throws {
        func role(_ host: String, _ port: Int, _ name: String = "Renamed") -> ProfileRole {
            parseProfile(link(host, port, name))!.role
        }
        for suffix in ["ameliajustamelia.com", "ameliajustamelia.net"] {
            for p in [2064, 2071] { precondition(role("MSK1." + suffix + ".", p) == .moscow) }
            for p in [2062, 2072] { precondition(role("msk1." + suffix, p) == .telegram) }
            for p in [8452, 8459, 8461] {
                for node in ["spb2", "msk2"] { precondition(role(node + "." + suffix, p) == .telegram) }
            }
            precondition(role("spb1." + suffix, 8473) == .telegram)
            precondition(role("spb1." + suffix, 2064) == .ordinary)
            precondition(role("msk1." + suffix, 8452) == .ordinary)
            for p in [2087, 2088] { precondition(role("msk1." + suffix, p, "Запасной 🇸🇪 · шифрование") == .ordinary) }
            let alias = "old." + suffix
            for name in ["🇷🇺  МосКва   1", " MOSCOW 🇷🇺", "Москва", "Moscow%201", "Москва1"] {
                precondition(role(alias, 443, name) == .moscow)
            }
            for name in ["Резервный 🇸🇪 · ТОЛЬКО    telegram", "Telegram  ONLY", "только%20Telegram"] {
                precondition(role(alias, 443, name) == .telegram)
            }
            for name in ["Резервный выход", "Москва → Швеция", "Финляндия через Moscow", "🇷🇺"] {
                precondition(role(alias, 443, name) == .ordinary)
            }
        }
        precondition(role("79.137.192.178", 2064) == .moscow)
        precondition(role("[::ffff:79.137.192.178]", 2072) == .telegram)
        precondition(role("msk1.ameliajustamelia.com", 2064, "Telegram only") == .moscow)
        precondition(role("msk1.ameliajustamelia.net", 2072, "Москва") == .telegram)
        precondition(parseProfile(link("msk1.ameliajustamelia.net", 2079, "Вход Москва 🇷🇺 · Швеция"))?.country == "SE")
        precondition(parseProfile(link("msk1.ameliajustamelia.net", 2071, "Швеция"))?.country == "RU")
        precondition(parseProfile(link("msk1.ameliajustamelia.net", 2079, "🇷🇺 Moscow entry · Sweden"))?.country == "SE")
        precondition(role("188.120.243.206", 8461) == .telegram)
        precondition(role("170.168.151.63", 8473) == .telegram)
        precondition(role("[2a0a:2b41:7:8f88:0:0:0:0]", 8473) == .telegram)
        precondition(role("msk1.ameliajustamelia.com.other.invalid", 2064, "Москва") == .ordinary)
        precondition(role("other.invalid", 2072, "Telegram only") == .ordinary)
        let unknown = link("other.invalid", 443, "Telegram only")
        let sub = try Subscription.parse(data: Data(unknown.utf8), key: "fixture")
        precondition(sub.locations[0].reserve)
        let graph = Data("""
        {"remarks":"New","outbounds":[{"protocol":"socks","settings":{"servers":[
          {"address":"other.invalid","port":443},{"address":"msk2.ameliajustamelia.net","port":8452}]}}]}
        """.utf8)
        let composite = try Subscription.parse(data: graph, key: nil)
        precondition(composite.locations[0].reserve)
        precondition(!ProfileRole.allowsTunnel(config: graph, role: "ordinary", manual: false))
        precondition(!ProfileRole.allowsTunnel(config: graph, role: nil, manual: true))
        precondition(ProfileRole.allowsTunnel(config: graph, role: "telegram", manual: true))
        let plain = parseProfile(link("other.invalid", 2064, "Exit"))!.outbound
        precondition(!ProfileRole.allowsTunnel(config: plain, role: "moscow", manual: false))
        precondition(ProfileRole.allowsTunnel(config: plain, role: "ordinary", manual: false))
    }

    // Let the actual connection task select and validate the endpoint. Intercept
    // at the transport boundary so no process, sockets or permissions are needed.
    static func startChecks() async throws {
        let model = AmeliaModel(preview: true)
        let host = "msk1.ameliajustamelia.net"
        let links = [link(host, 2072, "A"), link(host, 2071, "B"), link(host, 2088, "C")]
        let sub = try Subscription.parse(data: Data(links.joined(separator: "\n").utf8), key: "fixture")
        model.install(sub)
        model.ready = true
        var starts = [(Int, Bool)]()
        var measured = [Int]()
        model.startFixture = { starts.append(($0.port, $1)) }
        model.measureFixture = { measured = $0.map(\.port) }
        for row in sub.locations.suffix(2) {
            model.hints = OperatorHints(asn: nil, bad: nil, good: [
                OperatorHints.Endpoint(host: row.host, port: row.port, ok: Int.max)
            ], allowlist: true)
            model.selected = row
            model.manualLocation = nil
            model.toggle()
            for _ in 0..<100 where starts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            precondition(starts.count == 1 && starts[0] == (2088, false))
            starts.removeAll()
            model.choose(row)
            for _ in 0..<100 where starts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            precondition(starts.count == 1 && starts[0] == (row.port, true))
            starts.removeAll()
            model.connect(best: true)
            for _ in 0..<100 where starts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            precondition(starts.count == 1 && starts[0] == (2088, false) && measured == [2088])
            starts.removeAll()
            model.disconnect()
        }
        print("PASS transport admission, explicit selection and best-only probes")
    }

    static func modelChecks(_ sub: Subscription) throws {
        let model = AmeliaModel(preview: true)
        model.ready = true
        model.install(sub)
        let normal = sub.locations[0]
        let manual = Array(sub.locations.suffix(3))
        for row in manual {
            for savedManual in [nil, row.id] as [String?] {
                model.selected = nil
                model.restoreChoice(savedID: row.id, name: nil, manualID: savedManual, manualName: nil)
                precondition(model.selected == nil && !model.pickedManually)
                model.connect(userInitiated: true)
                precondition(model.requested && model.selected == nil)
                model.disconnect()
            }
            model.selected = row
            model.manualLocation = nil
            model.install(sub)
            precondition(model.selected == nil)
            model.choose(row)
            model.install(sub)
            precondition(model.pickedManually && model.selected == row)
            for maySwitch in [true, false] {
                let chosen = model.connectionCandidates(after: nil, best: false, maySwitch: maySwitch, explicit: row)
                precondition(chosen.first == row && chosen.dropFirst().allSatisfy(\.automatic))
                precondition(chosen.count == (maySwitch ? 14 : 1))
                for best in [false, true] {
                    let auto = model.connectionCandidates(after: nil, best: best, maySwitch: maySwitch, explicit: nil)
                    precondition(auto.allSatisfy(\.automatic))
                    if maySwitch { precondition(auto.first == normal) }
                    else { precondition(auto.isEmpty) }
                    let retry = model.connectionCandidates(after: row, best: best, maySwitch: maySwitch, explicit: nil)
                    precondition(retry.allSatisfy(\.automatic))
                }
            }
            model.toggle()
            precondition(model.requested && model.selected == row)
            model.automatic()
            precondition(model.requested && model.selected == nil && model.manualLocation == nil)
            model.disconnect()
            model.choose(row)
            model.connect(best: true)
            precondition(model.requested && !model.pickedManually && model.selected == nil)
            model.disconnect()
        }
        model.restoreChoice(savedID: normal.id, name: nil, manualID: manual[0].id, manualName: nil)
        precondition(model.selected == normal && !model.pickedManually)
        precondition(model.connectionCandidates(after: normal, best: false, maySwitch: false, explicit: nil) == [normal])
        model.restoreChoice(savedID: "old", name: "Twin", manualID: "old", manualName: "Twin")
        precondition(model.selected == nil && model.manualLocation == nil)
        model.choose(manual[0])
        model.toggle()
        model.willSleep()
        model.didWake()
        precondition(model.requested && model.selected == nil)
        model.disconnect()
        model.networkDidChange(internet: true, type: "Wi-Fi", interfaces: "a", linkChanged: false)
        model.choose(manual[1])
        model.toggle()
        model.networkDidChange(internet: true, type: "Ethernet", interfaces: "b", linkChanged: true)
        precondition(model.requested && model.selected == nil)
        model.disconnect()
        for locked in [SwitchMode.off, .automatic] {
            model.switchMode = locked
            model.choose(manual[2])
            model.toggle()
            model.willSleep()
            model.didWake()
            precondition(!model.requested && model.selected == manual[2])
        }
        model.switchMode = .always
        for rows in [manual, []] {
            let reduced = try cached(rows, expires: sub.expires)
            model.install(reduced)
            precondition(model.needsManualChoice && LocationOrder.candidates(model.locations).isEmpty)
            for mode in [ConnectionMode.proxy, .vpn] {
                model.mode = mode
                model.selected = rows.first
                model.manualLocation = nil
                model.toggle()
                precondition(!model.requested && model.notice == AmeliaError.noAutomaticLocation.localizedDescription)
                model.connect(best: true)
                precondition(!model.requested && model.selected == nil)
                if let row = rows.first {
                    model.choose(row)
                    model.toggle()
                    precondition(model.requested && model.pickedManually)
                    model.automatic()
                    precondition(!model.requested && !model.pickedManually && model.selected == nil)
                }
            }
        }
    }
}
