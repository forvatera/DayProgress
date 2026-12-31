import AppKit
import Combine
import SwiftUI

/// 无边框、不抢焦点的桌面浮窗。
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var isPositioning = false
    private(set) var isDraggingCard = false

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown && (isPositioning || event.modifierFlags.contains(.option)) {
            isDraggingCard = true
            defer { isDraggingCard = false }
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var panel: NSPanel?
    private let clock: DayClock
    private let defaults: UserDefaults

    override init() {
        clock = .shared
        defaults = .standard
        super.init()
    }

    init(clock: DayClock, defaults: UserDefaults = .standard) {
        self.clock = clock
        self.defaults = defaults
        super.init()
    }
    private var effectView: NSVisualEffectView?
    private var hostingView: NSHostingView<FloatingCardView>?
    private var cancellables: Set<AnyCancellable> = []
    private var welcomeWindow: NSWindow?
    private var hoverTimer: Timer?
    private var hoverClearSince: TimeInterval?
    private var hiddenForHover = false
    private var panelSizingSignature: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        updatePanelForSession()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        clock.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.updatePanelForSession()
            }
            .store(in: &cancellables)

        clock.$cardSize
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] size in
                self?.apply(cardSize: size)
            }
            .store(in: &cancellables)

        clock.$cardStyle
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] style in
                self?.apply(cardStyle: style)
            }
            .store(in: &cancellables)

        // 开发调试：DAYPROGRESS_DEBUG_POPOVER=1 / settings 时额外打开一个无边框窗口展示面板，方便截图。
        if let debug = ProcessInfo.processInfo.environment["DAYPROGRESS_DEBUG_POPOVER"] {
            let hosting = NSHostingView(rootView: PopoverView(clock: clock, startsOnSettings: debug == "settings"))
            let fitting = hosting.fittingSize
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: fitting),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.title = "DayProgress · Panel"
            window.contentView = hosting
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.setFrameOrigin(NSPoint(x: 150, y: 120))
            window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshClock), name: NSWorkspace.didWakeNotification, object: nil
        )
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshClock), name: name, object: nil)
        }
        presentWelcomeIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - 首次启动引导

    /// 第一次打开时用一个轻量窗口介绍菜单栏、浮窗和退出入口，只出现一次。
    private func presentWelcomeIfNeeded() {
        guard !defaults.bool(forKey: DayClock.Key.hasSeenWelcome) else { return }
        defaults.set(true, forKey: DayClock.Key.hasSeenWelcome)

        let language = clock.language
        let hosting = NSHostingView(
            rootView: WelcomeView(language: language) { [weak self] in
                self?.welcomeWindow?.close()
            }
        )
        let size = hosting.fittingSize

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = language == .chinese ? "欢迎使用 DayProgress" : "Welcome to DayProgress"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = hosting
        window.center()
        window.delegate = self
        welcomeWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - 浮窗

    private func createPanel(clock: DayClock) {
        let contentSize = FloatingCardView.preferredSize(clock: clock)
        panelSizingSignature = sizingSignature
        let panel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = clock.cardStyle != .plain
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.acceptsMouseMovedEvents = false

        let container = NSView(frame: NSRect(origin: .zero, size: contentSize))
        container.autoresizingMask = [.width, .height]


        let hosting = NSHostingView(rootView: FloatingCardView(clock: clock))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        panel.contentView = container
        self.panel = panel
        self.hostingView = hosting
        apply(cardStyle: clock.cardStyle)

        restorePositionIfNeeded()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidMove(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
        )
    }

    private var sizingSignature: [String] {
        [String(describing: clock.cardSize), clock.percentText, clock.displayCaption, clock.cardSecondaryText]
    }

    private func apply(cardSize: CardSize) {
        guard let panel, let container = panel.contentView else { return }
        let newSize = FloatingCardView.preferredSize(clock: clock)
        panelSizingSignature = sizingSignature
        guard panel.frame.size != newSize else {
            effectView?.layer?.cornerRadius = cardSize.cornerRadius
            return
        }
        var frame = panel.frame
        let topRight = NSPoint(x: frame.maxX, y: frame.maxY)
        frame.size = newSize
        frame.origin = clampOrigin(
            NSPoint(x: topRight.x - newSize.width, y: topRight.y - newSize.height),
            size: newSize
        )
        panel.setFrame(frame, display: true)
        container.frame = NSRect(origin: .zero, size: newSize)
        effectView?.frame = container.bounds
        hostingView?.frame = container.bounds
        effectView?.layer?.cornerRadius = cardSize.cornerRadius
        persistPosition()
        panel.invalidateShadow()
    }

    func apply(cardStyle: CardStyle) {
        guard let panel, let container = panel.contentView else { return }
        if cardStyle == .glass {
            if effectView == nil {
                let effect = NSVisualEffectView(frame: container.bounds)
                effect.autoresizingMask = [.width, .height]
                effect.material = .hudWindow
                effect.blendingMode = .behindWindow
                effect.state = .active
                effect.wantsLayer = true
                effect.layer?.cornerRadius = clock.cardSize.cornerRadius
                effect.layer?.cornerCurve = .continuous
                effect.layer?.masksToBounds = true
                container.addSubview(effect, positioned: .below, relativeTo: hostingView)
                effectView = effect
            }
        } else {
            effectView?.removeFromSuperview()
            effectView = nil
        }
        panel.hasShadow = cardStyle != .plain
        panel.invalidateShadow()
    }

    private func updatePanelForSession() {
        let shouldShow = clock.showFloatingCard && !clock.isWindowComplete
        if !shouldShow && clock.isPositioningCard { clock.isPositioningCard = false }
        if shouldShow != (panel != nil) {
            setPanelVisible(shouldShow)
        }
        if panel != nil && panelSizingSignature != sizingSignature {
            apply(cardSize: clock.cardSize)
        }
        updatePositioningMode()
    }

    private func updatePositioningMode() {
        guard let panel = panel as? FloatingPanel else { return }
        if panel.isPositioning != clock.isPositioningCard {
            panel.isPositioning = clock.isPositioningCard
            if panel.isPositioning {
                stopHoverMonitoring()
                panel.orderFrontRegardless()
            } else {
                startHoverMonitoring()
            }
        }
    }

    func setPanelVisible(_ visible: Bool) {
        if visible {
            clock.refresh()
            if panel == nil { createPanel(clock: clock) }
            clampPanelIntoView()
            panel?.orderFrontRegardless()
            startHoverMonitoring()
        } else {
            stopHoverMonitoring()
            guard let panel else { return }
            persistPosition()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: panel)
            panel.orderOut(nil)
            panel.contentView = nil
            hostingView = nil
            effectView = nil
            panel.close()
            self.panel = nil
        }
    }

    private func startHoverMonitoring() {
        guard hoverTimer == nil, !clock.isPositioningCard else { return }
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(checkCardHover), userInfo: nil, repeats: true)
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        checkCardHover()
    }

    private func stopHoverMonitoring() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverClearSince = nil
        hiddenForHover = false
    }

    @objc private func checkCardHover() {
        guard let panel else { return }
        // Holding Option reveals the card and allows dragging even when hover hiding is active.
        if clock.isPositioningCard || NSEvent.modifierFlags.contains(.option) || (panel as? FloatingPanel)?.isDraggingCard == true {
            hoverClearSince = nil
            if hiddenForHover {
                hiddenForHover = false
                panel.orderFrontRegardless()
            }
            return
        }
        let pointer = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let hoverArea = panel.frame.insetBy(dx: -16, dy: -16)
        if hoverArea.contains(pointer) {
            hoverClearSince = nil
            if !hiddenForHover {
                hiddenForHover = true
                panel.orderOut(nil)
            }
        } else if hiddenForHover {
            // Require three continuous seconds outside the card before restoring it.
            if let clearSince = hoverClearSince {
                if now - clearSince >= 3 {
                    hiddenForHover = false
                    hoverClearSince = nil
                    panel.orderFrontRegardless()
                }
            } else {
                hoverClearSince = now
            }
        }
    }

    @objc private func refreshClock() {
        clock.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopHoverMonitoring()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    /// 屏幕变化 / 重新显示时把浮窗拉回可见区域，避免拖到屏幕外后找不回来。
    private func clampPanelIntoView() {
        guard let panel else { return }
        let origin = clampOrigin(panel.frame.origin, size: panel.frame.size)
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    @objc private func screenParametersChanged() {
        clampPanelIntoView()
    }

    // MARK: - 位置

    private func restorePositionIfNeeded() {
        guard let panel else { return }
        let size = panel.frame.size

        let hasTopRight = defaults.object(forKey: DayClock.Key.floatingTopRightX) != nil
            && defaults.object(forKey: DayClock.Key.floatingTopRightY) != nil
        let hasOrigin = defaults.object(forKey: DayClock.Key.floatingX) != nil
            && defaults.object(forKey: DayClock.Key.floatingY) != nil

        if hasTopRight {
            let topRight = NSPoint(
                x: defaults.double(forKey: DayClock.Key.floatingTopRightX),
                y: defaults.double(forKey: DayClock.Key.floatingTopRightY)
            )
            let origin = NSPoint(x: topRight.x - size.width, y: topRight.y - size.height)
            panel.setFrameOrigin(clampOrigin(origin, size: size))
        } else if hasOrigin {
            // 兼容旧版本保存的左下角坐标。
            let stored = NSPoint(
                x: defaults.double(forKey: DayClock.Key.floatingX),
                y: defaults.double(forKey: DayClock.Key.floatingY)
            )
            panel.setFrameOrigin(clampOrigin(stored, size: size))
        } else if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - size.width - 8,
                y: visible.maxY - size.height - 8
            )
            panel.setFrameOrigin(origin)
        }

        persistPosition()
    }

    private func clampOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let frame = NSRect(origin: origin, size: size)
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return origin }
        let margin: CGFloat = 8
        var point = origin
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - size.width - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - size.height - margin)
        point.x = min(max(point.x, minX), maxX)
        point.y = min(max(point.y, minY), maxY)
        return point
    }

    private func persistPosition() {
        guard let panel else { return }
        let frame = panel.frame
        defaults.set(frame.origin.x, forKey: DayClock.Key.floatingX)
        defaults.set(frame.origin.y, forKey: DayClock.Key.floatingY)
        defaults.set(frame.maxX, forKey: DayClock.Key.floatingTopRightX)
        defaults.set(frame.maxY, forKey: DayClock.Key.floatingTopRightY)
    }

    @objc private func panelDidMove(_ notification: Notification) {
        persistPosition()
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === welcomeWindow else { return }
        welcomeWindow = nil
    }
}
