import AppKit
import SwiftUI

@main
enum CrestMain {
    static func main() {
        if Snapshot.runIfRequested() { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [NotchWindowController] = []
    private var statusItem: NSStatusItem?
    private var monitors: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindows()
        installMonitors()
        installStatusItem()

        let commands = PanelCommands.shared
        commands.open = { [weak self] tool in self?.activeController?.open(tool: tool, makeKey: true) }
        commands.close = { [weak self] in self?.controllers.forEach { $0.close() } }
        commands.setHold = { [weak self] on in self?.controllers.forEach { $0.hold(on) } }

        HotKeyManager.shared.action = { [weak self] in self?.activeController?.toggle() }
        HotKeyManager.shared.register(AppSettings.shared.hotKey)

        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .crestDisplaysChanged, object: nil)
        // Keep the panel open while a context menu or pop-up menu from it is showing.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.controllers.forEach { $0.hold(true) }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.controllers.forEach { $0.hold(false) }
        }

        Notifier.requestAuthorization()
        Services.startBackground()
    }

    /// The controller on the screen the mouse is on (falls back to the first one).
    private var activeController: NotchWindowController? {
        let p = NSEvent.mouseLocation
        return controllers.first { $0.screen.frame.contains(p) } ?? controllers.first
    }

    // MARK: Windows

    @objc private func rebuild() {
        DispatchQueue.main.async { self.buildWindows() }
    }

    private func buildWindows() {
        controllers.forEach { $0.tearDown() }
        controllers = targetScreens().map { NotchWindowController(screen: $0) }
    }

    private func targetScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        switch AppSettings.shared.displayMode {
        case .all: return screens
        case .main: return [NSScreen.screens.first].compactMap { $0 }
        case .notched:
            if let notched = screens.first(where: \.hasNotch) { return [notched] }
            if let builtIn = screens.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) { return [builtIn] }
            return [screens.first].compactMap { $0 }
        }
    }

    // MARK: Mouse & keyboard

    private func installMonitors() {
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: moveMask) { [weak self] e in
            if e.type == .leftMouseDragged { WindowSnapper.shared.mouseDragged() }
            self?.dispatchMove(dragging: e.type == .leftMouseDragged)
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: moveMask) { [weak self] e in
            self?.dispatchMove(dragging: e.type == .leftMouseDragged)
            return e
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let p = NSEvent.mouseLocation
            self?.controllers.forEach { $0.mouseDown(at: p) }
            WindowSnapper.shared.mouseDown(at: p)
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            let p = NSEvent.mouseLocation
            self?.controllers.forEach { $0.mouseUp(at: p) }
            WindowSnapper.shared.reset()
        } as Any)
        // Esc closes the panel when it has keyboard focus.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53, let self, self.controllers.contains(where: { $0.vm.isOpen }) {
                self.controllers.forEach { $0.close() }
                return nil
            }
            return e
        } as Any)
    }

    private func dispatchMove(dragging: Bool) {
        let p = NSEvent.mouseLocation
        controllers.forEach { $0.mouseMoved(to: p, dragging: dragging) }
    }

    // MARK: Menu bar item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Crest")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Panel  (\(AppSettings.shared.hotKey.display))", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Crest", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openPanel() { controllers.first?.open(makeKey: true) }

    @objc private func openSettings() {
        guard let c = controllers.first else { return }
        c.open(makeKey: true)
        c.vm.pinned = true
        withAnimation { c.vm.showingSettings = true }
    }
}

/// Background services that should run whether or not the panel is open
/// (clipboard watching, music polling, timers, sales polling). Tools register
/// their starters here so the app delegate doesn't need to know about each one.
enum Services {
    static var starters: [() -> Void] = []
    static func startBackground() {
        BackgroundServices.registerAll()
        starters.forEach { $0() }
    }
}
