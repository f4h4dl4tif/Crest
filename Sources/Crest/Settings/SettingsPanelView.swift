import SwiftUI
import UniformTypeIdentifiers

/// Settings live inside the notch: tool order and visibility, opening behaviour,
/// panel size per display, shortcut and general options.
struct SettingsPanelView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var settings = AppSettings.shared
    @State private var page: Page = .tools

    enum Page: Hashable { case tools, behaviour, displays, general }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                navItem(.tools, "Tools", "square.grid.2x2")
                navItem(.behaviour, "Behaviour", "cursorarrow.motionlines")
                navItem(.displays, "Displays", "display.2")
                navItem(.general, "General", "gearshape")
                Spacer()
                Text("Crest 1.0").font(.system(size: 10)).foregroundStyle(Palette.tertiary).padding(.leading, 8)
            }
            .frame(width: 128)

            ScrollView(showsIndicators: false) {
                Group {
                    switch page {
                    case .tools: ToolsSettings()
                    case .behaviour: BehaviourSettings()
                    case .displays: DisplaySettings()
                    case .general: GeneralSettings()
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private func navItem(_ p: Page, _ title: String, _ symbol: String) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { page = p } } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 16)
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
            }
            .foregroundStyle(page == p ? Palette.text : Palette.secondary)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(page == p ? Palette.cardHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Tools: drag to reorder, toggle visibility

private struct ToolsSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var dragging: ToolID?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 6)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(text: "Drag to reorder · click to show or hide")
                Spacer()
                Button("Reset") {
                    withAnimation { settings.toolOrder = ToolID.allCases; settings.hiddenTools = [] }
                }
                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(settings.toolOrder) { tool in
                    tile(tool)
                        .onDrag {
                            dragging = tool
                            return NSItemProvider(object: tool.rawValue as NSString)
                        }
                        .onDrop(of: [.text], delegate: ReorderDelegate(target: tool, dragging: $dragging))
                }
            }
        }
    }

    private func tile(_ tool: ToolID) -> some View {
        let hidden = settings.hiddenTools.contains(tool)
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                if hidden { settings.hiddenTools.remove(tool) }
                else if settings.visibleTools.count > 1 { settings.hiddenTools.insert(tool) }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                Image(systemName: tool.symbol).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hidden ? Palette.tertiary : Palette.text).frame(width: 16)
                Text(tool.title).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hidden ? Palette.tertiary : Palette.text).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: hidden ? "eye.slash" : "eye").font(.system(size: 10))
                    .foregroundStyle(hidden ? Palette.tertiary : Palette.accent)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.card))
            .opacity(dragging == tool ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tool.blurb)
    }
}

private struct ReorderDelegate: DropDelegate {
    let target: ToolID
    @Binding var dragging: ToolID?

    func dropEntered(info: DropInfo) {
        let settings = AppSettings.shared
        guard let d = dragging, d != target,
              let from = settings.toolOrder.firstIndex(of: d),
              let to = settings.toolOrder.firstIndex(of: target) else { return }
        withAnimation(.snappy(duration: 0.2)) {
            settings.toolOrder.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

// MARK: - Behaviour

private struct BehaviourSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var axTrusted = Accessibility.isTrusted
    @State private var snapping = WindowSnapper.shared.enabled {
        didSet { WindowSnapper.shared.enabled = snapping }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Open the panel on") {
                PillTabs(selection: $settings.openMode, options: [(.hover, "Hover"), (.click, "Click")], compact: true)
            }
            if settings.openMode == .hover {
                row("Hover delay") {
                    HStack {
                        Slider(value: $settings.hoverDelay, in: 0...0.8).frame(width: 140).controlSize(.small)
                        Text(String(format: "%.2fs", settings.hoverDelay)).font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(Palette.secondary).frame(width: 38)
                    }
                }
            }
            row("Keyboard shortcut") {
                Button { recording ? stopRecording() : startRecording() } label: {
                    Text(recording ? "Press keys…" : settings.hotKey.display)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(recording ? Palette.accent : Palette.text)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.card))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(recording ? Palette.accent : .clear))
                }
                .buttonStyle(.plain)
            }
            row("Closed notch shows") {
                PillTabs(selection: $settings.closedStyle, options: ClosedStyle.allCases.map { ($0, $0.title) }, compact: true)
            }
            row("Snap windows by dragging them to the notch") {
                HStack(spacing: 8) {
                    if snapping && !axTrusted {
                        Button("Grant Accessibility") { Accessibility.requestIfNeeded(); Accessibility.openSettings() }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                    }
                    Toggle("", isOn: $snapping).toggleStyle(.switch).controlSize(.mini)
                }
            }
            row("Haptic feedback on open") { Toggle("", isOn: $settings.haptics).toggleStyle(.switch).controlSize(.mini) }
            Text("Press Esc to close the panel. The pin keeps it open while you work.")
                .font(.system(size: 11)).foregroundStyle(Palette.tertiary)
        }
        .onDisappear { stopRecording() }
        .onChange(of: snapping) { _, on in
            WindowSnapper.shared.enabled = on
            if on && !Accessibility.isTrusted { Accessibility.requestIfNeeded() }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in axTrusted = Accessibility.isTrusted }
    }

    private func startRecording() {
        recording = true
        HotKeyManager.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stopRecording(); return nil }
            let mods = HotKeySpec.carbon(from: e.modifierFlags)
            guard mods != 0 else { return nil } // require at least one modifier
            settings.hotKey = HotKeySpec(keyCode: UInt32(e.keyCode), carbonModifiers: mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyManager.shared.register(settings.hotKey) }
        recording = false
    }
}

