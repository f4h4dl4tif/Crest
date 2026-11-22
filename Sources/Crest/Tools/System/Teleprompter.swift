import SwiftUI
import AppKit

// MARK: - Model

final class TeleprompterModel: ObservableObject {
    static let shared = TeleprompterModel()

    private struct Saved: Codable {
        var script: String
        var wpm: Double
        var fontSize: Double
        var mirrored: Bool
        var width: Double?
    }

    @Published var script: String { didSet { scheduleSave() } }
    /// Reading speed in words per minute.
    @Published var wpm: Double { didSet { scheduleSave() } }
    @Published var fontSize: Double { didSet { scheduleSave() } }
    @Published var mirrored: Bool { didSet { scheduleSave() } }
    @Published var width: Double { didSet { scheduleSave() } }

    // Playback (live only while the prompter window is open)
    @Published var isPlaying = false
    @Published var offset: CGFloat = 0
    @Published var isPresenting = false

    private let saver = Debouncer(delay: 0.6)

    static let sample = """
    Welcome to Crest's teleprompter.

    Paste or type your script in the panel, pick a speed, then press Under camera. \
    The text scrolls just below your camera, so your eyes stay close to the lens while you read.

    Hover over the prompter for controls. Press space to pause, the arrow keys to change speed, and Escape when you are done.
    """

    private init() {
        let s = Store.load(Saved.self, from: "teleprompter")
        script = s?.script ?? Self.sample
        wpm = s?.wpm ?? 140
        fontSize = s?.fontSize ?? 22
        mirrored = s?.mirrored ?? false
        width = s?.width ?? 520
    }

    var wordCount: Int {
        script.split { $0.isWhitespace || $0.isNewline }.count
    }

    var estimatedSeconds: Double { Double(wordCount) / max(40, wpm) * 60 }

    private func scheduleSave() {
        saver.run { [weak self] in
            guard let self else { return }
            Store.save(Saved(script: self.script, wpm: self.wpm, fontSize: self.fontSize,
                             mirrored: self.mirrored, width: self.width), to: "teleprompter")
        }
    }
}

// MARK: - Tool view

struct TeleprompterToolView: View {
    @ObservedObject private var model = TeleprompterModel.shared
    @FocusState private var editorFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.gap) {
            editor
            controls.frame(width: 196)
        }
        .padding(.bottom, 4)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card)
            TextEditor(text: $model.script)
                .font(.system(size: 13))
                .foregroundStyle(Palette.text)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($editorFocused)
                .padding(.horizontal, 8).padding(.vertical, 8)
            if model.script.isEmpty {
                Text("Type or paste your script…")
                    .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Fmt.number(Double(model.wordCount))).font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Palette.text)
                    Text("words").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(estimate).font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Palette.text)
                    Text("to read").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
            }
            Card(padding: 9) {
                VStack(alignment: .leading, spacing: 6) {
                    sliderRow(symbol: "hare", title: "Speed", value: "\(Int(model.wpm)) wpm") {
                        Slider(value: $model.wpm, in: 60...240, step: 5).controlSize(.mini).tint(Palette.accent)
                    }
                    sliderRow(symbol: "textformat.size", title: "Size", value: "\(Int(model.fontSize)) pt") {
                        Slider(value: $model.fontSize, in: 14...44, step: 1).controlSize(.mini).tint(Palette.accent)
                    }
                    HStack {
                        Text("Mirror text").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                        Spacer()
                        Toggle("", isOn: $model.mirrored).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                PrimaryButton(title: model.isPresenting ? "Showing" : "Under camera", symbol: "camera.metering.center.weighted",
                              disabled: model.wordCount == 0) {
                    editorFocused = false
                    TeleprompterWindow.shared.present()
                }
                if model.isPresenting {
                    IconButton(symbol: "xmark", size: 26, help: "Close prompter") { TeleprompterWindow.shared.dismiss() }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var estimate: String {
        let s = model.estimatedSeconds
        return s < 60 ? "\(Int(s.rounded()))s" : Fmt.clock(s)
    }

    private func sliderRow<S: View>(symbol: String, title: String, value: String, @ViewBuilder slider: () -> S) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Palette.tertiary)
                Text(title).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                Spacer()
                Text(value).font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.text)
            }
            slider()
        }
    }
}

