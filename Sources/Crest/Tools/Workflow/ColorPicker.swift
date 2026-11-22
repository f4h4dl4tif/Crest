import SwiftUI
import AppKit

// MARK: - Colour value

/// A sampled colour, always stored in sRGB (components 0...1).
struct PickedColor: Codable, Equatable, Identifiable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1
    var date = Date()

    var id: String { ColorFormat.hex.string(for: self, alpha: true) }

    init(r: Double, g: Double, b: Double, a: Double = 1, date: Date = Date()) {
        self.r = Self.clamp(r); self.g = Self.clamp(g); self.b = Self.clamp(b); self.a = Self.clamp(a)
        self.date = date
    }

    /// Converts any NSColor (P3, generic, catalog…) to sRGB first.
    init?(_ color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        self.init(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent),
                  a: Double(c.alphaComponent))
    }

    private static func clamp(_ v: Double) -> Double { min(1, max(0, v.isFinite ? v : 0)) }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    func sameColor(as o: PickedColor) -> Bool { id == o.id }

    // MARK: HSL

    var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        let d = mx - mn
        guard d > 0.000_01 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch mx {
        case r: h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    // MARK: WCAG

    /// Relative luminance per WCAG 2.x.
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.039_28 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    var contrastWithWhite: Double { 1.05 / (luminance + 0.05) }
    var contrastWithBlack: Double { (luminance + 0.05) / 0.05 }

    /// Text colour that reads best on top of this colour.
    var prefersDarkText: Bool { contrastWithBlack >= contrastWithWhite }
}

// MARK: - Output formats

enum ColorFormat: String, Codable, CaseIterable, Identifiable {
    case hex, rgb, hsl, swiftUI, nsColor, uiColor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hex: "HEX"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .swiftUI: "SwiftUI"
        case .nsColor: "NSColor"
        case .uiColor: "UIColor"
        }
    }

    func string(for c: PickedColor, alpha: Bool) -> String {
        let showAlpha = alpha && c.a < 0.999
        func byte(_ v: Double) -> Int { Int((v * 255).rounded()) }
        func f3(_ v: Double) -> String { String(format: "%.3f", v) }
        let a2 = String(format: "%.2f", c.a)
        switch self {
        case .hex:
            let base = String(format: "#%02X%02X%02X", byte(c.r), byte(c.g), byte(c.b))
            return showAlpha ? base + String(format: "%02X", byte(c.a)) : base
        case .rgb:
            return showAlpha ? "rgba(\(byte(c.r)), \(byte(c.g)), \(byte(c.b)), \(a2))"
                             : "rgb(\(byte(c.r)), \(byte(c.g)), \(byte(c.b)))"
        case .hsl:
            let (h, s, l) = c.hsl
            let body = "\(Int(h.rounded()) % 360), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%"
            return showAlpha ? "hsla(\(body), \(a2))" : "hsl(\(body))"
        case .swiftUI:
            let base = "Color(red: \(f3(c.r)), green: \(f3(c.g)), blue: \(f3(c.b))"
            return showAlpha ? base + ", opacity: \(a2))" : base + ")"
        case .nsColor:
            return "NSColor(srgbRed: \(f3(c.r)), green: \(f3(c.g)), blue: \(f3(c.b)), alpha: \(showAlpha ? a2 : "1.0"))"
        case .uiColor:
            return "UIColor(red: \(f3(c.r)), green: \(f3(c.g)), blue: \(f3(c.b)), alpha: \(showAlpha ? a2 : "1.0"))"
        }
    }
}

// MARK: - Service

final class ColorPickerService: ObservableObject {
    static let shared = ColorPickerService()

    private struct Saved: Codable {
        var current: PickedColor?
        var history: [PickedColor]
        var format: ColorFormat
        var alpha: Bool
    }

    static let historyLimit = 24

    @Published private(set) var current: PickedColor?
    @Published private(set) var history: [PickedColor] = []
    @Published var defaultFormat: ColorFormat = .hex { didSet { save() } }
    @Published var includeAlpha = false { didSet { save() } }
    @Published private(set) var isPicking = false
    /// The format most recently copied (drives the "Copied" feedback).
    @Published private(set) var copied: ColorFormat?

    private var sampler: NSColorSampler?
    private var copiedToken = 0
    private var loaded = false

    private init() {
        if let s = Store.load(Saved.self, from: "color-picker") {
            current = s.current
            history = Array(s.history.prefix(Self.historyLimit))
            defaultFormat = s.format
            includeAlpha = s.alpha
        }
        loaded = true
    }

