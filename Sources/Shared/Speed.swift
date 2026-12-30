import Darwin
import Foundation

enum SpeedMode: String, CaseIterable {
    case quick = "Быстро", normal = "Обычно"
    var megabytes: Int { self == .quick ? 2 : 10 }
}

struct SpeedValue: Codable, Equatable {
    let mbps: Double
    let time: Date
    func fresh(at now: Date) -> Bool {
        mbps.isFinite && mbps > 0 && (0..<86400).contains(now.timeIntervalSince(time))
    }
    var text: String { String(format: "%.1f Мбит/с", mbps) }
}

struct SpeedRound {
    enum Outcome {
        case failed
        case value(SpeedValue)
    }

    let targets: [String]
    let mode: SpeedMode
    var outcomes = [String: Outcome]()
    var stopped = false

    var remaining: [String] { targets.filter { outcomes[$0] == nil } }
    var retry: [String] {
        guard remaining.isEmpty else { return [] }
        return targets.filter { if case .failed? = outcomes[$0] { return true }; return false }
    }

    struct Ranked: Identifiable {
        let id: String
        let value: SpeedValue
    }

    func ranked(at now: Date) -> [Ranked] {
        targets.compactMap { id -> Ranked? in
            guard case .value(let value)? = outcomes[id], value.fresh(at: now) else { return nil }
            return Ranked(id: id, value: value)
        }.sorted { $0.value.mbps > $1.value.mbps }
    }
}

struct SpeedPlan: Identifiable {
    enum Action { case compare, single, resume, retry }
    let id = UUID()
    let revision: UUID
    let action: Action
    let candidates: [Location]
    var mode: SpeedMode
    var selected: Set<String>
    let excluded: Set<String>
    var targets: [String] { candidates.filter { !excluded.contains($0.id) && selected.contains($0.id) }.map(\.id) }
    var total: Int { targets.count * mode.megabytes }

    init(_ action: Action, locations: [Location], revision: UUID, mode: SpeedMode = .normal) {
        self.action = action
        self.revision = revision
        self.mode = mode
        var seen = Set<String>()
        candidates = locations.filter { seen.insert($0.id).inserted }
        let skipped = candidates.filter { item in
            item.reserve || (try? ProfileConfig(data: item.outbound))?.speedOutbound == nil
        }
        let exclusions = Set(skipped.map(\.id))
        excluded = exclusions
        selected = Set(candidates.map(\.id)).subtracting(exclusions)
    }

    func valid(current: UUID, busy: Bool, online: Bool) -> Bool {
        revision == current && !busy && online && !targets.isEmpty && targets.count == selected.count
    }
}

// One process owns both the isolated Xray listener and its authenticated HTTPS client.
// stdin stays open for the entire sample. EOF cancels the HTTP context even if the app dies.
@MainActor
final class SpeedWorker {
    private let process = Process()
    private let input = Pipe()

    func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func sample(_ location: Location, mode: SpeedMode, interface: String) async -> SpeedValue? {
        guard !location.reserve, !interface.isEmpty, !Task.isCancelled,
              let binary = Bundle.main.url(forAuxiliaryExecutable: "amelia-core"),
              let profile = try? ProfileConfig(data: location.outbound), let outbound = profile.speedOutbound else { return nil }
        let output = Pipe()
        process.executableURL = binary
        process.arguments = ["speed"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = [:]
        let payload: [String: Any] = ["Outbound": outbound, "Interface": interface, "Limit": mode.megabytes * 1_000_000]
        guard var message = try? JSONSerialization.data(withJSONObject: payload), message.count < 1_048_576 else { return nil }
        message.append(10)
        do { try process.run() } catch { return nil }
        let writer = input.fileHandleForWriting
        let config = message
        let send = Task.detached { try writer.write(contentsOf: config) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(27))
        while process.isRunning && !Task.isCancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if process.isRunning {
            stop()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        _ = await send.result
        try? writer.close()
        guard !Task.isCancelled, process.terminationStatus == 0,
              let data = try? output.fileHandleForReading.readToEnd(),
              let text = String(data: data, encoding: .utf8),
              let rate = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              rate.isFinite, rate > 0 else { return nil }
        return SpeedValue(mbps: rate, time: Date())
    }
}
