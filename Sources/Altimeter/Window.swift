import AppKit
import SwiftUI

enum DeckLayout {
    static let stageWidth: CGFloat = 468
    static let cardWidth: CGFloat = 356
    static let spineStep: CGFloat = 28
    static let peelRunway: CGFloat = 152
    static let rightPad: CGFloat = 22
    static let topPad: CGFloat = 10
    static let bottomPad: CGFloat = 28
    static let canvasWidth: CGFloat = peelRunway + stageWidth + rightPad
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {} // Esc stops some on-screen agents, so it must not close this
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), let delegate = NSApp.delegate as? AppDelegate {
            switch event.charactersIgnoringModifiers {
            case "+", "=": delegate.zoomIn(); return true
            case "-", "_": delegate.zoomOut(); return true
            case "0": delegate.zoomReset(); return true
            case "n", "N":
                delegate.store.openQuickCapture()
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var panel: FloatingPanel!
    let store = Store()
    var updater: AppUpdater!
    var grab: NSPoint? // where the pointer holds the window, from its corner
    var showStats = false
    private var scrollMonitor: Any?
    private var keyMonitor: Any?

    func drag() {
        let mouse = NSEvent.mouseLocation, corner = panel.frame.origin
        let hold = grab ?? NSPoint(x: mouse.x - corner.x, y: mouse.y - corner.y)
        grab = hold
        panel.setFrameOrigin(NSPoint(x: mouse.x - hold.x, y: mouse.y - hold.y))
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        // Clean up superseded v1 window frame preference key automatically.
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame Window")
        updater = AppUpdater()

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = DeckLayout.canvasWidth * zoom
        let height = desiredHeight() * zoom
        panel = FloatingPanel(
            contentRect: NSRect(x: screen.maxX - width - 8, y: screen.maxY - height - 10, width: width, height: height),
            styleMask: [.borderless, .miniaturizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = launchConfig.pinnedDeckLabel.map { "Altimeter — \($0)" } ?? "Altimeter"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // per-card shadows in SwiftUI so transparent space has zero rectangle/ghost
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: Zoomed(store: store, updater: updater))
        let autosave = launchConfig.pinnedDeckID.map { "WindowDeckV2-\($0)" } ?? "WindowDeckV2"
        panel.setFrameAutosaveName(autosave)

        // Ensure saved frame has the exact locked canvas width & current height from the top edge
        syncFrame(animate: false)
        installMonitors()
        updater.startDailyChecks()

        // Empty queue stays completely off screen until a task arrives or the Dock icon is clicked.
        let openCount = store.showDeckBar ? store.totalOpenAcrossDecks : store.waitingOnYou
        if openCount > 0 || !store.banners.isEmpty {
            panel.orderFrontRegardless()
            store.setPanelVisible(true)
        } else {
            panel.orderOut(nil)
            store.setPanelVisible(false)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        updater?.stopDailyChecks()
        store.shutdown()
        if let m = scrollMonitor {
            NSEvent.removeMonitor(m)
            scrollMonitor = nil
        }
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        NSApp.dockTile.badgeLabel = nil
    }

    private func installMonitors() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            guard !self.store.quickCaptureOpen, !self.store.collapsed, self.store.deckItems.count > 1 else { return event }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let hasTouchPhase = event.phase != []

            // Ignore post-lift momentum so one swipe never double-shuffles; consume only horizontal momentum.
            if event.momentumPhase != [] {
                return abs(dx) > abs(dy) * 1.15 ? nil : event
            }

            if event.phase == .ended || event.phase == .cancelled {
                let wasDragging = self.store.isDraggingCard
                DispatchQueue.main.async { self.store.handleHorizontalScroll(deltaX: 0, hasTouchPhase: true, isEnding: true) }
                return wasDragging ? nil : event
            }

            // While already holding a horizontal pull, keep tracking horizontal adjustments cleanly without triggering vertical scroll.
            if self.store.isDraggingCard && abs(dx) > 0.1 && abs(dx) >= abs(dy) * 0.6 {
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.36 : 10.0
                DispatchQueue.main.async { self.store.handleHorizontalScroll(deltaX: dx * scale, hasTouchPhase: hasTouchPhase, isEnding: false) }
                return nil
            }

            // Strictly horizontal-only to start a pull; let vertical scrolling pass through untouched.
            if abs(dx) > abs(dy) * 1.15 && abs(dx) > 0.4 {
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.36 : 10.0
                DispatchQueue.main.async { self.store.handleHorizontalScroll(deltaX: dx * scale, hasTouchPhase: hasTouchPhase, isEnding: false) }
                return nil
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if self.panel.firstResponder is NSTextView { return event }
            if !self.store.quickCaptureOpen && !self.store.collapsed {
                if event.keyCode == 124 { // Right arrow
                    self.store.shuffleStep(forward: true)
                    return nil
                } else if event.keyCode == 123 { // Left arrow
                    self.store.shuffleStep(forward: false)
                    return nil
                }
            }
            return event
        }
    }

    func desiredHeight() -> CGFloat {
        let topBottom = DeckLayout.topPad + DeckLayout.bottomPad
        if store.quickCaptureOpen {
            let attExtra: CGFloat = store.draftAttachments.isEmpty ? 0 : 48
            return topBottom + 236 + attExtra
        }
        let deckBarH: CGFloat = store.showDeckBar ? 31 : 0
        let bannerH: CGFloat = store.banners.isEmpty ? 0 : 38
        let statsH: CGFloat = showStats ? 164 : 0
        let capH: CGFloat = 36 + deckBarH + bannerH
        if store.collapsed || store.deckItems.isEmpty {
            return topBottom + capH + statsH
        }
        let details = UserDefaults.standard.bool(forKey: "details")
        let deckH: CGFloat = details ? 410 : 228
        return topBottom + capH + 6 + statsH + deckH
    }

    /// Grows and shrinks strictly from the top edge while keeping width locked at `DeckLayout.canvasWidth * zoom`.
    func syncFrame(animate: Bool = true) {
        guard let panel else { return }
        var f = panel.frame
        let top = f.maxY
        let right = f.maxX
        let targetW = DeckLayout.canvasWidth * zoom
        let targetH = desiredHeight() * zoom
        f.size = NSSize(width: targetW, height: targetH)
        f.origin.x = right - targetW
        f.origin.y = top - targetH
        if let s = (panel.screen ?? NSScreen.main)?.visibleFrame {
            f.origin.x = max(s.minX, min(f.origin.x, s.maxX - f.width))
            f.origin.y = max(s.minY, min(f.origin.y, s.maxY - f.height))
        }
        if abs(f.width - panel.frame.width) > 0.5 || abs(f.height - panel.frame.height) > 0.5 || abs(f.origin.y - panel.frame.origin.y) > 0.5 {
            panel.setFrame(f, display: true, animate: animate)
        }
    }

    func revealForContent() {
        syncFrame(animate: false)
        panel?.orderFrontRegardless()
        store.setPanelVisible(true)
        store.syncMergedPRsIfNeeded()
    }

    func revealForCapture() {
        syncFrame(animate: false)
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        store.setPanelVisible(true)
    }

    var zoom: CGFloat { UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1 }
    @objc func zoomIn() { setZoom(zoom + 0.1) }
    @objc func zoomOut() { setZoom(zoom - 0.1) }
    @objc func zoomReset() { setZoom(1) }

    /// The window scales cleanly from its top-right corner and stays on screen.
    private func setZoom(_ wanted: CGFloat) {
        let old = zoom, new = min(max((wanted * 10).rounded() / 10, 0.7), 1.8)
        guard new != old else { return }
        UserDefaults.standard.set(Double(new), forKey: "zoom")
        syncFrame(animate: false)
    }

    func ring() {
        revealForContent()
        NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: true)?.play()
    }

    /// The minus button, Cmd+M, or auto-hide when empty. An agent that called keeps waiting until Continue.
    @objc func hideWindow() {
        panel?.orderOut(nil)
        store.setPanelVisible(false)
    }

    @MainActor @objc func checkForUpdates() {
        revealForCapture()
        updater?.revealRequested = true
        updater?.check()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    /// Clicking Altimeter in the Dock:
    /// - When 0 tasks & 0 banners -> jumps straight into Quick Capture (type, Cmd+V paste, or voice).
    /// - Otherwise -> toggles window visibility.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let openCount = store.showDeckBar ? store.totalOpenAcrossDecks : store.waitingOnYou
        if openCount == 0 && store.banners.isEmpty {
            if panel.isVisible && store.quickCaptureOpen {
                store.closeQuickCapture()
            } else {
                store.openQuickCapture()
            }
            return false
        }
        if panel.isVisible {
            hideWindow()
        } else {
            revealForContent()
        }
        return false
    }
}
