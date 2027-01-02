import AppKit
import Foundation

extension AmeliaModel {
    func openShop(gift: Bool) async {
        let path = gift ? "/buy?gift=1" : "/shop"
        siteRetry = nil
        for host in Contract.siteHosts {
            let url = Contract.url(host, path)
            if let (_, reply) = try? await AmeliaService.request(url, timeout: 3, method: "HEAD"),
               (200...399).contains(reply.statusCode) || reply.statusCode == 405 {
                NSWorkspace.shared.open(url)
                return
            }
        }
        siteRetry = gift ? "gift" : "shop"
        notice = "Сайт недоступен. Повторите в настройках подписки."
    }

    func cabinet(payment: Bool = false) async {
        siteRetry = nil
        guard let key = subscription?.key else {
            if payment { await openShop(gift: false) } else { NSWorkspace.shared.open(Contract.bot("mysub")) }
            return
        }
        do {
            let url = try await AmeliaService.cabinet(key: key, payment: payment)
            guard subscription?.key == key else { return }
            NSWorkspace.shared.open(url)
        } catch {
            guard subscription?.key == key else { return }
            siteRetry = payment ? "pay" : "me"
            notice = "Кабинет недоступен. Повторите в настройках подписки или откройте бота."
        }
    }

    func telegramProxy() {
        if subscription?.expired == true {
            notice = "Прокси Telegram доступен с действующей подпиской."
            return
        }
        let url = URL(string: "tg://resolve?domain=amelianet_bot&start=tgproxy")!
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.open(Contract.bot("tgproxy")) }
    }

    func recheckExit() async {
        guard !checkingSites, !speedBusy, !phase.progressing else { return }
        checkingSites = true
        defer { checkingSites = false }
        let revision = speedRevision, session = requestID
        let active = phase.active
        let route: HTTPRoute
        if active, mode == .proxy {
            guard let lease, SystemProxy.isPublished(port: lease.port) else {
                disconnect()
                reportConnectionFailure(.proxyNotEffective)
                return
            }
            route = .proxy(lease.port)
        } else {
            route = .direct
        }
        let result = await AmeliaService.exit(route: route, direct: !active)
        guard revision == speedRevision, session == requestID, active == phase.active else { return }
        guard let result else { notice = "Проверка внешнего адреса не получила ответа."; return }
        if active, let selected, !result.matches(selected, requireAmelia: subscription?.key != nil) {
            exit = nil
            notice = "Проверка не подтвердила выход через выбранную локацию."
            if requested { connect() }
        } else {
            exit = result
            log(active ? "Выход соединения проверен" : "Проверен внешний адрес без Amelia")
        }
    }

    func checkNetwork() async {
        guard !checkingSites, !speedBusy, !pinging, !measuring, !phase.progressing else { return }
        let revision = speedRevision, session = requestID
        checkingSites = true
        defer { checkingSites = false }
        let route: HTTPRoute? = phase.active ? probePort.map(HTTPRoute.proxy) : HTTPRoute.direct
        guard let route else { return }
        async let dns = AmeliaService.resolves()
        async let ipv6 = AmeliaService.reachable(["https://[2606:4700:4700::1111]/"], route: route, timeout: 6, anyResponse: true)
        let (resolved, reachable) = await (dns, ipv6)
        guard session == requestID, revision == speedRevision else { return }
        connectionTest = "DNS Mac · " + (resolved ? "ответ есть" : "нет ответа") +
            (phase.active ? "  /  IPv6 через локацию · " : "  /  IPv6 без Amelia · ") +
            (reachable == nil ? "не подтверждён" : "ответ есть")
    }

    func checkSites(_ input: String? = nil) async {
        guard !checkingSites, !speedBusy, !pinging, !measuring, !phase.progressing else { return }
        let active = phase.active
        let revision = speedRevision, session = requestID
        let targets: [(String, String)]
        if let input {
            guard let domain = siteDomain(input) else { notice = "Введите действительный домен сайта."; return }
            targets = [(domain, "https://\(domain)/")]
        } else {
            guard active else { notice = "Подключитесь к локации для проверки сервисов."; return }
            targets = [("YouTube", "https://www.youtube.com/generate_204"), ("Gemini", "https://gemini.google.com/"),
                       ("ChatGPT", "https://chatgpt.com/"), ("Instagram", "https://www.instagram.com/"),
                       ("Telegram Web", "https://web.telegram.org/"), ("Discord", "https://discord.com/")]
        }
        checkingSites = true
        defer { checkingSites = false }
        let route: HTTPRoute
        if input == nil {
            guard let port = probePort else { return }
            route = .proxy(port)
        } else if active, mode == .proxy {
            guard let port = lease?.port else { return }
            route = .proxy(port)
        } else { route = .direct }
        diagnostics = []
        routingCheck = ""
        let compare = input != nil && active && mode == .proxy
        let scope = !active ? "Без Amelia" : (input == nil ? "Через выбранную локацию" : "По действующим правилам")
        let results = await withTaskGroup(of: (Int, SiteResult).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let url = URL(string: target.1)!
                    async let current = Self.checkSite(url, route: route, gemini: target.0 == "Gemini")
                    let direct = compare ? await Self.checkSite(url, route: .direct, gemini: false) : nil
                    let (code, blocked) = await current
                    return (index, SiteResult(id: target.1, title: target.0, current: code, direct: direct?.0, countryBlocked: blocked))
                }
            }
            var results = [(Int, SiteResult)]()
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        guard revision == speedRevision, session == requestID, active == phase.active else { return }
        diagnosticsScope = scope
        diagnostics = results
        if input != nil, active, let config = activeConfiguration {
            let decision = try? await CoreCheck.run(config, assets: activeAssets, site: targets[0].0, vpn: mode == .vpn)
            guard revision == speedRevision, session == requestID, active == phase.active, config == activeConfiguration else { return }
            let name = ["proxy": "через Amelia", "direct": "напрямую", "blocked": "заблокировано"][decision ?? ""]
            routingCheck = "Решение Xray для HTTPS с учётом правил DNS · " + (name ?? "не определено")
        }
        log("Проверка доступности сайтов завершена")
    }

    private nonisolated static func checkSite(_ url: URL, route: HTTPRoute, gemini: Bool) async -> (Int?, Bool) {
        guard let (data, response) = try? await AmeliaService.request(url, route: route, timeout: 8,
             maxBytes: gemini ? 131072 : 0, prefixOnly: true) else { return (nil, false) }
        let hint = (response.value(forHTTPHeaderField: "Location") ?? "") + String(decoding: data, as: UTF8.self)
        return (response.statusCode, gemini && (200...499).contains(response.statusCode) && SiteResult.gemini(hint))
    }

    private func beginSending(_ input: String) -> Bool {
        guard !sending else { return false }
        let digest = SpeedLink.digest(input)
        if let lastSent, lastSent.0 == digest, Date().timeIntervalSince(lastSent.1) < 30 {
            notice = "Повторная отправка временно заблокирована."
            return false
        }
        sending = true
        lastSent = (digest, Date())
        return true
    }

    func reportSite(_ input: String) async {
        guard let domain = siteDomain(input) else { notice = "Введите действительный домен сайта."; return }
        guard beginSending("site:" + domain) else { return }
        defer { sending = false }
        let defaults = UserDefaults.standard
        let iid = defaults.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        defaults.set(iid, forKey: "installationID")
        let body: [String: Any] = ["iid": iid, "d": domain, "app": Contract.version,
                                   "vpn": phase.active, "loc": cleanLocation]
        do {
            let data = try await AmeliaService.post("/app/sitecheck", body: body, proxy: probePort, siteCheck: true)
            guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  reply["ok"] as? Bool == true else { throw AmeliaError.request }
            notice = "Сообщение о сайте отправлено"
        } catch { notice = AmeliaError.request.localizedDescription }
    }

    func sendTechnical(probe: Bool) async {
        let name = probe ? "lastProbe" : "lastCrash"
        let now = Date()
        if let last = defaults?.object(forKey: name) as? Date,
           now.timeIntervalSince(last) < (probe ? 21600 : 86400) {
            notice = "Недавний отчёт уже учтён."
            return
        }
        guard beginSending(name) else { return }
        defer { sending = false }
        let iid = defaults?.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        defaults?.set(iid, forKey: "installationID")
        var data: [String: Any] = ["iid": iid, "app": Contract.version, "ts": Int(now.timeIntervalSince1970)]
        if probe {
            guard subscription?.key != nil, mode == .proxy else { return }
            let rows: [[String: Any]] = locations.compactMap { row in
                guard row.automatic, let value = measurements[row.id], (0...900).contains(now.timeIntervalSince(value.at)),
                      row.host.range(of: #"^[a-zA-Z0-9.:-]+$"#, options: .regularExpression) != nil else { return nil }
                var item: [String: Any] = ["host": row.host, "port": row.port,
                    "ok": value.milliseconds != nil, "stage": value.milliseconds == nil ? "data" : "ok"]
                if let ms = value.milliseconds { item["ms"] = ms }
                return item
            }
            guard !rows.isEmpty else { notice = "Сначала проверьте пинг."; return }
            data["path"] = "direct"
            data["net"] = "other"
            data["servers"] = Array(rows.prefix(40))
        } else {
            guard let coreFailure else { return }
            data["ts"] = Int(coreFailure.timeIntervalSince1970)
            data["code"] = Contract.build
            data["device"] = "Mac"
            data["thread"] = "core"
            data["where"] = "core_start"
            data["fatal"] = false
            data["xray"] = Contract.xray
            data["stack"] = "process: Amelia.Net\ncore unavailable"
        }
        let revision = accountRevision
        do {
            let bytes = try await AmeliaService.post(probe ? "/app/probe" : "/app/crash", body: data, proxy: nil)
            guard revision == accountRevision else { return }
            guard let reply = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  reply["ok"] as? Bool == true else { throw AmeliaError.request }
            defaults?.set(now, forKey: name)
            notice = "Отчёт отправлен."
        } catch { notice = AmeliaError.request.localizedDescription }
    }

    func sendReport() async {
        guard let key = subscription?.key else { notice = "Для отчёта нужна подписка Amelia."; return }
        guard beginSending("report") else { return }
        defer { sending = false }
        let servers: [[String: Any]] = locations.compactMap { location in
            guard let measurement = measurements[location.id] else { return nil }
            var row: [String: Any] = ["name": safeLocation(location),
                                      "ok": measurement.milliseconds != nil,
                                      "stage": measurement.milliseconds == nil ? "data" : "ok"]
            if let time = measurement.milliseconds { row["ms"] = time }
            return row
        }
        let lines = Array(journal.suffix(20)).map(\.text)
        let body: [String: Any] = ["key": key, "ts": Int(Date().timeIntervalSince1970), "app": Contract.version,
            "code": Contract.build, "xray": Contract.xray, "hy2": "xray-" + Contract.xray, "net": "other",
            "active": cleanLocation, "vpn": phase.active, "sub_active": subscription?.expired == false,
            "bypass_ru": routing.mode == .russianDirect, "journal": lines, "servers": Array(servers.prefix(40))]
        do {
            let data = try await AmeliaService.post("/app/report", body: body, proxy: probePort, manual: pickedManually)
            guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  result["ok"] as? Bool == true else { throw AmeliaError.request }
            guard subscription?.key == key else { return }
            defaults?.set(Date(), forKey: "waitingSupport")
            notice = "Отчёт отправлен"
            log("Диагностический отчёт отправлен по запросу")
        } catch { notice = AmeliaError.request.localizedDescription }
    }

    func refreshSupport() async {
        guard let key = subscription?.key, !readingSupport else { return }
        lastThreadCheck = Date()
        readingSupport = true
        defer { readingSupport = false }
        do {
            let thread = try await AmeliaService.thread(key: key, proxy: probePort)
            guard subscription?.key == key, !Task.isCancelled else { return }
            var ids = Set<String>()
            supportMessages = thread.filter { ids.insert($0.id).inserted }
            noteReply(supportMessages)
            if let last = supportMessages.last {
                defaults?.set(last.d == "in" ? Date(timeIntervalSince1970: last.ts) : nil, forKey: "waitingSupport")
            }
            if supportStatus == "Не удалось получить переписку." { supportStatus = nil }
        } catch {
            if subscription?.key == key, !Task.isCancelled { supportStatus = "Не удалось получить переписку." }
        }
    }

    func sendSupport(_ input: String) async -> Bool {
        guard let key = subscription?.key else { return false }
        let clean = CleanText.report(input.trimmingCharacters(in: .whitespacesAndNewlines), key: key, limit: 1500)
        guard !clean.isEmpty, beginSending("support:" + clean) else { return false }
        defer { sending = false }
        do {
            let data = try await AmeliaService.post("/app/support", body: ["key": key, "text": clean,
                    "about": diagnosticText, "app": Contract.version], proxy: probePort)
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  json["ok"] as? Bool == true else { throw AmeliaError.request }
            guard subscription?.key == key else { return false }
            defaults?.set(Date(), forKey: "waitingSupport")
            supportStatus = "Сообщение отправлено"
            log("Сообщение в поддержку отправлено")
            await refreshSupport()
            return true
        } catch {
            guard subscription?.key == key else { return false }
            supportStatus = AmeliaError.request.localizedDescription
            return false
        }
    }

    private func safeLocation(_ location: Location) -> String {
        guard subscription?.key != nil else { return location.kind.rawValue }
        let name = CleanText.report(location.name, key: subscription?.key, limit: 100)
        guard name.range(of: #"^[А-Яа-яЁё 0-9🇦-🇿-]+$"#, options: .regularExpression) != nil else {
            return location.kind.rawValue
        }
        return name
    }

    var cleanLocation: String { selected.map(safeLocation) ?? "—" }

    var diagnosticText: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let summary = ["Amelia.Net \(Contract.version) · Xray \(Contract.xray)",
                       "macOS \(system.majorVersion).\(system.minorVersion) · \(mode.rawValue)",
                       "\(phase.title) · \(cleanLocation)"] + journal.suffix(20).map(\.text)
        return CleanText.report(summary.joined(separator: "\n"), key: subscription?.key, limit: 4000)
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticText, forType: .string)
        notice = "Очищенная диагностика скопирована"
    }
}
