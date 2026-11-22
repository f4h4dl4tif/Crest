import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Background work for the productivity tools (clipboard watcher, shelf retention).
enum ProductivityServices {
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        ClipboardStore.shared.startWatching()
        ShelfStore.shared.startCleanup()
        // Warm caches in the background so the tabs open instantly.
        DispatchQueue.global(qos: .utility).async {
            _ = EmojiCatalog.all
        }
        ShortcutsStore.shared.refreshIfStale()
        CurrencyRates.shared.refreshIfStale()
    }
}

// MARK: - Shared UI pieces

/// Small capsule filter chip ("All", "Pinned", "Text"…).
struct ProdChip: View {
    let title: String
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)) }
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Color.black : (hover ? Palette.text : Palette.secondary))
            .padding(.horizontal, 9).padding(.vertical, 4.5)
            .background(Capsule().fill(selected ? Color.white : (hover ? Palette.cardHover : Palette.card)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: selected)
    }
}

/// A transient confirmation pill ("Copied 😀") shown over a tool.
struct ToastPill: View {
    let text: String
    var symbol: String = "checkmark.circle.fill"
    var tint: Color = Palette.green
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(Color(white: 0.16)))
        .overlay(Capsule().strokeBorder(Palette.stroke))
        .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
    }
}

/// Holds a toast message and clears it after a moment.
final class ToastModel: ObservableObject {
    struct Toast: Equatable { var id = UUID(); var text: String; var symbol: String; var tint: Color }
    @Published private(set) var current: Toast?

    func show(_ text: String, symbol: String = "checkmark.circle.fill", tint: Color = Palette.green, seconds: Double = 1.4) {
        let t = Toast(text: text, symbol: symbol, tint: tint)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { current = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.current?.id == t.id else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.current = nil }
        }
    }
}

extension View {
    /// Overlays the toast at the bottom center.
    func toast(_ model: ToastModel) -> some View {
        overlay(alignment: .bottom) {
            if let t = model.current {
                ToastPill(text: t.text, symbol: t.symbol, tint: t.tint)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
    }

    /// Apply to popover content: keeps the notch panel open while the popover is visible.
    func holdsPanel() -> some View {
        onAppear { PanelCommands.shared.setHold(true) }
            .onDisappear { PanelCommands.shared.setHold(false) }
    }
}

/// Small helpers shared by the file-based tools.
enum ProdFiles {
    /// Returns `url` or "name 2.ext", "name 3.ext"… so nothing is overwritten.
    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// Loads file URLs from drop providers and calls back on the main queue.
    static func loadURLs(_ providers: [NSItemProvider], done: @escaping ([URL]) -> Void) {
        var urls: [(Int, URL)] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for (i, p) in providers.enumerated() where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append((i, url)); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let ordered = urls.sorted { $0.0 < $1.0 }.map(\.1)
            if !ordered.isEmpty { done(ordered) }
        }
    }

    static func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Runs an open panel with the notch held open.
    static func chooseFiles(types: [UTType], multiple: Bool = true, directory: URL? = nil, prompt: String = "Choose") -> [URL] {
        PanelCommands.shared.setHold(true)
        defer { PanelCommands.shared.setHold(false) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        panel.prompt = prompt
        if let directory { panel.directoryURL = directory }
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// Exposes an NSView so AppKit pickers (sharing) can anchor to a SwiftUI control.
final class ViewAnchor {
    weak var view: NSView?
}

struct AnchorReader: NSViewRepresentable {
    let anchor: ViewAnchor
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        anchor.view = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

/// Shows the macOS share sheet for files, keeping the panel open while it is up.
final class SharePresenter: NSObject, NSSharingServicePickerDelegate {
    static let shared = SharePresenter()
    private var holding = false

    func show(_ items: [Any], from anchor: ViewAnchor) {
        guard let view = anchor.view, !items.isEmpty else { return }
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        setHold(true)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        // Keep holding briefly so the chosen service's UI can appear.
        DispatchQueue.main.asyncAfter(deadline: .now() + (service == nil ? 0 : 1.5)) { self.setHold(false) }
    }

    private func setHold(_ on: Bool) {
        guard holding != on else { return }
        holding = on
        PanelCommands.shared.setHold(on)
    }
}

/// A relative "edited just now" style label.
enum ProdRelative {
    static func edited(_ date: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(date)
        if s < 45 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: now)
    }
}

/// A destructive button that asks for a second click ("Delete?") instead of an alert,
/// which works better inside the borderless notch panel.
struct ConfirmButton: View {
    let symbol: String
    let title: String
    var confirmTitle: String = "Delete?"
    var size: CGFloat = 22
    let action: () -> Void
    @State private var armed = false
    @State private var hover = false

    var body: some View {
        Button {
            if armed { armed = false; action() } else {
                withAnimation(.snappy(duration: 0.18)) { armed = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    withAnimation(.snappy(duration: 0.18)) { armed = false }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold))
                if armed { Text(confirmTitle).font(.system(size: 11, weight: .semibold)) }
                else if !title.isEmpty { Text(title).font(.system(size: 11, weight: .medium)) }
            }
            .foregroundStyle(armed ? Color.white : (hover ? Palette.text : Palette.secondary))
            .padding(.horizontal, (armed || !title.isEmpty) ? 8 : 0)
            .frame(minWidth: size, minHeight: size)
            .background(Capsule().fill(armed ? Palette.red.opacity(0.9) : (hover ? Palette.cardHover : Color.clear)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
