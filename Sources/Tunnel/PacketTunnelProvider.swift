import Darwin
import Foundation
import NetworkExtension

// Xray's Darwin TUN reads a four-byte network-order family prefix.
// The descriptor passed to the core belongs to our datagram socketpair.
// PacketFlow stays the sole interface to Apple's tunnel.
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ameliajustamelia.macos.packetflow")
    private var socket: Int32 = -1
    private var source: DispatchSourceRead?
    private var session = UUID()
    private var running = false

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        guard let config = options?["configuration"] as? Data, config.count < 1024 * 1024,
              ProfileRole.allowsTunnel(config: config, role: options?["profileRole"] as? String,
                                       manual: (options?["manual"] as? NSNumber)?.boolValue == true),
              let resources = Bundle.main.resourceURL else { completionHandler(failure(1)); return }
        queue.async {
            guard !self.running else { completionHandler(self.failure(1)); return }
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0 else {
                completionHandler(self.failure(2))
                return
            }
            defer { Darwin.close(pair[1]) }
            let fd = pair[0]
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                Darwin.close(fd)
                completionHandler(self.failure(2))
                return
            }
            var capacity: Int32 = 256 * 1024
            for endpoint in pair {
                _ = setsockopt(endpoint, SOL_SOCKET, SO_SNDBUF, &capacity, socklen_t(MemoryLayout<Int32>.size))
                _ = setsockopt(endpoint, SOL_SOCKET, SO_RCVBUF, &capacity, socklen_t(MemoryLayout<Int32>.size))
            }
            let assets = resources.appendingPathComponent("geo").path
            let count = config.count
            var bytes = config
            let status = assets.withCString { path in
                bytes.withUnsafeMutableBytes { raw in
                    AmeliaStart(raw.bindMemory(to: CChar.self).baseAddress, Int32(count), pair[1], UnsafeMutablePointer(mutating: path))
                }
            }
            guard status == 0 else {
                Darwin.close(fd)
                completionHandler(self.failure(3))
                return
            }
            self.socket = fd
            self.running = true
            let id = UUID()
            self.session = id
            self.setTunnelNetworkSettings(self.settings()) { error in
                self.queue.async {
                    guard self.running, self.session == id else { completionHandler(self.failure(4)); return }
                    if let error {
                        self.close()
                        completionHandler(error)
                        return
                    }
                    self.startReading(fd, id: id)
                    self.writeToCore(id: id)
                    completionHandler(nil)
                }
            }
        }
    }

    private func settings() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "198.18.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.2"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd12:ae1a:2::2"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        let dns = NEDNSSettings(servers: ["198.18.0.1"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = 1400
        return settings
    }

    private func startReading(_ fd: Int32, id: UUID) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, running, session == id else { return }
            var packets = [Data]()
            var families = [NSNumber]()
            var buffer = [UInt8](repeating: 0, count: 65536)
            for _ in 0..<64 {
                let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                guard count > 4 else { break }
                let family = Int32(buffer[3])
                guard family == AF_INET || family == AF_INET6 else { continue }
                packets.append(Data(buffer[4..<count]))
                families.append(NSNumber(value: family))
            }
            if !packets.isEmpty { _ = packetFlow.writePackets(packets, withProtocols: families) }
        }
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    private func writeToCore(id: UUID) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self else { return }
            queue.async {
                guard self.running, self.session == id, self.socket >= 0 else { return }
                for (packet, protocolNumber) in zip(packets, families) {
                    let family = protocolNumber.uint32Value
                    guard family == AF_INET || family == AF_INET6 else { continue }
                    var prefix = family.bigEndian
                    var frame = withUnsafeBytes(of: &prefix) { Data($0) }
                    frame.append(packet)
                    _ = frame.withUnsafeBytes { send(self.socket, $0.baseAddress, $0.count, 0) }
                }
                self.writeToCore(id: id)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.close()
            completionHandler()
        }
    }

    private func close() {
        guard running else { return }
        running = false
        _ = shutdown(socket, SHUT_RDWR)
        if let source { source.cancel() }
        else if socket >= 0 { Darwin.close(socket) }
        source = nil
        socket = -1
        AmeliaStop()
    }

    private func failure(_ code: Int) -> NSError { NSError(domain: "Amelia.PacketTunnel", code: code) }
}
