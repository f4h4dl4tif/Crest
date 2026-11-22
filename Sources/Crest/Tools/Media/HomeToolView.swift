import SwiftUI
import EventKit

struct HomeToolView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var np = NowPlayingService.shared
    @ObservedObject private var ek = EventKitService.shared

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    greeting
                    nowPlayingCard
                        .frame(maxHeight: .infinity)
                }
                .frame(width: geo.size.width * 0.5)

                VStack(alignment: .leading, spacing: 10) {
                    todaySection
                    remindersSection
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.vertical, 2)
        .onAppear {
            ek.refreshAccess()
            if ek.remindersAccess == .granted { ek.fetchReminders() }
        }
    }

    // MARK: Greeting

    private var greeting: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 1) {
                Text(settings.userName.isEmpty ? "Hello!" : "Hello, \(settings.userName)!")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(Fmt.day(ctx.date, format: "EEEE, d MMMM"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
        }
    }

    // MARK: Now playing

    @ViewBuilder private var nowPlayingCard: some View {
        Card(padding: 12) {
            if let t = np.track {
                HomeNowPlaying(track: t, artwork: np.artwork, accent: np.accent)
            } else if let denied = np.automationDenied {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Allow control of \(denied.displayName)", systemImage: "lock.shield")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("Privacy & Security › Automation").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    SecondaryButton(title: "Open Settings") { np.openAutomationSettings() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                MediaNothingPlayingView(compact: true)
            }
        }
        .background(alignment: .topLeading) {
            // Soft glow from the cover colour.
            if np.track != nil {
                RadialGradient(colors: [np.accent.opacity(0.22), .clear], center: .topLeading, startRadius: 0, endRadius: 220)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Today

    private var todaySection: some View {
        let upcoming: (label: String, events: [EKEvent]) = ek.calendarAccess == .granted ? ek.upcomingToday(limit: 3) : (label: "Today", events: [])
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel(text: upcoming.label, symbol: "calendar")
                Spacer()
                if ek.calendarAccess == .granted {
                    Text(Fmt.day(Date(), format: "d MMM")).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                }
            }
            if ek.calendarAccess != .granted {
                EKAccessGate(access: ek.calendarAccess, kind: .event, compact: true)
            } else if upcoming.events.isEmpty {
                Text("No more events today")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
                    .padding(.vertical, 6).padding(.horizontal, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(upcoming.events, id: \.calendarItemExternalIdentifierOrID) { e in
                        CalendarEventRow(event: e, day: e.startDate < Calendar.current.startOfDay(for: Date()) ? Date() : e.startDate, compact: true)
                    }
                }
            }
        }
    }

    // MARK: Reminders

    private var remindersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel(text: "Reminders", symbol: "checklist")
                Spacer()
                if ek.remindersAccess == .granted, !ek.reminders.isEmpty {
                    Text("\(ek.reminders.count)").font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.tertiary)
                }
            }
            if ek.remindersAccess != .granted {
                EKAccessGate(access: ek.remindersAccess, kind: .reminder, compact: true)
            } else if ek.reminders.isEmpty {
                Text(ek.remindersLoaded ? "All caught up" : "Loading…")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
                    .padding(.vertical, 6).padding(.horizontal, 4)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(ek.reminders.prefix(6), id: \.calendarItemIdentifier) { r in
                            EKReminderRow(reminder: r, showList: false, compact: true)
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                        }
                    }
                }
            }
        }
    }
}

private struct HomeNowPlaying: View {
    let track: NowPlayingTrack
    let artwork: NSImage?
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                MediaArtwork(image: artwork, radius: 11, tint: accent)
                    .frame(width: 76, height: 76)
                    .shadow(color: accent.opacity(0.3), radius: 8, y: 3)
                    .overlay(alignment: .bottomTrailing) {
                        MediaSourceBadge(source: track.source, showName: false, size: 13)
                            .background(Capsule().fill(.black.opacity(0.55)))
                            .offset(x: 5, y: 5)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(track.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if track.isPlaying {
                            EqualizerView(tint: accent, bars: 3).frame(width: 12, height: 10)
                        }
                    }
                    Text([track.artist, track.source.displayName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                    if !track.album.isEmpty {
                        Text(track.album)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 6)
            MediaProgress(track: track, tint: accent)
            HStack {
                Spacer()
                MediaTransportControls(track: track, scale: 1)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