    /// Closes the panel, shows the system eyedropper, then reopens on the Colour Picker tab
    /// with the colour copied in the default format.
    func pick() {
        DispatchQueue.main.async { self.beginPick() }
    }

    private func beginPick() {
        guard !isPicking else { return }
        isPicking = true
        PanelCommands.shared.setHold(false)
        PanelCommands.shared.close()
        // Let the panel animate away so it can't be sampled or steal the click.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let s = NSColorSampler()
            self.sampler = s
            s.show { [weak self] picked in
                DispatchQueue.main.async { self?.finishPick(picked) }
            }
        }
    }

    private func finishPick(_ ns: NSColor?) {
        sampler = nil
        isPicking = false
        guard let ns, let c = PickedColor(ns) else { return } // cancelled with Escape
        load(c)
        let text = copy(defaultFormat)
        PanelCommands.shared.open(.colors)
        LiveActivityCenter.shared.show(flash: .init(symbol: "eyedropper.halffull", tint: c.color,
                                                    text: "Copied \(text.count > 18 ? ColorFormat.hex.string(for: c, alpha: false) : text)"),
                                       for: 2.5)
    }

    /// Makes `c` the current colour and moves it to the front of history.
    func load(_ c: PickedColor) {
        var c = c
        c.date = Date()
        current = c
        history.removeAll { $0.sameColor(as: c) }
        history.insert(c, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        save()
    }

    func remove(_ c: PickedColor) {
        history.removeAll { $0.sameColor(as: c) }
        save()
    }

    func clearHistory() {
        history.removeAll()
        save()
    }

    func string(_ format: ColorFormat, for c: PickedColor? = nil) -> String? {
        guard let c = c ?? current else { return nil }
        return format.string(for: c, alpha: includeAlpha)
    }

    @discardableResult
    func copy(_ format: ColorFormat, color: PickedColor? = nil) -> String {
        guard let text = string(format, for: color) else { return "" }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        ClipboardStore.markOwnWrite()
        copiedToken += 1
        let token = copiedToken
        withAnimation(.easeOut(duration: 0.15)) { copied = format }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.copiedToken == token else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.copied = nil }
        }
        return text
    }

    private func save() {
        guard loaded else { return }
        Store.save(Saved(current: current, history: history, format: defaultFormat, alpha: includeAlpha), to: "color-picker")
    }
}

// MARK: - Tool view

