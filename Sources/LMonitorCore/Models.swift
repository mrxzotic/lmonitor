import Foundation

enum VPNState: Equatable, Sendable {
    case on(Set<String>)
    case off
    case switching
    case unknown

    var isOn: Bool {
        if case .on = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .on: return L10n.vpnOn
        case .off: return L10n.vpnOff
        case .switching: return L10n.vpnSwitching
        case .unknown: return L10n.vpnUnknown
        }
    }
}

struct Country: Equatable, Hashable, Sendable {
    let code: String

    init?(rawCode: String) {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 2, trimmed.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return nil
        }
        self.code = trimmed
    }

    var flag: String {
        let base: UInt32 = 127397
        var scalars = String.UnicodeScalarView()
        for scalar in code.unicodeScalars {
            if let regional = UnicodeScalar(base + scalar.value) {
                scalars.append(regional)
            }
        }
        return String(scalars)
    }

    var localizedName: String {
        let localeID = L10n.isRussian ? "ru_RU" : "en_US"
        let locale = Locale(identifier: localeID)
        if let name = locale.localizedString(forRegionCode: code), !name.isEmpty {
            if L10n.isRussian && name == "Соединенные Штаты" { return "США" }
            if !L10n.isRussian && name == "United States" { return "US" }
            return name.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
        }
        return code
    }

    static func fromTrace(_ text: String) -> Country? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("loc=") {
                return Country(rawCode: String(line.dropFirst(4)))
            }
        }
        return nil
    }
}

enum EgressProbeState: Equatable, Sendable {
    case idle
    case checking
    case resolved(Country)
    case rateLimited(retryAfter: Date)
    case unavailable(String)

    var country: Country? {
        if case .resolved(let c) = self { return c }
        return nil
    }
}

struct EgressSnapshot: Equatable, Sendable {
    var chatGPT: EgressProbeState = .idle
    var claude: EgressProbeState = .idle
    var lastKnownFlags: String = ""
    var measuredAt: Date? = nil
    var routeEpoch: Int = 0
    var staleAfter: TimeInterval = 900

    var currentFlags: String {
        let c1 = chatGPT.country
        let c2 = claude.country
        let list: [Country?] = (c1 == c2) ? [c1] : [c1, c2]
        return list.compactMap { $0?.flag }.joined(separator: " ")
    }

    var isChecking: Bool {
        chatGPT == .checking || claude == .checking
    }

    func isStale(now: Date) -> Bool {
        guard let measuredAt else { return false }
        return now.timeIntervalSince(measuredAt) > staleAfter
    }
}

enum MetricTone: Equatable, Sendable {
    case healthy
    case warning
    case critical
    case standby
    case unknown
}

struct QuotaWindow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let icon: BrandIconKind
    let remainingPercent: Double?
    let resetsAt: Date?
    let measuredAt: Date?
    let staleAfter: TimeInterval
    let isStandby: Bool
    /// Optional non-percentage display value (e.g. "$12.40" for prepaid API balance providers like DeepSeek).
    let displayValue: String?
    /// Explicit tone override when `displayValue` is used instead of percentage.
    let explicitTone: MetricTone?
    /// Optional detail tooltip (e.g. granted vs topped-up balance breakdown).
    let detailTooltip: String?
    /// Optional URL opened when clicking a balance row.
    let actionURL: URL?

    init(
        id: String,
        label: String,
        icon: BrandIconKind,
        remainingPercent: Double?,
        resetsAt: Date?,
        measuredAt: Date?,
        staleAfter: TimeInterval = 1800,
        isStandby: Bool = false,
        displayValue: String? = nil,
        explicitTone: MetricTone? = nil,
        detailTooltip: String? = nil,
        actionURL: URL? = nil
    ) {
        self.id = id
        self.label = label
        self.icon = icon
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.measuredAt = measuredAt
        self.staleAfter = staleAfter
        self.isStandby = isStandby
        self.displayValue = displayValue
        self.explicitTone = explicitTone
        self.detailTooltip = detailTooltip
        self.actionURL = actionURL
    }

    var isBalanceMode: Bool {
        displayValue != nil
    }

    func isResetPassed(now: Date) -> Bool {
        if isStandby { return true }
        guard let resetsAt else { return false }
        return resetsAt <= now
    }

    func isStale(now: Date) -> Bool {
        guard let measuredAt else { return true }
        return now.timeIntervalSince(measuredAt) > staleAfter
    }

    func tone(now: Date) -> MetricTone {
        if let explicitTone {
            if isStale(now: now) { return .unknown }
            return explicitTone
        }
        guard let pct = remainingPercent else { return .unknown }
        if isResetPassed(now: now) { return .standby }
        if isStale(now: now) { return .unknown }
        if pct <= 10 { return .critical }
        if pct <= 30 { return .warning }
        return .healthy
    }
}

enum ProviderAvailability: Equatable, Sendable {
    case hidden
    case loading
    case ready
    case empty(String)
    case error(String)
}

struct AIProviderSnapshot: Equatable, Sendable {
    let id: String
    let title: String
    let icon: BrandIconKind
    var availability: ProviderAvailability = .hidden
    var windows: [QuotaWindow] = []
    var measuredAt: Date? = nil
    var staleAfter: TimeInterval = 1800

    var isVisible: Bool {
        availability != .hidden
    }

    func isStale(now: Date) -> Bool {
        guard let measuredAt else { return false }
        return now.timeIntervalSince(measuredAt) > staleAfter
    }
}
