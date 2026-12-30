import SwiftUI

struct SpeedConfirmation: View {
    @ObservedObject var model: AmeliaModel
    @State var plan: SpeedPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(plan.action == .single ? "Скорость локации" : "Сравнение скорости").font(.title2.bold())
            Picker("Объём на локацию", selection: $plan.mode) {
                ForEach(SpeedMode.allCases, id: \.self) { mode in
                    Text("\(mode.rawValue) · до \(mode.megabytes) МБ").tag(mode)
                }
            }.pickerStyle(.segmented).disabled(plan.action == .resume)
            if plan.action == .compare || plan.action == .retry {
                HStack {
                    Button("Выбрать все") { plan.selected = Set(plan.candidates.map(\.id)).subtracting(plan.excluded) }
                    Button("Снять выбор") { plan.selected.removeAll() }
                }
            }
            Text("В проверку войдут только отмеченные локации из этого списка.").font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.candidates) { location in
                        Toggle(isOn: Binding(get: { plan.selected.contains(location.id) }, set: { include in
                            if include { plan.selected.insert(location.id) } else { plan.selected.remove(location.id) }
                        })) {
                            Text(location.flag + " " + model.displayName(location) +
                                 (location.reserve ? " · пропуск, только Telegram" : plan.excluded.contains(location.id) ? " · маршрут нельзя изолировать" : ""))
                        }.disabled(plan.excluded.contains(location.id) || plan.action == .resume || plan.action == .single)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Выбрано \(plan.targets.count) · до \(plan.total) МБ").font(.headline)
            if plan.mode == .quick { Text("Предварительно · быстрый замер не заменяет обычный.").font(.callout) }
            let metered = model.speedLink?.metered == true
            Text((metered ? "Лимитная сеть. " : "") + "Служебный трафик сверх оценки. Загрузка расходует пакет по тарифу и квоту подписки.")
                .foregroundStyle(metered ? Brand.amber : Brand.muted).fixedSize(horizontal: false, vertical: true)
            if plan.revision != model.speedRevision {
                Text("Сеть или список изменились. Откройте проверку заново.").foregroundStyle(Brand.amber)
            } else if let reason = model.speedBlocked {
                Text(reason).foregroundStyle(Brand.amber)
            }
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { model.speedPlan = nil }.keyboardShortcut(.cancelAction)
                Button("Начать") { model.startSpeed(plan) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.speedBlocked != nil || !plan.valid(current: model.speedRevision,
                        busy: model.speedBusy, online: !model.macOffline))
            }
        }.padding(22).frame(width: 490, height: 470)
    }
}

struct SpeedRow: View {
    @ObservedObject var model: AmeliaModel
    let location: Location

    var body: some View {
        let id = location.id
        if let round = model.speedRound, round.targets.contains(id) {
            switch round.outcomes[id] {
            case .value(let value)?:
                if value.fresh(at: Date()) {
                    SecondaryText(value.text + (round.mode == .quick ? " · предварительно" : ""))
                }
            case .failed?: SecondaryText("Скорость измерить не удалось")
            case nil:
                SecondaryText(round.stopped ? "Остановлено" : round.remaining.first == id ? "Измеряем…" : "В очереди")
            }
        } else if let cached = model.speedCache[id], cached.fresh(at: Date()) {
            SecondaryText(cached.text + " · прошлый замер")
        }
    }
}

struct SpeedResults: View {
    @ObservedObject var model: AmeliaModel
    let compact: Bool

    var body: some View {
        if model.speedRound != nil || model.singleSpeed != nil {
            VStack(alignment: .leading, spacing: 9) {
                if model.speedBusy {
                    let running = model.speedSingle ? model.singleSpeed : model.speedRound
                    if let running, let current = running.remaining.first, let location = find(current) {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(model.speedStopping ? "Останавливаем…" : "Замер · \(model.displayName(location))")
                            Spacer()
                            Button("Остановить", action: model.stopSpeed).disabled(model.speedStopping)
                        }
                        ProgressView(value: Double(running.outcomes.count), total: Double(running.targets.count))
                        Text("Проверено \(running.outcomes.count) из \(running.targets.count) · успешно \(running.ranked(at: Date()).count)")
                    }
                }
                if !compact {
                    if let single = model.singleSpeed, let id = single.targets.first, let location = find(id) {
                        if let value = single.ranked(at: Date()).first?.value {
                            Text("Отдельно · \(model.displayName(location)) · \(value.text) · \(value.time, style: .time)")
                            if single.mode == .quick { SecondaryText("Предварительно") }
                        } else if single.stopped || single.remaining.isEmpty {
                            Text(single.stopped ? "Одиночный замер остановлен" : "Нет результата одиночного замера")
                            Button("Повторить замер") { model.prepareSpeed(.single, candidates: [location]) }
                                .disabled(model.speedBusy)
                        }
                    }
                    if let round = model.speedRound { ranking(round) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).modifier(GlassPanel())
        }
    }

    private func find(_ id: String) -> Location? { model.locations.first { $0.id == id } }

    @ViewBuilder private func ranking(_ round: SpeedRound) -> some View {
        let now = Date()
        let ranked = round.ranked(at: now)
        if round.mode == .quick { Text("Предварительно").foregroundStyle(Brand.amber) }
        if round.stopped || round.remaining.isEmpty {
            Text("Проверено \(round.outcomes.count) из \(round.targets.count) · успешно \(ranked.count)")
            if ranked.isEmpty && round.remaining.isEmpty { Text("Измерить скорость не удалось ни в одной локации.") }
        }
        if !ranked.isEmpty {
            Text("Лучшие для видео").font(.headline)
            ForEach(Array(ranked.prefix(3)), id: \.id) { item in
                if let location = find(item.id) {
                    let current = model.selected?.id == item.id
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(location.flag) \(model.displayName(location))\(current ? " · текущая" : "") · \(item.value.text)")
                            .foregroundStyle(item.id == ranked.first?.id ? Brand.mint : Brand.text)
                        HStack {
                            Text(item.value.time, style: .time)
                            if let ping = model.measurements[item.id], let ms = ping.milliseconds,
                               (0...900).contains(now.timeIntervalSince(ping.at)) { Text("· \(ms) мс") }
                        }.font(.caption)
                    }
                }
            }
            if ranked.count > 1, ranked[1].value.mbps >= ranked[0].value.mbps * 0.9 {
                SecondaryText("Разница до 10% может объясняться колебаниями скорости сети.")
            }
        }
        if !model.speedBusy {
            if round.stopped && !round.remaining.isEmpty {
                Button("Продолжить") { model.prepareSpeed(.resume, candidates: round.remaining.compactMap(find)) }
            } else if !round.retry.isEmpty {
                Button("Повторить неудачные") { model.prepareSpeed(.retry, candidates: round.retry.compactMap(find)) }
            }
        }
    }
}
