import Darwin
import Foundation

func unusedLoopbackPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw AmeliaError.core }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let result = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            guard bind(fd, sa, length) == 0 else { return -1 as Int32 }
            return getsockname(fd, sa, &length)
        }
    }
    guard result == 0 else { throw AmeliaError.core }
    return Int(UInt16(bigEndian: address.sin_port))
}

@MainActor
final class CoreProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private(set) var port: Int?
    let probePort: Int
    var running: Bool { process.isRunning }

    init(port: Int?, probe: Int) {
        self.port = port
        probePort = probe
    }

    func start(config: Data, onExit: (@MainActor () -> Void)? = nil) async throws {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "amelia-core") else {
            throw AmeliaError.missingCore
        }
        process.executableURL = executable
        process.arguments = ["session"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if let assets = LocalStorage.assets {
            var environment = ProcessInfo.processInfo.environment
            environment["XRAY_LOCATION_ASSET"] = assets.path
            environment.removeValue(forKey: "XRAY_TUN_FD")
            process.environment = environment
        }
        process.terminationHandler = { _ in
            guard let onExit else { return }
            Task { @MainActor in onExit() }
        }
        let stream = AsyncStream<Bool> { continuation in
            output.fileHandleForReading.readabilityHandler = { handle in
                // The core writes one byte only, and writes it after the listeners are bound.
                continuation.yield(handle.availableData == Data([1]))
                continuation.finish()
            }
            continuation.onTermination = { [output = self.output] _ in output.fileHandleForReading.readabilityHandler = nil }
        }
        do {
            try process.run()
            var bytes = config
            bytes.append(0x0A)
            let writer = input.fileHandleForWriting
            try await Task.detached { try writer.write(contentsOf: bytes) }.value
            let ready = await withTaskGroup(of: Bool.self) { group in
                group.addTask { for await result in stream { return result }; return false }
                group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            try Task.checkCancellation()
            guard ready, process.isRunning else { throw AmeliaError.core }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func waitForExit() async throws {
        for _ in 0..<40 {
            if !process.isRunning { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        if process.isRunning { throw AmeliaError.core }
    }
}
