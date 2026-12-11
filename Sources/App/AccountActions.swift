import AppKit
import Foundation

struct SiteResult: Identifiable {
    let id: String
    let title: String
    let current: Int?
    let direct: Int?

    static func label(_ status: Int?) -> String {
        guard let status else { return "Нет ответа" }
        return switch status {
        case 200...299: "Открывается"
        case 401, 403, 451: "Доступ ограничен"
        case 429: "Слишком много запросов"
        case 300...499: "Ответ получен"
        default: "Нет ответа"
        }
    }
}

extension AmeliaModel {
    func cabinet(payment: Bool = false) async {
        guard let key = subscription?.key else {
            NSWorkspace.shared.open(payment ? Contract.url(Contract.siteHosts[0], "/shop") : Contract.bot("mysub"))
            return
        }
        do {
            let url = try await AmeliaService.cabinet(key: key, payment: payment)
            NSWorkspace.shared.open(url)
        } catch { notice = "Личный кабинет недоступен. Его также можно открыть в Telegram." }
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
        let active = phase.active
        let route: HTTPRoute
        if active, mode == .proxy {
            guard let lease, SystemProxy.isPublished(port: lease.port) else {
                disconnect()
                notice = AmeliaError.proxyNotEffective.localizedDescription
                return
            }
            route = .proxy(lease.port)
        } else {
            route = .direct
        }
        let result = await AmeliaService.exit(route: route, direct: !active)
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

    func checkSites(_ input: String? = nil) async {
        guard !checkingSites else { return }
        let active = phase.active
        let targets: [(String, String)]
        if let input {
            guard let domain = siteDomain(input) else { notice = "Введите действительный домен сайта."; return }
            targets = [(domain, "https://\(domain)/")]
        } else {
            targets = [("YouTube", "https://www.youtube.com/generate_204"), ("Gemini", "https://gemini.google.com/"),
                       ("ChatGPT", "https://chatgpt.com/"), ("Instagram", "https://www.instagram.com/"),
                       ("Telegram", "https://web.telegram.org/"), ("Discord", "https://discord.com/")]
        }
        checkingSites = true
        defer { checkingSites = false }
        let route: HTTPRoute = active && mode == .proxy ? .system : .direct
        let compare = active && mode == .proxy
        diagnostics = await withTaskGroup(of: (Int, SiteResult).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let url = URL(string: target.1)!
                    async let current = Self.checkSite(url, route: route)
                    let direct = compare ? await Self.checkSite(url, route: .direct) : nil
                    return (index, SiteResult(id: target.1, title: target.0, current: await current, direct: direct))
                }
            }
            var results = [(Int, SiteResult)]()
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        log("Проверка доступности сайтов завершена")
    }

    private nonisolated static func checkSite(_ url: URL, route: HTTPRoute) async -> Int? {
        let result = try? await AmeliaService.request(url, route: route, timeout: 8, maxBytes: 16_777_216, method: "HEAD")
        return result?.1.statusCode
    }

    func reportSite(_ input: String) async {
        guard let domain = siteDomain(input) else { notice = "Введите действительный домен сайта."; return }
        let defaults = UserDefaults.standard
        let iid = defaults.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        defaults.set(iid, forKey: "installationID")
        let body: [String: Any] = ["iid": iid, "d": domain, "app": Contract.version,
                                   "vpn": phase.active, "loc": cleanLocation]
        do {
            _ = try await AmeliaService.post("/app/sitecheck", body: body, proxy: probePort, siteCheck: true)
            notice = "Сообщение о сайте отправлено"
        } catch { notice = AmeliaError.request.localizedDescription }
    }

    func sendReport() async {
        guard let key = subscription?.key else { notice = "Для отчёта нужна подписка Amelia."; return }
        let servers: [[String: Any]] = locations.compactMap { location in
            guard let measurement = measurements[location.id] else { return nil }
            var row: [String: Any] = ["name": CleanText.report(location.name, key: key, limit: 100),
                                      "ok": measurement.milliseconds != nil,
                                      "stage": measurement.milliseconds == nil ? "data" : "ok"]
            if let time = measurement.milliseconds { row["ms"] = time }
            return row
        }
        let lines = Array(journal.suffix(20)).map(\.text)
        let body: [String: Any] = ["key": key, "ts": Int(Date().timeIntervalSince1970), "app": Contract.version,
            "code": 1, "xray": Contract.xray, "hy2": "xray-" + Contract.xray, "net": "other",
            "active": cleanLocation, "vpn": phase.active, "sub_active": subscription?.expired == false,
            "bypass_ru": routing.mode == .russianDirect, "journal": lines, "servers": Array(servers.prefix(40))]
        do {
            let data = try await AmeliaService.post("/app/report", body: body, proxy: probePort, manual: pickedManually)
            guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  result["ok"] as? Bool == true else { throw AmeliaError.request }
            notice = "Отчёт отправлен"
            log("Диагностический отчёт отправлен по запросу")
        } catch { notice = AmeliaError.request.localizedDescription }
    }

    func refreshSupport() async {
        guard let key = subscription?.key else { return }
        do {
            let thread = try await AmeliaService.thread(key: key, proxy: probePort)
            guard subscription?.key == key, !Task.isCancelled else { return }
            supportMessages = thread
        } catch { }
    }

    func sendSupport(_ input: String) async -> Bool {
        guard let key = subscription?.key else { return false }
        let clean = CleanText.report(input.trimmingCharacters(in: .whitespacesAndNewlines), key: key, limit: 1500)
        guard !clean.isEmpty else { return false }
        do {
            let data = try await AmeliaService.post("/app/support", body: ["key": key, "text": clean,
                    "about": diagnosticText, "app": Contract.version], proxy: probePort)
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  json["ok"] as? Bool == true else { throw AmeliaError.request }
            supportStatus = "Сообщение отправлено"
            log("Сообщение в поддержку отправлено")
            await refreshSupport()
            return true
        } catch {
            supportStatus = AmeliaError.request.localizedDescription
            return false
        }
    }

    var cleanLocation: String { CleanText.report(selected?.name ?? "—", key: subscription?.key, limit: 100) }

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
