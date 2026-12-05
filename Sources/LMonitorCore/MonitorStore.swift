import Foundation
import Network
import Combine

@MainActor
final class MonitorStore: ObservableObject {
    @Published var vpnState: VPNState = .unknown
    @Published var egress: EgressSnapshot = EgressSnapshot()
    @Published var antigravity: AIProviderSnapshot = AIProviderSnapshot(
        id: "antigravity",
        title: "Antigravity",
        icon: .antigravity,
        availability: AntigravityProvider.isInstalled ? .loading : .hidden
    )
    @Published var codex: AIProviderSnapshot = AIProviderSnapshot(
        id: "codex",
        title: "Codex",
        icon: .openai,
        availability: CodexProvider.isInstalled ? .loading : .hidden
    )
    @Published var claude: AIProviderSnapshot = ClaudeProvider.readCache()
    @Published var deepseek: AIProviderSnapshot = AIProviderSnapshot(
        id: "deepseek",
        title: "DeepSeek",
        icon: .deepseek,
        availability: DeepSeekProvider.isConfigured ? .loading : .hidden
    )
    @Published var isRefreshing: Bool = false
    @Published var lastRefreshAt: Date? = nil
    @Published var hoveredID: String? = nil
    @Published var openOnHover: Bool {
        didSet {
            UserDefaults.standard.set(openOnHover, forKey: Self.openOnHoverKey)
            onHoverSettingChanged?(openOnHover)
        }
    }
    @Published var checkEgressEnabled: Bool {
        didSet {
            UserDefaults.standard.set(checkEgressEnabled, forKey: Self.checkEgressKey)
            if checkEgressEnabled {
                startEgressProbe()
            } else {
                egressTask?.cancel()
                egressTask = nil
                egressRetryTask?.cancel()
                egressRetryTask = nil
                egress = EgressSnapshot(routeEpoch: routeEpoch)
                onStatusBarNeedsUpdate?()
            }
        }
    }

    var onStatusBarNeedsUpdate: (() -> Void)?
    var onHoverSettingChanged: ((Bool) -> Void)?

    private static let openOnHoverKey = "lmonitor.openOnHover"
    private static let checkEgressKey = "lmonitor.checkEgress"

    private let pathMonitor = NWPathMonitor()
    private var sawInitialPath = false
    private var routeEpoch: Int = 0
    private var egressTaskToken: Int = 0
    private var telemetryTaskToken: Int = 0
    private var pendingManualRefresh: Bool = false
    private var pathDebounceTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var vpnTickTask: Task<Void, Never>?
    private var statusBarTickTask: Task<Void, Never>?
    private var periodicTelemetryTask: Task<Void, Never>?
    private var periodicEgressTask: Task<Void, Never>?
    private var egressTask: Task<Void, Never>?
    private var egressRetryTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?

    private var chatGPTRetryAfter: Date = .distantPast
    private var claudeRetryAfter: Date = .distantPast
    private var lastTelemetryRefresh: Date = .distantPast

    init() {
        self.openOnHover = UserDefaults.standard.bool(forKey: Self.openOnHoverKey)
        if UserDefaults.standard.object(forKey: Self.checkEgressKey) == nil {
            self.checkEgressEnabled = true
        } else {
            self.checkEgressEnabled = UserDefaults.standard.bool(forKey: Self.checkEgressKey)
        }
    }

    var visibleProviders: [AIProviderSnapshot] {
        [antigravity, codex, claude, deepseek].filter(\.isVisible)
    }

    func setHover(id: String, hovering: Bool) {
        if hovering {
            hoveredID = id
        } else if hoveredID == id {
            hoveredID = nil
        }
    }

