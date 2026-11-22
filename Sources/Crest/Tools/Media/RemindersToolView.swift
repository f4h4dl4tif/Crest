import SwiftUI
import EventKit

struct RemindersToolView: View {
    @ObservedObject private var ek = EventKitService.shared
    @State private var newTitle = ""
    @State private var due: ReminderQuickDue = .none
    @State private var listFilter: String? = nil      // calendarIdentifier; nil = all lists
    @AppStorage("reminders.listFilter") private var storedFilter = ""

    var body: some View {
        Group {
            if ek.remindersAccess == .granted {
                content
            } else {
                EKAccessGate(access: ek.remindersAccess, kind: .reminder)
            }
        }
        .onAppear {
            ek.refreshAccess()
            listFilter = storedFilter.isEmpty ? nil : storedFilter
            ek.fetchReminders()
        }
    }

    private var filtered: [EKReminder] {
        guard let id = listFilter else { return ek.reminders }
        return ek.reminders.filter { $0.calendar?.calendarIdentifier == id }
    }

    private var selectedList: EKCalendar? {
        guard let id = listFilter else { return nil }
        return ek.reminderLists.first { $0.calendarIdentifier == id }
    }

    private var content: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                PanelTextField(placeholder: selectedList.map { "New Reminder in \($0.title)" } ?? "New Reminder",
                               text: $newTitle, symbol: "plus.circle.fill", onSubmit: add)
                dueMenu
                listMenu
            }
            if !ek.remindersLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                EmptyStateView(symbol: "checkmark.circle", title: "All done",
                               message: listFilter == nil ? "No open reminders. Add one above." : "Nothing left in this list.")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered, id: \.calendarItemIdentifier) { r in
                            EKReminderRow(reminder: r, showList: listFilter == nil && ek.reminderLists.count > 1)
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .leading))))
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
        .padding(.top, 2)
    }

    private var dueMenu: some View {
        Menu {
            ForEach(ReminderQuickDue.allCases, id: \.self) { d in
                Button { due = d } label: {
                    if d == due { Label(d.title, systemImage: "checkmark") } else { Text(d.title) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: due == .none ? "calendar.badge.plus" : "calendar")
                    .font(.system(size: 11, weight: .semibold))
                if due != .none { Text(due.short).font(.system(size: 11, weight: .medium)) }
            }
            .foregroundStyle(due == .none ? Palette.secondary : Palette.orange)
            .padding(.horizontal, 9).frame(height: 29)
            .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.card))
        }
        .menuStyle(.button)
            .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Due date for the new reminder")
    }

    private var listMenu: some View {
        Menu {
            Button { setFilter(nil) } label: {
                if listFilter == nil { Label("All Lists", systemImage: "checkmark") } else { Text("All Lists") }
            }
            Divider()
            ForEach(ek.reminderLists, id: \.calendarIdentifier) { list in
                let count = ek.reminders.filter { $0.calendar?.calendarIdentifier == list.calendarIdentifier }.count
                Button { setFilter(list.calendarIdentifier) } label: {
                    let title = "\(list.title)  \(count)"
                    if listFilter == list.calendarIdentifier { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
            Divider()
            Button("Open Reminders") { ek.openRemindersApp() }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(selectedList?.swiftUIColor ?? Palette.secondary).frame(width: 7, height: 7)
                Text(selectedList?.title ?? "All").font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: 90, alignment: .leading)
                Text("\(filtered.count)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.tertiary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.tertiary)
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 9).frame(height: 29)
            .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.card))
        }
        .menuStyle(.button)
            .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func setFilter(_ id: String?) {
        withAnimation(.snappy(duration: 0.22)) { listFilter = id }
        storedFilter = id ?? ""
    }

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        let (date, allDay) = due.resolve()
        let list = selectedList?.allowsContentModifications == true ? selectedList : nil
        if ek.addReminder(title: title, due: date, allDay: allDay, list: list) {
            newTitle = ""
            due = .none
        }
    }
}

// MARK: - Row

struct EKReminderRow: View {
    let reminder: EKReminder
    var showList = true
    var compact = false
    @State private var completing = false

    var body: some View {
        let listColor = reminder.calendar?.swiftUIColor ?? Palette.accent
        let dueInfo = ReminderDue(reminder)
        HStack(spacing: 9) {
            CheckCircle(checked: completing, tint: listColor) { complete() }
                .scaleEffect(completing ? 1.15 : 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if reminder.priority > 0 && reminder.priority <= 9 {
                        Text(priorityMarks).font(.system(size: compact ? 11.5 : 12, weight: .bold)).foregroundStyle(Palette.orange)
                    }
                    Text(reminder.title ?? "")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                        .foregroundStyle(completing ? Palette.tertiary : Palette.text)
                        .strikethrough(completing, color: Palette.tertiary)
                        .lineLimit(1)
                }
                if !compact, let notes = reminder.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    Text(notes.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let text = compact ? dueInfo.shortText : dueInfo.text {
                Text(text)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(dueInfo.color)
                    .lineLimit(1)
            }
            if showList {
                Circle().fill(listColor).frame(width: 6, height: 6)
                    .help(reminder.calendar?.title ?? "")
            }
        }
        .padding(.horizontal, compact ? 4 : 8)
        .padding(.vertical, compact ? 4 : 6)
        .contentShape(Rectangle())
        .hoverHighlight()
        .opacity(completing ? 0.6 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: completing)
    }

    private var priorityMarks: String {
        switch reminder.priority {
        case 1...4: "!!!"
        case 5: "!!"
        default: "!"
        }
    }

    private func complete() {
        guard !completing else { return }
        completing = true
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            EventKitService.shared.complete(reminder)
        }
    }
}

// MARK: - Quick due dates

enum ReminderQuickDue: CaseIterable {
    case none, today, tonight, tomorrow, weekend, nextWeek

    var title: String {
        switch self {
        case .none: "No Due Date"
        case .today: "Today"
        case .tonight: "This Evening (18:00)"
        case .tomorrow: "Tomorrow Morning (09:00)"
        case .weekend: "This Weekend"
        case .nextWeek: "Next Week"
        }
    }

    var short: String {
        switch self {
        case .none: ""
        case .today: "Today"
        case .tonight: "18:00"
        case .tomorrow: "Tomorrow"
        case .weekend: "Weekend"
        case .nextWeek: "Next Week"
        }
    }

    /// The due date and whether it's an all-day (date only) reminder.
    func resolve(now: Date = Date()) -> (Date?, Bool) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        func at(_ day: Date, _ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day }
        switch self {
        case .none: return (nil, false)
        case .today: return (today, true)
        case .tonight:
            let six = at(today, 18)
            return (six > now ? six : at(now, min(cal.component(.hour, from: now) + 1, 23)), false)
        case .tomorrow: return (at(cal.date(byAdding: .day, value: 1, to: today)!, 9), false)
        case .weekend:
            let sat = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: 7), matchingPolicy: .nextTime) ?? today
            return (at(sat, 9), false)
        case .nextWeek:
            let mon = cal.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? today
            return (at(mon, 9), false)
        }
    }
}
