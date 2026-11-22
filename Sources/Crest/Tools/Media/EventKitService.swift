import SwiftUI
import EventKit
import AppKit

enum EKAccess: Equatable {
    case notDetermined, denied, granted

    static func current(_ type: EKEntityType) -> EKAccess {
        switch EKEventStore.authorizationStatus(for: type) {
        case .notDetermined: return .notDetermined
        case .fullAccess, .authorized: return .granted
        default: return .denied   // denied, restricted, writeOnly
        }
    }
}

/// One EKEventStore shared by Home, Calendar and Reminders.
final class EventKitService: ObservableObject {
    static let shared = EventKitService()

    let store = EKEventStore()

    @Published private(set) var calendarAccess: EKAccess = EKAccess.current(.event)
    @Published private(set) var remindersAccess: EKAccess = EKAccess.current(.reminder)
    /// Bumped whenever the store changes, so views re-query.
    @Published private(set) var revision = 0
    @Published private(set) var reminders: [EKReminder] = []
    @Published private(set) var reminderLists: [EKCalendar] = []
    @Published private(set) var remindersLoaded = false

    private var started = false
    private var reminderFetch: Any?

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.storeChanged()
        }
        // Midnight rollover and wake: "today" changes.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAccess()
            self?.storeChanged()
        }
        refreshAccess()
        if remindersAccess == .granted { fetchReminders() }
    }

    /// Re-reads authorization (the user may have changed it in System Settings).
    func refreshAccess() {
        let c = EKAccess.current(.event), r = EKAccess.current(.reminder)
        if c != calendarAccess { calendarAccess = c; revision += 1 }
        if r != remindersAccess {
            remindersAccess = r
            if r == .granted { fetchReminders() }
        }
    }

    private func storeChanged() {
        revision += 1
        if remindersAccess == .granted { fetchReminders() }
    }

    // MARK: Access

    func requestCalendarAccess() {
        PanelCommands.shared.setHold(true)
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                PanelCommands.shared.setHold(false)
                self.calendarAccess = granted ? .granted : EKAccess.current(.event)
                if granted { self.store.refreshSourcesIfNecessary() }
                self.revision += 1
            }
        }
    }

    func requestRemindersAccess() {
        PanelCommands.shared.setHold(true)
        store.requestFullAccessToReminders { granted, _ in
            DispatchQueue.main.async {
                PanelCommands.shared.setHold(false)
                self.remindersAccess = granted ? .granted : EKAccess.current(.reminder)
                if granted { self.fetchReminders() }
            }
        }
    }

    static func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Events

    func events(from start: Date, to end: Date) -> [EKEvent] {
        guard calendarAccess == .granted else { return [] }
        let cals = store.calendars(for: .event)
        guard !cals.isEmpty else { return [] }
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: cals)
        return store.events(matching: pred).sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return $0.startDate < $1.startDate
        }
    }

    func events(on day: Date) -> [EKEvent] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        return events(from: start, to: cal.date(byAdding: .day, value: 1, to: start)!)
    }

    /// Events that haven't finished yet today (all-day first), then tomorrow's if today is done.
    func upcomingToday(limit: Int = 4) -> (label: String, events: [EKEvent]) {
        let now = Date()
        let today = events(on: now).filter { $0.endDate > now }
        if !today.isEmpty { return ("Today", Array(today.prefix(limit))) }
        let tomorrow = events(on: Calendar.current.date(byAdding: .day, value: 1, to: now)!)
        if !tomorrow.isEmpty { return ("Tomorrow", Array(tomorrow.prefix(limit))) }
        return ("Today", [])
    }

    func open(_ event: EKEvent) {
        // Calendar's URL scheme jumps to the event; fall back to just opening the app.
        if let id = event.calendarItemIdentifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"),
           NSWorkspace.shared.open(url) {
            return
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    // MARK: Reminders

    func fetchReminders() {
        guard remindersAccess == .granted else { return }
        if let f = reminderFetch { store.cancelFetchRequest(f) }
        let lists = store.calendars(for: .reminder)
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        reminderFetch = store.fetchReminders(matching: pred) { [weak self] result in
            let sorted = (result ?? []).sorted(by: Self.reminderOrder)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reminderLists = lists.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                self.reminders = sorted
                self.remindersLoaded = true
                self.reminderFetch = nil
            }
        }
    }

    /// Dated reminders first (soonest first), then undated by creation.
    private static func reminderOrder(_ a: EKReminder, _ b: EKReminder) -> Bool {
        switch (a.dueDate, b.dueDate) {
        case let (x?, y?): return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return (a.creationDate ?? .distantPast) > (b.creationDate ?? .distantPast)
        }
    }

    func complete(_ reminder: EKReminder) {
        reminder.isCompleted = true
        do {
            try store.save(reminder, commit: true)
            withAnimation(.snappy(duration: 0.3)) {
                reminders.removeAll { $0.calendarItemIdentifier == reminder.calendarItemIdentifier }
            }
        } catch {
            reminder.isCompleted = false
            NSSound.beep()
        }
    }

    @discardableResult
    func addReminder(title: String, due: Date?, allDay: Bool = false, list: EKCalendar?) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, remindersAccess == .granted else { return false }
        guard let target = list ?? store.defaultCalendarForNewReminders() ?? store.calendars(for: .reminder).first(where: \.allowsContentModifications) else {
            return false
        }
        let r = EKReminder(eventStore: store)
        r.title = trimmed
        r.calendar = target
        if let due {
            let comps: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            r.dueDateComponents = Calendar.current.dateComponents(comps, from: due)
            if !allDay { r.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        do {
            try store.save(r, commit: true)
            withAnimation(.snappy(duration: 0.3)) {
                reminders.append(r)
                reminders.sort(by: Self.reminderOrder)
            }
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    func openRemindersApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}

// MARK: - Reminder formatting

enum ReminderDue {
    case none
    case overdue(String)
    case today(String)
    case tomorrow(String)
    case later(String)

    init(_ r: EKReminder, now: Date = Date()) {
        guard let comps = r.dueDateComponents, let date = Calendar.current.date(from: comps) else { self = .none; return }
        let hasTime = comps.hour != nil
        let cal = Calendar.current
        let time = hasTime ? Fmt.time(date) : nil
        let overdue = hasTime ? date < now : cal.startOfDay(for: date) < cal.startOfDay(for: now)
        if overdue {
            if cal.isDateInYesterday(date) { self = .overdue("Yesterday" + (time.map { " \($0)" } ?? "")) }
            else if cal.isDateInToday(date) { self = .overdue("Today \(time ?? "")") }
            else { self = .overdue(Fmt.day(date, format: "d MMM")) }
        } else if cal.isDateInToday(date) {
            self = .today(time.map { "Today \($0)" } ?? "Today")
        } else if cal.isDateInTomorrow(date) {
            self = .tomorrow(time.map { "Tomorrow \($0)" } ?? "Tomorrow")
        } else {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 99
            let base = days < 7 ? Fmt.day(date, format: "EEEE") : Fmt.day(date, format: "d MMM")
            self = .later(base + (time.map { " \($0)" } ?? ""))
        }
    }

    var text: String? {
        switch self {
        case .none: nil
        case .overdue(let s): "Overdue · " + s
        case .today(let s), .tomorrow(let s), .later(let s): s
        }
    }

    var shortText: String? {
        switch self {
        case .overdue: "Overdue"
        default: text
        }
    }

    var color: Color {
        switch self {
        case .overdue: Palette.red
        case .today: Palette.orange
        default: Palette.secondary
        }
    }
}

extension EKReminder {
    var dueDate: Date? { dueDateComponents.flatMap { Calendar.current.date(from: $0) } }
}

extension EKCalendar {
    var swiftUIColor: Color { Color(nsColor: color ?? .systemBlue) }
}

extension EKEvent {
    /// "09:00 – 10:30", "All day", "Until 14:00" for multi-day spills.
    func timeRange(on day: Date = Date()) -> String {
        if isAllDay { return "All day" }
        let cal = Calendar.current
        let startsToday = cal.isDate(startDate, inSameDayAs: day)
        let endsToday = cal.isDate(endDate, inSameDayAs: day) || endDate == cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day))
        switch (startsToday, endsToday) {
        case (true, true): return "\(Fmt.time(startDate)) – \(Fmt.time(endDate))"
        case (true, false): return "From \(Fmt.time(startDate))"
        case (false, true): return "Until \(Fmt.time(endDate))"
        default: return "All day"
        }
    }

    var isHappeningNow: Bool { !isAllDay && startDate <= Date() && endDate > Date() }
}
