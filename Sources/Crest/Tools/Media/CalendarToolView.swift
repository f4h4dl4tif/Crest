import SwiftUI
import EventKit

/// Permission prompt / denied state for Calendar and Reminders.
struct EKAccessGate: View {
    let access: EKAccess
    let kind: EKEntityType
    var compact = false

    private var name: String { kind == .event ? "Calendar" : "Reminders" }
    private var pane: String { kind == .event ? "Privacy_Calendars" : "Privacy_Reminders" }

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 6) {
                Text(access == .denied ? "\(name) access is off." : "See your \(name.lowercased()) here.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                SecondaryButton(title: access == .denied ? "Open Settings" : "Allow Access", symbol: access == .denied ? "gearshape" : "lock.open") { act() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } else {
            EmptyStateView(
                symbol: kind == .event ? "calendar.badge.exclamationmark" : "checklist",
                title: access == .denied ? "\(name) access is off" : "Connect \(name)",
                message: access == .denied
                    ? "Allow Crest in System Settings › Privacy & Security › \(name)."
                    : (kind == .event ? "Crest shows your month and today's events in the notch." : "Check off and add reminders right from the notch."),
                actionTitle: access == .denied ? "Open System Settings" : "Allow Access",
                action: act)
        }
    }

    private func act() {
        let ek = EventKitService.shared
        if access == .denied {
            EventKitService.openPrivacySettings(pane)
        } else if kind == .event {
            ek.requestCalendarAccess()
        } else {
            ek.requestRemindersAccess()
        }
    }
}

// MARK: - Calendar tool

struct CalendarToolView: View {
    @ObservedObject private var ek = EventKitService.shared
    @State private var month: Date = Calendar.current.crestStartOfMonth(for: Date())
    @State private var selected: Date = Calendar.current.startOfDay(for: Date())
    @State private var monthEvents: [Date: [EKEvent]] = [:]
    @State private var direction: Edge = .trailing

    private let cal = Calendar.current

    var body: some View {
        Group {
            if ek.calendarAccess == .granted {
                content
            } else {
                EKAccessGate(access: ek.calendarAccess, kind: .event)
            }
        }
        .onAppear { ek.refreshAccess(); reload() }
        .onChange(of: ek.revision) { _, _ in reload() }
        .onChange(of: month) { _, _ in reload() }
    }

