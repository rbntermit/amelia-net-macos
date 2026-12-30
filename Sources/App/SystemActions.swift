import AppKit
import Foundation
import ServiceManagement
import UserNotifications

extension AmeliaModel {
    func readLoginStatus() {
        loginEnabled = SMAppService.mainApp.status == .enabled
    }

    func login(_ enable: Bool) async {
        do {
            if enable { try SMAppService.mainApp.register() }
            else { try await SMAppService.mainApp.unregister() }
        } catch { notice = "Проверьте разрешение в «Основные → Объекты входа»." }
        readLoginStatus()
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func setNotifications(_ enabled: Bool) async {
        let center = UNUserNotificationCenter.current()
        if enabled {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                notice = "Разрешите уведомления Amelia.Net в настройках macOS."
                return
            }
        }
        notifications = enabled
        defaults?.set(enabled, forKey: "notifications")
        if enabled { scheduleReminders() } else { clearReminders() }
    }

    func clearReminders() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func scheduleReminders() {
        guard notifications else { return }
        let center = UNUserNotificationCenter.current()
        let stages = [3, 1, 0]
        center.removePendingNotificationRequests(withIdentifiers: stages.map { "expiry-\($0)" })
        guard let end = subscription?.expires else { return }
        for days in stages {
            guard let date = Calendar.current.date(byAdding: .day, value: -days, to: end),
                  date > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Amelia.Net"
            content.body = days == 3 ? "Подписка закончится через три дня." :
                days == 1 ? "Подписка закончится завтра." : "Срок подписки закончился."
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: "expiry-\(days)", content: content, trigger: trigger),
                       withCompletionHandler: nil)
        }
    }

    func noteReply(_ messages: [SupportReply]) {
        guard let newest = messages.filter({ $0.d == "out" }).max(by: { $0.ts < $1.ts }) else { return }
        let previous = defaults?.double(forKey: "lastReply") ?? 0
        guard newest.ts > previous else { return }
        defaults?.set(newest.ts, forKey: "lastReply")
        guard notifications, screen != .support || !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = "Amelia.Net"
        content.body = "Поддержка ответила. Откройте переписку в приложении."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "support", content: content, trigger: nil),
                                                withCompletionHandler: nil)
    }

    func hideAnnouncement(_ text: String) {
        hiddenNews = SpeedLink.digest(text)
        defaults?.set(hiddenNews, forKey: "hiddenNews")
    }
}
