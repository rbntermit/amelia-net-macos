import AppKit
import SwiftUI

struct SettingsPage: View {
    @ObservedObject var model: AmeliaModel
    let openImport: () -> Void
    let remove: () -> Void
    @State private var domain = ""
    @State private var route: SiteRoute = .tunneled
    @State private var invalidDomain = false

    var body: some View {
        VStack(spacing: 13) {
            connection
            systemSettings
            routing
            account
            AppUpdateSettings(updater: model.updater)
            capabilities
        }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionName("Режим соединения")
            Picker("Режим соединения", selection: Binding(get: { model.mode }, set: model.changeMode)) {
                ForEach(ConnectionMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode).disabled(mode == .vpn && !VPNController.included)
                }
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 430)
            if model.mode == .proxy {
                SecondaryText("Прокси настраивается для текущего подключения в «Системные настройки → Сеть → Wi‑Fi или Ethernet → Подробнее → Прокси». macOS может запросить пароль администратора.")
                Toggle("Отключать INCY при подключении",
                       isOn: Binding(get: { model.disconnectINCYOnConnect }, set: model.setDisconnectINCYOnConnect))
            } else {
                SecondaryText("При первом подключении разрешите расширение Amelia.Net и добавление конфигурации в раздел «VPN» macOS.")
            }
            if !VPNController.included {
                SecondaryText("Запись Amelia.Net в разделе «VPN» macOS создаёт режим «Системный VPN». Для него нужна сборка с подписанным расширением.")
            }
            if model.recoveryNeeded {
                Button("Восстановить системный прокси", action: model.restoreProxy)
                    .buttonStyle(AccentButton())
            }
            Divider().overlay(Brand.stroke)
            HStack {
                Text("Автопереключение").font(.system(size: 13, weight: .medium))
                Spacer()
                Picker("Автопереключение", selection: Binding(get: { model.switchMode }, set: model.changeSwitchMode)) {
                    ForEach(SwitchMode.allCases) { value in Text(value.rawValue).tag(value) }
                }.labelsHidden().frame(maxWidth: 200)
            }
        }
        .modifier(GlassPanel())
    }

    private var systemSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionName("На этом Mac")
            Toggle("Запускать при входе", isOn: Binding(get: { model.loginEnabled },
                set: { enabled in Task { await model.login(enabled) } }))
            Toggle("Восстановить активное соединение при запуске", isOn: Binding(get: { model.reconnectAtLaunch },
                set: { enabled in
                    model.reconnectAtLaunch = enabled
                    model.defaults?.set(enabled, forKey: "reconnectAtLaunch")
                }))
            SecondaryText("В режиме прокси macOS может запросить разрешение один раз при запуске.")
            Toggle("Напоминания о сроке и ответы поддержки", isOn: Binding(get: { model.notifications },
                set: { enabled in Task { await model.setNotifications(enabled) } }))
            SecondaryText("Пока приложение запущено и вы ждёте ответа, проверяем переписку раз в 15 минут.")
            Toggle("Проверять ограничения мобильной сети", isOn: Binding(get: { model.restrictionCheck },
                set: { enabled in
                    model.restrictionCheck = enabled
                    model.defaults?.set(enabled, forKey: "restrictionCheck")
                }))
            SecondaryText("При массовых сбоях на сотовом интерфейсе в режиме прокси сравниваем доступность российских и зарубежных адресов.")
        }.modifier(GlassPanel())
    }

    private var routing: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                SectionName("Маршрутизация")
                Spacer()
                Picker("Маршрутизация", selection: Binding(get: { model.routing.mode }, set: { value in
                    var routing = model.routing
                    routing.mode = value
                    model.changeRouting(routing)
                })) {
                    ForEach(RoutingMode.allCases) { value in Text(value.title).tag(value) }
                }.labelsHidden().frame(maxWidth: 245)
            }
            if model.mode == .proxy {
                HStack {
                    Button("Обновить геобазы") { Task { await model.updateGeo() } }
                        .disabled(model.updatingGeo || model.locations.isEmpty || model.speedBusy)
                    if model.updatingGeo { ProgressView().controlSize(.small) }
                    if let date = model.geoDate {
                        Text(date, style: .date)
                        Button("Откатить", action: model.restoreGeo).disabled(model.updatingGeo)
                    }
                }
            } else { SecondaryText("Системный VPN использует геобазы из подписанного расширения.") }
            SecondaryText("Личные правила действуют для домена и его поддоменов. Более точный домен имеет приоритет.")
            ViewThatFits(in: .horizontal) {
                HStack { domainInput; routePicker; saveRule }
                VStack(alignment: .leading) { domainInput; HStack { routePicker; saveRule } }
            }
            if invalidDomain { Text("Проверьте домен. Служебные домены Amelia защищены.").font(.caption).foregroundStyle(Brand.amber) }
            ForEach(model.routing.personal.keys.sorted(), id: \.self) { value in
                HStack {
                    Text(value).lineLimit(1)
                    Spacer()
                    Picker(value, selection: Binding(get: { model.routing.personal[value] ?? .tunneled }, set: {
                        _ = model.setSiteRule(value, route: $0)
                    })) {
                        ForEach(SiteRoute.allCases) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 135)
                    Button(role: .destructive) { _ = model.setSiteRule(value, route: nil) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).accessibilityLabel("Удалить правило для \(value)")
                }
            }
        }.modifier(GlassPanel())
    }

    private var domainInput: some View {
        TextField("Домен сайта", text: $domain).textFieldStyle(.roundedBorder)
            .frame(minWidth: 115).onSubmit(performRule)
    }
    private var routePicker: some View {
        Picker("Правило сайта", selection: $route) {
            ForEach(SiteRoute.allCases) { Text($0.rawValue).tag($0) }
        }.labelsHidden().frame(width: 135)
    }
    private var saveRule: some View { Button("Сохранить", action: performRule).disabled(domain.isEmpty) }
    private func performRule() {
        invalidDomain = !model.setSiteRule(domain, route: route)
        if !invalidDomain { domain = "" }
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionName("Подписка")
            if let sub = model.subscription {
                SecondaryText("Локаций: \(sub.locations.count) · обновлено \(sub.fetched.formatted(.dateTime.day().month().hour().minute()))")
                if let mirror = sub.mirror {
                    SecondaryText("\(mirror) · каждые \(Int(sub.interval / 3600)) ч")
                }
                if sub.used != nil || sub.quota != nil {
                    let bytes = sub.used.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .decimal) } ?? "нет данных"
                    let limit = sub.quota.map { $0 == 0 ? "без лимита" : ByteCountFormatter.string(fromByteCount: $0, countStyle: .decimal) }
                    SecondaryText("Использовано \(bytes) · \(limit ?? "квота неизвестна")")
                }
                if model.cached { SecondaryText("Последняя рабочая копия. Повтор через пять минут.") }
            }
            ViewThatFits(in: .horizontal) {
                HStack { accountButtons }
                VStack(alignment: .leading) { accountButtons }
            }
            HStack {
                Button("Продлить") { Task { await model.cabinet(payment: true) } }
                Button("Подарить подписку") { Task { await model.openShop(gift: true) } }
                Link("Открыть бота", destination: Contract.bot("mysub"))
            }
            HStack {
                Link("Оплата в боте", destination: Contract.bot("pay"))
                Link("Состояние сервиса в боте", destination: Contract.bot("status"))
            }
            if let retry = model.siteRetry {
                Button("Повторить открытие сайта") {
                    Task {
                        if retry == "gift" || retry == "shop" { await model.openShop(gift: retry == "gift") }
                        else { await model.cabinet(payment: retry == "pay") }
                    }
                }
            }
        }.modifier(GlassPanel())
    }

    @ViewBuilder private var accountButtons: some View {
        Button("Обновить подписку") { Task { await model.refresh() } }.disabled(model.loading || model.subscription?.key == nil)
        Button(model.subscription == nil ? "Импортировать…" : "Заменить ключ…", action: openImport).disabled(!model.ready)
        Button("Удалить", role: .destructive, action: remove).disabled(model.loading || model.subscription == nil)
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionName("Возможности macOS")
            capability("Исключения по приложениям", "Системный прокси не различает приложения. Для per-app VPN требуется управляемое развёртывание MDM.")
            capability("Российские приложения", "Список Android-пакетов не применяется на macOS. Можно настроить правила сайтов.")
            capability("Работа при закрытом окне", "Подключение остаётся активным. Управление доступно в строке меню.")
            capability("Amelia.Net \(Contract.version)", "Xray-core \(Contract.xray) · на основе Amelia.Net для Android и Windows")
        }.modifier(GlassPanel())
    }

    private func capability(_ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium))
            SecondaryText(description)
        }
    }
}

