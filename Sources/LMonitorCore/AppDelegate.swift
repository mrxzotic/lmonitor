import AppKit
import SwiftUI
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let store = MonitorStore()
    private var lockFileDescriptor: Int32 = -1

    private var hoverOpenWorkItem: DispatchWorkItem?
    private var hoverCloseTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    private var openedByHover = false
    private var popoverShowGeneration = 0
    private var lastCloseAt: Date = .distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !acquireSingleInstanceLock() {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)

        configurePopover()
        configureStatusButton()

        store.onStatusBarNeedsUpdate = { [weak self] in
            self?.renderStatusBar()
        }
        store.onHoverSettingChanged = { [weak self] enabled in
            self?.configureHoverTracking(enabled: enabled)
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store.handleWake()
            }
        }

        configureHoverTracking(enabled: store.openOnHover)
        renderStatusBar()
        store.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        hoverOpenWorkItem?.cancel()
        hoverCloseTimer?.invalidate()
        if lockFileDescriptor >= 0 {
            flock(lockFileDescriptor, LOCK_UN)
            close(lockFileDescriptor)
            lockFileDescriptor = -1
        }
    }

    private func acquireSingleInstanceLock() -> Bool {
        try? FileManager.default.createDirectory(
            atPath: ConfigPaths.cacheDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let fd = open(ConfigPaths.instanceLockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        lockFileDescriptor = fd
        return true
    }

    private func configurePopover() {
        let hosting = NSHostingController(rootView: PopoverView(store: store))
        hosting.sizingOptions = .preferredContentSize

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = hosting
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.imageHugsTitle = true
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func configureHoverTracking(enabled: Bool) {
        guard let button = statusItem.button else { return }
        button.subviews.filter { $0 is HoverProxyView }.forEach { $0.removeFromSuperview() }
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        hoverCloseTimer?.invalidate()
        hoverCloseTimer = nil

        guard enabled else { return }
        let proxy = HoverProxyView(frame: button.bounds)
        proxy.autoresizingMask = [.width, .height]
        proxy.onEnter = { [weak self] in self?.scheduleHoverOpen() }
        proxy.onExit = { [weak self] in self?.scheduleHoverCloseCheck() }
        button.addSubview(proxy)
    }

    private func scheduleHoverOpen() {
        guard store.openOnHover, !popover.isShown else { return }
        hoverOpenWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.store.openOnHover, !self.popover.isShown else { return }
            self.showPopover(byHover: true)
            self.startHoverExitWatcher(generation: self.popoverShowGeneration)
        }
        hoverOpenWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    private func scheduleHoverCloseCheck() {
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        if popover.isShown && openedByHover && store.openOnHover {
            startHoverExitWatcher(generation: popoverShowGeneration)
        }
    }

    private func startHoverExitWatcher(generation: Int) {
        hoverCloseTimer?.invalidate()
        var outsideTicks = 0
        hoverCloseTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else { timer.invalidate(); return }
                guard self.popover.isShown,
                      self.openedByHover,
                      self.store.openOnHover,
                      self.popoverShowGeneration == generation else {
                    timer.invalidate()
                    return
                }
                let mouse = NSEvent.mouseLocation
                let buttonRect: NSRect = {
                    guard let btn = self.statusItem.button, let win = btn.window else { return .zero }
                    let inWin = btn.convert(btn.bounds, to: nil)
                    return win.convertToScreen(inWin).insetBy(dx: -8, dy: -8)
                }()
                let popoverRect = self.popover.contentViewController?.view.window?.frame.insetBy(dx: -12, dy: -12) ?? .zero
                if buttonRect.contains(mouse) || popoverRect.contains(mouse) {
                    outsideTicks = 0
                } else {
                    outsideTicks += 1
                    if outsideTicks >= 3 {
                        timer.invalidate()
                        self.popover.performClose(nil)
                    }
                }
            }
        }
    }

    @objc private func handleStatusButtonClick(_ sender: Any?) {
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil

        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            if popover.isShown { popover.performClose(sender) }
            showContextMenu()
            return
        }

        if popover.isShown {
            if openedByHover {
                openedByHover = false
                hoverCloseTimer?.invalidate()
                hoverCloseTimer = nil
                NSApp.activate(ignoringOtherApps: true)
                popover.contentViewController?.view.window?.makeKey()
            } else {
                popover.performClose(sender)
            }
            return
        }

        if Date().timeIntervalSince(lastCloseAt) < 0.25 {
            return
        }
        showPopover(byHover: false)
    }

    private func showPopover(byHover: Bool) {
        guard let button = statusItem.button else { return }
        openedByHover = byHover
        popoverShowGeneration += 1
        store.handlePopoverOpen()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if !byHover {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        lastCloseAt = Date()
        openedByHover = false
        store.hoveredID = nil
        hoverCloseTimer?.invalidate()
        hoverCloseTimer = nil
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: L10n.menuRefresh, action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let hoverItem = NSMenuItem(title: L10n.menuOpenOnHover, action: #selector(menuToggleHover), keyEquivalent: "")
        hoverItem.target = self
        hoverItem.state = store.openOnHover ? .on : .off
        menu.addItem(hoverItem)

        let egressItem = NSMenuItem(title: L10n.menuCheckEgress, action: #selector(menuToggleEgress), keyEquivalent: "")
        egressItem.target = self
        egressItem.state = store.checkEgressEnabled ? .on : .off
        menu.addItem(egressItem)

        let configItem = NSMenuItem(title: L10n.menuOpenConfig, action: #selector(menuOpenConfig), keyEquivalent: "")
        configItem.target = self
        menu.addItem(configItem)

        menu.addItem(.separator())

        let links: [(String, String)] = [
            ("Claude Usage", "https://claude.ai/settings/usage"),
            ("ChatGPT Codex", "https://chatgpt.com/codex/settings/usage"),
            ("DeepSeek Usage", "https://platform.deepseek.com/usage")
        ]
        for (title, urlString) in links {
            let item = NSMenuItem(title: title, action: #selector(menuOpenURL(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = urlString
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.menuQuit, action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        store.manualRefresh()
    }

    @objc private func menuToggleHover() {
        store.openOnHover.toggle()
    }

    @objc private func menuToggleEgress() {
        store.checkEgressEnabled.toggle()
    }

    @objc private func menuOpenConfig() {
        ConfigPaths.ensureTokensExample()
        let url = URL(fileURLWithPath: ConfigPaths.tokensEnvPath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func menuOpenURL(_ sender: NSMenuItem) {
        guard let str = sender.representedObject as? String, let url = URL(string: str) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Fixed-Width Menu Bar Icon (14x16)

    private func renderStatusBar() {
        guard let button = statusItem.button else { return }

        let activeFlags = store.egress.currentFlags
        let displayFlags = !activeFlags.isEmpty ? activeFlags : store.egress.lastKnownFlags
        let dimmedFlags = activeFlags.isEmpty && store.egress.isChecking && !displayFlags.isEmpty

        button.image = statusDotImage(hasFlags: !displayFlags.isEmpty)
        if displayFlags.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
        } else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: dimmedFlags ? NSColor.labelColor.withAlphaComponent(0.4) : NSColor.labelColor
            ]
            button.attributedTitle = NSAttributedString(string: displayFlags, attributes: attrs)
            button.imagePosition = .imageLeft
        }

        let now = Date()
        var tooltipLines = [store.vpnState.title]
        if store.checkEgressEnabled {
            if let c = store.egress.chatGPT.country { tooltipLines.append("ChatGPT: \(c.flag) \(c.code)") }
            if let c = store.egress.claude.country { tooltipLines.append("Claude: \(c.flag) \(c.code)") }
        }
        if store.hasAlertCondition(now: now) {
            tooltipLines.append(L10n.alertSuffix)
        } else if store.hasWarningCondition(now: now) {
            tooltipLines.append(L10n.warningSuffix)
        }
        button.toolTip = tooltipLines.joined(separator: "\n")
        button.setAccessibilityLabel(tooltipLines.joined(separator: ", "))
    }

    private func statusDotImage(hasFlags: Bool) -> NSImage {
        let now = Date()
        let showAlert = store.hasAlertCondition(now: now)
        let showWarning = !showAlert && store.hasWarningCondition(now: now)

        let width: CGFloat = hasFlags ? 18 : 14
        let height: CGFloat = 16

        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let dotRect = NSRect(x: 3, y: 4, width: 8, height: 8)

            switch self.store.vpnState {
            case .on:
                SemanticColors.healthyNSColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            case .off:
                NSColor.secondaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            case .switching, .unknown:
                NSColor.tertiaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                let pattern: [CGFloat] = [2, 2]
                ring.setLineDash(pattern, count: 2, phase: 0)
                ring.stroke()
            }

            if showAlert || showWarning {
                let pipCenter = NSPoint(x: 10.5, y: 11.5)
                let knockoutRect = NSRect(x: pipCenter.x - 3.5, y: pipCenter.y - 3.5, width: 7, height: 7)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: knockoutRect).fill()

                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let pipColor: NSColor = showAlert ? .systemRed : .systemOrange
                pipColor.setFill()
                let pipRect = NSRect(x: pipCenter.x - 2.5, y: pipCenter.y - 2.5, width: 5, height: 5)
                NSBezierPath(ovalIn: pipRect).fill()
            }
            return true
        }
    }
}

private final class HoverProxyView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let newArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(newArea)
        area = newArea
    }

    override func mouseEntered(with event: NSEvent) {
        onEnter?()
    }

    override func mouseExited(with event: NSEvent) {
        onExit?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }
}
