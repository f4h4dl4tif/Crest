import SwiftUI
import AppKit

final class ShortcutsStore: ObservableObject {
    static let shared = ShortcutsStore()

    enum RunState: Equatable { case running, done, failed(String) }

    private struct Cache: Codable { var names: [String]; var date: Date }

    @Published private(set) var names: [String] = []
    @Published private(set) var loading = false
    @Published private(set) var loadError: String?
    @Published private(set) var lastLoaded: Date?
    @Published private(set) var states: [String: RunState] = [:]

    private let queue = DispatchQueue(label: "crest.shortcuts", qos: .userInitiated, attributes: .concurrent)

    private init() {
        if let c = Store.load(Cache.self, from: "shortcuts-cache") {
            names = c.names
            lastLoaded = c.date
        }
    }

    func refreshIfStale() {
        if let d = lastLoaded, Date().timeIntervalSince(d) < 600 { return }
        refresh()
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        queue.async { [weak self] in
            let result = Shell.run("/usr/bin/shortcuts", ["list"])
            let list = result.output
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                if result.status != 0 {
                    self.loadError = "Couldn't read your shortcuts."
                    return
                }
                self.loadError = nil
                self.names = list
                self.lastLoaded = Date()
                Store.save(Cache(names: list, date: Date()), to: "shortcuts-cache")
            }
        }
    }

    func run(_ name: String) {
        if states[name] == .running { return }
        states[name] = .running
        queue.async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", name]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            var state: RunState
            do {
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    state = .done
                } else {
                    let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    state = .failed(msg.isEmpty ? "Shortcut failed" : msg)
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                withAnimation(.easeOut(duration: 0.15)) { self.states[name] = state }
                DispatchQueue.main.asyncAfter(deadline: .now() + (state == .done ? 1.8 : 4)) {
                    if self.states[name] == state {
                        withAnimation(.easeOut(duration: 0.2)) { self.states[name] = nil }
                    }
                }
            }
        }
    }

    static func openApp(edit name: String? = nil) {
        if let name, let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "shortcuts://open-shortcut?name=\(enc)") {
            NSWorkspace.shared.open(url)
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Icons

    /// A best-guess SF Symbol for a shortcut, from words in its name.
    static func symbol(for name: String) -> String {
        let n = name.lowercased()
        let table: [([String], String)] = [
            (["timer", "pomodoro", "focus"], "timer"),
            (["alarm", "wake"], "alarm"),
            (["music", "play", "song", "spotify", "playlist"], "music.note"),
            (["photo", "image", "picture", "screenshot", "resize"], "photo"),
            (["camera", "scan"], "camera"),
            (["mail", "email"], "envelope"),
            (["message", "text", "sms", "imessage"], "message"),
            (["call", "phone", "facetime"], "phone"),
            (["note", "journal", "log", "write"], "note.text"),
            (["todo", "task", "reminder", "list"], "checklist"),
            (["calendar", "meeting", "event", "schedule"], "calendar"),
            (["weather", "rain"], "cloud.sun"),
            (["home", "light", "lamp", "scene"], "lightbulb"),
            (["dark", "night", "mode"], "moon"),
            (["wifi", "network"], "wifi"),
            (["bluetooth", "airpods", "headphone"], "headphones"),
            (["battery", "power", "charge"], "battery.75"),
            (["clipboard", "copy", "paste"], "doc.on.clipboard"),
            (["file", "folder", "finder", "pdf", "document"], "folder"),
            (["web", "safari", "url", "link", "open"], "safari"),
            (["translate", "language"], "character.bubble"),
            (["map", "direction", "location", "drive", "commute"], "map"),
            (["water", "drink"], "drop"),
            (["health", "workout", "run", "walk", "fitness"], "figure.run"),
            (["money", "pay", "budget", "expense"], "dollarsign.circle"),
            (["shut", "restart", "sleep", "lock"], "power"),
            (["volume", "sound", "audio", "mute"], "speaker.wave.2"),
            (["share", "send", "airdrop"], "square.and.arrow.up"),
            (["ai", "chatgpt", "ask", "gpt", "claude"], "sparkles"),
            (["clean", "clear", "trash"], "trash"),
        ]
        for (words, sym) in table where words.contains(where: { n.contains($0) }) { return sym }
        return "square.stack.3d.up.fill"
    }

    static func tint(for name: String) -> Color {
        let colors: [Color] = [Palette.accent, Palette.purple, Palette.pink, Palette.orange, Palette.teal,
                               Palette.green, Palette.red, Palette.yellow]
        var h: UInt32 = 5381
        for b in name.utf8 { h = (h &* 33) &+ UInt32(b) }
        return colors[Int(h % UInt32(colors.count))]
    }
}

struct ShortcutsToolView: View {
    @ObservedObject private var store = ShortcutsStore.shared
    @State private var query = ""

    private var filtered: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? store.names : store.names.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Search shortcuts", text: $query, symbol: "magnifyingglass") {
                    if let first = filtered.first { store.run(first) }
                }
                if store.loading {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 24, height: 24)
                } else {
                    IconButton(symbol: "arrow.clockwise", size: 26, help: "Refresh") { store.refresh() }
                }
                SecondaryButton(title: "Open Shortcuts", symbol: "arrow.up.forward.app") { ShortcutsStore.openApp() }
            }

            if store.names.isEmpty {
                if store.loading {
                    EmptyStateView(symbol: "square.stack.3d.up", title: "Loading shortcuts…")
                } else {
                    EmptyStateView(symbol: "square.stack.3d.up", title: store.loadError ?? "No shortcuts yet",
                                   message: "Create shortcuts in the Shortcuts app and they'll show up here.",
                                   actionTitle: "Open Shortcuts") { ShortcutsStore.openApp() }
                }
            } else if filtered.isEmpty {
                EmptyStateView(symbol: "magnifyingglass", title: "No matches", message: "No shortcut named “\(query)”.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(filtered, id: \.self) { name in
                            ShortcutButton(name: name, state: store.states[name]) { store.run(name) }
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
        }
        .padding(.bottom, 4)
        .onAppear { store.refreshIfStale() }
    }
}

private struct ShortcutButton: View {
    let name: String
    let state: ShortcutsStore.RunState?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let tint = ShortcutsStore.tint(for: name)
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [tint, tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                    stateIcon
                }
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(subtitleColor).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Metrics.smallRadius + 2, style: .continuous)
                .fill(hover ? Palette.cardHover : Palette.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(failureMessage ?? "Run “\(name)”")
        .contextMenu {
            Button("Run") { action() }
            Button("Edit in Shortcuts") { ShortcutsStore.openApp(edit: name) }
        }
    }

    @ViewBuilder private var stateIcon: some View {
        switch state {
        case .running:
            ProgressView().controlSize(.small).scaleEffect(0.6).tint(.white)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
        case nil:
            Image(systemName: ShortcutsStore.symbol(for: name)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
        }
    }

    private var subtitle: String {
        switch state {
        case .running: "Running…"
        case .done: "Done"
        case .failed: "Failed"
        case nil: hover ? "Click to run" : "Shortcut"
        }
    }

    private var subtitleColor: Color {
        switch state {
        case .done: Palette.green
        case .failed: Palette.red
        default: Palette.tertiary
        }
    }

    private var failureMessage: String? {
        if case .failed(let m) = state { return m }
        return nil
    }
}