    private var content: some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 14) {
                monthGrid
                    .frame(width: min(max(geo.size.width * 0.42, 240), 330))
                dayList
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Month grid

    private var monthGrid: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Text(Fmt.day(month, format: "MMMM"))
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Palette.text)
                + Text(" " + Fmt.day(month, format: "yyyy"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                Spacer()
                if !cal.isDate(month, equalTo: Date(), toGranularity: .month) || !cal.isDateInToday(selected) {
                    Button("Today") { goToToday() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 6)
                        .transition(.opacity)
                }
                IconButton(symbol: "chevron.left", size: 22, help: "Previous month") { shift(-1) }
                IconButton(symbol: "chevron.right", size: 22, help: "Next month") { shift(1) }
            }
            HStack(spacing: 0) {
                ForEach(weekdaySymbols.indices, id: \.self) { i in
                    Text(weekdaySymbols[i])
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Palette.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            let weeks = gridWeeks
            VStack(spacing: 1) {
                ForEach(weeks.indices, id: \.self) { w in
                    HStack(spacing: 1) {
                        ForEach(weeks[w], id: \.self) { day in dayCell(day) }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .id(month)
            .transition(.asymmetric(insertion: .move(edge: direction).combined(with: .opacity),
                                    removal: .opacity))
        }
        .clipped()
    }

    private func dayCell(_ day: Date) -> some View {
        let inMonth = cal.isDate(day, equalTo: month, toGranularity: .month)
        let isToday = cal.isDateInToday(day)
        let isSelected = cal.isDate(day, inSameDayAs: selected)
        let events = monthEvents[day] ?? []
        let colors = Array(uniqueColors(events).prefix(3))
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selected = day
                if !inMonth { direction = day < month ? .leading : .trailing; month = cal.crestStartOfMonth(for: day) }
            }
        } label: {
            VStack(spacing: 2) {
                Text("\(cal.component(.day, from: day))")
                    .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? Color.white : (inMonth ? Palette.text : Palette.tertiary.opacity(0.7)))
                    .frame(width: 22, height: 22)
                    .background {
                        if isToday {
                            Circle().fill(Palette.red)
                        } else if isSelected {
                            Circle().fill(Color.white.opacity(0.16))
                        }
                    }
                HStack(spacing: 2) {
                    ForEach(colors.indices, id: \.self) { i in
                        Circle().fill(colors[i]).frame(width: 3.5, height: 3.5)
                    }
                }
                .frame(height: 3.5)
                .opacity(inMonth ? 1 : 0.4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Day list

    private var dayList: some View {
        let events = monthEvents[selected] ?? ek.events(on: selected)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(selected))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Spacer()
                Text(events.isEmpty ? "" : "\(events.count) event\(events.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.tertiary)
            }
            if events.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "sun.max").font(.system(size: 20, weight: .light)).foregroundStyle(Palette.tertiary)
                    Text("No events").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card.opacity(0.6)))
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(events, id: \.calendarItemExternalIdentifierOrID) { e in
                            CalendarEventRow(event: e, day: selected)
                        }
                    }
                }
            }
        }
        .id(selected)
        .transition(.opacity)
    }

    private func dayTitle(_ d: Date) -> String {
        if cal.isDateInToday(d) { return "Today · " + Fmt.day(d, format: "EEEE d MMMM") }
        if cal.isDateInTomorrow(d) { return "Tomorrow · " + Fmt.day(d, format: "EEEE d MMMM") }
        if cal.isDateInYesterday(d) { return "Yesterday · " + Fmt.day(d, format: "EEEE d MMMM") }
        return Fmt.day(d, format: "EEEE d MMMM")
    }

    // MARK: Data

    private var weekdaySymbols: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    private var gridWeeks: [[Date]] {
        let first = month
        let weekday = cal.component(.weekday, from: first)
        let lead = (weekday - cal.firstWeekday + 7) % 7
        let days = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let total = Int(ceil(Double(lead + days) / 7.0)) * 7
        let start = cal.date(byAdding: .day, value: -lead, to: first)!
        let all = (0..<total).map { cal.date(byAdding: .day, value: $0, to: start)! }
        return stride(from: 0, to: all.count, by: 7).map { Array(all[$0..<min($0 + 7, all.count)]) }
    }

    private func reload() {
        guard ek.calendarAccess == .granted else { monthEvents = [:]; return }
        let weeks = gridWeeks
        guard let start = weeks.first?.first, let lastDay = weeks.last?.last,
              let end = cal.date(byAdding: .day, value: 1, to: lastDay) else { return }
        var map: [Date: [EKEvent]] = [:]
        for e in ek.events(from: start, to: end) {
            // Spread multi-day events over each day they touch.
            var d = cal.startOfDay(for: max(e.startDate, start))
            let last = e.endDate.addingTimeInterval(e.isAllDay ? -1 : -0.001)
            while d <= last && d < end {
                map[d, default: []].append(e)
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
            if e.startDate == e.endDate { map[cal.startOfDay(for: e.startDate), default: []].append(e) }
        }
        monthEvents = map
    }

    private func uniqueColors(_ events: [EKEvent]) -> [Color] {
        var seen = Set<String>(), out: [Color] = []
        for e in events {
            let id = e.calendar?.calendarIdentifier ?? ""
            if seen.insert(id).inserted { out.append(e.calendar?.swiftUIColor ?? Palette.accent) }
        }
        return out
    }

    private func shift(_ delta: Int) {
        direction = delta > 0 ? .trailing : .leading
        withAnimation(.snappy(duration: 0.25)) {
            month = cal.date(byAdding: .month, value: delta, to: month)!
            if !cal.isDate(selected, equalTo: month, toGranularity: .month) {
                selected = cal.isDate(Date(), equalTo: month, toGranularity: .month) ? cal.startOfDay(for: Date()) : month
            }
        }
    }

    private func goToToday() {
        let today = cal.startOfDay(for: Date())
        direction = today < month ? .leading : .trailing
        withAnimation(.snappy(duration: 0.25)) {
            month = cal.crestStartOfMonth(for: today)
            selected = today
        }
    }
}

/// One event: calendar colour bar, title, time range, location.
struct CalendarEventRow: View {
    let event: EKEvent
    var day: Date = Date()
    var compact = false

    var body: some View {
        let color = event.calendar?.swiftUIColor ?? Palette.accent
        let now = event.isHappeningNow && Calendar.current.isDateInToday(day)
        Button { EventKitService.shared.open(event) } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title?.isEmpty == false ? event.title! : "Untitled")
                        .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if now {
                            Text("Now").font(.system(size: 9.5, weight: .bold)).foregroundStyle(color)
                        }
                        Text(event.timeRange(on: day))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Palette.secondary)
                        if !compact, let loc = event.location?.split(separator: "\n").first, !loc.isEmpty {
                            Text("· " + loc).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, compact ? 4 : 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous)
                .fill(now ? color.opacity(0.16) : (compact ? Color.clear : Palette.card)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .help("Open in Calendar")
    }
}

extension EKEvent {
    /// Recurring events share an identifier, so key by identifier + start.
    var calendarItemExternalIdentifierOrID: String {
        "\(eventIdentifier ?? calendarItemIdentifier)-\(startDate.timeIntervalSince1970)"
    }
}

extension Calendar {
    func crestStartOfMonth(for d: Date) -> Date {
        date(from: dateComponents([.year, .month], from: d)) ?? startOfDay(for: d)
    }
}
