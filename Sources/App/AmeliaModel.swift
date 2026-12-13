import AppKit
import Darwin
import Foundation
import Network
import Security
import SwiftUI

enum Phase: Equatable {
    case off, starting, checking, switching, connected, limited, offline, paused, manualFailed, failed
    case proxyNotEffective, permission

    var title: String {
        switch self {
        case .off: "Не подключено"
        case .starting: "Подключаемся…"
        case .checking: "Проверяем интернет…"
        case .switching: "Меняем локацию…"
        case .connected: "Подключено"
        case .limited: "Резервная локация · только Telegram"
        case .offline: "На Mac нет интернета"
        case .paused: "Ожидаем пробуждения Mac"
        case .manualFailed: "Выбранная локация не отвечает"
        case .failed: "Локации не ответили"
        case .proxyNotEffective: "Системный прокси не применён"
        case .permission: "Требуется разрешение macOS"
        }
    }

    var progressing: Bool { self == .starting || self == .checking || self == .switching }
    var active: Bool { self == .connected || self == .limited }
}

enum Screen: String, CaseIterable, Identifiable {
    case home = "Подключение", locations = "Локации", settings = "Настройки", journal = "Журнал"
    case diagnostics = "Диагностика", support = "Поддержка"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: "power"
        case .locations: "globe.europe.africa"
        case .settings: "gearshape"
        case .journal: "list.bullet.rectangle"
        case .diagnostics: "stethoscope"
        case .support: "bubble.left.and.bubble.right"
        }
    }
}

struct JournalEntry: Identifiable, Codable {
    let id: UUID
    let date: Date
    let text: String

    init(_ text: String) {
        id = UUID()
        date = Date()
        self.text = text
    }
}

@MainActor
final class AmeliaModel: ObservableObject {
    @Published var screen: Screen = .home
    @Published var subscription: Subscription?
    @Published var selected: Location?
    @Published var manualLocation: Location?
    @Published var phase: Phase = .off
    @Published var detail: String?
    @Published var notice: String?
    @Published var exit: ExitAnswer?
    @Published var measurements = [String: Measurement]()
    @Published var hints: OperatorHints?
    @Published var lastCheck: Date?
    @Published var requested = false
    @Published var loading = false
    @Published var pinging = false
    @Published var ready = false
    @Published var pendingKey: String?
    @Published var recoveryNeeded = false
    @Published var mode: ConnectionMode = .proxy
    @Published private(set) var disconnectINCYOnConnect = false
    @Published var switchMode: SwitchMode = .always
    @Published var routing = RoutingSettings()
    @Published var journal = [JournalEntry]()
    @Published var cached = false
    @Published var connectedAt: Date?
    @Published var supportMessages = [SupportReply]()
    @Published var supportStatus: String?
    @Published var diagnostics = [SiteResult]()
    @Published var checkingSites = false
    @Published var showImport = false
    @Published var macOffline = false

    let vpn = VPNController()
    let updater = AppUpdater()
    var core: CoreProcess?
    var lease: ProxyLease?
    private var stoppedCore: CoreProcess?
    private var proxyPermission = ProxyPermissionAttempt()
    var vpnProbe: Int?
    var probePort: Int? { core?.probePort ?? vpnProbe }
    var proxyActive: Bool { lease != nil && core?.running == true }
    var pickedManually: Bool { selected?.id != nil && selected?.id == manualLocation?.id }
    var locations: [Location] { subscription?.locations ?? [] }

    private let path = NWPathMonitor()
    private let defaults: UserDefaults?
    private var instanceLock: Int32 = -1
    private var connection: Task<Void, Never>?
    private var refreshLoop: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var hintsTask: Task<Void, Never>?
    private var requestID = UUID()
    private var quarantine = [String: Date]()
    private var switches = [Date]()
    private var networkType = "other"
    private var networkInterface = ""
    private var networkKey: String { "\(networkType)-\(hints?.asn ?? 0)" }
    private var pathKnown = false
    private var sleeping = false
    private var stableManualUntil: Date?
    private var online = true
    private var started = false
    private var recovering = false
    private let journalFile = LocalStorage.directory.appendingPathComponent("journal.json")

