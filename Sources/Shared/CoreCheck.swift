import Foundation
import Darwin

enum CoreCheck {
    // Configurations and site names travel over stdin only. No shell, temp file, or diagnostic log.
    static func run(_ config: Data, assets: URL?, site: String? = nil, vpn: Bool = false) async throws -> String {
        try await Task.detached(priority: .utility) {
            guard let binary = Bundle.main.url(forAuxiliaryExecutable: "amelia-core"),
                  var object = try JSONSerialization.jsonObject(with: config) as? [String: Any] else {
                throw AmeliaError.missingCore
            }
            if let site {
                object["site"] = site
                object["ingress"] = vpn ? "packet" : "web"
            }
            let bytes = try JSONSerialization.data(withJSONObject: object) + Data([10])
            guard bytes.count < 1_048_576 else { throw AmeliaError.invalidProfiles }
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = binary
            process.arguments = [site == nil ? "check" : "route"]
            process.environment = assets.map { ["XRAY_LOCATION_ASSET": $0.path] } ?? [:]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timer = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
            defer {
                timer.cancel()
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
            try input.fileHandleForWriting.write(contentsOf: bytes)
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AmeliaError.core }
            return String(data: try output.fileHandleForReading.readToEnd() ?? Data(), encoding: .utf8) ?? ""
        }.value
    }

    static func validate(_ location: Location, routes: RouteProfile?, settings: RoutingSettings,
                         assets: URL? = LocalStorage.assets) async throws {
        let config = try CoreConfiguration.make(location: location, port: nil, probe: unusedLoopbackPort(),
            profile: routes, settings: settings, geo: assets != nil, vpn: false)
        _ = try await run(config, assets: assets)
    }
}
