import AppKit
import Darwin
import SwiftUI

@MainActor
enum ScreenshotCapture {
    static func run(destination: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                let fixture = model()
                let screens: [(String, Screen, Phase)] = [
                    ("01-disconnected", .home, .off), ("02-connected-fixture", .home, .connected),
                    ("03-locations", .locations, .off), ("04-settings", .settings, .off),
                    ("05-speed-fixture", .locations, .off), ("06-compact-fixture", .locations, .off),
                    ("07-diagnostics", .diagnostics, .off)
                ]
                for (file, screen, phase) in screens {
                    fixture.screen = screen
                    fixture.phase = phase
                    fixture.requested = phase == .connected
                    fixture.connectedAt = phase == .connected ? Date().addingTimeInterval(-12) : nil
                    if file == "05-speed-fixture" {
                        var round = SpeedRound(targets: ["fi3", "se1", "kz2"], mode: .quick)
                        round.outcomes["fi3"] = .value(SpeedValue(mbps: 18.5, time: Date()))
                        round.outcomes["se1"] = .value(SpeedValue(mbps: 20, time: Date()))
                        round.outcomes["kz2"] = .failed
                        fixture.speedRound = round
                    }
                    try await capture(fixture, url: destination.appendingPathComponent(file + ".png"),
                                      compact: file == "06-compact-fixture")
                }
                Darwin.exit(0)
            } catch {
                FileHandle.standardError.write(Data("SwiftUI screenshot capture failed\n".utf8))
                Darwin.exit(1)
            }
        }
        app.run()
    }

    private static func capture(_ model: AmeliaModel, url: URL, compact: Bool) async throws {
        let size = compact ? NSSize(width: 650, height: 610) : NSSize(width: 1080, height: 695)
        let root = MainWindow(model: model).frame(width: size.width, height: size.height)
        let controller = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: compact ? .aqua : .darkAqua)
        window.setContentSize(size)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        let view = controller.view
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw AmeliaError.request }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), png.count > 30_000 else { throw AmeliaError.request }
        try png.write(to: url)
    }

    private static func model() -> AmeliaModel {
        let model = AmeliaModel(preview: true)
        let values: [(String, String, ProfileKind, Int)] = [
            ("Финляндия 3 🇫🇮", "fi3", .hysteria, 139), ("Швеция 1 🇸🇪", "se1", .reality, 50),
            ("Казахстан 2 🇰🇿", "kz2", .hysteria, 169), ("Нидерланды 1 🇳🇱", "nl1", .reality, 50),
            ("Швеция 2 🇸🇪", "se2", .reality, 138), ("Финляндия 1 🇫🇮", "fi1", .hysteria, 39),
            ("Нидерланды 3 🇳🇱", "nl3", .reality, 146), ("Казахстан 1 🇰🇿", "kz1", .hysteria, 138),
            ("Запасной 🇸🇪", "spare", .reality, 82)
        ]
        let locations = values.map {
            Location(id: $0.1, name: $0.0, host: "example.invalid", port: 443, kind: $0.2, outbound: Data())
        }
        let now = Date()
        model.subscription = Subscription(key: nil, title: "Amelia.Net", expires: now.addingTimeInterval(143 * 86400 - 10),
            fetched: now, interval: 43200, mirror: nil, locations: locations, routes: nil)
        model.selected = locations[2]
        model.ready = true
        model.lastCheck = now.addingTimeInterval(-120)
        model.measurements = Dictionary(uniqueKeysWithValues: values.map { ($0.1, Measurement(at: now, milliseconds: $0.3)) })
        model.exit = ExitAnswer(ok: true, ours: true, via: "kz2", cc: "KZ", ip: "192.0.2.10")
        return model
    }
}