    init(preview: Bool = false) {
        defaults = preview ? nil : .standard
        if let defaults {
            let savedMode = defaults.string(forKey: "mode").flatMap(ConnectionMode.init(rawValue:))
            mode = savedMode == .vpn && VPNController.included ? .vpn : .proxy
            disconnectINCYOnConnect = defaults.bool(forKey: "disconnectINCYOnConnect")
            switchMode = defaults.string(forKey: "switchMode").flatMap(SwitchMode.init(rawValue:)) ?? .always
            if let data = defaults.data(forKey: "routing"), let value = try? JSONDecoder().decode(RoutingSettings.self, from: data) {
                routing = value
            }
            switches = (defaults.array(forKey: "switches") as? [Date] ?? [])
                .filter { Date().timeIntervalSince($0) < 1800 }
        }
    }

    func boot() async {
        guard !started, defaults != nil else { return }
        started = true
        guard lockInstance() else { notice = AmeliaError.proxyBusy.localizedDescription; return }
        if let data = try? Data(contentsOf: journalFile), data.count <= 100_000,
           let entries = try? JSONDecoder().decode([JournalEntry].self, from: data) {
            journal = Array(entries.suffix(120))
        }
        recoveryNeeded = SystemProxy.needsRecovery
        if recoveryNeeded { restoreProxy() }
        await vpn.restoreOnLaunch()
        vpn.onApproval = { [weak self] in
            self?.detail = "Откройте «Системные настройки» и разрешите расширение Amelia.Net."
        }
        do {
            let saved = try await Task.detached { try SecureSubscription.load() }.value
            install(saved)
        } catch { notice = AmeliaError.keychain.localizedDescription }
        ready = true
        if let incoming = pendingKey {
            pendingKey = nil
            acceptLink(incoming)
        }
        path.pathUpdateHandler = { [weak self] update in
            let internet = update.status == .satisfied
            let type = update.usesInterfaceType(.wifi) ? "Wi-Fi" : update.usesInterfaceType(.wiredEthernet) ? "Ethernet" : "other"
            let interfaces = update.availableInterfaces
                .filter { $0.type == .wifi || $0.type == .wiredEthernet || $0.type == .cellular }
                .map(\.name).sorted().joined(separator: ",")
            Task { @MainActor in self?.networkDidChange(internet: internet, type: type, interfaces: interfaces) }
        }
        path.start(queue: DispatchQueue(label: "com.ameliajustamelia.macos.network"))
        refreshLoop = Task { [weak self] in
            await self?.refresh(silent: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self else { return }
                if let sub = subscription, Date().timeIntervalSince(sub.fetched) >= sub.interval {
                    await refresh(silent: true)
                }
                if mode == .proxy, lastHintsAt.map({ Date().timeIntervalSince($0) >= 1800 }) != false {
                    refreshHints()
                }
            }
        }
    }

    private func lockInstance() -> Bool {
        do { try LocalStorage.prepare() } catch { return false }
        let url = LocalStorage.directory.appendingPathComponent("owner.lock")
        instanceLock = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard instanceLock >= 0 else { return false }
        guard flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else {
            close(instanceLock)
            instanceLock = -1
            return false
        }
        return true
    }

    func restoreProxy() {
        guard !recovering, lease == nil, instanceLock >= 0 else { return }
        recovering = true
        defer { recovering = false; recoveryNeeded = SystemProxy.needsRecovery }
        guard SystemProxy.needsRecovery else { return }
        do {
            let auth = try SystemProxy.authorization()
            defer { AuthorizationFree(auth, []) }
            try SystemProxy.restore(auth: auth)
            log("Исходные настройки системного прокси восстановлены")
            notice = nil
        } catch {
            notice = AmeliaError.proxyRecovery.localizedDescription
            log("Восстановление системного прокси ожидает разрешения")
        }
    }

