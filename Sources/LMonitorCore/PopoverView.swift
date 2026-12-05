import SwiftUI
import AppKit

struct PopoverView: View {
    @ObservedObject var store: MonitorStore
    var frozenNow: Date? = nil

    var body: some View {
        if let frozenNow {
            content(now: frozenNow)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                content(now: context.date)
            }
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            vpnHeader(now: now)
            HairlineDivider()

            limitsSection(now: now)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
        .padding(.top, 8)
        .frame(width: UIMetrics.popoverWidth)
        .background {
            Button("") {
                store.manualRefresh()
            }
            .keyboardShortcut("r", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Top Header: VPN Country + Inline Status Dot

    private func vpnHeader(now: Date) -> some View {
        let info = vpnDisplayInfo(now: now)

        return HStack(alignment: .center, spacing: UIMetrics.iconGap) {
            Group {
                if let flag = info.flag {
                    Text(flag)
                        .font(.system(size: 14))
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: UIMetrics.iconBox, height: UIMetrics.iconBox, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(info.headline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    InlineVPNStatusDot(
                        color: info.dotColor,
                        hollow: info.dotHollow,
                        dashed: info.dotDashed
                    )
                }

                if let subtitle = info.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(info.subtitleColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: UIMetrics.valueGap)
        }
        .frame(height: 36)
        .padding(.horizontal, UIMetrics.insetX)
        .padding(.bottom, 4)
    }

    private struct VPNDisplayInfo {
        let flag: String?
        let headline: String
        let subtitle: String?
        let subtitleColor: Color
        let dotColor: Color
        let dotHollow: Bool
        let dotDashed: Bool
    }

    private func vpnDisplayInfo(now: Date) -> VPNDisplayInfo {
        let c1 = store.egress.chatGPT
        let c2 = store.egress.claude
        let isStale = store.egress.isStale(now: now)

        let dotColor: Color
        let dotHollow: Bool
        let dotDashed: Bool
        switch store.vpnState {
        case .on:
            dotColor = isStale ? Color(nsColor: .tertiaryLabelColor) : SemanticColors.healthy
            dotHollow = false
            dotDashed = isStale
        case .off:
            dotColor = Color(nsColor: .secondaryLabelColor)
            dotHollow = true
            dotDashed = false
        case .switching, .unknown:
            dotColor = Color(nsColor: .tertiaryLabelColor)
            dotHollow = false
            dotDashed = true
        }

        if !store.checkEgressEnabled {
            return VPNDisplayInfo(
                flag: nil,
                headline: store.vpnState.title,
                subtitle: L10n.egressDisabled,
                subtitleColor: .secondary,
                dotColor: dotColor,
                dotHollow: dotHollow,
                dotDashed: dotDashed
            )
        }

        let flag: String?
        let headline: String
        let subtitle: String?
        var subtitleColor: Color = .secondary

        switch (c1, c2) {
        case (.resolved(let a), .resolved(let b)) where a == b:
            flag = a.flag
            headline = a.localizedName
            if store.vpnState.isOn {
                subtitle = isStale ? TimeFormatting.age(store.egress.measuredAt, now: now) : nil
            } else {
                subtitle = L10n.vpnOff
            }
        case (.resolved(let a), .resolved(let b)):
            flag = nil
            headline = store.vpnState.isOn ? L10n.splitRoutes : L10n.vpnOff
            subtitle = "ChatGPT \(a.flag), Claude \(b.flag)"
        case (.checking, _), (_, .checking):
            flag = nil
            headline = store.vpnState.title
            subtitle = L10n.checkingRoute
        case (.resolved(let a), .rateLimited), (.rateLimited, .resolved(let a)):
            flag = a.flag
            headline = a.localizedName
            subtitle = store.vpnState.isOn ? nil : L10n.vpnOff
        case (.rateLimited, _), (_, .rateLimited):
            flag = nil
            headline = store.vpnState.title
            subtitle = L10n.rateLimitedRetry
            subtitleColor = SemanticColors.warning
        case (.resolved(let a), .unavailable(let err)):
            flag = a.flag
            headline = a.localizedName
            subtitle = "Claude: \(err.lowercased())"
            subtitleColor = SemanticColors.warning
        case (.unavailable(let err), .resolved(let b)):
            flag = b.flag
            headline = b.localizedName
            subtitle = "ChatGPT: \(err.lowercased())"
            subtitleColor = SemanticColors.warning
        case (.unavailable(let err), _), (_, .unavailable(let err)):
            flag = nil
            headline = store.vpnState.title
            subtitle = err
            subtitleColor = SemanticColors.warning
        default:
            flag = nil
            headline = store.vpnState.title
            subtitle = L10n.noData
        }

        return VPNDisplayInfo(
            flag: flag,
            headline: headline,
            subtitle: subtitle,
            subtitleColor: subtitleColor,
            dotColor: dotColor,
            dotHollow: dotHollow,
            dotDashed: dotDashed
        )
    }

    // MARK: - Limits Section (Auto-Hidden Uninstalled Providers)

    private func limitsSection(now: Date) -> some View {
        let providers = store.visibleProviders
        return VStack(alignment: .leading, spacing: 0) {
            if providers.isEmpty {
                EmptyProvidersView()
            } else {
                ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                    if index > 0 {
                        GroupSeparator()
                    }
                    providerRows(provider, now: now)
                }
            }
        }
    }

    @ViewBuilder
    private func providerRows(_ provider: AIProviderSnapshot, now: Date) -> some View {
        switch provider.availability {
        case .hidden:
            EmptyView()
        case .loading:
            QuotaFallbackRow(icon: provider.icon, label: provider.title, meta: nil, value: L10n.loading, tone: .unknown)
        case .empty(let msg):
            QuotaFallbackRow(icon: provider.icon, label: provider.title, meta: nil, value: msg, tone: .unknown)
        case .error(let msg):
            QuotaFallbackRow(icon: provider.icon, label: provider.title, meta: msg, value: L10n.noData, tone: .unknown, isWarningMeta: true)
        case .ready:
            ForEach(provider.windows) { window in
                QuotaWindowRow(
                    window: window,
                    now: now,
                    isHovered: store.hoveredID == window.id,
                    onHover: { store.setHover(id: window.id, hovering: $0) }
                )
            }
        }
    }
}

// MARK: - Empty Setup State

private struct EmptyProvidersView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.noProvidersTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
            Text(L10n.noProvidersHint)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, UIMetrics.insetX)
        .padding(.vertical, 6)
    }
}

// MARK: - Inline VPN Status Dot

private struct InlineVPNStatusDot: View {
    let color: Color
    let hollow: Bool
    let dashed: Bool

