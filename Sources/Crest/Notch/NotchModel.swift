import SwiftUI
import AppKit

/// The notch outline: concave "ears" at the top that blend into the menu bar,
/// straight sides, and rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = bottomRadius
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Per-display state of the notch panel.
final class NotchViewModel: ObservableObject {
    let screen: NSScreen
    @Published private(set) var isOpen = false
    @Published var pinned = false
    @Published var showingSettings = false
    @Published var selected: ToolID
    @Published var dropTargeted = false
    @Published var hovering = false
    /// Width of the live-activity wings on the closed notch (0 when none).
    @Published var wingWidth: CGFloat = 0
    /// A banner (calendar alert, device, message) is showing under the closed notch.
    @Published var bannerActive = false
    /// A window is being dragged onto the notch: show the snap picker.
    @Published var snapping = false
    @Published var snapZone: SnapZone?

    static let bannerHeight: CGFloat = 52
    static let snapSize = CGSize(width: 500, height: 92)

    /// The window is always this size; only the black shape inside it animates.
    static let windowSize = CGSize(width: 900, height: 470)
    static let headerExtra: CGFloat = 4
    static let tabBarHeight: CGFloat = 44

    init(screen: NSScreen) {
        self.screen = screen
        let settings = AppSettings.shared
        selected = settings.visibleTools.contains(settings.lastTool) ? settings.lastTool : (settings.visibleTools.first ?? .home)
    }

    var notch: CGSize { screen.notchSize }
    var headerHeight: CGFloat { max(notch.height, 30) + NotchViewModel.headerExtra }
    var panelSize: PanelSize { AppSettings.shared.panelSize(for: screen) }

    var topRadius: CGFloat { isOpen || bannerActive || snapping ? 14 : 6 }
    var bottomRadius: CGFloat { isOpen ? 28 : (bannerActive || snapping ? 22 : 12) }

    var openSize: CGSize {
        let d = panelSize.dims
        return CGSize(width: d.width, height: headerHeight + d.height + NotchViewModel.tabBarHeight + 10)
    }

    var closedSize: CGSize {
        if snapping {
            return CGSize(width: NotchViewModel.snapSize.width, height: notch.height + NotchViewModel.snapSize.height)
        }
        if bannerActive {
            return CGSize(width: max(notch.width + 250, 430), height: notch.height + NotchViewModel.bannerHeight)
        }
        return CGSize(width: notch.width + topRadius * 2 + wingWidth * 2 + (hovering && !isOpen ? 16 : 0),
               height: notch.height + (hovering && !isOpen ? 3 : 0))
    }

    var currentSize: CGSize { isOpen ? openSize : closedSize }

    /// Visible shape in screen coordinates, used for hover detection and click-through.
    func hitRect(expandedBy pad: CGFloat = 0) -> NSRect {
        let s = currentSize
        let f = screen.frame
        return NSRect(x: f.midX - s.width / 2 - pad, y: f.maxY - s.height - pad, width: s.width + pad * 2, height: s.height + pad)
    }

    /// The area that triggers opening while closed (the notch plus a little slack).
    func triggerRect() -> NSRect {
        let s = closedSize
        let f = screen.frame
        let w = max(s.width, notch.width + 40)
        return NSRect(x: f.midX - w / 2, y: f.maxY - s.height - 6, width: w, height: s.height + 6)
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: open ? 0.78 : 0.92)) {
            isOpen = open
            if !open { showingSettings = false; hovering = false }
        }
        if open && AppSettings.shared.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    func select(_ tool: ToolID) {
        withAnimation(.snappy(duration: 0.25)) {
            selected = tool
            showingSettings = false
        }
        AppSettings.shared.lastTool = tool
    }
}