    func acceptLink(_ text: String) {
        guard let key = parseKey(text) else { notice = AmeliaError.invalidKey.localizedDescription; return }
        guard ready else { pendingKey = key; return }
        guard key != subscription?.key else { return }
        if subscription != nil { pendingKey = key }
        else { Task { await importInput(key) } }
    }

    func importInput(_ text: String) async {
        guard ready, !loading else { return }
        let key = parseKey(text)
        loading = true
        notice = nil
        defer { loading = false }
        do {
            let fresh: Subscription
            if let key {
                fresh = try await AmeliaService.subscription(key: key, previous: nil, proxy: probePort)
            } else {
                fresh = try Subscription.parse(data: Data(text.utf8), key: nil)
            }
            try await Task.detached { try SecureSubscription.save(fresh) }.value
            disconnect()
            install(fresh, reset: true)
            screen = .home
            showImport = false
            log("Подписка импортирована")
        } catch {
            notice = (error as? AmeliaError ?? .subscription).localizedDescription
        }
    }

    func importFile(_ url: URL) async {
        guard ready, !loading else { return }
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try await Task.detached { () throws -> String in
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                guard let data = try file.read(upToCount: 262_145), data.count <= 262_144,
                      let text = String(data: data, encoding: .utf8) else { throw AmeliaError.invalidProfiles }
                return text
            }.value
            await importInput(text)
        } catch { notice = AmeliaError.invalidProfiles.localizedDescription }
    }

    func forget() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        disconnect()
        do {
            try await Task.detached { try SecureSubscription.remove() }.value
            install(nil, reset: true)
            screen = .home
        } catch { notice = AmeliaError.keychain.localizedDescription }
    }

    func refresh(silent: Bool = false) async {
        guard ready, !loading, let previous = subscription, let key = previous.key else { return }
        loading = true
        defer { loading = false }
        do {
            let fresh = try await AmeliaService.subscription(key: key, previous: previous, proxy: probePort, manual: pickedManually)
            try await Task.detached { try SecureSubscription.save(fresh) }.value
            let old = selected
            install(fresh)
            log("Подписка обновлена")
            if !silent { notice = "Подписка обновлена" }
            if requested && (old != selected || previous.routes != fresh.routes) { connect() }
        } catch {
            cached = true
            if !silent { notice = "Зеркала недоступны. Используем последнюю рабочую подписку." }
            log("Обновление подписки недоступно. Сохранена последняя рабочая копия")
        }
    }

    private func install(_ fresh: Subscription?, reset: Bool = false) {
        let savedID = reset ? nil : selected?.id ?? defaults?.string(forKey: "location")
        let name = reset ? nil : selected?.name
        let manualID = reset ? nil : manualLocation?.id ?? defaults?.string(forKey: "manualLocation")
        let manualName = reset ? nil : manualLocation?.name
        subscription = fresh
        cached = false
        if reset {
            measurements = [:]
            supportMessages = []
            supportStatus = nil
            quarantine = [:]
        }
        manualLocation = locations.first { $0.id == manualID || $0.name == manualName }
        let allowed = locations.filter { canChoose($0) }
        selected = allowed.first { $0.id == savedID || $0.name == name }
        persistChoice()
    }

    private func persistChoice() {
        defaults?.set(selected?.id, forKey: "location")
        defaults?.set(manualLocation?.id, forKey: "manualLocation")
    }

    func choose(_ location: Location, back: Bool = false) {
        selected = location
        manualLocation = location
        stableManualUntil = back ? Date().addingTimeInterval(600) : nil
        persistChoice()
        if requested { connect() }
    }

    func canChoose(_ location: Location) -> Bool {
        subscription?.expired == true || (!location.reserve && !location.moscow) || manualLocation?.id == location.id
    }

    func leaveReserve() {
        if requested { connect(best: true); return }
        manualLocation = nil
        let ordered = LocationOrder.order(locations, after: nil, expired: subscription?.expired == true,
            measurements: measurements, quarantine: quarantine, hints: hints,
            preferred: defaults?.string(forKey: "preferred-" + networkKey))
        selected = ordered.first
        persistChoice()
    }

    func changeMode(_ value: ConnectionMode) {
        guard value != .vpn || VPNController.included else {
            notice = AmeliaError.vpnUnavailable.localizedDescription
            return
        }
        guard mode != value else { return }
        disconnect()
        mode = value
        defaults?.set(mode.rawValue, forKey: "mode")
    }

    func changeSwitchMode(_ value: SwitchMode) {
        switchMode = value
        defaults?.set(value.rawValue, forKey: "switchMode")
    }

    func setDisconnectINCYOnConnect(_ enabled: Bool) {
        disconnectINCYOnConnect = enabled
        defaults?.set(enabled, forKey: "disconnectINCYOnConnect")
    }

    func changeRouting(_ value: RoutingSettings) {
        guard value != routing else { return }
        routing = value
        defaults?.set(try? JSONEncoder().encode(routing), forKey: "routing")
        if requested { connect() }
    }

    func setSiteRule(_ value: String, route: SiteRoute?) -> Bool {
        guard let domain = siteDomain(value),
              !Contract.exitHosts.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) else { return false }
        var new = routing
        new.personal[domain] = route
        changeRouting(new)
        return true
    }

    func toggle() {
        if requested { disconnect() }
        else { connect(userInitiated: true) }
    }

    func connect(best: Bool = false, delay: Duration? = nil, userInitiated: Bool = false) {
        guard ready, !locations.isEmpty, !recoveryNeeded else { return }
        let alreadyRequested = requested
        requested = true
        let startingProxyByRequest = (userInitiated || best) && mode == .proxy && lease == nil
        let shouldDisconnectINCY = startingProxyByRequest && disconnectINCYOnConnect
        if startingProxyByRequest { proxyPermission.begin() }
        if best {
            manualLocation = nil
            stableManualUntil = nil
            selected = nil
            persistChoice()
        }
        notice = nil
        let old = connection
        old?.cancel()
        requestID = UUID()
        let id = requestID
        stopTransport(keepingProxy: alreadyRequested && mode == .proxy)
        guard !recoveryNeeded else { requested = false; phase = .permission; return }
        phase = .starting
        detail = nil
        connection = Task { [weak self] in
            await old?.value
            guard !Task.isCancelled, let self, requestID == id else { return }
            if let delay { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, requestID == id else { return }
            if shouldDisconnectINCY, disconnectINCYOnConnect {
                await requestINCYDisconnect(id: id)
                guard !Task.isCancelled, requestID == id else { return }
            }
            await run(id: id, measureBest: best || (selected == nil && !alreadyRequested))
        }
    }

    private func requestINCYDisconnect(id: UUID) async {
        let url = URL(string: "incy://disconnect")!
        let workspace = NSWorkspace.shared
        guard workspace.urlForApplication(toOpen: url) != nil else { return }
        detail = "Запрашиваем отключение INCY…"
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        let app = try? await workspace.open(url, configuration: options)
        guard !Task.isCancelled, requestID == id else { return }
        detail = nil
        log(app != nil ? "В INCY отправлен запрос на отключение" : "Не удалось отправить запрос на отключение INCY")
    }

    func disconnect() {
        requested = false
        proxyPermission.clear()
        requestID = UUID()
        connection?.cancel()
        stopTransport()
        phase = recoveryNeeded ? .permission : .off
        detail = nil
    }

    func reportConnectionFailure(_ failure: AmeliaError) {
        let visibleFailure = recoveryNeeded ? .proxyRecovery : failure
        switch visibleFailure {
        case .proxyNotEffective:
            phase = .proxyNotEffective
        case .proxyPermission, .proxyRecovery, .proxyBusy, .proxyNeedsUser, .vpnPermission, .vpnUnavailable:
            phase = .permission
        default:
            phase = .failed
        }
        detail = visibleFailure.localizedDescription
        log(failure.localizedDescription)
    }

    private func stopTransport(keepingProxy: Bool = false) {
        if !keepingProxy {
            if let lease {
                do { try lease.restore(); log("Исходные настройки системного прокси восстановлены") }
                catch { notice = AmeliaError.proxyRecovery.localizedDescription }
            }
            lease = nil
        }
        recoveryNeeded = lease == nil && instanceLock >= 0 && SystemProxy.needsRecovery
        if let core {
            core.stop()
            stoppedCore = core
        }
        core = nil
        vpnProbe = nil
        vpn.stop()
        exit = nil
        connectedAt = nil
    }

    func willSleep() {
        sleeping = true
        guard requested else { return }
        requestID = UUID()
        connection?.cancel()
        stopTransport(keepingProxy: mode == .proxy)
        phase = recoveryNeeded ? .permission : .paused
    }

    func didWake() {
        sleeping = false
        if requested { connect(delay: .seconds(5)) }
    }

    func shutdown() {
        disconnect()
        pingTask?.cancel()
        refreshLoop?.cancel()
        hintsTask?.cancel()
        path.cancel()
    }

    private func networkDidChange(internet: Bool, type: String, interfaces: String) {
        let initial = !pathKnown
        let changesPhysicalPath = mode == .proxy || !requested
        let changed = !initial && (internet != online || (changesPhysicalPath && (type != networkType || interfaces != networkInterface)))
        pathKnown = true
        online = internet
        macOffline = !internet
        networkType = type
        networkInterface = interfaces
        guard changed || initial else { return }
        if changed {
            measurements = [:]
            quarantine = [:]
            hints = nil
            pingTask?.cancel()
            log(internet ? "Сеть Mac изменилась" : "На Mac нет интернета")
        }
        if internet, mode == .proxy || !requested { refreshHints() }
        if changed, requested, !sleeping { connect(delay: internet ? .seconds(5) : nil) }
    }

    private var lastHintsAt: Date?
    private func refreshHints() {
        hintsTask?.cancel()
        lastHintsAt = Date()
        hintsTask = Task { [weak self] in
            let value = await AmeliaService.hints()
            guard !Task.isCancelled else { return }
            self?.hints = value
        }
    }

    func log(_ text: String) {
        journal.append(JournalEntry(CleanText.report(text, key: subscription?.key, limit: 180)))
        if journal.count > 120 { journal.removeFirst(journal.count - 120) }
        if instanceLock >= 0, let data = try? JSONEncoder().encode(journal) {
            try? LocalStorage.write(data, to: journalFile)
        }
    }

    private func valid(_ id: UUID) throws {
        try Task.checkCancellation()
        guard requested, requestID == id else { throw CancellationError() }
    }

    private func run(id: UUID, measureBest: Bool) async {
        var reconnectAfter = [120, 300, 600]
        var offlineAfter = [30, 60, 120]
        var failed: Location?
        var shouldReload = true
        do {
            if mode == .vpn && !VPNController.included { throw AmeliaError.vpnUnavailable }
            if measureBest, online, mode == .proxy {
                phase = .checking
                detail = "Сравниваем время ответа локаций"
                await measure(locations.filter { canChoose($0) })
            }
            var origin = selected
            while true {
                try valid(id)
                if !online || macOffline {
                    phase = .offline
                    detail = "Проверим локацию, когда интернет вернётся"
                    let wait = offlineAfter.isEmpty ? 300 : offlineAfter.removeFirst()
                    try await Task.sleep(for: .seconds(wait))
                    try valid(id)
                    if online, await directInternet() {
                        macOffline = false
                        try await Task.sleep(for: .seconds(5))
                    }
                    continue
                }
                let manual = pickedManually
                let maySwitch = switchMode.allows(manual: manual, locked: stableManualUntil.map { $0 > Date() } == true && manual)
                var candidates = LocationOrder.order(locations, after: failed, expired: subscription?.expired == true,
                                                     measurements: measurements, quarantine: quarantine, hints: hints,
                                                     preferred: defaults?.string(forKey: "preferred-" + networkKey))
                if let selected, canChoose(selected), failed == nil { candidates.removeAll { $0.id == selected.id }; candidates.insert(selected, at: 0) }
                if !maySwitch, let selected { candidates = [selected] }
                if !maySwitch, selected == nil { candidates = Array(candidates.prefix(1)) }
                if failed != nil, maySwitch, mode == .proxy {
                    let toCheck = candidates.filter { candidate in
                        measurements[candidate.id].map { Date().timeIntervalSince($0.at) > 900 } ?? true
                    }.prefix(4)
                    await measure(Array(toCheck), timeout: 3)
                    try valid(id)
                    let recentFailures = Set(toCheck.filter { measurements[$0.id]?.milliseconds == nil }.map(\.id))
                    candidates.removeAll { recentFailures.contains($0.id) }
                }
                switches.removeAll { Date().timeIntervalSince($0) > 1800 }
                let atLimit = failed != nil && switches.count >= 4
                if atLimit {
                    candidates = candidates.filter { candidate in
                        measurements[candidate.id].map { $0.milliseconds != nil && Date().timeIntervalSince($0.at) < 120 } ?? false
                    }
                }
                var active: Location?
                let from = failed
                for location in candidates {
                    try valid(id)
                    if !online || macOffline { break }
                    if origin == nil { origin = location }
                    let wasManual = manualLocation?.id == location.id
                    phase = failed == nil ? .starting : .switching
                    detail = from.map { "\($0.title) не ответил · пробуем \(location.title)" }
                    selected = location
                    do {
                        let time = try await start(location, id: id, retries: wasManual ? 3 : 2)
                        try valid(id)
                        record(location, time: time)
                        persistChoice()
                        if let from, from.id != location.id, !atLimit {
                            switches.append(Date())
                            defaults?.set(switches, forKey: "switches")
                        }
                        defaults?.set(location.id, forKey: "preferred-" + networkKey)
                        let limited = location.reserve && exit == nil
                        phase = limited ? .limited : .connected
                        detail = nil
                        connectedAt = Date()
                        active = location
                        if limited { log("Резервная локация ответила через Telegram") }
                        else if exit == nil { log("Трафик подтверждён. Сервис проверки внешнего адреса не ответил") }
                        else { log("Соединение подтверждено") }
                        break
                    } catch is CancellationError { throw CancellationError() }
                    catch let error as AmeliaError where [.proxyPermission, .proxyRecovery, .proxyBusy, .missingCore,
                                                          .proxyNotEffective, .proxyNeedsUser, .vpnPermission,
                                                          .vpnUnavailable].contains(error) { throw error }
                    catch {
                        try valid(id)
                        stopTransport(keepingProxy: mode == .proxy)
                        if recoveryNeeded { throw AmeliaError.proxyRecovery }
                        if !(await directInternet()) { macOffline = true; break }
                        record(location, time: nil)
                        failed = location
                        log("Локация не ответила на проверку")
                    }
                }
                try valid(id)
                if let active {
                    failed = active
                    shouldReload = true
                    origin = active
                    reconnectAfter = [120, 300, 600]
                    offlineAfter = [30, 60, 120]
                    try await watch(active, id: id)
                    try valid(id)
                    stopTransport(keepingProxy: mode == .proxy)
                    if recoveryNeeded { throw AmeliaError.proxyRecovery }
                    if macOffline { continue }
                    failed = active
                    if switchMode.allows(manual: manualLocation?.id == active.id,
                                         locked: stableManualUntil.map { $0 > Date() } == true && manualLocation?.id == active.id) {
                        quarantine[active.id] = Date().addingTimeInterval(1800)
                    }
                    if mode == .proxy, lastHintsAt.map({ Date().timeIntervalSince($0) >= 120 }) != false {
                        refreshHints()
                    }
                    log("Повторная проверка не подтвердила трафик")
                    continue
                }
                if macOffline { continue }
                if shouldReload, maySwitch, mode == .proxy {
                    shouldReload = false
                    let refreshed = try await resubscribe(id: id)
                    if refreshed { failed = nil; continue }
                }
                selected = origin.flatMap { target in locations.first { $0.id == target.id || $0.name == target.name } }
                    ?? manualLocation ?? selected
                phase = !maySwitch && manualLocation != nil ? .manualFailed : .failed
                if lease != nil {
                    stopTransport()
                    if recoveryNeeded { throw AmeliaError.proxyRecovery }
                    requested = false
                    proxyPermission.clear()
                    detail = "Исходные настройки прокси восстановлены. Выберите локацию и подключитесь снова."
                    return
                }
                detail = "Можно выбрать другую локацию или дождаться повторной проверки"
                let wait = atLimit ? 300 : reconnectAfter.isEmpty ? 900 : reconnectAfter.removeFirst()
                try await Task.sleep(for: .seconds(wait))
                failed = nil
            }
        } catch is CancellationError {
            return
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            stopTransport()
            requested = false
            proxyPermission.clear()
            reportConnectionFailure(error as? AmeliaError ?? .core)
        }
    }

    private func resubscribe(id: UUID) async throws -> Bool {
        guard !loading, let sub = subscription, let key = sub.key else { return false }
        loading = true
        defer { loading = false }
        let fresh = try? await AmeliaService.subscription(key: key, previous: sub, proxy: nil, recovery: true)
        try valid(id)
        guard let fresh, fresh.locations != sub.locations else { return false }
        do {
            try await Task.detached { try SecureSubscription.save(fresh) }.value
        } catch { return false }
        install(fresh)
        log("Загружен новый список локаций")
        return true
    }

    private func start(_ location: Location, id: UUID, retries: Int) async throws -> Int {
        if let stoppedCore {
            try await stoppedCore.waitForExit()
            try valid(id)
            self.stoppedCore = nil
        }
        var probe = try unusedLoopbackPort()
        switch mode {
        case .proxy:
            let port = try lease?.port ?? unusedLoopbackPort()
            while probe == port { probe = try unusedLoopbackPort() }
            let process = CoreProcess(port: port, probe: probe)
            core = process
            let config = try CoreConfiguration.make(location: location, port: port, probe: probe,
                profile: subscription?.routes, settings: routing, geo: LocalStorage.geoAvailable, vpn: false)
            try await process.start(config: config) { [weak self, weak process] in
                guard let self, let process, core === process, phase.active, requested else { return }
                connect(delay: .seconds(1))
            }
        case .vpn:
            await vpn.stopAndWait()
            try valid(id)
            vpnProbe = probe
            let config = try CoreConfiguration.make(location: location, port: nil, probe: probe,
                profile: subscription?.routes, settings: routing, geo: LocalStorage.geoAvailable, vpn: true)
            do { try await vpn.start(configuration: config) }
            catch is CancellationError { throw CancellationError() }
            catch { throw error as? AmeliaError ?? AmeliaError.vpnPermission }
        }
        try valid(id)
        phase = .checking
        detail = "Проверяем интернет через «\(location.title)»"
        try await Task.sleep(for: .seconds(3))
        _ = await AmeliaService.reachable(Contract.health, route: .proxy(probe), timeout: 2, anyResponse: false)
        let time = try await confirmTraffic(probe: probe, retries: retries, id: id)
        guard let time else { throw AmeliaError.verification }
        let route: HTTPRoute
        if mode == .proxy {
            guard let port = core?.port else { throw AmeliaError.core }
            if lease == nil {
                try valid(id)
                guard proxyPermission.consume() else { throw AmeliaError.proxyNeedsUser }
                lease = try ProxyLease(port: port)
            }
            try await waitForPublishedProxy(port: port, id: id)
            route = .proxy(port)
        } else {
            route = .direct
        }
        let verified = await AmeliaService.exit(route: route)
        try valid(id)
        let ameliaAccount = subscription?.key != nil
        let matchesProfile: Bool
        if mode == .vpn, let verified {
            let expected = await AmeliaService.exit(route: .proxy(probe))
            matchesProfile = expected.map { verified.sameExit(as: $0) } ?? false
        } else {
            matchesProfile = true
        }
        try valid(id)
        if let verified, matchesProfile, verified.matches(location, requireAmelia: ameliaAccount) {
            exit = verified
        } else if location.reserve {
            guard await AmeliaService.reachable([Contract.fallbackHealth], route: route, timeout: 6, anyResponse: true) != nil
            else { throw AmeliaError.verification }
        } else if verified == nil, mode == .proxy {
            // The profile already passed a forced tunnel probe. Confirm the effective system ingress as well.
            guard await AmeliaService.responseTime(route: route) != nil else { throw AmeliaError.verification }
        } else {
            throw AmeliaError.verification
        }
        try valid(id)
        macOffline = false
        return time
    }

    private func waitForPublishedProxy(port: Int, id: UUID) async throws {
        for _ in 0..<20 {
            try valid(id)
            if SystemProxy.isPublished(port: port) { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw AmeliaError.proxyNotEffective
    }

    private func confirmTraffic(probe: Int, retries: Int, id: UUID) async throws -> Int? {
        let started = ContinuousClock.now
        for attempt in 0..<retries {
            try valid(id)
            let timeout: Double = retries == 3 && attempt == 2 ? 10 : 6
            if let time = await AmeliaService.responseTime(route: .proxy(probe), timeout: timeout) { return time }
            if !online { return nil }
            if attempt == 0, !(await directInternet()) { return nil }
            let elapsed = started.duration(to: .now)
            if attempt + 1 < retries {
                let delay = retries == 3 && attempt == 1 ? max(.seconds(10), .seconds(30) - elapsed)
                    : .seconds(retries == 3 ? 10 : 1)
                try await Task.sleep(for: delay)
            }
        }
        return nil
    }

    private func watch(_ location: Location, id: UUID) async throws {
        while true {
            try await Task.sleep(for: .seconds(30))
            try valid(id)
            guard let probe = probePort, mode == .vpn ? vpn.connected : proxyActive else { return }
            if let lease, !SystemProxy.isPublished(port: lease.port) { throw AmeliaError.proxyNotEffective }
            let retries = manualLocation?.id == location.id ? 3 : 2
            let time = try await confirmTraffic(probe: probe, retries: retries, id: id)
            try valid(id)
            if let time { record(location, time: time) }
            else {
                macOffline = !(await directInternet())
                if !macOffline { record(location, time: nil) }
                return
            }
        }
    }

    private func directInternet() async -> Bool {
        guard online else { return false }
        // The VPN routes this process too. There the path monitor is the independent signal.
        if mode == .vpn && vpn.connected { return true }
        return await AmeliaService.reachable(Contract.directHealth, route: .direct, timeout: 4, anyResponse: true) != nil
    }

    private func record(_ location: Location, time: Int?) {
        measurements[location.id] = Measurement(at: Date(), milliseconds: time)
        lastCheck = Date()
    }

    func pingAll() {
        if pinging { pingTask?.cancel(); return }
        guard ready, !locations.isEmpty else { return }
        pinging = true
        pingTask = Task { [weak self] in
            guard let self else { return }
            defer { pinging = false }
            await measure(locations)
        }
    }

    private func measure(_ values: [Location], timeout: Double = 5) async {
        for start in stride(from: 0, to: values.count, by: 6) {
            if Task.isCancelled { return }
            let group = values[start..<min(start + 6, values.count)]
            await withTaskGroup(of: (Location, Int?).self) { tasks in
                for location in group {
                    tasks.addTask { [profile = subscription?.routes, settings = routing] in
                        let time = await Self.measureOne(location, profile: profile, settings: settings, timeout: timeout)
                        return (location, time)
                    }
                }
                for await (location, time) in tasks where !Task.isCancelled { record(location, time: time) }
            }
        }
    }

    private static func measureOne(_ location: Location, profile: RouteProfile?, settings: RoutingSettings,
                                   timeout: Double) async -> Int? {
        guard !Task.isCancelled, let port = try? unusedLoopbackPort(),
              let config = try? CoreConfiguration.make(location: location, port: nil, probe: port, profile: profile,
                settings: settings, geo: LocalStorage.geoAvailable, vpn: false) else { return nil }
        let process = CoreProcess(port: nil, probe: port)
        defer { process.stop() }
        guard (try? await process.start(config: config)) != nil else { return nil }
        return await AmeliaService.reachable(Contract.health, route: .proxy(port), timeout: timeout, anyResponse: false)
    }
}