    var body: some View {
        Group {
            if dashed {
                Circle().stroke(color, style: StrokeStyle(lineWidth: 1.4, dash: [2, 2]))
            } else if hollow {
                Circle().stroke(color, lineWidth: 1.4)
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
}

// MARK: - Quota & Balance Rows

private struct QuotaWindowRow: View {
    let window: QuotaWindow
    let now: Date
    let isHovered: Bool
    let onHover: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let resetPassed = window.isResetPassed(now: now)
        let stale = window.isStale(now: now)
        let tone = window.tone(now: now)
        let timer = timerText(resetPassed: resetPassed, stale: stale)
        let value = valueText(resetPassed: resetPassed, stale: stale)

        let rowContent = HStack(alignment: .center, spacing: UIMetrics.iconGap) {
            BrandIconView(kind: window.icon)

            Text(window.label)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: UIMetrics.valueGap)

            if let timer {
                Text(timer)
                    .font(.system(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(valueColor(tone: tone))
                .frame(minWidth: 36, alignment: .trailing)
                .lineLimit(1)

            if window.isBalanceMode {
                StatusDot(
                    color: SemanticColors.forMetric(tone),
                    hollow: false,
                    dashed: (tone == .unknown || stale)
                )
            } else {
                ProgressRing(
                    fraction: (resetPassed || stale) ? nil : window.remainingPercent.map { $0 / 100.0 },
                    tone: tone
                )
            }
        }
        .frame(height: 28)

        if let url = window.actionURL {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                rowContent
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isHovered
                                    ? (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                                    : Color.clear
                            )
                    )
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.plain)
            .onHover(perform: onHover)
            .help(tooltipText(resetPassed: resetPassed, stale: stale))
            .accessibilityElement(children: .combine)
        } else {
            rowContent
                .padding(.horizontal, UIMetrics.insetX)
                .help(tooltipText(resetPassed: resetPassed, stale: stale))
                .accessibilityElement(children: .combine)
        }
    }

    private func valueColor(tone: MetricTone) -> Color {
        if window.isBalanceMode || window.explicitTone != nil {
            switch tone {
            case .critical: return SemanticColors.critical
            case .warning: return SemanticColors.warning
            case .unknown: return Color(nsColor: .secondaryLabelColor)
            default: return Color.primary
            }
        }
        return (tone == .unknown || tone == .standby) ? Color(nsColor: .secondaryLabelColor) : Color.primary
    }

    private func timerText(resetPassed: Bool, stale: Bool) -> String? {
        if window.isBalanceMode || resetPassed || stale { return nil }
        return TimeFormatting.resetCountdown(window.resetsAt, now: now)
    }

    private func valueText(resetPassed: Bool, stale: Bool) -> String {
        if let display = window.displayValue {
            if stale {
                if let age = TimeFormatting.age(window.measuredAt, now: now) {
                    return L10n.snapshotAge(age)
                }
                return L10n.noData
            }
            return display
        }
        if resetPassed { return "ready" }
        if stale {
            if let age = TimeFormatting.age(window.measuredAt, now: now) {
                return L10n.snapshotAge(age)
            }
            return L10n.noData
        }
        guard let pct = window.remainingPercent else { return L10n.noData }
        return "\(Int(pct.rounded()))%"
    }

    private func tooltipText(resetPassed: Bool, stale: Bool) -> String {
        if let detail = window.detailTooltip, !detail.isEmpty {
            return detail
        }
        if resetPassed {
            return L10n.standbyTooltip
        }
        if stale, let age = TimeFormatting.age(window.measuredAt, now: now) {
            return L10n.snapshotTooltip(age)
        }
        return ""
    }
}

private struct QuotaFallbackRow: View {
    let icon: BrandIconKind
    let label: String
    let meta: String?
    let value: String
    let tone: MetricTone
    var isWarningMeta: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: UIMetrics.iconGap) {
            BrandIconView(kind: icon)

            Text(label)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: UIMetrics.valueGap)

            Text(meta ?? value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isWarningMeta ? SemanticColors.warning : Color(nsColor: .secondaryLabelColor))
                .lineLimit(1)

            ProgressRing(fraction: nil, tone: tone)
        }
        .frame(height: 28)
        .padding(.horizontal, UIMetrics.insetX)
        .help(meta ?? value)
        .accessibilityElement(children: .combine)
    }
}
