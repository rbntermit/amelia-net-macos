import AppKit
import SwiftUI

struct HomePage: View {
    @ObservedObject var model: AmeliaModel
    let compact: Bool

    var body: some View {
        VStack(spacing: 17) {
            if let news = model.subscription?.announcement, !news.isEmpty, model.hiddenNews != SpeedLink.digest(news) {
                HStack(alignment: .top) {
                    Text(verbatim: news).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Скрыть") { model.hideAnnouncement(news) }
                }.modifier(GlassPanel())
            }
            if compact {
                VStack(spacing: 13) { hero; locationPanel }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    hero.frame(maxWidth: .infinity)
                    locationPanel.frame(maxWidth: .infinity)
                }
            }
            if model.speedBusy { SpeedResults(model: model, compact: true) }
            if model.macOffline && model.phase == .off {
                Label("На Mac нет интернета", systemImage: "wifi.slash")
                    .foregroundStyle(Brand.amber).modifier(GlassPanel())
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: compact ? 2 : 3), spacing: 10) {
                tile("Тарифы и оплата", emoji: "💳") { Task { await model.cabinet(payment: true) } }
                tile("Пригласить друга", emoji: "🎁") { NSWorkspace.shared.open(Contract.bot("referral")) }
                tile("Не работает?", emoji: "🩺") { model.screen = .diagnostics }
                tile("Поддержка", emoji: "💬") { model.screen = .support }
                tile("Помощь", emoji: "❓") { NSWorkspace.shared.open(Contract.bot("help")) }
                tile("Наша группа", emoji: "📣") { NSWorkspace.shared.open(URL(string: "https://t.me/amelia_net")!) }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 15) {
            PowerControl(phase: model.phase, requested: model.requested, action: model.toggle)
                .disabled(!model.ready || model.locations.isEmpty || model.recoveryNeeded)
            HStack(spacing: 7) {
                Circle().fill(Brand.color(model.phase)).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(model.phase.title).font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Brand.color(model.phase))
            if let detail = model.detail {
                Text(detail).font(.callout).foregroundStyle(Brand.muted).multilineTextAlignment(.center)
                if model.phase == .proxyNotEffective {
                    SecondaryText("Если включён другой VPN, временно отключите его и повторите подключение.")
                        .multilineTextAlignment(.center)
                }
            } else if model.phase == .connected, let time = model.connectedAt {
                HStack(spacing: 4) {
                    Text("В сети")
                    Text(time, style: .timer).monospacedDigit()
                }
                .font(.system(size: 12)).foregroundStyle(Brand.muted)
            } else {
                SecondaryText(model.mode == .proxy ? "Прокси для приложений, которые используют настройки сети macOS" : "Трафик через Network Extension")
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 282)
        .modifier(GlassPanel(padding: 14, tone: Color(hex: 0x121942).opacity(0.35)))
    }

    private var locationPanel: some View {
        VStack(spacing: 11) {
            Button { model.screen = .locations } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Локация").font(.system(size: 12, weight: .medium)).foregroundStyle(Brand.muted)
                    HStack(spacing: 9) {
                        Text(model.selected?.flag ?? "🌐").font(.system(size: 24)).accessibilityHidden(true)
                        Text(model.selected.map(model.displayName) ?? "Автовыбор")
                            .font(.system(size: 18, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 3)
                        PingLabel(value: model.selected.flatMap { model.measurements[$0.id] })
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.sky)
                    }
                    SecondaryText(model.selected?.kind.rawValue ?? (model.needsManualChoice ?
                        "Выберите локацию вручную" : "Amelia подберёт доступную локацию"))
                }
                .padding(15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassButton())
            .help("Локации · ⌘L")
            Button { model.connect(best: true) } label: {
                HStack {
                    Image(systemName: "bolt.fill").foregroundStyle(Brand.amber)
                    Text("Подключить лучший").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(Brand.sky)
                }
                .padding(.horizontal, 15).frame(height: 42).contentShape(Rectangle())
            }
            .buttonStyle(GlassButton(tint: Brand.sky.opacity(0.11)))
            .disabled(!model.ready || model.locations.isEmpty || model.recoveryNeeded)
            if model.requested, let manual = model.manualLocation, manual.id != model.selected?.id {
                Button("Вернуться на \(manual.title)") { model.choose(manual, back: true) }.buttonStyle(.link)
            }
            if model.needsManualChoice && !model.pickedManually {
                Button("Нет локаций для автоподключения. Выбрать вручную…") { model.screen = .locations }
                    .buttonStyle(.link)
            }
            if model.selected?.reserve == true {
                HStack {
                    SecondaryText("Резервная локация для Telegram")
                    Spacer()
                    Button("Вернуться на обычную", action: model.leaveReserve).buttonStyle(.link)
                }.modifier(GlassPanel(padding: 11, tone: Brand.amber.opacity(0.08)))
            }
            Button(action: model.telegramProxy) {
                HStack(spacing: 11) {
                    Image(systemName: "paperplane.fill").font(.system(size: 16)).foregroundStyle(Brand.sky)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Прокси для Telegram").font(.system(size: 13, weight: .semibold))
                        SecondaryText("Только Telegram, без VPN")
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Brand.muted)
                }
                .padding(13).contentShape(Rectangle())
            }
            .buttonStyle(GlassButton())
            exitPanel
        }
    }

    @ViewBuilder private var exitPanel: some View {
        if model.phase == .connected, let exit = model.exit {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: "checkmark.shield.fill").font(.system(size: 19)).foregroundStyle(Brand.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(exit.ours == true ? "Выход Amelia подтверждён" : "Внешний выход проверен")
                        .font(.system(size: 13, weight: .semibold))
                    Text([exit.country, exit.code, exit.displayIP].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Brand.muted)
                        .textSelection(.enabled).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .modifier(GlassPanel(padding: 13, tone: Brand.mint.opacity(0.10)))
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 10) {
                Image(systemName: model.phase == .offline ? "wifi.slash" : "shield").foregroundStyle(Brand.sky)
                SecondaryText(model.phase.active ? "Внешний выход не подтверждён" :
                    model.phase.progressing ? "Ожидаем подтверждение выхода" : "Выход проверяется при подключении")
            }
            .modifier(GlassPanel(padding: 13, tone: Brand.glass.opacity(0.6)))
        }
    }

    private func tile(_ title: String, emoji: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(emoji).font(.system(size: 20)).accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Brand.muted.opacity(0.8))
            }
            .padding(.horizontal, 13).frame(height: 56).contentShape(Rectangle())
        }
        .buttonStyle(GlassButton())
    }
}