// MARK: - Floating prompter window

private final class PrompterPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class TeleprompterWindow: NSObject, NSWindowDelegate {
    static let shared = TeleprompterWindow()

    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var ticker: Timer?
    private var lastTick = Date()
    private var model: TeleprompterModel { .shared }
    /// Height of the laid-out text, reported by the view.
    var textHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0

    static let height: CGFloat = 190

    func present() {
        PanelCommands.shared.close()
        let screen = Self.activeScreen()
        let notch = screen.notchSize
        let width = max(CGFloat(model.width), notch.width + 120)
        let frame = NSRect(x: screen.frame.midX - width / 2,
                           y: screen.frame.maxY - notch.height - Self.height + (screen.hasNotch ? notch.height : 0),
                           width: width, height: Self.height)

        model.offset = 0
        if let panel {
            panel.setFrame(frame, display: true)
        } else {
            let p = PrompterPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                  backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.minSize = NSSize(width: 320, height: 120)
            p.delegate = self
            panel = p
            installMonitors()
        }
        // Rebuilt each time: the notch inset depends on the screen it opens on.
        let host = NSHostingView(rootView: PrompterView(topInset: screen.hasNotch ? notch.height : 0))
        host.autoresizingMask = [.width, .height]
        panel?.contentView = host
        panel?.alphaValue = 0
        panel?.orderFrontRegardless()
        panel?.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel?.animator().alphaValue = 1
        }
        model.isPresenting = true
        // Give the reader a beat before the text starts moving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.model.isPresenting else { return }
            self.setPlaying(true)
        }
    }

    func dismiss() {
        setPlaying(false)
        guard let panel else { return }
        model.width = Double(panel.frame.width)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            panel.orderOut(nil)
            self?.model.isPresenting = false
        })
    }

    func setPlaying(_ on: Bool) {
        model.isPlaying = on
        ticker?.invalidate()
        ticker = nil
        guard on else { return }
        if atEnd { model.offset = 0 }
        lastTick = Date()
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    func togglePlay() { setPlaying(!model.isPlaying) }

    func restart() {
        model.offset = 0
        setPlaying(true)
    }

    func nudge(by delta: CGFloat) {
        model.offset = min(maxOffset, max(0, model.offset + delta))
    }

    /// Stops once the last line has reached the reading line.
    private var maxOffset: CGFloat { max(0, textHeight - CGFloat(model.fontSize) * 1.3) }
    private var atEnd: Bool { model.offset >= maxOffset - 1 }

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        let words = max(1, model.wordCount)
        // Points per second derived from the real laid-out height: height per word x words per second.
        let speed = textHeight / CGFloat(words) * CGFloat(model.wpm / 60)
        model.offset += speed * CGFloat(min(dt, 0.1))
        if atEnd {
            model.offset = maxOffset
            setPlaying(false)
        }
    }

    private func installMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let panel = self.panel, e.window === panel else { return e }
            switch e.keyCode {
            case 53: self.dismiss(); return nil                         // esc
            case 49: self.togglePlay(); return nil                      // space
            case 126: self.model.wpm = min(240, self.model.wpm + 10); return nil // up
            case 125: self.model.wpm = max(60, self.model.wpm - 10); return nil  // down
            case 123: self.nudge(by: -CGFloat(self.model.fontSize) * 3); return nil
            case 124: self.nudge(by: CGFloat(self.model.fontSize) * 3); return nil
            default: return e
            }
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, let panel = self.panel, e.window === panel else { return e }
            self.nudge(by: -e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 8))
            return nil
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel { model.width = Double(panel.frame.width) }
    }

    static func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

