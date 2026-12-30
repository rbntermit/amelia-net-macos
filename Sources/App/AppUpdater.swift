import Combine
import Foundation
#if AMELIA_SPARKLE
import Sparkle
#endif

@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheck = true
    @Published private(set) var installsUpdates = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var result: String?

    #if AMELIA_SPARKLE
    private var controller: SPUStandardUpdaterController?
    private var observations = Set<AnyCancellable>()
    #endif

    func start() {
        #if AMELIA_SPARKLE
        guard controller == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String == AppRelease.index(vpn: VPNController.included).absoluteString,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") is String else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        installsUpdates = true
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.canCheck = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.automaticChecks = $0 }.store(in: &observations)
        updater.automaticallyDownloadsUpdates = false
        controller.startUpdater()
        #endif
    }

    func setAutomaticChecks(_ enabled: Bool) {
        #if AMELIA_SPARKLE
        controller?.updater.automaticallyChecksForUpdates = enabled
        #endif
    }

    func check() {
        guard canCheck else { return }
        canCheck = false
        result = "Проверяем канал Amelia…"
        Task {
            defer { canCheck = true }
            do {
                let vpn = VPNController.included
                let url = AppRelease.index(vpn: vpn)
                let (data, response) = try await AmeliaService.request(url, route: .system, timeout: 12, maxBytes: 524288)
                guard response.statusCode == 200, response.url == url else { throw AmeliaError.request }
                try AppRelease.validate(data, vpn: vpn)
                #if AMELIA_SPARKLE
                if let controller {
                    result = nil
                    controller.checkForUpdates(nil)
                    return
                }
                #endif
                result = "Лента доступна. Проверка подписи и установка доступны в подписанной сборке."
            } catch {
                result = "Канал обновлений Amelia для macOS пока недоступен. Повторите позже."
            }
        }
    }
}
