import AppKit
import SwiftUI

public enum LMonitorEntry {
    public static let version = "0.2.0"

    @MainActor
    public static func run() {
        let args = CommandLine.arguments
        if args.contains("--version") || args.contains("-v") {
            print("lmonitor \(version)")
            exit(0)
        }
        if let idx = args.firstIndex(of: "--render-demo"), idx + 1 < args.count {
            renderDemoAndExit(outputDir: args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--render-preview"), idx + 1 < args.count {
            renderPreviewAndExit(outputDir: args[idx + 1])
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    @MainActor
    private static func renderDemoAndExit(outputDir: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let now = Date()
        let store = MonitorStore()
        store.vpnState = .on(["demo"])
        let us = Country(rawCode: "US")!
        store.egress = EgressSnapshot(chatGPT: .resolved(us), claude: .resolved(us), measuredAt: now, routeEpoch: 1)

        store.antigravity = AIProviderSnapshot(
            id: "antigravity",
            title: "Antigravity",
            icon: .antigravity,
            availability: .ready,
            windows: [
                QuotaWindow(id: "d-g5", label: "Gemini 5h", icon: .gemini, remainingPercent: 86, resetsAt: now.addingTimeInterval(2 * 3600 + 42 * 60), measuredAt: now),
                QuotaWindow(id: "d-g7", label: "Gemini 7d", icon: .gemini, remainingPercent: 64, resetsAt: now.addingTimeInterval(4 * 86400 + 18 * 3600), measuredAt: now),
                QuotaWindow(id: "d-cg", label: "Claude & GPT", icon: .antigravity, remainingPercent: 100, resetsAt: now.addingTimeInterval(3 * 86400 + 5 * 3600), measuredAt: now)
            ],
            measuredAt: now
        )
        store.codex = AIProviderSnapshot(
            id: "codex",
            title: "Codex",
            icon: .openai,
            availability: .ready,
            windows: [
                QuotaWindow(id: "d-cx", label: "Codex 7d", icon: .openai, remainingPercent: 52, resetsAt: now.addingTimeInterval(4 * 86400 + 11 * 3600), measuredAt: now)
            ],
            measuredAt: now
        )
        store.claude = AIProviderSnapshot(
            id: "claude",
            title: "Claude",
            icon: .claude,
            availability: .ready,
            windows: [
                QuotaWindow(id: "d-c5", label: "Claude 5h", icon: .claude, remainingPercent: 78, resetsAt: now.addingTimeInterval(3 * 3600 + 15 * 60), measuredAt: now),
                QuotaWindow(id: "d-c7", label: "Claude 7d", icon: .claude, remainingPercent: 91, resetsAt: now.addingTimeInterval(6 * 86400 + 14 * 3600), measuredAt: now)
            ],
            measuredAt: now
        )
        store.deepseek = AIProviderSnapshot(
            id: "deepseek",
            title: "DeepSeek",
            icon: .deepseek,
            availability: .ready,
            windows: [
                QuotaWindow(
                    id: "d-ds",
                    label: "DeepSeek",
                    icon: .deepseek,
                    remainingPercent: nil,
                    resetsAt: nil,
                    measuredAt: now,
                    displayValue: "$14.80",
                    explicitTone: .healthy,
                    actionURL: DeepSeekProvider.usageURL
                )
            ],
            measuredAt: now
        )
        store.lastRefreshAt = now

        let ok = writePreviews(store: store, now: now, outputDir: outputDir)
        exit(ok ? 0 : 1)
    }

    @MainActor
    private static func renderPreviewAndExit(outputDir: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let store = MonitorStore()
        store.vpnState = VPNState.read()
        let sem = DispatchSemaphore(value: 0)
        var renderSucceeded = false

        Task { @MainActor in
            async let chat = EgressProber.probeChatGPT()
            async let cl = EgressProber.probeClaude()
            async let agy = AntigravityProvider.fetch()
            async let cdx = CodexProvider.fetch()
            async let cla = ClaudeProvider.fetch()
            async let ds = DeepSeekProvider.fetch()

            let (c1, c2, a, cx, clSnap, dsSnap) = await (chat, cl, agy, cdx, cla, ds)
            let now = Date()
            store.egress = EgressSnapshot(chatGPT: c1, claude: c2, measuredAt: now, routeEpoch: 1)
            store.antigravity = a
            store.codex = cx
            store.claude = clSnap
            store.deepseek = dsSnap
            store.lastRefreshAt = now

            renderSucceeded = writePreviews(store: store, now: now, outputDir: outputDir)
            sem.signal()
        }

        let deadline = Date().addingTimeInterval(20)
        while sem.wait(timeout: .now()) == .timedOut && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        exit(renderSucceeded ? 0 : 1)
    }

    @MainActor
    private static func writePreviews(store: MonitorStore, now: Date, outputDir: String) -> Bool {
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            var wroteCount = 0

            for (name, scheme, bg) in [
                ("preview-light.png", ColorScheme.light, NSColor(srgbRed: 0.985, green: 0.985, blue: 0.99, alpha: 1)),
                ("preview-dark.png", ColorScheme.dark, NSColor(srgbRed: 0.145, green: 0.148, blue: 0.155, alpha: 1))
            ] {
                let root = PopoverView(store: store, frozenNow: now)
                    .environment(\.colorScheme, scheme)
                    .background(Color(nsColor: bg))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                                lineWidth: 0.5
                            )
                    )
                    .padding(14)
                    .background(scheme == .dark ? Color(white: 0.08) : Color(white: 0.88))

                let renderer = ImageRenderer(content: root)
                renderer.scale = 2.0
                guard let cgImage = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
                    continue
                }
                try png.write(to: dirURL.appendingPathComponent(name), options: .atomic)
                wroteCount += 1
            }
            return wroteCount == 2
        } catch {
            fputs("render error: \(error)\n", stderr)
            return false
        }
    }
}
