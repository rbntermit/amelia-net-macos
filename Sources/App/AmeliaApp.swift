import AppKit
import Darwin
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AmeliaModel()
    private var workspaceObservers = [NSObjectProtocol]()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.didWake() }
            }
        ]
        Task {
            await model.boot()
            if model.ready { model.updater.start() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "amelia" { model.acceptLink(url.absoluteString) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidHide(_ notification: Notification) {
        model.stopSpeed()
        model.speedPlan = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        model.shutdown()
    }
}

@MainActor
struct AmeliaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Amelia.Net", id: "home") {
            MainWindow(model: delegate.model)
                .environmentObject(delegate.model)
        }
        .defaultSize(width: 1080, height: 695)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .commands { AmeliaCommands(model: delegate.model) }
        MenuBarExtra {
            MenuActions(model: delegate.model)
        } label: {
            MenuIcon(model: delegate.model)
        }
    }
}

private struct AmeliaCommands: Commands {
    @ObservedObject var model: AmeliaModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Импорт подписки…") { show(.home); model.showImport = true }
                .keyboardShortcut("o").disabled(!model.ready)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Настройки…") { show(.settings) }.keyboardShortcut(",")
        }
        CommandGroup(after: .appInfo) {
            CheckAppUpdatesCommand(updater: model.updater) { show(.settings) }
        }
        CommandMenu("Amelia.Net") {
            Button(model.requested ? "Отключить" : "Подключить", action: model.toggle)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.requested && (model.locations.isEmpty || !model.ready || model.recoveryNeeded))
            Button("Подключить лучший") { model.connect(best: true) }
                .keyboardShortcut("b").disabled(model.locations.isEmpty || !model.ready || model.recoveryNeeded)
            Divider()
            Button("Подключение") { show(.home) }.keyboardShortcut("1")
            Button("Локации") { show(.locations) }.keyboardShortcut("l")
            Button("Скорость выбранной локации…") {
                if let location = model.selected {
                    show(.locations)
                    model.prepareSpeed(.single, candidates: [location])
                }
            }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.selected == nil || model.speedBusy)
            Button("Журнал") { show(.journal) }.keyboardShortcut("j")
            Button("Диагностика") { show(.diagnostics) }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Обновить подписку") { Task { await model.refresh() } }.keyboardShortcut("r")
                .disabled(model.loading || model.subscription?.key == nil)
        }
    }

    private func show(_ screen: Screen) {
        model.screen = screen
        openWindow(id: "home")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

private struct CheckAppUpdatesCommand: View {
    @ObservedObject var updater: AppUpdater
    let showSettings: () -> Void

    var body: some View {
        Button("Проверить обновления…") {
            showSettings()
            updater.check()
        }
        .disabled(!updater.canCheck)
    }
}

private struct MenuIcon: View {
    @ObservedObject var model: AmeliaModel
    var body: some View {
        Label("Amelia.Net · \(model.phase.title)",
              systemImage: model.phase == .connected ? "shield.checkered" : model.macOffline ? "wifi.slash" : "power.circle")
            .labelStyle(.iconOnly)
    }
}

private struct MenuActions: View {
    @ObservedObject var model: AmeliaModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.phase.title)
        Text(model.mode.rawValue)
        if let location = model.selected { Text("\(location.flag) \(location.title)") }
        if model.needsManualChoice && !model.pickedManually {
            Button("Выбрать локацию вручную…") { show(.locations) }
        }
        Divider()
        Button(model.requested ? "Отключить" : "Подключить", action: model.toggle)
            .disabled(!model.requested && (model.locations.isEmpty || !model.ready || model.recoveryNeeded))
        Button("Подключить лучший") { model.connect(best: true) }
            .disabled(model.locations.isEmpty || !model.ready || model.recoveryNeeded)
        if model.speedBusy { Button("Остановить замер", action: model.stopSpeed).disabled(model.speedStopping) }
        Button("Локации") { show(.locations) }
        Button("Диагностика") { show(.diagnostics) }
        Button("Настройки") { show(.settings) }
        Button("Открыть Amelia.Net") { show(.home) }
        Divider()
        Button("Завершить Amelia.Net") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }

    private func show(_ screen: Screen) {
        model.screen = screen
        openWindow(id: "home")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

#if !AMELIA_MODEL_CHECKS
@main
@MainActor
struct Launcher {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = CommandLine.arguments
        if arguments.count == 3 && arguments[1] == "--capture-fixtures" {
            ScreenshotCapture.run(destination: URL(fileURLWithPath: arguments[2], isDirectory: true))
        } else {
            AmeliaApp.main()
        }
    }
}
#endif
