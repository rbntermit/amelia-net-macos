import CryptoKit
import Foundation
import Network
import SystemConfiguration

struct SpeedLink: Equatable {
    let interface: String
    let metered: Bool
    let fingerprint: String

    static func current(_ path: NWPath) -> SpeedLink? {
        guard path.status == .satisfied, !path.usesInterfaceType(.other) else { return nil }
        let physical = path.availableInterfaces.filter {
            [.wifi, .wiredEthernet, .cellular].contains($0.type) && path.usesInterfaceType($0.type)
        }
        var signatures = [String]()
        var names = Set<String>()
        for family in ["IPv4", "IPv6"] {
            guard let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(family)" as CFString) as? [String: Any],
                  let name = state["PrimaryInterface"] as? String else { continue }
            guard physical.contains(where: { $0.name == name }) else { return nil }
            names.insert(name)
            let local = SCDynamicStoreCopyValue(nil, "State:/Network/Interface/\(name)/\(family)" as CFString) as? [String: Any]
            let details = [state["PrimaryService"], state["Router"], local?["NetworkSignature"], local?["Addresses"]]
            signatures.append(details.map { String(describing: $0) }.joined(separator: "|"))
        }
        guard names.count == 1, let name = names.first else { return nil }
        return SpeedLink(interface: name, metered: path.isExpensive || path.isConstrained,
                         fingerprint: digest(signatures.joined(separator: "|")))
    }

    static func digest(_ input: String) -> String {
        Data(SHA256.hash(data: Data(input.utf8))).base64EncodedString()
    }
}

extension AmeliaModel {
    var speedBlocked: String? {
        if speedBusy { return "Дождитесь завершения замера." }
        if pinging || checkingSites || phase.progressing || measuring || updatingGeo { return "Дождитесь завершения проверки." }
        if macOffline { return "На Mac нет интернета." }
        if (mode == .vpn && requested) || speedLink == nil {
            return "Для замера нужен отдельный сетевой маршрут. Проверьте сеть и активные VPN."
        }
        return nil
    }

    func displayName(_ location: Location) -> String {
        let matches = locations.filter { $0.title == location.title }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == location.id }) else { return location.title }
        return "\(location.title) · №\(index + 1)"
    }

    private var speedCacheKey: String? {
        guard let link = speedLink, let subscription else { return nil }
        let profiles = subscription.locations.map { $0.id + ":" + SpeedLink.digest($0.outbound.base64EncodedString()) }
        return SpeedLink.digest(link.fingerprint + "|" + (subscription.key ?? "") + "|" + profiles.joined(separator: "|"))
    }

    func discardExpiredSpeeds() {
        let now = Date()
        let fresh = speedCache.filter { $0.value.fresh(at: now) }
        guard fresh.count != speedCache.count else { return }
        speedCache = fresh
        defaults?.set(try? JSONEncoder().encode(fresh), forKey: "speedCache")
    }

    func resetSpeed(clear: Bool) {
        let hadWork = speedPlan != nil || speedRound != nil || singleSpeed != nil || speedBusy
        speedRevision = UUID()
        stopSpeed()
        speedRound = nil
        singleSpeed = nil
        speedCache = [:]
        if clear {
            defaults?.removeObject(forKey: "speedCache")
            defaults?.removeObject(forKey: "speedScope")
        } else if let scope = speedCacheKey, defaults?.string(forKey: "speedScope") == scope,
                  let data = defaults?.data(forKey: "speedCache"),
                  let saved = try? JSONDecoder().decode([String: SpeedValue].self, from: data) {
            speedCache = saved
            discardExpiredSpeeds()
        } else if speedLink != nil {
            defaults?.removeObject(forKey: "speedCache")
            defaults?.removeObject(forKey: "speedScope")
        }
        if hadWork { notice = "Сеть или подписка изменилась. Начните новый замер." }
    }

    func prepareSpeed(_ action: SpeedPlan.Action, candidates: [Location]) {
        guard !speedBusy, speedPlan == nil else { return }
        speedPlan = SpeedPlan(action, locations: candidates, revision: speedRevision,
                              mode: action == .resume || action == .retry ? speedRound?.mode ?? .normal : .normal)
    }

    func stopSpeed() {
        guard speedBusy else { return }
        speedStopping = true
        speedTask?.cancel()
        speedWorker?.stop()
    }

    func startSpeed(_ plan: SpeedPlan) {
        guard speedPlan?.id == plan.id, let link = speedLink, speedBlocked == nil,
              plan.valid(current: speedRevision, busy: speedBusy, online: !macOffline),
              plan.candidates.allSatisfy({ locations.contains($0) }) else { return }
        let ids = plan.targets
        if plan.action == .resume {
            guard let previous = speedRound, previous.stopped, previous.remaining == ids,
                  previous.mode == plan.mode else { return }
            speedRound?.stopped = false
        } else if plan.action == .single {
            singleSpeed = SpeedRound(targets: ids, mode: plan.mode)
        } else {
            speedRound = SpeedRound(targets: ids, mode: plan.mode)
        }
        speedPlan = nil
        speedBusy = true
        speedSingle = plan.action == .single
        speedTask = Task {
            defer {
                speedWorker = nil
                speedTask = nil
                speedStopping = false
                speedBusy = false
            }
            for id in ids {
                guard !Task.isCancelled, speedRevision == plan.revision,
                      let location = locations.first(where: { $0.id == id }) else { break }
                #if AMELIA_MODEL_CHECKS
                let value = await sampleFixture?(location, plan.mode)
                #else
                let worker = SpeedWorker()
                speedWorker = worker
                let value = await worker.sample(location, mode: plan.mode, interface: link.interface)
                #endif
                guard !Task.isCancelled, speedRevision == plan.revision else { break }
                let result = value.map(SpeedRound.Outcome.value) ?? .failed
                if speedSingle { singleSpeed?.outcomes[id] = result }
                else { speedRound?.outcomes[id] = result }
                if let value, plan.mode == .normal, let scope = speedCacheKey {
                    speedCache[id] = value
                    speedCache = speedCache.filter { $0.value.fresh(at: Date()) }
                    defaults?.set(try? JSONEncoder().encode(speedCache), forKey: "speedCache")
                    defaults?.set(scope, forKey: "speedScope")
                }
            }
            if Task.isCancelled && plan.revision == speedRevision {
                if speedSingle { singleSpeed?.stopped = true }
                else { speedRound?.stopped = true }
            }
        }
    }
}
