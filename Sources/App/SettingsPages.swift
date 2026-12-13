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
                    ForEach(RoutingMode.allCases) { value in Text(value.rawValue).tag(value) }
                }.labelsHidden().frame(maxWidth: 245)
            }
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
                if model.cached { SecondaryText("Используется последняя рабочая копия") }
            }
            ViewThatFits(in: .horizontal) {
                HStack { accountButtons }
                VStack(alignment: .leading) { accountButtons }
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
            capability("Исключения по приложениям", "На личном Mac недоступны. Per-app VPN использует приложения, управляемые MDM.")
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
                Toggle("Устанавливать обновления автоматически",
                       isOn: Binding(get: { updater.automaticInstalls }, set: updater.setAutomaticInstalls))
                    .disabled(!updater.automaticChecks)
            } else {
                SecondaryText("В этой сборке новые версии можно скачать с GitHub.")
                if let result = updater.result { SecondaryText(result) }
                if let release = updater.release { Link("Открыть выпуск \(release.version)", destination: release.page) }
            }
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
    @State private var confirmSite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Что видно снаружи")
                if let exit = model.exit {
                    Text([exit.country, exit.code, exit.displayIP].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                Button("Проверить внешний адрес") { Task { await model.recheckExit() } }
            }.modifier(GlassPanel())
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Проверка доступности")
                HStack {
                    TextField("Домен сайта", text: $site).textFieldStyle(.roundedBorder)
                    Button("Проверить") { Task { await model.checkSites(site) } }.disabled(site.isEmpty || model.checkingSites)
                }
                if let domain = siteDomain(site), let rule = matchingRule(domain) {
                    SecondaryText("Личное правило для \(domain) · \(rule.rawValue)")
                }
                HStack {
                    Button("Проверить сервисы") { Task { await model.checkSites() } }.disabled(model.checkingSites)
                    Button("Сообщить о сайте…") { confirmSite = true }.disabled(siteDomain(site) == nil)
                    if model.checkingSites { ProgressView().controlSize(.small) }
                }
                ForEach(model.diagnostics) { row in
                    HStack {
                        Text(row.title)
                        Spacer()
                        Text(SiteResult.label(row.current)).foregroundStyle(Brand.muted)
                        if let direct = row.direct { Text("Напрямую · " + SiteResult.label(direct)).foregroundStyle(Brand.muted) }
                    }
                    .font(.callout).padding(.vertical, 6)
                }
            }.modifier(GlassPanel())
            VStack(alignment: .leading, spacing: 10) {
                SectionName("Поддержка")
                ViewThatFits(in: .horizontal) {
                    HStack { reportButtons }
                    VStack(alignment: .leading) { reportButtons }
                }
            }.modifier(GlassPanel())
        }
        .confirmationDialog("Отправить диагностический отчёт?", isPresented: $confirmReport) {
            Button("Отправить отчёт") { Task { await model.sendReport() } }
        } message: { Text("Amelia получит результаты проверок, очищенный журнал и идентификатор подписки для ответа.") }
        .confirmationDialog("Отправить домен в Amelia?", isPresented: $confirmSite) {
            Button("Отправить") { Task { await model.reportSite(site) } }
        } message: { Text(siteDomain(site) ?? "") }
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
