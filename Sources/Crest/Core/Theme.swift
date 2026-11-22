import SwiftUI
import AppKit

// MARK: - Palette
//
// The panel is always pure black (it continues the hardware notch), so the palette
// is a fixed dark one rather than following the system appearance.

enum Palette {
    static let background = Color.black
    static let card = Color.white.opacity(0.07)
    static let cardHover = Color.white.opacity(0.11)
    static let stroke = Color.white.opacity(0.08)
    static let text = Color.white
    static let secondary = Color.white.opacity(0.58)
    static let tertiary = Color.white.opacity(0.36)
    static let accent = Color(red: 0.40, green: 0.58, blue: 1.0)
    static let purple = Color(red: 0.66, green: 0.58, blue: 1.0)
    static let green = Color(red: 0.30, green: 0.85, blue: 0.48)
    static let red = Color(red: 1.0, green: 0.38, blue: 0.36)
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.24)
    static let yellow = Color(red: 1.0, green: 0.84, blue: 0.30)
    static let teal = Color(red: 0.32, green: 0.80, blue: 0.86)
    static let pink = Color(red: 1.0, green: 0.45, blue: 0.68)
}

enum Metrics {
    static let cardRadius: CGFloat = 14
    static let smallRadius: CGFloat = 9
    static let gap: CGFloat = 10
}

// MARK: - Cards & labels

/// The standard rounded tile used across every tool.
struct Card<Content: View>: View {
    var padding: CGFloat = 12
    var highlight = false
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(highlight ? Palette.cardHover : Palette.card)
            )
    }
}

/// Small uppercase-ish caption above a group ("Today", "Reminders", "Top pages").
struct SectionLabel: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = Palette.secondary
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(tint)
    }
}

/// Large numeric readout ("$5,997.00", "24°", "34%").
struct BigNumber: View {
    let text: String
    var size: CGFloat = 26
    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// A small metric tile: caption on top, value under it.
struct StatTile: View {
    let title: String
    let value: String
    var detail: String? = nil
    var tint: Color = Palette.text
    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.secondary)
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let detail {
                    Text(detail).font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Buttons

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 26
    var tint: Color = Palette.secondary
    var active = false
    var help: String? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(active ? Palette.text : (hover ? Palette.text : tint))
                .frame(width: size, height: size)
                .background(Circle().fill(active ? Palette.accent.opacity(0.85) : (hover ? Palette.cardHover : Color.clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help ?? "")
    }
}

struct PrimaryButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = Palette.accent
    var disabled = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(disabled ? 0.35 : (hover ? 1 : 0.88))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover = $0 }
    }
}

struct SecondaryButton: View {
    let title: String
    var symbol: String? = nil
    var active = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(active ? Palette.text : Palette.text.opacity(0.85))
            .padding(.horizontal, 11).padding(.vertical, 5.5)
            .background(Capsule().fill(active ? Palette.accent.opacity(0.8) : (hover ? Palette.cardHover : Palette.card)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Capsule segmented control ("Today | 7D | 30D", "Timer | Stopwatch | Pomodoro").
struct PillTabs<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    var compact = false
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let (value, label) = options[i]
                let selected = value == selection
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = value }
                } label: {
                    Text(label)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.text : Palette.secondary)
                        .padding(.horizontal, compact ? 8 : 10).padding(.vertical, compact ? 3.5 : 4.5)
                        .background {
                            if selected {
                                Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "pill", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.card))
    }
}

// MARK: - Inputs

struct PanelTextField: View {
    let placeholder: String
    @Binding var text: String
    var symbol: String? = nil
    var secure = false
    var onSubmit: () -> Void = {}
    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.tertiary)
            }
            Group {
                if secure {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Palette.tertiary))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Palette.tertiary))
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.text)
            .onSubmit(onSubmit)
            if !text.isEmpty && !secure {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.card))
    }
}

/// Round checkbox used by To-Dos and Reminders.
struct CheckCircle: View {
    let checked: Bool
    var tint: Color = Palette.accent
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(checked ? tint : Palette.tertiary, lineWidth: 1.5)
                if checked {
                    Circle().fill(tint).padding(3)
                }
            }
            .frame(width: 15, height: 15)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Status views

struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Palette.tertiary)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
            if let message {
                Text(message).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 360)
            }
            if let actionTitle, let action {
                PrimaryButton(title: actionTitle, action: action).padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ToolPlaceholder: View {
    let name: String
    var body: some View { EmptyStateView(symbol: "hammer", title: name, message: "Coming soon.") }
}

/// Thin horizontal progress bar.
struct ProgressBar: View {
    let value: Double // 0...1
    var tint: Color = Palette.accent
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(tint).frame(width: max(height, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// Small line chart for trends (stocks, usage, stats history).
struct Sparkline: View {
    let values: [Double]
    var tint: Color = Palette.accent
    var fill = true
    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                if fill, pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
    }
    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1, let lo = values.min(), let hi = values.max() else { return [] }
        let span = hi - lo == 0 ? 1 : hi - lo
        return values.enumerated().map { i, v in
            CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                    y: size.height - size.height * CGFloat((v - lo) / span) * 0.92 - 2)
        }
    }
}

/// Simple vertical bar chart (daily sales, usage by day).
struct MiniBarChart: View {
    let values: [Double]
    var tint: Color = Palette.accent
    var highlightLast = true
    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 0.0001)
            HStack(alignment: .bottom, spacing: max(1, geo.size.width / CGFloat(max(values.count, 1)) * 0.25)) {
                ForEach(values.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(tint.opacity(highlightLast && i == values.count - 1 ? 1 : 0.55))
                        .frame(height: max(2, geo.size.height * CGFloat(values[i] / maxV)))
                }
            }
        }
    }
}

// MARK: - Modifiers

struct HoverHighlight: ViewModifier {
    var radius: CGFloat = Metrics.smallRadius
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? Palette.cardHover : .clear))
            .onHover { hover = $0 }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = Metrics.smallRadius) -> some View { modifier(HoverHighlight(radius: radius)) }
}

// MARK: - Formatting

enum Fmt {
    static func currency(_ value: Double, code: String = "USD", decimals: Int = 2) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.maximumFractionDigits = decimals
        f.minimumFractionDigits = decimals
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func number(_ value: Double, decimals: Int = 0) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = decimals
        f.minimumFractionDigits = decimals
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// 1.2K, 3.4M, 2.5B
    static func compact(_ value: Double) -> String {
        let a = abs(value)
        switch a {
        case 1_000_000_000...: return String(format: "%.1fB", value / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", value / 1_000_000)
        case 1_000...: return String(format: "%.1fK", value / 1_000)
        default: return String(format: "%.0f", value)
        }
    }

    static func bytes(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    static func percent(_ value: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f%%", value * 100)
    }

    /// "now", "33m", "1h", "2d"
    static func age(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86400: return "\(Int(s / 3600))h"
        default: return "\(Int(s / 86400))d"
        }
    }

    /// 1:42, 1:02:03
    static func clock(_ seconds: TimeInterval) -> String {
        let t = Int(max(0, seconds.rounded()))
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "1d 15h", "21m"
    static func duration(_ seconds: TimeInterval) -> String {
        let t = Int(max(0, seconds))
        let d = t / 86400, h = (t % 86400) / 3600, m = (t % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }

    static func day(_ date: Date, format: String = "EEE, d MMM") -> String {
        let f = DateFormatter(); f.dateFormat = format; return f.string(from: date)
    }
}

// MARK: - App icons

enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = img
        return img
    }
}