private struct PrompterView: View {
    @ObservedObject private var model = TeleprompterModel.shared
    let topInset: CGFloat
    @State private var hover = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(topLeadingRadius: topInset > 0 ? 0 : 16, bottomLeadingRadius: 20,
                                       bottomTrailingRadius: 20, topTrailingRadius: topInset > 0 ? 0 : 16,
                                       style: .continuous)
                    .fill(Color.black)

                // Scrolling script
                VStack(spacing: 0) {
                    Text(model.script)
                        .font(.system(size: model.fontSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineSpacing(model.fontSize * 0.25)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(GeometryReader { t in
                            Color.clear
                                .onAppear { TeleprompterWindow.shared.textHeight = t.size.height }
                                .onChange(of: t.size.height) { _, h in TeleprompterWindow.shared.textHeight = h }
                        })
                        .padding(.top, geo.size.height * 0.28)
                        .offset(y: -model.offset)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 26)
                .frame(width: geo.size.width, height: geo.size.height - topInset, alignment: .top)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                             .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .scaleEffect(x: model.mirrored ? -1 : 1, y: 1)
                .padding(.top, topInset)

                // Reading line marker
                HStack {
                    Image(systemName: "arrowtriangle.right.fill")
                    Spacer()
                    Image(systemName: "arrowtriangle.left.fill")
                }
                .font(.system(size: 7))
                .foregroundStyle(Palette.accent.opacity(0.7))
                .padding(.horizontal, 8)
                .offset(y: topInset + (geo.size.height - topInset) * 0.28 + model.fontSize * 0.55)

                if hover || !model.isPlaying { controls.padding(.bottom, 10).frame(maxHeight: .infinity, alignment: .bottom) }
            }
            .onAppear { TeleprompterWindow.shared.viewportHeight = geo.size.height - topInset }
            .onChange(of: geo.size.height) { _, h in TeleprompterWindow.shared.viewportHeight = h - topInset }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .preferredColorScheme(.dark)
    }

    private var controls: some View {
        let w = TeleprompterWindow.shared
        return HStack(spacing: 4) {
            IconButton(symbol: "backward.end.fill", size: 26, tint: Palette.text, help: "Restart") { w.restart() }
            IconButton(symbol: model.isPlaying ? "pause.fill" : "play.fill", size: 30, tint: Palette.text, active: true,
                       help: "Play / pause (space)") { w.togglePlay() }
            Divider().frame(height: 14).overlay(Color.white.opacity(0.2)).padding(.horizontal, 2)
            IconButton(symbol: "tortoise.fill", size: 24, help: "Slower (↓)") { model.wpm = max(60, model.wpm - 10) }
            Text("\(Int(model.wpm))").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.secondary).frame(minWidth: 24)
            IconButton(symbol: "hare.fill", size: 24, help: "Faster (↑)") { model.wpm = min(240, model.wpm + 10) }
            IconButton(symbol: "textformat.size.smaller", size: 24, help: "Smaller text") { model.fontSize = max(14, model.fontSize - 2) }
            IconButton(symbol: "textformat.size.larger", size: 24, help: "Larger text") { model.fontSize = min(44, model.fontSize + 2) }
            IconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", size: 24, active: model.mirrored,
                       help: "Mirror") { model.mirrored.toggle() }
            Divider().frame(height: 14).overlay(Color.white.opacity(0.2)).padding(.horizontal, 2)
            Button { w.dismiss() } label: {
                Text("Done").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4.5)
                    .background(Capsule().fill(.white))
            }
            .buttonStyle(.plain)
            .help("Close (esc)")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color(white: 0.14).opacity(0.96)))
        .overlay(Capsule().strokeBorder(Palette.stroke))
        .transition(.opacity)
    }
}
