import Foundation

enum L10n {
    static var isRussian: Bool {
        if let override = ProcessInfo.processInfo.environment["LMONITOR_LANG"]?.lowercased() {
            return override.hasPrefix("ru")
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") ?? false
    }

    static func t(_ ru: String, _ en: String) -> String {
        isRussian ? ru : en
    }

    static var vpnOn: String { t("VPN подключен", "VPN connected") }
    static var vpnOff: String { t("VPN выключен", "VPN off") }
    static var vpnSwitching: String { t("Переключение", "Switching") }
    static var vpnUnknown: String { t("Статус неизвестен", "Status unknown") }

    static var splitRoutes: String { t("Разные маршруты", "Split routes") }
    static var checkingRoute: String { t("Проверка маршрута", "Checking route") }
    static var egressDisabled: String { t("Проверка страны выкл", "Country check off") }
    static var rateLimitedRetry: String { t("Лимит проверок, повтор скоро", "Rate limited, retrying soon") }
    static var noData: String { t("нет данных", "no data") }
    static var loading: String { t("загрузка", "loading") }
    static var resetLabel: String { t("сброс", "reset") }

    static var noResponse: String { t("Нет ответа", "No response") }
    static var routeIntercepted: String { t("Перехват маршрута", "Route intercepted") }
    static var unknownResponse: String { t("Неизвестный ответ", "Unknown response") }
    static var timeout: String { t("Таймаут", "Timeout") }
    static var noNetwork: String { t("Нет сети", "No network") }
    static func httpCode(_ code: Int) -> String { t("Код \(code)", "HTTP \(code)") }

    static func providerTimeout(_ name: String) -> String { t("\(name) не отвечает", "\(name) timed out") }
    static func providerError(_ name: String) -> String { t("Ошибка \(name)", "\(name) error") }
    static var signInRequired: String { t("Нужен вход", "Sign in required") }
    static var usageBlocked: String { t("Лимит заблокирован", "Usage blocked") }
    static var claudeSetupHint: String { t("настройте statusLine", "configure statusLine") }
    static func snapshotAge(_ age: String) -> String { t("снимок \(age)", "cached \(age)") }
    static func snapshotTooltip(_ age: String) -> String { t("Снимок от \(age) назад", "Snapshot from \(age) ago") }
    static var standbyTooltip: String {
        t("Окно сбросилось · обновится при первом запросе или ⌘R", "Window reset · updates on first request or ⌘R")
    }

    static var balanceUnavailable: String { t("Баланс исчерпан", "Unavailable") }
    static var invalidKey: String { t("Неверный ключ", "Invalid key") }
    static var insecureTokenFile: String { t("Нужен chmod 600", "Fix chmod 600") }

    static var noProvidersTitle: String { t("Провайдеры не найдены", "No providers detected") }
    static var noProvidersHint: String {
        t("Установите claude, codex, agy или добавьте DEEPSEEK_API_KEY", "Install claude, codex, agy or add DEEPSEEK_API_KEY")
    }

    static var menuRefresh: String { t("Обновить", "Refresh") }
    static var menuOpenOnHover: String { t("Открывать при наведении", "Open on hover") }
    static var menuCheckEgress: String { t("Проверять страну выхода", "Check egress country") }
    static var menuOpenConfig: String { t("Открыть конфиг (tokens.env)", "Open config (tokens.env)") }
    static var menuQuit: String { t("Выход", "Quit") }

    static var alertSuffix: String { t("требуется внимание", "alert") }
    static var warningSuffix: String { t("низкий остаток", "low remaining") }
}
