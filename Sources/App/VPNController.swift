import Foundation
import NetworkExtension
import SystemExtensions

enum ConnectionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case proxy = "Системный прокси", vpn = "Системный VPN"
    var id: String { rawValue }
}

@MainActor
final class VPNController: NSObject, OSSystemExtensionRequestDelegate {
    static let providerID = "com.ameliajustamelia.macos.tunnel"
    static var included: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/\(providerID).systemextension").path)
    }

    private var manager: NETunnelProviderManager?
    private var activation: CheckedContinuation<Void, Error>?
    private var activationRequest: OSSystemExtensionRequest?
    var connected: Bool { manager?.connection.status == .connected }
    var onApproval: (() -> Void)?

    func start(configuration: Data, role: ProfileRole, manual: Bool) async throws {
        guard ProfileRole.allowsTunnel(config: configuration, role: role.rawValue, manual: manual)
        else { throw AmeliaError.noAutomaticLocation }
        guard Self.included else { throw AmeliaError.vpnUnavailable }
        if manager == nil { try await activate() }
        try Task.checkCancellation()
        let all = try await NETunnelProviderManager.loadAllFromPreferences()
        let saved = all.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerID }
        let manager = saved ?? NETunnelProviderManager()
        if saved == nil || !manager.isEnabled {
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.providerID
            proto.serverAddress = "Amelia.Net"
            manager.protocolConfiguration = proto
            manager.localizedDescription = "Amelia.Net"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        }
        try Task.checkCancellation()
        self.manager = manager
        try manager.connection.startVPNTunnel(options: [
            "configuration": configuration as NSData, "profileRole": role.rawValue as NSString,
            "manual": NSNumber(value: manual)
        ])
        for attempt in 0..<120 {
            try Task.checkCancellation()
            if connected { return }
            if attempt > 8, [.invalid, .disconnected].contains(manager.connection.status) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw AmeliaError.vpnPermission
    }

    func stop() {
        let pending = activation
        activation = nil
        activationRequest = nil
        pending?.resume(throwing: CancellationError())
        manager?.connection.stopVPNTunnel()
    }

    func stopAndWait() async {
        stop()
        for _ in 0..<40 {
            guard let status = manager?.connection.status, status != .disconnected, status != .invalid else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
    }

    func restoreOnLaunch() async {
        guard Self.included, let all = try? await NETunnelProviderManager.loadAllFromPreferences() else { return }
        manager = all.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerID }
        await stopAndWait()
    }

    private func activate() async throws {
        guard activation == nil else { throw AmeliaError.vpnPermission }
        try await withCheckedThrowingContinuation { continuation in
            activation = continuation
            let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.providerID, queue: .main)
            activationRequest = request
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in if activationRequest === request { onApproval?() } }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest,
                             actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        let ready = result == .completed
        Task { @MainActor in
            guard activationRequest === request else { return }
            let pending = activation
            activation = nil
            activationRequest = nil
            if ready { pending?.resume() }
            else { pending?.resume(throwing: AmeliaError.vpnPermission) }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        Task { @MainActor in
            guard activationRequest === request else { return }
            let pending = activation
            activation = nil
            activationRequest = nil
            pending?.resume(throwing: AmeliaError.vpnPermission)
        }
    }
}
