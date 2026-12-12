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
    @Published private(set) var automaticInstalls = false
    @Published private(set) var release: AppRelease?
    @Published private(set) var result: String?

    #if AMELIA_SPARKLE
    private var controller: SPUStandardUpdaterController?
    private var observations = Set<AnyCancellable>()
    #endif

    func start() {
        #if AMELIA_SPARKLE
        guard controller == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") is String else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        installsUpdates = true
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.canCheck = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.automaticChecks = $0 }.store(in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.automaticInstalls = $0 }.store(in: &observations)
        controller.startUpdater()
        #endif
    }

    func setAutomaticChecks(_ enabled: Bool) {
        #if AMELIA_SPARKLE
        controller?.updater.automaticallyChecksForUpdates = enabled
        #endif
    }

    func setAutomaticInstalls(_ enabled: Bool) {
        #if AMELIA_SPARKLE
        controller?.updater.automaticallyDownloadsUpdates = enabled
        #endif
    }

    func check() {
        guard canCheck else { return }
        #if AMELIA_SPARKLE
        if let controller {
            controller.checkForUpdates(nil)
            return
        }
        #endif
        canCheck = false
        release = nil
        result = "Проверяем обновления…"
        Task {
            defer { canCheck = true }
            do {
                let (data, response) = try await AmeliaService.request(AppRelease.index, route: .system, timeout: 12, maxBytes: 524_288)
                guard response.statusCode == 200 else { throw AmeliaError.request }
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? Contract.version
                release = try AppRelease.latest(in: data, current: version, vpn: VPNController.included)
                result = release.map { "Доступна Amelia.Net \($0.version)." } ?? "У вас последняя версия."
            } catch {
                result = "Не удалось проверить обновления. Попробуйте позже."
            }
        }
    }
}
