import SwiftUI

/// Every tool that can appear in the panel's tab bar.
enum ToolID: String, CaseIterable, Codable, Identifiable {
    case home, nowPlaying, revenue, aiUsage, analytics, shelf, todos, calendar, reminders,
         timers, stats, weather, clipboard, notes, stocks, shortcuts, emoji, units,
         ask, teleprompter, mirror, capture, converter, controls, devices, alerts, colors, meeting, feedback

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .nowPlaying: "Now Playing"
        case .revenue: "Revenue"
        case .aiUsage: "AI Usage"
        case .analytics: "Analytics"
        case .shelf: "Shelf"
        case .todos: "To-Dos"
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        case .timers: "Timers"
        case .stats: "Stats"
        case .weather: "Weather"
        case .clipboard: "Clipboard"
        case .notes: "Notes"
        case .stocks: "Stocks"
        case .shortcuts: "Shortcuts"
        case .emoji: "Emoji"
        case .units: "Units"
        case .ask: "Ask Crest"
        case .teleprompter: "Teleprompter"
        case .mirror: "Mirror"
        case .capture: "Capture"
        case .converter: "Image Converter"
        case .controls: "Controls"
        case .devices: "Devices"
        case .alerts: "Alerts"
        case .colors: "Colour Picker"
        case .meeting: "Meeting"
        case .feedback: "Feedback"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .nowPlaying: "music.note"
        case .revenue: "dollarsign.circle.fill"
        case .aiUsage: "gauge.with.dots.needle.67percent"
        case .analytics: "chart.xyaxis.line"
        case .shelf: "tray.full.fill"
        case .todos: "checklist"
        case .calendar: "calendar"
        case .reminders: "list.bullet.circle.fill"
        case .timers: "timer"
        case .stats: "cpu"
        case .weather: "cloud.sun.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .notes: "note.text"
        case .stocks: "chart.line.uptrend.xyaxis"
        case .shortcuts: "square.stack.3d.up.fill"
        case .emoji: "face.smiling"
        case .units: "arrow.left.arrow.right"
        case .ask: "sparkles"
        case .teleprompter: "text.alignleft"
        case .mirror: "camera.fill"
        case .capture: "camera.viewfinder"
        case .converter: "photo.on.rectangle.angled"
        case .controls: "slider.horizontal.3"
        case .devices: "battery.75percent"
        case .alerts: "bell.badge.fill"
        case .colors: "eyedropper.halffull"
        case .meeting: "video.fill"
        case .feedback: "envelope.fill"
        }
    }

    /// One-line description shown in Settings.
    var blurb: String {
        switch self {
        case .home: "Now playing, today's events and reminders"
        case .nowPlaying: "Cover, controls and synced lyrics"
        case .revenue: "Sales from Stripe, Polar, Gumroad and more"
        case .aiUsage: "Claude Code, Codex and OpenRouter usage"
        case .analytics: "Visitors from DataFast or Google Analytics"
        case .shelf: "Drop files, AirDrop them"
        case .todos: "A quick list for the task at hand"
        case .calendar: "Your month and today's events"
        case .reminders: "Check things off"
        case .timers: "Timer, stopwatch, Pomodoro, water"
        case .stats: "CPU, memory, disk, network, battery"
        case .weather: "Now, hourly and 7-day"
        case .clipboard: "Everything you copied"
        case .notes: "Jot it down"
        case .stocks: "Your tickers with live charts"
        case .shortcuts: "Run macOS Shortcuts"
        case .emoji: "Search every emoji"
        case .units: "Converts as you type"
        case .ask: "Private on-device AI chat"
        case .teleprompter: "Read your script under the camera"
        case .mirror: "Quick camera check"
        case .capture: "Screenshots and screen recording"
        case .converter: "Convert images, export PDF"
        case .controls: "Night Light, brightness, keyboard light, keep awake"
        case .devices: "Mac, AirPods, mouse and keyboard battery; camera and mic use"
        case .alerts: "Calendar and message alerts in the notch, volume HUD"
        case .colors: "Eyedropper with HEX, RGB and SwiftUI output"
        case .meeting: "One tap: Do Not Disturb, clean desktop, mirror, teleprompter"
        case .feedback: "Request a feature or report a bug"
        }
    }

    @ViewBuilder
    var view: some View {
        switch self {
        case .home: HomeToolView()
        case .nowPlaying: NowPlayingToolView()
        case .revenue: RevenueToolView()
        case .aiUsage: AIUsageToolView()
        case .analytics: AnalyticsToolView()
        case .shelf: ShelfToolView()
        case .todos: TodosToolView()
        case .calendar: CalendarToolView()
        case .reminders: RemindersToolView()
        case .timers: TimersToolView()
        case .stats: StatsToolView()
        case .weather: WeatherToolView()
        case .clipboard: ClipboardToolView()
        case .notes: NotesToolView()
        case .stocks: StocksToolView()
        case .shortcuts: ShortcutsToolView()
        case .emoji: EmojiToolView()
        case .units: UnitsToolView()
        case .ask: AskToolView()
        case .teleprompter: TeleprompterToolView()
        case .mirror: MirrorToolView()
        case .capture: CaptureToolView()
        case .converter: ConverterToolView()
        case .controls: ControlsToolView()
        case .devices: DevicesToolView()
        case .alerts: AlertsToolView()
        case .colors: ColorPickerToolView()
        case .meeting: MeetingToolView()
        case .feedback: FeedbackToolView()
        }
    }
}
