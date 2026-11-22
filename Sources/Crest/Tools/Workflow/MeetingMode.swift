import SwiftUI
import AppKit
import Combine
import EventKit

// MARK: - Meeting mode

/// One tap to get ready for a call: Focus on (via Shortcuts), clean desktop, keep awake,
/// camera check, teleprompter. "End meeting" reverses only what it changed.
final class MeetingMode: ObservableObject {
    static let shared = MeetingMode()

    enum Step: String, CaseIterable, Identifiable {
        case focus, desktop, awake, mirror, teleprompter
        var id: String { rawValue }

        var title: String {
            switch self {
            case .focus: "Do Not Disturb"
            case .desktop: "Hide desktop icons"
            case .awake: "Keep Mac awake"
            case .mirror: "Camera check"
            case .teleprompter: "Teleprompter"
            }
        }

        var symbol: String {
            switch self {
            case .focus: "moon.fill"
            case .desktop: "menubar.dock.rectangle"
            case .awake: "cup.and.saucer.fill"
            case .mirror: "camera.fill"
            case .teleprompter: "text.alignleft"
            }
        }

        var tint: Color {
            switch self {
            case .focus: Palette.purple
            case .desktop: Palette.teal
            case .awake: Palette.orange
            case .mirror: Palette.green
            case .teleprompter: Palette.accent
            }
        }

        var blurb: String {
            switch self {
            case .focus: "Runs your Focus shortcuts"
            case .desktop: "Restored when you end"
            case .awake: "No display sleep mid-call"
            case .mirror: "Opens Mirror to check your look"
            case .teleprompter: "Starts automatically after a delay"
            }
        }
    }

    enum Status: Equatable {
        case idle
        case running(String)
        case done(String)
        case skipped(String)
        case failed(String)
    }

    struct Prefs: Codable, Equatable {
        var focus = true
        var desktop = true
        var awake = true
        var mirror = true
        var autoTeleprompter = false
        var teleprompterDelay: Double = 10
        var focusOnShortcut: String?
        var focusOffShortcut: String?

        func enabled(_ s: Step) -> Bool {
            switch s {
            case .focus: focus
            case .desktop: desktop
            case .awake: awake
            case .mirror: mirror
            case .teleprompter: autoTeleprompter
            }
        }

        mutating func set(_ s: Step, _ on: Bool) {
            switch s {
            case .focus: focus = on
            case .desktop: desktop = on
            case .awake: awake = on
            case .mirror: mirror = on
            case .teleprompter: autoTeleprompter = on
            }
        }
    }

    /// What this meeting changed, so End can undo exactly that (persisted across relaunch).
    struct Session: Codable, Equatable {
        var start: Date
        var focusOn = false
        var hidDesktopIcons = false
        var startedKeepAwake = false
        var title: String?
    }

    private struct SavedSession: Codable { var session: Session? }

    static let defaultOnName = "Crest Focus On"
    static let defaultOffName = "Crest Focus Off"

    @Published var prefs: Prefs { didSet { if prefs != oldValue { Store.save(prefs, to: "meeting-prefs") } } }
    @Published private(set) var session: Session?
    @Published private(set) var statuses: [Step: Status] = [:]
    /// True when the session was restored after Crest quit mid-meeting.
    @Published private(set) var recovered = false
    @Published private(set) var teleprompterAt: Date?
    /// Result of the last "Focus off" run (shown after the meeting ends).
    @Published private(set) var endError: String?
    @Published private(set) var testing: [String: Status] = [:]

    var isActive: Bool { session != nil }

    private var ownTimer: LiveActivityCenter.TimerActivity?
    private var timerSub: AnyCancellable?
    private var prompterSub: AnyCancellable?
    private var teleprompterWork: DispatchWorkItem?
    private let queue = DispatchQueue(label: "crest.meeting", qos: .userInitiated)
    private var bootstrapped = false

    private init() {
        prefs = Store.load(Prefs.self, from: "meeting-prefs") ?? Prefs()
    }

    // MARK: Shortcut names

    /// The chosen shortcut, else the default-named one if it exists in the user's library.
    var onShortcut: String? { resolved(prefs.focusOnShortcut, fallback: Self.defaultOnName) }
    var offShortcut: String? { resolved(prefs.focusOffShortcut, fallback: Self.defaultOffName) }