    func start() {
        refreshVPNState(routeChanged: true, forceProbe: true)
        refreshClaudeCache()
        refreshTelemetry(force: true)

        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.sawInitialPath {
                    self.sawInitialPath = true
                    return
                }
                guard path.status == .satisfied else { return }
                self.pathDebounceTask?.cancel()
                self.pathDebounceTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.refreshVPNState(routeChanged: true, forceProbe: true)
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "local.lmonitor.network"))

        vpnTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { break }
                self.refreshVPNState(routeChanged: false, forceProbe: false)
            }
        }

        // Keep menu bar alert/warning pip and Claude statusLine cache synchronized with time.
        statusBarTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { break }
                self.refreshClaudeCache()
                self.onStatusBarNeedsUpdate?()
            }
        }

        periodicEgressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(600))
                guard !Task.isCancelled, let self else { break }
                if self.checkEgressEnabled {
                    self.startEgressProbe()
                }
            }
        }

        periodicTelemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self else { break }
                self.refreshTelemetry(force: false)
            }
        }
    }

    func stop() {
        pathMonitor.cancel()
        pathDebounceTask?.cancel()
        wakeTask?.cancel()
        vpnTickTask?.cancel()
        statusBarTickTask?.cancel()
        periodicTelemetryTask?.cancel()
        periodicEgressTask?.cancel()
        egressTask?.cancel()
        egressRetryTask?.cancel()
        telemetryTask?.cancel()
    }

    func handleWake() {
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.refreshVPNState(routeChanged: true, forceProbe: true)
            self.refreshTelemetry(force: true)
        }
    }

    func handlePopoverOpen() {
        refreshVPNState(routeChanged: false, forceProbe: shouldProbeEgressOnOpen())
        refreshClaudeCache()
        if Date().timeIntervalSince(lastTelemetryRefresh) > 60 {
            refreshTelemetry(force: false)
        }
    }

    func manualRefresh() {
        refreshVPNState(routeChanged: false, forceProbe: true)
        refreshClaudeCache()
        refreshTelemetry(force: true)
    }

    func hasAlertCondition(now: Date = Date()) -> Bool {
        for provider in visibleProviders {
            if provider.windows.contains(where: { $0.tone(now: now) == .critical }) {
                return true
            }
        }
        return false
    }

    func hasWarningCondition(now: Date = Date()) -> Bool {
        for provider in visibleProviders {
            if provider.windows.contains(where: { $0.tone(now: now) == .warning }) {
                return true
            }
        }
        return false
    }

    private func shouldProbeEgressOnOpen() -> Bool {
        guard checkEgressEnabled else { return false }
        guard let measuredAt = egress.measuredAt else { return true }
        return Date().timeIntervalSince(measuredAt) > 60
    }

    private func refreshVPNState(routeChanged: Bool, forceProbe: Bool) {
        let current = VPNState.read()
        let stateChanged = (current != vpnState)

        if stateChanged || routeChanged {
            vpnState = current
            routeEpoch += 1
            egressTask?.cancel()
            egressTask = nil

            if checkEgressEnabled {
                let preservedFlags = !egress.currentFlags.isEmpty ? egress.currentFlags : egress.lastKnownFlags
                egress = EgressSnapshot(
                    chatGPT: .checking,
                    claude: .checking,
                    lastKnownFlags: preservedFlags,
                    measuredAt: nil,
                    routeEpoch: routeEpoch
                )
            } else {
                egress = EgressSnapshot(routeEpoch: routeEpoch)
            }
            onStatusBarNeedsUpdate?()
        }

        if checkEgressEnabled && (forceProbe || stateChanged || routeChanged) {
            startEgressProbe()
        }
    }

    private func startEgressProbe() {
        guard checkEgressEnabled, egressTask == nil else { return }
        let epoch = routeEpoch
        let probeStart = Date()

        let skipChatGPT = probeStart < chatGPTRetryAfter
        let skipClaude = probeStart < claudeRetryAfter
        if skipChatGPT && skipClaude {
            egress.chatGPT = .rateLimited(retryAfter: chatGPTRetryAfter)
            egress.claude = .rateLimited(retryAfter: claudeRetryAfter)
            scheduleEgressRetry(until: min(chatGPTRetryAfter, claudeRetryAfter))
            onStatusBarNeedsUpdate?()
            return
        }

        let preservedFlags = !egress.currentFlags.isEmpty ? egress.currentFlags : egress.lastKnownFlags
        egress.lastKnownFlags = preservedFlags
        if !skipChatGPT, egress.chatGPT.country == nil { egress.chatGPT = .checking }
        if !skipClaude, egress.claude.country == nil { egress.claude = .checking }
        onStatusBarNeedsUpdate?()

        egressTaskToken += 1
        let token = egressTaskToken

        egressTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.egressTaskToken == token {
                    self.egressTask = nil
                }
            }

            async let chatRes: EgressProbeState = skipChatGPT
                ? .rateLimited(retryAfter: self.chatGPTRetryAfter)
                : EgressProber.probeChatGPT(now: probeStart)
            async let claudeRes: EgressProbeState = skipClaude
                ? .rateLimited(retryAfter: self.claudeRetryAfter)
                : EgressProber.probeClaude(now: probeStart)

            let (c1, c2) = await (chatRes, claudeRes)

            if case .rateLimited(let until) = c1 { self.chatGPTRetryAfter = max(self.chatGPTRetryAfter, until) }
            if case .rateLimited(let until) = c2 { self.claudeRetryAfter = max(self.claudeRetryAfter, until) }

            guard !Task.isCancelled, self.checkEgressEnabled, self.routeEpoch == epoch else { return }

            let measured = Date()
            var next = EgressSnapshot(
                chatGPT: c1,
                claude: c2,
                lastKnownFlags: preservedFlags,
                measuredAt: measured,
                routeEpoch: epoch
            )
            if !next.currentFlags.isEmpty {
                next.lastKnownFlags = next.currentFlags
            } else {
                next.lastKnownFlags = ""
            }
            self.egress = next

            var retryDates: [Date] = []
            if case .rateLimited(let d) = c1 { retryDates.append(d) }
            if case .rateLimited(let d) = c2 { retryDates.append(d) }
            if let earliest = retryDates.min() {
                self.scheduleEgressRetry(until: earliest)
            }

            self.onStatusBarNeedsUpdate?()
        }
    }

    private func scheduleEgressRetry(until date: Date) {
        egressRetryTask?.cancel()
        let delay = max(5, date.timeIntervalSinceNow + 1)
        egressRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.checkEgressEnabled else { return }
            self.startEgressProbe()
        }
    }

    private func refreshClaudeCache() {
        let cached = ClaudeProvider.readCache()
        if cached != claude {
            claude = cached
            onStatusBarNeedsUpdate?()
        }
    }

    private func refreshTelemetry(force: Bool) {
        if telemetryTask != nil {
            if force { pendingManualRefresh = true }
            return
        }
        if !force && Date().timeIntervalSince(lastTelemetryRefresh) < 45 { return }

        telemetryTaskToken += 1
        let token = telemetryTaskToken
        isRefreshing = true
        telemetryTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.telemetryTaskToken == token {
                    self.isRefreshing = false
                    self.telemetryTask = nil
                    self.lastTelemetryRefresh = Date()
                    self.lastRefreshAt = self.lastTelemetryRefresh
                    self.onStatusBarNeedsUpdate?()

                    if self.pendingManualRefresh {
                        self.pendingManualRefresh = false
                        self.refreshTelemetry(force: true)
                    }
                }
            }

            enum ProviderUpdate: Sendable {
                case antigravity(AIProviderSnapshot)
                case codex(AIProviderSnapshot)
                case claude(AIProviderSnapshot)
                case deepseek(AIProviderSnapshot)
            }

            await withTaskGroup(of: ProviderUpdate.self) { group in
                group.addTask { .antigravity(await AntigravityProvider.fetch()) }
                group.addTask { .codex(await CodexProvider.fetch()) }
                group.addTask { .claude(await ClaudeProvider.fetch()) }
                group.addTask { .deepseek(await DeepSeekProvider.fetch()) }

                for await update in group {
                    guard !Task.isCancelled else { break }
                    switch update {
                    case .antigravity(let snap):
                        if !Self.shouldPreserve(existing: self.antigravity, incoming: snap, force: force) {
                            self.antigravity = snap
                        }
                    case .codex(let snap):
                        if !Self.shouldPreserve(existing: self.codex, incoming: snap, force: force) {
                            self.codex = snap
                        }
                    case .claude(let snap):
                        self.claude = snap
                    case .deepseek(let snap):
                        if !Self.shouldPreserve(existing: self.deepseek, incoming: snap, force: force) {
                            self.deepseek = snap
                        }
                    }
                    self.onStatusBarNeedsUpdate?()
                }
            }
        }
    }

    private static func shouldPreserve(existing: AIProviderSnapshot, incoming: AIProviderSnapshot, force: Bool) -> Bool {
        guard case .error = incoming.availability,
              existing.availability == .ready,
              !existing.windows.isEmpty,
              let measured = existing.measuredAt else {
            return false
        }
        let age = Date().timeIntervalSince(measured)
        let maxAge: TimeInterval = force ? 600 : existing.staleAfter
        return age < maxAge
    }
}
