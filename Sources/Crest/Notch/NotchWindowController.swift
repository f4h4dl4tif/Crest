import AppKit
import SwiftUI

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the transparent window that hosts the notch on one display, and decides
/// when it opens, closes and lets clicks through.
final class NotchWindowController {
    let screen: NSScreen
    let vm: NotchViewModel
    let panel: NotchPanel
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var previousApp: NSRunningApplication?
    private var holdCount = 0

    init(screen: NSScreen) {
        self.screen = screen
        vm = NotchViewModel(screen: screen)
        let size = NotchViewModel.windowSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        panel = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: NotchRootView().environmentObject(vm))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func tearDown() {
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: Opening & closing

    func open(tool: ToolID? = nil, makeKey: Bool = false) {
        cancelTimers()
        if let tool { vm.select(tool) }
        if !vm.isOpen, let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            previousApp = front
        }
        vm.setOpen(true)
        panel.ignoresMouseEvents = false
        if makeKey { panel.makeKey() }
    }

    func close() {
        cancelTimers()
        guard vm.isOpen else { return }
        vm.pinned = false
        vm.setOpen(false)
        if panel.isKeyWindow {
            panel.resignKey()
            previousApp?.activate()
        }
        previousApp = nil
        // The panel's views are gone once the close animation ends; return their memory.
        MemoryRelief.soon(after: 1.5)
    }

    func toggle() { vm.isOpen ? close() : open(makeKey: true) }

    func hold(_ on: Bool) { holdCount = max(0, holdCount + (on ? 1 : -1)) }

    private func cancelTimers() {
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
    }

    // MARK: Mouse tracking

    /// Called for every mouse move/drag anywhere on screen.
    func mouseMoved(to p: NSPoint, dragging: Bool) {
        let settings = AppSettings.shared
        if dragging, !vm.isOpen, WindowSnapper.shared.isWindowDrag {
            handleWindowDrag(at: p)
            return
        }
        if vm.isOpen {
            let inside = vm.hitRect(expandedBy: 8).contains(p)
            panel.ignoresMouseEvents = !inside
            if inside || vm.pinned || holdCount > 0 {
                closeWork?.cancel(); closeWork = nil
            } else if closeWork == nil, settings.openMode == .hover || dragging {
                let w = DispatchWorkItem { [weak self] in self?.close() }
                closeWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
            }
        } else {
            let inside = vm.triggerRect().contains(p)
            panel.ignoresMouseEvents = !inside
            if vm.hovering != inside {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { vm.hovering = inside }
            }
            // While a banner is showing, hovering must not open the panel (so its button can be clicked).
            if inside && ((settings.openMode == .hover && !vm.bannerActive) || dragging) {
                if openWork == nil {
                    let w = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.openWork = nil
                        self.open(tool: dragging ? .shelf : nil)
                    }
                    openWork = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + (dragging ? 0.05 : settings.hoverDelay), execute: w)
                }
            } else {
                openWork?.cancel(); openWork = nil
            }
        }
    }

    // MARK: Window snapping

    private func handleWindowDrag(at p: NSPoint) {
        let f = screen.frame
        let snap = NotchViewModel.snapSize
        let pickerWidth = snap.width
        let pickerHeight = vm.notch.height + snap.height
        let zoneRect = NSRect(x: f.midX - pickerWidth / 2 - 20, y: f.maxY - pickerHeight - 40,
                              width: pickerWidth + 40, height: pickerHeight + 40)
        let near = vm.snapping ? zoneRect.contains(p) : vm.triggerRect().insetBy(dx: -30, dy: -20).contains(p)
        if near != vm.snapping {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                vm.snapping = near
                if !near { vm.snapZone = nil }
            }
        }
        guard near else { return }
        let inner = pickerWidth - 24
        let x = p.x - (f.midX - pickerWidth / 2 + 12)
        let index = Int((x / inner) * CGFloat(SnapZone.allCases.count))
        let zone = SnapZone.allCases[min(max(index, 0), SnapZone.allCases.count - 1)]
        if vm.snapZone != zone {
            vm.snapZone = zone
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    func mouseUp(at p: NSPoint) {
        guard vm.snapping else { return }
        WindowSnapper.shared.mouseUp(zone: vm.snapZone, on: screen)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            vm.snapping = false
            vm.snapZone = nil
        }
    }

    /// A click somewhere on screen (outside our windows when it comes from the global monitor).
    func mouseDown(at p: NSPoint) {
        guard vm.isOpen, !vm.pinned, holdCount == 0 else { return }
        if !vm.hitRect(expandedBy: 4).contains(p) { close() }
    }
}
