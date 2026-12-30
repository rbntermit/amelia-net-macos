import Foundation

struct SiteResult: Identifiable {
    let id: String
    let title: String
    let current: Int?
    let direct: Int?

    var countryBlocked = false

    static func gemini(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["unavailable-country", "not available in your country", "not supported in your country",
                "not currently supported in your country", "isn't currently supported in your country",
                "isn’t currently supported in your country", "isn't available in your country",
                "isn’t available in your country"].contains { lower.contains($0) }
    }

    static func label(_ status: Int?) -> String {
        guard let status else { return "Нет ответа" }
        return switch status {
        case 200...299: "Ответ страницы"
        case 401, 403, 451: "Доступ ограничен"
        case 429: "Слишком много запросов"
        case 300...499: "Доступ не подтверждён"
        default: "Ошибка сервиса"
        }
    }
}