    private func resolved(_ chosen: String?, fallback: String) -> String? {
        if let chosen, !chosen.isEmpty { return chosen }
        let names = ShortcutsStore.shared.names
        return names.first { $0.caseInsensitiveCompare(fallback) == .orderedSame }
    }

    // MARK: Lifecycle

    /// Called once at launch: restores a meeting that was running when Crest quit.
    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        ShortcutsStore.shared.refreshIfStale()
        timerSub = LiveActivityCenter.shared.$timer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                // Reclaim the closed-notch slot when another timer finishes mid-meeting.
                guard let self, t == nil, self.session != nil else { return }
                DispatchQueue.main.async { self.claimNotchTimer() }
            }
        prompterSub = TeleprompterModel.shared.$isPresenting
            .receive(on: DispatchQueue.main)
            .sink { [weak self] showing in
                guard let self, self.session != nil else { return }
                if showing {
                    self.cancelAutoTeleprompter()
                    self.statuses[.teleprompter] = .done("Showing under the camera")
                } else if case .done = self.statuses[.teleprompter] {
                    self.statuses[.teleprompter] = .idle
                }
            }

        guard let saved = Store.load(SavedSession.self, from: "meeting-session")?.session else { return }
        session = saved
        recovered = true
        // The keep-awake assertion died with the old process; take it again.
        if saved.startedKeepAwake, !KeepAwake.shared.active {
            KeepAwake.shared.start(minutes: nil)
        }
        statuses = [
            .focus: saved.focusOn ? .done("On") : .skipped("Not changed"),
            .desktop: saved.hidDesktopIcons ? .done("Hidden") : .skipped("Not changed"),
            .awake: saved.startedKeepAwake ? .done("Awake") : .skipped("Not changed"),
            .mirror: .skipped("—"),
            .teleprompter: .idle,
        ]
        claimNotchTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, let s = self.session else { return }
            LiveActivityCenter.shared.show(banner: .init(
                icon: .symbol("video.fill", Palette.red),
                title: "Meeting mode is still on",
                subtitle: "Started \(Fmt.time(s.start)) · Crest quit during the meeting",
                tint: Palette.red,
                actionTitle: "End meeting",
                action: { MeetingMode.shared.end() },
                duration: 15))
        }
    }

    func setEnabled(_ step: Step, _ on: Bool) { prefs.set(step, on) }

    // MARK: Start

    func start(title: String? = nil) {
        guard session == nil else { return }
        endError = nil
        recovered = false
        var s = Session(start: Date())
        s.title = title
        session = s
        persist()
        statuses = Dictionary(uniqueKeysWithValues: Step.allCases.map { ($0, Status.idle) })
        claimNotchTimer()

        // a) Focus via Shortcuts
        if prefs.focus {
            if let name = onShortcut {
                statuses[.focus] = .running("Running “\(name)”…")
                runShortcut(name) { [weak self] error in
                    guard let self, self.session != nil else { return }
                    if let error {
                        self.statuses[.focus] = .failed(error)
                    } else {
                        self.session?.focusOn = true
                        self.persist()
                        self.statuses[.focus] = .done("On")
                    }
                }
            } else {
                statuses[.focus] = .failed("Choose a “Focus on” shortcut in settings")
            }
        } else {
            statuses[.focus] = .skipped("Off")
        }

        // b) Desktop icons — remember whether they were already hidden.
        if prefs.desktop {
            statuses[.desktop] = .running("Hiding…")
            queue.async { [weak self] in
                let hidden = Self.readDesktopIconsHidden()
                DispatchQueue.main.async {
                    guard let self, self.session != nil else { return }
                    if hidden {
                        self.statuses[.desktop] = .done("Already hidden")
                    } else {
                        SystemToggles.shared.setDesktopIcons(hidden: true)
                        self.session?.hidDesktopIcons = true
                        self.persist()
                        self.statuses[.desktop] = .done("Hidden")
                    }
                }
            }
        } else {
            statuses[.desktop] = .skipped("Off")
        }

        // c) Keep awake — don't take over a keep-awake the user set themselves.
        if prefs.awake {
            if KeepAwake.shared.active {
                statuses[.awake] = .done("Already on")
            } else {
                KeepAwake.shared.start(minutes: nil)
                if KeepAwake.shared.active {
                    session?.startedKeepAwake = true
                    persist()
                    statuses[.awake] = .done("Awake")
                } else {
                    statuses[.awake] = .failed("macOS refused the power assertion")
                }
            }
        } else {
            statuses[.awake] = .skipped("Off")
        }

        // e) Teleprompter — automatic after a delay, otherwise manual.
        if prefs.autoTeleprompter {
            scheduleAutoTeleprompter()
        } else {
            statuses[.teleprompter] = .idle
        }

        // d) Camera check — open Mirror, then offer the teleprompter.
        if prefs.mirror {
            statuses[.mirror] = .done("Mirror opened")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                PanelCommands.shared.open(.mirror)
            }
        } else {
            statuses[.mirror] = .skipped("Off")
        }

        LiveActivityCenter.shared.show(banner: .init(
            icon: .symbol("video.fill", Palette.red),
            title: prefs.mirror ? "Looks good?" : "Meeting mode on",
            subtitle: prefs.autoTeleprompter
                ? "Teleprompter starts in \(Int(prefs.teleprompterDelay))s"
                : "Start the teleprompter when you're ready",
            tint: Palette.red,
            actionTitle: "Teleprompter",
            action: { MeetingMode.shared.startTeleprompter() },
            duration: 10))
    }

    // MARK: Teleprompter

    func startTeleprompter() {
        cancelAutoTeleprompter()
        if TeleprompterModel.shared.wordCount == 0 {
            // Nothing to read yet: take them to the editor instead of an empty prompter.
            PanelCommands.shared.open(.teleprompter)
            if session != nil { statuses[.teleprompter] = .failed("Add a script first") }
            return
        }
        TeleprompterWindow.shared.present()
    }

    private func scheduleAutoTeleprompter() {
        cancelAutoTeleprompter()
        let delay = max(3, prefs.teleprompterDelay)
        teleprompterAt = Date().addingTimeInterval(delay)
        statuses[.teleprompter] = .running("Starts in \(Int(delay))s")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session != nil else { return }
            self.teleprompterAt = nil
            if !TeleprompterModel.shared.isPresenting { self.startTeleprompter() }
        }
        teleprompterWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelAutoTeleprompter() {
        teleprompterWork?.cancel()
        teleprompterWork = nil
        if teleprompterAt != nil {
            teleprompterAt = nil
            if case .running = statuses[.teleprompter] { statuses[.teleprompter] = .idle }
        }
    }

    // MARK: End

    func end() {
        DispatchQueue.main.async { self.performEnd() }
    }

    private func performEnd() {
        guard let s = session else { return }
        cancelAutoTeleprompter()

        if s.focusOn {
            if let off = offShortcut {
                runShortcut(off) { [weak self] error in
                    if let error {
                        self?.endError = "Focus off failed: \(error)"
                        LiveActivityCenter.shared.show(banner: .init(
                            icon: .symbol("moon.fill", Palette.red), title: "Couldn't turn Focus off",
                            subtitle: error, tint: Palette.red, duration: 8))
                    }
                }
            } else {
                endError = "Choose a “Focus off” shortcut — Do Not Disturb is still on."
            }
        }
        if s.hidDesktopIcons {
            SystemToggles.shared.setDesktopIcons(hidden: false)
        }
        if s.startedKeepAwake, KeepAwake.shared.active, KeepAwake.shared.chosenMinutes == nil {
            KeepAwake.shared.stop()
        }
        if TeleprompterModel.shared.isPresenting {
            TeleprompterWindow.shared.dismiss()
        }
        if let mine = ownTimer, LiveActivityCenter.shared.timer == mine {
            LiveActivityCenter.shared.timer = nil
        }
        ownTimer = nil

        let elapsed = Date().timeIntervalSince(s.start)
        session = nil
        recovered = false
        statuses = [:]
        persist()
        LiveActivityCenter.shared.show(flash: .init(symbol: "video.slash.fill", tint: Palette.secondary,
                                                    text: "Meeting ended · \(Fmt.clock(elapsed))"), for: 3)
    }

    // MARK: Notch timer

    private func claimNotchTimer() {
        guard let s = session else { return }
        let center = LiveActivityCenter.shared
        guard center.timer == nil else { return } // never clobber a running timer
        let t = LiveActivityCenter.TimerActivity(symbol: "video.fill", tint: Palette.red,
                                                 endDate: nil, startDate: s.start, pausedText: nil)
        ownTimer = t
        center.timer = t
    }

    // MARK: Shortcuts

    /// Test-runs a shortcut from settings.
    func test(_ name: String) {
        testing[name] = .running("Running…")
        runShortcut(name) { [weak self] error in
            self?.testing[name] = error.map { .failed($0) } ?? .done("Worked")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.testing[name] = nil }
        }
    }

    /// Runs `shortcuts run <name>` off the main thread; completion on main with an error message or nil.
    private func runShortcut(_ name: String, completion: @escaping (String?) -> Void) {
        queue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", name]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            var message: String?
            do {
                try p.run()
                // A Focus shortcut takes well under a second; don't hang forever on a broken one.
                let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
                let data = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timeout.cancel()
                if p.terminationReason == .uncaughtSignal {
                    message = "Timed out"
                } else if p.terminationStatus != 0 {
                    message = Self.cleanError(String(data: data, encoding: .utf8) ?? "", name: name)
                }
            } catch {
                message = error.localizedDescription
            }
            DispatchQueue.main.async { completion(message) }
        }
    }

    private static func cleanError(_ raw: String, name: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("Error:") { s = String(s.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        let lower = s.lowercased()
        if lower.contains("couldn’t find") || lower.contains("couldn't find") || lower.contains("not found") {
            return "No shortcut named “\(name)”"
        }
        if s.isEmpty { return "“\(name)” failed" }
        return s.count > 120 ? String(s.prefix(117)) + "…" : s
    }

    // MARK: Helpers

    private static func readDesktopIconsHidden() -> Bool {
        let r = Shell.run("/usr/bin/defaults", ["read", "com.apple.finder", "CreateDesktop"])
        let v = r.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return r.status == 0 && (v == "0" || v == "false" || v == "no")
    }

    private func persist() {
        Store.save(SavedSession(session: session), to: "meeting-session")
    }
}

// MARK: - Upcoming meeting (calendar, read-only)

struct UpcomingMeeting: Equatable {
    var title: String
    var start: Date
    var end: Date
    var url: URL
    var provider: String
    var calendarColor: Color
    var event: EKEvent

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.start == b.start && a.url == b.url
    }

    /// The next event (already started or within `hours`) that carries a video-call link.
    static func next(within hours: Double = 12) -> UpcomingMeeting? {
        let ek = EventKitService.shared
        guard ek.calendarAccess == .granted else { return nil }
        let now = Date()
        let events = ek.events(from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(hours * 3600))
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
        for e in events {
            if let (url, provider) = meetingLink(in: e) {
                return UpcomingMeeting(title: e.title?.isEmpty == false ? e.title! : "Meeting",
                                       start: e.startDate, end: e.endDate, url: url, provider: provider,
                                       calendarColor: e.calendar?.swiftUIColor ?? Palette.accent, event: e)
            }
        }
        return nil
    }

    private static let providers: [(host: String, path: String?, name: String)] = [
        ("zoom.us", nil, "Zoom"), ("zoomgov.com", nil, "Zoom"),
        ("meet.google.com", nil, "Google Meet"),
        ("teams.microsoft.com", nil, "Teams"), ("teams.live.com", nil, "Teams"),
        ("webex.com", nil, "Webex"), ("facetime.apple.com", nil, "FaceTime"),
        ("whereby.com", nil, "Whereby"), ("around.co", nil, "Around"),
        ("meet.jit.si", nil, "Jitsi"), ("chime.aws", nil, "Chime"),
        ("gotomeeting.com", nil, "GoTo"), ("meet.goto.com", nil, "GoTo"),
        ("app.slack.com", "/huddle", "Slack"), ("discord.gg", nil, "Discord"),
        ("riverside.fm", nil, "Riverside"), ("app.gather.town", nil, "Gather"),
    ]

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func meetingLink(in e: EKEvent) -> (URL, String)? {
        var candidates: [URL] = []
        if let u = e.url { candidates.append(u) }
        for text in [e.location, e.notes].compactMap({ $0 }) where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            detector?.enumerateMatches(in: text, range: range) { m, _, _ in
                if let u = m?.url { candidates.append(u) }
            }
        }
        for u in candidates {
            guard let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = u.host?.lowercased() else { continue }
            if let p = providers.first(where: { (host == $0.host || host.hasSuffix("." + $0.host))
                && ($0.path == nil || u.path.hasPrefix($0.path!)) }) {
                return (u, p.name)
            }
        }
        return nil
    }
}