// MARK: - Displays

private struct DisplaySettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisplayMap()
                .frame(height: 92)
            row("Show the notch on") {
                Picker("", selection: $settings.displayMode) {
                    ForEach(DisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 190).controlSize(.small)
            }
            SectionLabel(text: "Panel size")
            ForEach(NSScreen.screens, id: \.crestKey) { screen in
                row(screen.localizedName + (screen.hasNotch ? " (notch)" : "")) {
                    PillTabs(selection: Binding(get: { settings.panelSize(for: screen) },
                                                set: { settings.setPanelSize($0, for: screen) }),
                             options: PanelSize.allCases.map { ($0, $0.title) }, compact: true)
                }
            }
        }
    }
}

/// A small picture of the connected displays, arranged as in System Settings.
private struct DisplayMap: View {
    var body: some View {
        GeometryReader { geo in
            let screens = NSScreen.screens
            let union = screens.reduce(NSRect.null) { $0.union($1.frame) }
            let scale = min(geo.size.width / max(union.width, 1), geo.size.height / max(union.height, 1)) * 0.9
            let ox = (geo.size.width - union.width * scale) / 2
            let oy = (geo.size.height - union.height * scale) / 2
            ZStack(alignment: .topLeading) {
                ForEach(screens, id: \.crestKey) { s in
                    let r = s.frame
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.purple.opacity(0.5), Palette.accent.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                        .overlay(alignment: .top) {
                            Capsule().fill(Color.black).frame(width: max(10, s.notchSize.width * scale), height: 4)
                        }
                        .overlay(Text(s.localizedName).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.85)).padding(4), alignment: .bottomLeading)
                        .frame(width: r.width * scale, height: r.height * scale)
                        .offset(x: ox + (r.minX - union.minX) * scale, y: oy + (union.maxY - r.maxY) * scale)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius).fill(Palette.card))
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Your name (for the greeting)") {
                TextField("", text: $settings.userName).textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Palette.card)).frame(width: 160)
            }
            row("Open at login") { Toggle("", isOn: $settings.launchAtLogin).toggleStyle(.switch).controlSize(.mini) }
            row("Data folder") {
                SecondaryButton(title: "Show in Finder", symbol: "folder") { NSWorkspace.shared.open(Store.directory) }
            }
            Text("Crest never phones home. API keys are kept in your Keychain, everything else stays in the data folder on this Mac.")
                .font(.system(size: 11)).foregroundStyle(Palette.tertiary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                SecondaryButton(title: "Quit Crest", symbol: "power") { NSApp.terminate(nil) }
            }
        }
    }
}

@ViewBuilder
private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    HStack {
        Text(title).font(.system(size: 12)).foregroundStyle(Palette.text)
        Spacer()
        content()
    }
    .padding(.horizontal, 10).padding(.vertical, 7)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.card))
}