struct PingLabel: View {
    let value: Measurement?
    var body: some View {
        if let value, (0...900).contains(Date().timeIntervalSince(value.at)) {
            if let milliseconds = value.milliseconds {
                Text("\(milliseconds) мс").foregroundStyle(milliseconds < 350 ? Brand.mint : Brand.amber)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
            } else { Text("Нет ответа").font(.caption).foregroundStyle(Brand.amber) }
        } else { Text("—").foregroundStyle(Brand.muted).accessibilityLabel("Пинг не измерен") }
    }
}

struct LocationsPage: View {
    @ObservedObject var model: AmeliaModel
    @State private var search = ""

    private var filtered: [Location] {
        guard !search.isEmpty else { return model.locations }
        return model.locations.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.kind.rawValue.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                Button(action: model.pingAll) {
                    Label(model.pinging ? "Остановить проверку" : "Проверить пинг", systemImage: model.pinging ? "stop.fill" : "bolt.fill")
                }
                .buttonStyle(AccentButton()).disabled(model.locations.isEmpty || model.speedBusy || model.checkingSites)
                Button("Скорость всех") { model.prepareSpeed(.compare, candidates: filtered) }
                    .disabled(model.speedBusy || filtered.isEmpty)
            }
            HStack {
                Button("Авто") { model.automatic(); model.screen = .home }
                    .disabled(model.locations.isEmpty).help("Сбросить ручной выбор и следовать порядку подписки")
                Button { Task { await model.refresh() } } label: { Label("Обновить локации", systemImage: "arrow.clockwise") }
                    .disabled(model.loading || model.subscription?.key == nil)
                Spacer()
                if model.loading || model.pinging { ProgressView().controlSize(.small) }
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Brand.muted)
                TextField("Найти локацию", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Очистить поиск")
                }
            }
            .modifier(GlassPanel(padding: 11))
            if let time = model.lastCheck {
                HStack(spacing: 4) {
                    Text("Последняя проверка")
                    Text(time, style: .relative)
                }.font(.caption).foregroundStyle(Brand.muted)
            }
            SpeedResults(model: model, compact: false)
            if filtered.isEmpty {
                SecondaryText(model.subscription == nil ? "Импортируйте подписку, чтобы увидеть локации." :
                              model.locations.isEmpty ? "В подписке нет локаций. Обновите список." : "Локации не найдены.")
            }
            LazyVStack(spacing: 7) {
                ForEach(filtered) { location in
                    locationRow(location)
                }
            }
        }
    }

    private func locationRow(_ location: Location) -> some View {
        let current = model.selected?.id == location.id
        let blocked = model.hints?.bad?.contains { $0.matches(location) } == true && model.measurements[location.id]?.milliseconds == nil
        return Button { model.choose(location); model.screen = .home } label: {
            HStack(spacing: 13) {
                Image(systemName: current ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 17)).foregroundStyle(current ? Brand.sky : Brand.muted)
                Text(location.flag).font(.system(size: 21)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.displayName(location)).font(.system(size: 15, weight: current ? .semibold : .medium))
                    SpeedRow(model: model, location: location)
                    SecondaryText(location.kind.rawValue + (blocked ? " · Ограничения у провайдера" : ""))
                }
                Spacer()
                if location.reserve { SecondaryText("Только Telegram · вручную") }
                else if location.moscow { SecondaryText("Москва · вручную") }
                PingLabel(value: model.measurements[location.id])
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassButton(tint: current ? Brand.sky.opacity(0.19) : Brand.glass))
        .contextMenu {
            Button("Проверить скорость…") { model.prepareSpeed(.single, candidates: [location]) }
                .disabled(model.speedBusy || location.reserve)
        }
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