private struct AppUpdateSettings: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionName("Обновление приложения")
            if updater.installsUpdates {
                Toggle("Проверять обновления автоматически",
                       isOn: Binding(get: { updater.automaticChecks }, set: updater.setAutomaticChecks))
                SecondaryText("Установка после подтверждения и проверки подписи Sparkle.")
            } else {
                SecondaryText("Локальная сборка. Доступна только проверка канала Amelia.")
            }
            if let result = updater.result { SecondaryText(result) }
            Button("Проверить обновления…", action: updater.check).disabled(!updater.canCheck)
        }.modifier(GlassPanel())
    }
}

struct JournalPage: View {
    @ObservedObject var model: AmeliaModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: model.copyDiagnostics) { Label("Скопировать диагностику", systemImage: "doc.on.doc") }
                .buttonStyle(AccentButton())
            if model.journal.isEmpty { SecondaryText("События подключения и подписки появятся здесь.") }
            ForEach(model.journal.reversed()) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 15) {
                    Text(entry.date.formatted(.dateTime.day().month().hour().minute().second()))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Brand.muted).fixedSize()
                    Text(entry.text).font(.callout).textSelection(.enabled)
                }.modifier(GlassPanel(padding: 12))
            }
        }
    }
}

struct DiagnosticsPage: View {
    @ObservedObject var model: AmeliaModel
    @State private var site = ""
    @State private var confirmReport = false
    @State private var confirmTechnical = false
    @State private var probeReport = false
    @State private var confirmSite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Как у меня")
                SecondaryText(model.phase.active ? "Что видно снаружи · через Amelia" : "Что видно снаружи · без Amelia")
                HStack {
                    Button("DNS и IPv6") { Task { await model.checkNetwork() } }.disabled(busy)
                    Button(model.pinging ? "Остановить" : "Все локации", action: model.pingAll)
                        .disabled(model.locations.isEmpty || model.speedBusy || model.checkingSites)
                }
                if !model.connectionTest.isEmpty { SecondaryText(model.connectionTest) }
                if let last = model.lastCheck {
                    let count = model.measurements.values.filter { $0.milliseconds != nil }.count
                    Text("Ответили \(count) из \(model.measurements.count) проверенных · \(last, style: .relative)")
                    Button("Посмотреть локации") { model.screen = .locations }.buttonStyle(.link)
                }
                if let exit = model.exit {
                    Text([exit.country, exit.code, exit.displayIP].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                Button("Проверить внешний адрес") { Task { await model.recheckExit() } }.disabled(busy)
            }.modifier(GlassPanel())
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Проверка доступности")
                HStack {
                    TextField("Домен сайта", text: $site).textFieldStyle(.roundedBorder)
                    Button("Проверить") { Task { await model.checkSites(site) } }.disabled(siteDomain(site) == nil || busy)
                }
                if let domain = siteDomain(site), let rule = matchingRule(domain) {
                    SecondaryText("Личное правило для \(domain) · \(rule.rawValue)")
                }
                if let domain = siteDomain(site), !Contract.mirrors.contains(domain) {
                    HStack {
                        Button("Через Amelia") { _ = model.setSiteRule(domain, route: .tunneled) }
                        Button("Напрямую") { _ = model.setSiteRule(domain, route: .direct) }
                        if model.routing.personal[domain] != nil {
                            Button("Удалить правило") { _ = model.setSiteRule(domain, route: nil) }
                        }
                    }
                }
                if !model.phase.active { SecondaryText("Для проверки сервисов подключитесь к локации. Сайт можно проверить без Amelia.") }
                HStack {
                    Button("Проверить сервисы") { Task { await model.checkSites() } }.disabled(busy || !model.phase.active)
                    Button("Сообщить о сайте…") { confirmSite = true }.disabled(siteDomain(site) == nil)
                    if model.checkingSites { ProgressView().controlSize(.small) }
                }
                if !model.diagnostics.isEmpty {
                    SecondaryText(model.diagnosticsScope + " · Ответ страницы не гарантирует работу чата.")
                    if !model.routingCheck.isEmpty { SecondaryText(model.routingCheck) }
                }
                ForEach(model.diagnostics) { row in
                    HStack {
                        Text(row.title)
                        Spacer()
                        Text(row.countryBlocked ? "Gemini недоступен в стране" : SiteResult.label(row.current)).foregroundStyle(Brand.muted)
                        if let direct = row.direct { Text("Напрямую · " + SiteResult.label(direct)).foregroundStyle(Brand.muted) }
                    }
                    .font(.callout).padding(.vertical, 6)
                }
            }.modifier(GlassPanel())
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Поддержка")
                SecondaryText("Автоматическая отправка выключена. Скорость, личные правила и история сайтов в отчёты не входят.")
                HStack {
                    if model.mode == .proxy && model.subscription?.key != nil {
                        Button("Отправить пинги…") { probeReport = true; confirmTechnical = true }
                            .disabled(model.sending || busy || model.measurements.isEmpty)
                    }
                    if model.coreFailure != nil {
                        Button("Сообщить о сбое ядра…") { probeReport = false; confirmTechnical = true }
                            .disabled(model.sending)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { reportButtons }
                    VStack(alignment: .leading) { reportButtons }
                }
            }.modifier(GlassPanel())
        }
        .confirmationDialog("Отправить технические данные?", isPresented: $confirmTechnical) {
            Button("Отправить") { Task { await model.sendTechnical(probe: probeReport) } }
        } message: {
            Text(probeReport ? "Amelia получит адреса и порты серверов подписки, пинги и случайный идентификатор установки." :
                "Amelia получит код сбоя, время, версии клиента и ядра и случайный идентификатор установки.")
        }
        .confirmationDialog("Отправить диагностический отчёт?", isPresented: $confirmReport) {
            Button("Отправить отчёт") { Task { await model.sendReport() } }
        } message: { Text("Amelia получит результаты проверок, очищенный журнал и идентификатор подписки для ответа.") }
        .confirmationDialog("Отправить домен в Amelia?", isPresented: $confirmSite) {
            Button("Отправить") { Task { await model.reportSite(site) } }
        } message: { Text(siteDomain(site) ?? "") }
    }

    private var busy: Bool {
        model.checkingSites || model.pinging || model.measuring || model.speedBusy || model.phase.progressing
    }

    @ViewBuilder private var reportButtons: some View {
        Button("Состояние сервиса") { NSWorkspace.shared.open(Contract.url(Contract.siteHosts[0], "/status")) }
        Button("Скопировать диагностику", action: model.copyDiagnostics)
        Button("Отправить отчёт…") { confirmReport = true }.disabled(model.subscription?.key == nil)
    }

    private func matchingRule(_ domain: String) -> SiteRoute? {
        model.routing.personal.keys.filter { domain == $0 || domain.hasSuffix("." + $0) }
            .max(by: { $0.count < $1.count }).flatMap { model.routing.personal[$0] }
    }
}

