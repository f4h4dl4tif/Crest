import Foundation
import AppKit
import EventKit
import SwiftUI

/// Drops a banner under the notch shortly before each calendar event, with a Join button
/// when the event carries a video-call link. Never prompts for access from the background.
final class CalendarAlerts: ObservableObject {
    static let shared = CalendarAlerts()

    private var timer: Timer?
    private var alerted: [String: Date] = (UserDefaults.standard.dictionary(forKey: "crest.ambient.alertedEvents") as? [String: Date]) ?? [:]
    private var wakeObserver: NSObjectProtocol?

    func start() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.check() }
        }
        update()
    }

    func update() {
        timer?.invalidate()
        timer = nil
        guard AmbientSettings.shared.calendarAlerts else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.check() }
    }

    var hasAccess: Bool { EKAccess.current(.event) == .granted }

    func check() {
        guard AmbientSettings.shared.calendarAlerts, hasAccess else { return }
        let ek = EventKitService.shared
        ek.refreshAccess()
        let now = Date()
        let lead = TimeInterval(AmbientSettings.shared.calendarLeadMinutes * 60)
        // Events that started up to a minute ago (we might have just woken) or start within the lead time.
        let events = ek.events(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(lead + 1))
        for ev in events {
            guard !ev.isAllDay, let start = ev.startDate, start >= now.addingTimeInterval(-60),
                  start <= now.addingTimeInterval(lead + 1), ev.status != .canceled else { continue }
            if let me = ev.attendees?.first(where: { $0.isCurrentUser }), me.participantStatus == .declined { continue }
            let key = "\(ev.calendarItemIdentifier)|\(Int(start.timeIntervalSince1970))"
            guard alerted[key] == nil else { continue }
            alerted[key] = now
            announce(ev, start: start, now: now)
        }
        // Forget old entries.
        alerted = alerted.filter { now.timeIntervalSince($0.value) < 2 * 86400 }
        UserDefaults.standard.set(alerted, forKey: "crest.ambient.alertedEvents")
    }

    private func announce(_ ev: EKEvent, start: Date, now: Date) {
        let mins = Int((start.timeIntervalSince(now) / 60).rounded())
        let when = mins <= 0 ? "now" : "in \(mins) min"
        let color = ev.calendar.map { Color(nsColor: $0.color) } ?? Palette.accent
        let link = Self.meetingLink(for: ev)
        var subtitle = Fmt.time(start)
        if let end = ev.endDate { subtitle += "–" + Fmt.time(end) }
        if let loc = ev.location?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty, !loc.lowercased().hasPrefix("http") {
            subtitle += " · " + loc
        } else if let link, let host = link.host {
            subtitle += " · " + Self.serviceName(host)
        }
        LiveActivityCenter.shared.show(banner: .init(
            icon: .symbol(link != nil ? "video.fill" : "calendar", color),
            title: ev.title?.isEmpty == false ? ev.title! : "Event",
            subtitle: subtitle, trailing: when, tint: color,
            actionTitle: link != nil ? "Join" : nil,
            action: link.map { url in { NSWorkspace.shared.open(url) } },
            duration: link != nil ? 15 : 10))
    }

    // MARK: Meeting links

    private static let linkRegex: NSRegularExpression? = try? NSRegularExpression(pattern:
        #"(?:https?://|zoommtg://)[^\s<>"'()]*(?:zoom\.us/(?:j|my|w|s)/|meet\.google\.com/[a-z]|teams\.microsoft\.com/l/meetup-join|teams\.live\.com/meet|webex\.com/|whereby\.com/|around\.co/|facetime\.apple\.com/join|meet\.jit\.si/|chime\.aws/)[^\s<>"'()]*"#,
        options: [.caseInsensitive])

    static func meetingLink(for ev: EKEvent) -> URL? {
        var sources: [String] = []
        if let u = ev.url?.absoluteString { sources.append(u) }
        if let l = ev.location { sources.append(l) }
        if let n = ev.notes { sources.append(n) }
        for s in sources {
            if let url = firstLink(in: s) { return url }
        }
        return nil
    }

    static func firstLink(in text: String) -> URL? {
        guard let re = linkRegex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return nil }
        var s = String(text[r])
        while let last = s.last, ".,;>".contains(last) { s.removeLast() }
        return URL(string: s)
    }

    static func serviceName(_ host: String) -> String {
        let h = host.lowercased()
        if h.contains("zoom") { return "Zoom" }
        if h.contains("meet.google") { return "Google Meet" }
        if h.contains("teams") { return "Teams" }
        if h.contains("webex") { return "Webex" }
        if h.contains("whereby") { return "Whereby" }
        if h.contains("around") { return "Around" }
        if h.contains("facetime") { return "FaceTime" }
        if h.contains("jit.si") { return "Jitsi" }
        if h.contains("chime") { return "Chime" }
        return host
    }
}
