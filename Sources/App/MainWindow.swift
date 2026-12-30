import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindow: View {
    @ObservedObject var model: AmeliaModel
    @State private var keyInput = ""
    @State private var importFile = false
    @State private var removeSubscription = false

    var body: some View {
        GeometryReader { window in
            let compact = window.size.width < 850
            HStack(spacing: 0) {
                sidebar(compact: compact)
                Rectangle().fill(Brand.stroke).frame(width: 1)
                VStack(alignment: .leading, spacing: 0) {
                    if let notice = model.notice {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle").foregroundStyle(Brand.sky)
                            Text(notice).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            Button { model.notice = nil } label: { Image(systemName: "xmark").padding(3) }
                                .buttonStyle(.plain).accessibilityLabel("Закрыть сообщение")
                        }
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .background(Color(hex: 0x19265C).opacity(0.96))
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            header
                            content(compact: compact)
                        }
                        .padding(compact ? 20 : 26)
                        .frame(maxWidth: 1150)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .scrollIndicators(.automatic)
                }
                .background { BrandBackground() }
            }
        }
        .frame(minWidth: 650, minHeight: 540)
        .background(Brand.night)
        .foregroundStyle(Brand.text)
        .tint(Brand.sky)
        .preferredColorScheme(.dark)
        .onDisappear { model.stopSpeed(); model.speedPlan = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let window = event.object as? NSWindow, window.title == "Amelia.Net" {
                model.stopSpeed()
                model.speedPlan = nil
            }
        }
        .sheet(item: $model.speedPlan) { plan in SpeedConfirmation(model: model, plan: plan) }
        .sheet(isPresented: $model.showImport, onDismiss: {
            keyInput = ""
            if let text = model.queuedReplacement {
                model.queuedReplacement = nil
                model.pendingKey = text
            }
        }) {
            VStack(alignment: .leading, spacing: 18) {
                HStack { Brand.image("ic_amelia_logo").resizable().scaledToFit().frame(width: 34, height: 34)
                    Text("Импорт подписки").font(.title2.bold()) }
                SecondaryText("Вставьте ключ, ссылку подписки или ссылку amelia://key/…")
                SecureField("Ключ или ссылка", text: $keyInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { performImport() }
                if model.loading { ProgressView().controlSize(.small) }
                if let notice = model.notice { Text(notice).font(.callout).foregroundStyle(Brand.amber) }
                HStack {
                    Button("Из файла…") { model.showImport = false; importFile = true }
                    Spacer()
                    Button("Отмена", role: .cancel) { model.showImport = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Импортировать", action: performImport).keyboardShortcut(.defaultAction)
                        .disabled(keyInput.isEmpty || model.loading || !model.ready)
                }
            }
            .padding(24).frame(width: 455)
        }
        .fileImporter(isPresented: $importFile, allowedContentTypes: [.plainText, .data]) { result in
            if case .success(let url) = result { Task { await model.importFile(url) } }
        }
        .alert("Заменить текущую подписку и очистить её данные?", isPresented: Binding(get: { model.ready && model.pendingKey != nil },
                                                               set: { if !$0 { model.pendingKey = nil } })) {
            Button("Оставить текущий", role: .cancel) { model.pendingKey = nil }
            if let key = model.pendingKey {
                Button("Заменить") {
                    model.pendingKey = nil
                    Task { await model.importInput(key, confirmed: true) }
                }
            }
        }
        .alert("Удалить подписку с этого Mac?", isPresented: $removeSubscription) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { Task { await model.forget() } }
        }
    }

    private func performImport() {
        let text = keyInput
        Task { await model.importInput(text) }
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(alignment: compact ? .center : .leading, spacing: 7) {
            HStack(spacing: 9) {
                Brand.image("ic_amelia_logo").resizable().scaledToFit().frame(width: 39, height: 39)
                    .accessibilityHidden(true)
                if !compact { Text("Amelia.Net").font(.system(size: 21, weight: .bold)) }
            }
            .padding(.bottom, 25).padding(.top, 19)
            ForEach(Screen.allCases) { screen in
                Button { model.screen = screen } label: {
                    HStack(spacing: 10) {
                        Image(systemName: screen.icon).font(.system(size: 15, weight: .medium)).frame(width: 20)
                        if !compact { Text(screen.rawValue).font(.system(size: 13, weight: .medium)); Spacer(minLength: 0) }
                    }
                    .padding(.horizontal, compact ? 9 : 11).frame(height: 39)
                    .background(model.screen == screen ? Brand.sky.opacity(0.17) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                    .foregroundStyle(model.screen == screen ? Brand.sky : Brand.muted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(screen.rawValue)
                .accessibilityAddTraits(model.screen == screen ? .isSelected : [])
                .help(screen.rawValue)
            }
            Spacer()
            Divider().overlay(Brand.stroke)
            Button { Task { await model.cabinet() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle")
                    if !compact { Text("Личный кабинет"); Spacer(); Image(systemName: "arrow.up.right").font(.caption) }
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Brand.muted)
                .padding(.horizontal, compact ? 8 : 10).frame(height: 41).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Личный кабинет").help("Личный кабинет")
        }
        .padding(.horizontal, compact ? 11 : 15)
        .padding(.bottom, 13)
        .frame(width: compact ? 66 : 191)
        .frame(maxHeight: .infinity)
        .background(Color(hex: 0x10183B))
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center) {
                heading
                Spacer(minLength: 12)
                modePill
            }
            VStack(alignment: .leading, spacing: 12) { heading; modePill }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(model.screen.rawValue)
                .font(.system(size: 32, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if model.screen == .home, let sub = model.subscription {
                HStack(spacing: 7) {
                    Image(systemName: "calendar").font(.caption)
                    Text(subscriptionText(sub))
                    if let expires = sub.expires, expires.timeIntervalSinceNow < 259_200 {
                        Button("Продлить") { Task { await model.cabinet(payment: true) } }.buttonStyle(.link)
                    }
                }
                .font(.system(size: 13)).foregroundStyle(sub.expired ? Brand.amber : Brand.muted)
                if model.cached { SecondaryText("Последняя рабочая копия") }
            } else if model.screen == .home, model.macOffline {
                Label("На Mac нет интернета", systemImage: "wifi.slash").foregroundStyle(Brand.amber)
            }
        }
    }

    private var modePill: some View {
        Button { model.screen = .settings } label: {
            HStack(spacing: 8) {
                Image(systemName: model.mode == .proxy ? "network" : "shield.lefthalf.filled")
                    .foregroundStyle(Brand.sky)
                Text(model.mode.rawValue).font(.system(size: 12, weight: .medium))
            }.padding(.horizontal, 11).padding(.vertical, 8)
                .background(Brand.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(Brand.stroke))
        }
        .buttonStyle(.plain)
        .help("Режим соединения")
    }

    @ViewBuilder private func content(compact: Bool) -> some View {
        switch model.screen {
        case .home:
            if model.subscription == nil { onboarding }
            else { HomePage(model: model, compact: compact) }
        case .locations: LocationsPage(model: model)
        case .settings:
            SettingsPage(model: model, openImport: { model.showImport = true }, remove: { removeSubscription = true })
        case .journal: JournalPage(model: model)
        case .diagnostics: DiagnosticsPage(model: model)
        case .support: SupportPage(model: model)
        }
    }

    private var onboarding: some View {
        VStack(alignment: .leading, spacing: 19) {
            Brand.image("ic_amelia_logo").resizable().scaledToFit().frame(width: 76, height: 76)
            Text("Подключите Amelia.Net").font(.system(size: 30, weight: .bold))
            SecondaryText("Импортируйте подписку Amelia, чтобы получить список локаций.")
            HStack(spacing: 12) {
                Button { model.showImport = true } label: { Label("Ввести ключ", systemImage: "key") }
                    .buttonStyle(AccentButton()).disabled(!model.ready)
                Button("Импортировать файл…") { importFile = true }.disabled(!model.ready)
            }
            Button("Тарифы и оплата") { Task { await model.cabinet(payment: true) } }.buttonStyle(.link)
        }
        .modifier(GlassPanel(padding: 28))
        .padding(.top, 20)
    }

    private func subscriptionText(_ sub: Subscription) -> String {
        guard let expires = sub.expires else {
            return sub.key == nil ? "Профили из файла" : "Подписка без ограничения по сроку"
        }
        let date = expires.formatted(.dateTime.day().month(.twoDigits).locale(Locale(identifier: "ru_RU")))
        if sub.expired { return "Подписка истекла \(date)" }
        let days = max(0, Int(ceil(expires.timeIntervalSinceNow / 86400)))
        return "Подписка до \(date) · осталось \(days) дн."
    }
}