struct SupportPage: View {
    @ObservedObject var model: AmeliaModel
    @State private var message = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.subscription?.key != nil {
                ForEach(model.supportMessages) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        SecondaryText(item.d == "out" ? "Поддержка Amelia" : "Вы")
                        Text(CleanText.report(item.x, key: model.subscription?.key, limit: 1500)).textSelection(.enabled)
                    }.modifier(GlassPanel(tone: item.d == "out" ? Brand.sky.opacity(0.13) : Brand.glass))
                }
                VStack(alignment: .leading, spacing: 10) {
                    SectionName("Написать в поддержку")
                    SecondaryText("Вместе с текстом уйдут ключ подписки и очищенная диагностика. Не указывайте пароли.")
                    TextEditor(text: $message).frame(minHeight: 92).padding(5)
                        .accessibilityLabel("Сообщение для поддержки")
                    HStack {
                        Button("Отправить") { send() }.buttonStyle(AccentButton())
                            .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if sending { ProgressView().controlSize(.small) }
                        if let status = model.supportStatus { SecondaryText(status) }
                    }
                }.modifier(GlassPanel())
            } else {
                SecondaryText("С ключом Amelia можно переписываться с поддержкой здесь.")
            }
            Button("Открыть поддержку в Telegram") { NSWorkspace.shared.open(Contract.bot("support")) }.buttonStyle(.link)
        }
        .onChange(of: model.accountRevision) { _ in message = "" }
        .task(id: model.subscription?.key) {
            while !Task.isCancelled, model.subscription?.key != nil {
                await model.refreshSupport()
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
            }
        }
    }

    private func send() {
        let content = message
        sending = true
        Task {
            if await model.sendSupport(content), message == content { message = "" }
            sending = false
        }
    }
}
