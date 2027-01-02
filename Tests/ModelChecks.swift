import Foundation

// No boot(), Keychain, network or system preferences. Exercise the app's real
// admission, confirmation, queue, pause and cleanup logic with a controlled worker.
@main
@MainActor
struct ModelChecks {
    static func main() async throws {
        try ManualProfileChecks.run()
        try await ManualProfileChecks.startChecks()
        let model = AmeliaModel(preview: true)
        let raw = (1...3).map { "socks://127.0.0.1:3100\($0)#Twin" }.joined(separator: "\n")
        model.subscription = try Subscription.parse(data: Data(raw.utf8), key: nil)
        let rows = model.locations
        let ids = rows.map(\.id)
        model.ready = true
        model.selected = rows[1]
        model.manualLocation = rows[1]
        model.requested = true
        model.phase = .connected
        model.speedLink = SpeedLink(interface: "fixture", metered: true, fingerprint: "A")
        let session = model.requestID
        var calls = [String]()
        var inFlight = 0
        model.sampleFixture = { location, mode in
            precondition(inFlight == 0 && mode == .quick)
            inFlight += 1
            defer { inFlight -= 1 }
            calls.append(location.id)
            if calls.count == 2 { return nil }
            if calls.count == 3 { try? await Task.sleep(for: .seconds(10)) }
            return SpeedValue(mbps: 20, time: Date())
        }
        model.prepareSpeed(.compare, candidates: rows)
        let stale = model.speedPlan!
        for network in ["B", "A"] {
            model.speedLink = SpeedLink(interface: "fixture", metered: true, fingerprint: network)
            model.resetSpeed(clear: true)
        }
        model.startSpeed(stale)
        precondition(!model.speedBusy)
        model.speedPlan = nil
        model.prepareSpeed(.compare, candidates: rows)
        var plan = model.speedPlan!
        plan.mode = .quick
        model.pinging = true
        model.startSpeed(plan)
        precondition(!model.speedBusy)
        model.pinging = false
        model.startSpeed(plan)
        model.startSpeed(plan)
        precondition(model.speedBusy)
        for _ in 0..<200 where calls.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(calls == ids)
        model.stopSpeed()
        model.prepareSpeed(.compare, candidates: rows)
        precondition(model.speedPlan == nil)
        await model.speedTask?.value
        precondition(model.speedRound?.remaining == [ids[2]] && !model.speedBusy)
        model.prepareSpeed(.resume, candidates: [rows[2]])
        let resume = model.speedPlan!
        precondition(resume.total == 2)
        model.startSpeed(resume)
        await model.speedTask?.value
        precondition(model.speedRound?.retry == [ids[1]])
        model.prepareSpeed(.retry, candidates: [rows[1]])
        let retry = model.speedPlan!
        model.startSpeed(retry)
        await model.speedTask?.value
        precondition(calls == ids + [ids[2], ids[1]] && model.speedCache.isEmpty)
        precondition(model.speedRound?.targets == [ids[1]])
        precondition(model.selected == rows[1] && model.manualLocation == rows[1])
        precondition(model.requestID == session && model.phase == .connected && model.requested)
        precondition(model.locations == rows && inFlight == 0)
        model.prepareSpeed(.single, candidates: [rows[0]])
        let changed = model.speedPlan!
        model.subscription = try Subscription.parse(data: Data((raw + "\nsocks://127.0.0.1:31555#New").utf8), key: nil)
        model.resetSpeed(clear: true)
        model.startSpeed(changed)
        precondition(model.speedRound == nil && !model.speedBusy)
        print("PASS model queue, admission, resume, retry, cancellation and invalidation")
    }
}
