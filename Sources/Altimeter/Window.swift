import AppKit
import SwiftUI

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {} // Esc stops some on-screen agents, so it must not close this
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), let delegate = NSApp.delegate as? AppDelegate {
            switch event.charactersIgnoringModifiers {
            case "+", "=": delegate.zoomIn(); return true
            case "-", "_": delegate.zoomOut(); return true
            case "0": delegate.zoomReset(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: FloatingPanel!
    let store = Store()
    var grab: NSPoint? // where the pointer holds the window, from its corner
    func drag() {
        let mouse = NSEvent.mouseLocation, corner = panel.frame.origin
        let hold = grab ?? NSPoint(x: mouse.x - corner.x, y: mouse.y - corner.y)
        grab = hold
        panel.setFrameOrigin(NSPoint(x: mouse.x - hold.x, y: mouse.y - hold.y))
    }
    func applicationDidFinishLaunching(_ note: Notification) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height: CGFloat = UserDefaults.standard.bool(forKey: "details") ? 620 : 380
        panel = FloatingPanel(contentRect: NSRect(x: screen.maxX - 350, y: screen.maxY - height - 10, width: 340, height: height),
                              styleMask: [.borderless, .miniaturizable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Altimeter"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: Zoomed(store: store))
        panel.setFrameAutosaveName("Window")
        panel.setFrame(NSRect(origin: panel.frame.origin, size: windowWillResize(panel, to: panel.frame.size)), display: false) // it may have been saved too small
        panel.orderFrontRegardless()
    }
    // Grows and shrinks from the top edge, so the header stays where it was.
    func resize(_ details: Bool) {
        var f = panel.frame
        let height: CGFloat = (details ? 620 : 380) * zoom
        f.origin.y += f.height - height
        f.size.height = height
        if let s = panel.screen?.visibleFrame, f.minY < s.minY { f.origin.y = s.minY }
        panel.setFrame(f, display: true, animate: true)
    }
    /// panel.minSize doesn't last, because the SwiftUI view resets it to zero when it draws.
    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        NSSize(width: max(size.width, 340 * zoom), height: max(size.height, 260 * zoom))
    }
    var zoom: CGFloat { UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1 }
    @objc func zoomIn() { setZoom(zoom + 0.1) }
    @objc func zoomOut() { setZoom(zoom - 0.1) }
    @objc func zoomReset() { setZoom(1) }
    /// The window grows with the text, from its top left corner, and stays on the screen.
    private func setZoom(_ wanted: CGFloat) {
        let old = zoom, new = min(max((wanted * 10).rounded() / 10, 0.7), 2)
        guard new != old else { return }
        UserDefaults.standard.set(Double(new), forKey: "zoom")
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: f.width * new / old, height: f.height * new / old)
        if let s = panel.screen?.visibleFrame {
            f.size = NSSize(width: min(f.width, s.width), height: min(f.height, s.height))
            f.origin.x = max(s.minX, min(f.minX, s.maxX - f.width))
            f.origin.y = max(s.minY, min(top - f.height, s.maxY - f.height))
        } else { f.origin.y = top - f.height }
        panel.setFrame(f, display: true)
    }
    func ring() {
        panel.orderFrontRegardless()
        NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: true)?.play()
    }
    /// The minus button and Cmd+M. An agent that called keeps waiting until Continue.
    @objc func hideWindow() { panel.orderOut(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        return false
    }
}