struct ColorPickerToolView: View {
    @ObservedObject private var service = ColorPickerService.shared

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.gap) {
            leftColumn.frame(width: 196)
            rightColumn
        }
        .padding(.bottom, 4)
    }

    // MARK: Left: swatch + contrast

    private var leftColumn: some View {
        VStack(spacing: 8) {
            swatch
            if let c = service.current {
                contrastCard(c)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var swatch: some View {
        ZStack(alignment: .bottomLeading) {
            if let c = service.current {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(c.color)
                    .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                        .strokeBorder(Palette.stroke, lineWidth: 1))
                VStack(alignment: .leading, spacing: 1) {
                    Text(ColorFormat.hex.string(for: c, alpha: service.includeAlpha))
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    Text(ColorFormat.rgb.string(for: c, alpha: false))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .opacity(0.75)
                }
                .foregroundStyle(c.prefersDarkText ? Color.black : Color.white)
                .padding(10)
            } else {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Palette.tertiary, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                VStack(spacing: 5) {
                    Image(systemName: "eyedropper.halffull").font(.system(size: 22, weight: .light))
                    Text("No colour yet").font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: service.current == nil ? 150 : 104)
        .overlay(alignment: .topTrailing) {
            pickButton.padding(8)
        }
    }

    private var pickButton: some View {
        Button { service.pick() } label: {
            HStack(spacing: 5) {
                Image(systemName: "eyedropper").font(.system(size: 11, weight: .semibold))
                Text(service.isPicking ? "Picking…" : "Pick colour").font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(service.isPicking)
        .help("Close the panel and pick any colour on screen")
    }

    private func contrastCard(_ c: PickedColor) -> some View {
        Card(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Contrast", symbol: "circle.lefthalf.filled")
                contrastRow(c, on: .white, ratio: c.contrastWithWhite, label: "White")
                contrastRow(c, on: .black, ratio: c.contrastWithBlack, label: "Black")
            }
        }
    }

    private func contrastRow(_ c: PickedColor, on bg: Color, ratio: Double, label: String) -> some View {
        HStack(spacing: 7) {
            Text("Aa")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(c.color)
                .frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bg))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: "%.2f:1", ratio))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.text)
                Text("on \(label.lowercased())").font(.system(size: 9.5)).foregroundStyle(Palette.tertiary)
            }
            Spacer(minLength: 2)
            WCAGBadge(ratio: ratio)
        }
    }

    // MARK: Right: formats + history

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if service.current != nil {
                formatsList
            } else {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pick any pixel on screen").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        Text("The panel tucks away, you click a colour, and it's copied as \(service.defaultFormat.title). Press Escape to cancel.")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        PrimaryButton(title: "Pick colour", symbol: "eyedropper", disabled: service.isPicking) { service.pick() }
                            .padding(.top, 2)
                    }
                }
            }
            Spacer(minLength: 0)
            historySection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 6) {
            SectionLabel(text: "Formats", symbol: "number")
            Spacer()
            Menu {
                Section("Copy after picking as") {
                    ForEach(ColorFormat.allCases) { f in
                        Button {
                            service.defaultFormat = f
                        } label: {
                            if f == service.defaultFormat { Label(f.title, systemImage: "checkmark") } else { Text(f.title) }
                        }
                    }
                }
                Divider()
                Toggle("Include alpha when not opaque", isOn: $service.includeAlpha)
            } label: {
                HStack(spacing: 3) {
                    Text("Copies as \(service.defaultFormat.title)").font(.system(size: 10.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                }
                .foregroundStyle(Palette.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var formatsList: some View {
        VStack(spacing: 1) {
            ForEach(ColorFormat.allCases) { f in
                FormatRow(format: f,
                          value: service.string(f) ?? "",
                          isDefault: f == service.defaultFormat,
                          copied: service.copied == f) {
                    service.copy(f)
                }
                .contextMenu {
                    Button("Copy \(f.title)") { service.copy(f) }
                    Button("Use \(f.title) as default") { service.defaultFormat = f }
                }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SectionLabel(text: "Recent", symbol: "clock")
                Spacer()
                if !service.history.isEmpty {
                    Button("Clear") { withAnimation(.snappy) { service.clearHistory() } }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.tertiary)
                }
            }
            if service.history.isEmpty {
                Text("Colours you pick appear here.")
                    .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                    .frame(height: 22, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(service.history) { c in
                            HistorySwatch(color: c, selected: service.current?.sameColor(as: c) == true) {
                                withAnimation(.snappy(duration: 0.2)) { service.load(c) }
                            }
                            .contextMenu {
                                Button("Copy \(service.defaultFormat.title)") { service.copy(service.defaultFormat, color: c) }
                                Button("Copy HEX") { service.copy(.hex, color: c) }
                                Divider()
                                Button("Delete", role: .destructive) { withAnimation(.snappy) { service.remove(c) } }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
            }
        }
    }
}

// MARK: - Pieces

private struct FormatRow: View {
    let format: ColorFormat
    let value: String
    let isDefault: Bool
    let copied: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    Text(format.title).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isDefault ? Palette.accent : Palette.secondary)
                    if isDefault {
                        Circle().fill(Palette.accent).frame(width: 4, height: 4)
                    }
                }
                .frame(width: 64, alignment: .leading)
                Text(value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.disabled)
                Spacer(minLength: 4)
                if copied {
                    Label("Copied", systemImage: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.green)
                        .transition(.opacity)
                } else {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.tertiary)
                        .opacity(hover ? 1 : 0)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? Palette.cardHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Copy \(format.title)")
    }
}

private struct HistorySwatch: View {
    let color: PickedColor
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.color)
                .frame(width: 24, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.white : Palette.stroke, lineWidth: selected ? 1.5 : 1))
                .scaleEffect(hover ? 1.08 : 1)
                .animation(.snappy(duration: 0.15), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(ColorFormat.hex.string(for: color, alpha: true))
    }
}

private struct WCAGBadge: View {
    let ratio: Double

    private var level: (String, Color) {
        switch ratio {
        case 7...: ("AAA", Palette.green)
        case 4.5...: ("AA", Palette.green)
        case 3...: ("AA Large", Palette.yellow)
        default: ("Fail", Palette.red)
        }
    }

    var body: some View {
        let (text, tint) = level
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.16)))
            .help(String(format: "WCAG contrast %.2f:1 — AA needs 4.5, AAA 7, large text 3", ratio))
    }
}
