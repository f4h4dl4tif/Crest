import SwiftUI
import Foundation

// MARK: - Currency rates

final class CurrencyRates: ObservableObject {
    static let shared = CurrencyRates()

    struct Snapshot: Codable {
        var base: String
        var date: String       // ECB reference date
        var fetched: Date
        var rates: [String: Double]
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var loading = false
    @Published private(set) var error: String?

    /// Currencies shown first; the rest follow alphabetically.
    static let common = ["USD", "EUR", "GBP", "JPY", "CAD", "AUD", "CHF", "CNY", "INR", "SEK", "NZD", "SGD", "HKD", "KRW", "MXN", "BRL"]

    private init() { snapshot = Store.load(Snapshot.self, from: "currency-rates") }

    var codes: [String] {
        let available = Set((snapshot?.rates.keys).map(Array.init) ?? []).union(["USD"])
        let first = Self.common.filter { available.contains($0) || snapshot == nil }
        let rest = available.subtracting(first).sorted()
        return first + rest
    }

    func refreshIfStale() {
        if let s = snapshot, Date().timeIntervalSince(s.fetched) < 12 * 3600 { return }
        refresh()
    }

    func refresh() {
        guard !loading, let url = URL(string: "https://api.frankfurter.app/latest?from=USD") else { return }
        loading = true
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { [weak self] data, response, err in
            struct Payload: Decodable { var base: String; var date: String; var rates: [String: Double] }
            let decoded = data.flatMap { try? JSONDecoder().decode(Payload.self, from: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                guard let p = decoded, !p.rates.isEmpty else {
                    self.error = err?.localizedDescription ?? "Couldn't load exchange rates"
                    return
                }
                var rates = p.rates
                rates[p.base] = 1
                let snap = Snapshot(base: p.base, date: p.date, fetched: Date(), rates: rates)
                self.snapshot = snap
                self.error = nil
                Store.save(snap, to: "currency-rates")
            }
        }.resume()
    }

    /// Units per 1 USD.
    func rate(_ code: String) -> Double? {
        if code == "USD" { return 1 }
        return snapshot?.rates[code]
    }

    static func name(_ code: String) -> String {
        Locale.current.localizedString(forCurrencyCode: code) ?? code
    }
}

// MARK: - Unit model

struct UnitChoice: Identifiable, Hashable {
    enum Kind: Hashable {
        case dimension(Dimension)
        case factor(Double)          // multiplier to the category's base unit (bytes)
        case currency(String)
    }
    let id: String
    let label: String
    let symbol: String
    let kind: Kind

    static func == (a: UnitChoice, b: UnitChoice) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum UnitCategory: String, CaseIterable, Identifiable {
    case money, length, mass, temp, data, volume, speed
    var id: String { rawValue }

    var title: String {
        switch self {
        case .money: "Money"
        case .length: "Length"
        case .mass: "Mass"
        case .temp: "Temp"
        case .data: "Data"
        case .volume: "Volume"
        case .speed: "Speed"
        }
    }

    private static func d(_ id: String, _ label: String, _ symbol: String, _ unit: Dimension) -> UnitChoice {
        UnitChoice(id: id, label: label, symbol: symbol, kind: .dimension(unit))
    }
    private static func f(_ id: String, _ label: String, _ symbol: String, _ factor: Double) -> UnitChoice {
        UnitChoice(id: id, label: label, symbol: symbol, kind: .factor(factor))
    }

    var units: [UnitChoice] {
        switch self {
        case .money:
            return CurrencyRates.shared.codes.map {
                UnitChoice(id: $0, label: CurrencyRates.name($0), symbol: $0, kind: .currency($0))
            }
        case .length:
            return [
                Self.d("mm", "Millimetres", "mm", UnitLength.millimeters),
                Self.d("cm", "Centimetres", "cm", UnitLength.centimeters),
                Self.d("m", "Metres", "m", UnitLength.meters),
                Self.d("km", "Kilometres", "km", UnitLength.kilometers),
                Self.d("in", "Inches", "in", UnitLength.inches),
                Self.d("ft", "Feet", "ft", UnitLength.feet),
                Self.d("yd", "Yards", "yd", UnitLength.yards),
                Self.d("mi", "Miles", "mi", UnitLength.miles),
                Self.d("nmi", "Nautical miles", "nmi", UnitLength.nauticalMiles),
            ]
        case .mass:
            return [
                Self.d("mg", "Milligrams", "mg", UnitMass.milligrams),
                Self.d("g", "Grams", "g", UnitMass.grams),
                Self.d("kg", "Kilograms", "kg", UnitMass.kilograms),
                Self.d("t", "Tonnes", "t", UnitMass.metricTons),
                Self.d("oz", "Ounces", "oz", UnitMass.ounces),
                Self.d("lb", "Pounds", "lb", UnitMass.pounds),
                Self.d("st", "Stone", "st", UnitMass.stones),
            ]
        case .temp:
            return [
                Self.d("c", "Celsius", "°C", UnitTemperature.celsius),
                Self.d("f", "Fahrenheit", "°F", UnitTemperature.fahrenheit),
                Self.d("k", "Kelvin", "K", UnitTemperature.kelvin),
            ]
        case .data:
            return [
                Self.f("b", "Bits", "bit", 0.125),
                Self.f("B", "Bytes", "B", 1),
                Self.f("KB", "Kilobytes", "KB", 1e3),
                Self.f("MB", "Megabytes", "MB", 1e6),
                Self.f("GB", "Gigabytes", "GB", 1e9),
                Self.f("TB", "Terabytes", "TB", 1e12),
                Self.f("PB", "Petabytes", "PB", 1e15),
                Self.f("KiB", "Kibibytes", "KiB", 1024),
                Self.f("MiB", "Mebibytes", "MiB", 1_048_576),
                Self.f("GiB", "Gibibytes", "GiB", 1_073_741_824),
                Self.f("TiB", "Tebibytes", "TiB", 1_099_511_627_776),
                Self.f("Mb", "Megabits", "Mbit", 125_000),
                Self.f("Gb", "Gigabits", "Gbit", 125_000_000),
            ]
        case .volume:
            return [
                Self.d("ml", "Millilitres", "mL", UnitVolume.milliliters),
                Self.d("l", "Litres", "L", UnitVolume.liters),
                Self.d("m3", "Cubic metres", "m³", UnitVolume.cubicMeters),
                Self.d("tsp", "Teaspoons", "tsp", UnitVolume.teaspoons),
                Self.d("tbsp", "Tablespoons", "tbsp", UnitVolume.tablespoons),
                Self.d("floz", "Fluid ounces (US)", "fl oz", UnitVolume.fluidOunces),
                Self.d("cup", "Cups (US)", "cup", UnitVolume.cups),
                Self.d("pt", "Pints (US)", "pt", UnitVolume.pints),
                Self.d("qt", "Quarts (US)", "qt", UnitVolume.quarts),
                Self.d("gal", "Gallons (US)", "gal", UnitVolume.gallons),
                Self.d("impgal", "Gallons (UK)", "UK gal", UnitVolume.imperialGallons),
            ]
        case .speed:
            return [
                Self.d("ms", "Metres per second", "m/s", UnitSpeed.metersPerSecond),
                Self.d("kmh", "Kilometres per hour", "km/h", UnitSpeed.kilometersPerHour),
                Self.d("mph", "Miles per hour", "mph", UnitSpeed.milesPerHour),
                Self.d("kn", "Knots", "kn", UnitSpeed.knots),
                Self.d("fts", "Feet per second", "ft/s", UnitSpeed(symbol: "ft/s", converter: UnitConverterLinear(coefficient: 0.3048))),
            ]
        }
    }

    /// Sensible starting pair.
    var defaults: (String, String) {
        switch self {
        case .money: ("USD", "EUR")
        case .length: ("km", "mi")
        case .mass: ("kg", "lb")
        case .temp: ("c", "f")
        case .data: ("GB", "GiB")
        case .volume: ("l", "gal")
        case .speed: ("kmh", "mph")
        }
    }
}

enum UnitMath {
    static func convert(_ value: Double, from: UnitChoice, to: UnitChoice) -> Double? {
        switch (from.kind, to.kind) {
        case let (.dimension(a), .dimension(b)):
            return Measurement(value: value, unit: a).converted(to: b).value
        case let (.factor(a), .factor(b)):
            return value * a / b
        case let (.currency(a), .currency(b)):
            guard let ra = CurrencyRates.shared.rate(a), let rb = CurrencyRates.shared.rate(b), ra > 0 else { return nil }
            return value / ra * rb
        default:
            return nil
        }
    }

    static func parse(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        let dec = Locale.current.decimalSeparator ?? "."
        let group = Locale.current.groupingSeparator ?? ","
        t = t.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{00A0}", with: "")
        if dec != "." {
            t = t.replacingOccurrences(of: group, with: "").replacingOccurrences(of: dec, with: ".")
        } else {
            t = t.replacingOccurrences(of: ",", with: "")
        }
        return Double(t)
    }

    static func format(_ v: Double, money: Bool = false) -> String {
        guard v.isFinite else { return "" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        let a = abs(v)
        if money {
            f.maximumFractionDigits = a >= 1 ? 2 : 4
            f.minimumFractionDigits = 0
        } else if a == 0 {
            f.maximumFractionDigits = 0
        } else if a >= 1e15 || a < 1e-6 {
            f.numberStyle = .scientific
            f.maximumSignificantDigits = 6
        } else if a >= 1 {
            f.maximumFractionDigits = max(0, 6 - Int(log10(a)))
        } else {
            f.usesSignificantDigits = true
            f.maximumSignificantDigits = 6
        }
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
}

// MARK: - View

struct UnitsToolView: View {
    @ObservedObject private var rates = CurrencyRates.shared
    /// "calc" for the calculator, otherwise a UnitCategory raw value.
    @AppStorage("units.category") private var categoryRaw = Self.calcTab
    @State private var left = "1"
    @State private var right = ""
    @State private var leftID = ""
    @State private var rightID = ""
    @State private var lastEdited = 0   // 0 = left, 1 = right
    @State private var swapAngle = 0.0
    @StateObject private var toast = ToastModel()

    static let calcTab = "calc"
    private var isCalc: Bool { categoryRaw == Self.calcTab }
    private var category: UnitCategory { UnitCategory(rawValue: categoryRaw) ?? .length }
    private var units: [UnitChoice] { category.units }
    private var leftUnit: UnitChoice? { units.first { $0.id == leftID } ?? units.first }
    private var rightUnit: UnitChoice? { units.first { $0.id == rightID } ?? units.dropFirst().first }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                PillTabs(selection: Binding(get: { categoryRaw }, set: { select($0) }),
                         options: [(Self.calcTab, "Calc")] + UnitCategory.allCases.map { ($0.rawValue, $0.title) })
                Spacer(minLength: 0)
            }

            if isCalc {
                CalcPane()
            } else {
                converter
            }
        }
        .padding(.top, 4)
        .toast(toast)
        .onAppear {
            if leftID.isEmpty { applyDefaults() }
            if !isCalc && category == .money { rates.refreshIfStale() }
            recompute()
        }
        .onChange(of: rates.snapshot?.fetched) { _, _ in recompute() }
    }

    @ViewBuilder private var converter: some View {
        HStack(spacing: 10) {
            ValuePane(text: leftBinding, unit: leftUnit, units: units, money: category == .money) { u in
                leftID = u.id; recompute()
            } onCopy: { copy(left, leftUnit) }
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { swapAngle += 180 }
                swap(&leftID, &rightID)
                swap(&left, &right)
                lastEdited = 1 - lastEdited
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Palette.cardHover))
                    .rotationEffect(.degrees(swapAngle))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Swap units")
            ValuePane(text: rightBinding, unit: rightUnit, units: units, money: category == .money) { u in
                rightID = u.id; recompute()
            } onCopy: { copy(right, rightUnit) }
        }

        infoLine
        Spacer(minLength: 0)
    }

    private func select(_ raw: String) {
        guard raw != categoryRaw else { return }
        if raw == Self.calcTab { categoryRaw = raw; return }
        guard let c = UnitCategory(rawValue: raw) else { return }
        if isCalc {
            // Coming back from Calc: keep the previous pair if it belongs to this category.
            categoryRaw = c.rawValue
            if !c.units.contains(where: { $0.id == leftID }) || !c.units.contains(where: { $0.id == rightID }) {
                applyDefaults()
            }
            if c == .money { rates.refreshIfStale() }
            recompute()
        } else {
            switchTo(c)
        }
    }

    // MARK: Bindings

    private var leftBinding: Binding<String> {
        Binding(get: { left }, set: { v in
            left = v
            lastEdited = 0
            right = converted(v, from: leftUnit, to: rightUnit)
        })
    }

    private var rightBinding: Binding<String> {
        Binding(get: { right }, set: { v in
            right = v
            lastEdited = 1
            left = converted(v, from: rightUnit, to: leftUnit)
        })
    }

    private func converted(_ s: String, from: UnitChoice?, to: UnitChoice?) -> String {
        guard let from, let to, let v = UnitMath.parse(s),
              let out = UnitMath.convert(v, from: from, to: to) else { return "" }
        return UnitMath.format(out, money: category == .money)
    }

    private func recompute() {
        if lastEdited == 0 { right = converted(left, from: leftUnit, to: rightUnit) }
        else { left = converted(right, from: rightUnit, to: leftUnit) }
    }

    private func switchTo(_ c: UnitCategory) {
        guard c != category else { return }
        categoryRaw = c.rawValue
        applyDefaults()
        if c == .money { rates.refreshIfStale() }
        recompute()
    }

    private func applyDefaults() {
        let (a, b) = category.defaults
        leftID = a
        rightID = b
        lastEdited = 0
        if UnitMath.parse(left) == nil { left = category == .temp ? "20" : "1" }
    }

    private func copy(_ value: String, _ unit: UnitChoice?) {
        guard !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        ClipboardStore.markOwnWrite()
        toast.show("Copied \(value) \(unit?.symbol ?? "")")
    }

    // MARK: Info

    @ViewBuilder private var infoLine: some View {
        HStack(spacing: 6) {
            if let l = leftUnit, let r = rightUnit, let one = UnitMath.convert(1, from: l, to: r) {
                Text("1 \(l.symbol) = \(UnitMath.format(one, money: false)) \(r.symbol)")
                    .foregroundStyle(Palette.secondary)
            }
            Spacer()
            if category == .money {
                if rates.loading {
                    ProgressView().controlSize(.small).scaleEffect(0.6)
                }
                if let s = rates.snapshot {
                    Text("Rates from \(Self.rateDate(s.date)) · updated \(Fmt.age(s.fetched)) ago".replacingOccurrences(of: "now ago", with: "just now"))
                        .foregroundStyle(Palette.tertiary)
                } else if let e = rates.error {
                    Text(e).foregroundStyle(Palette.orange).lineLimit(1)
                } else {
                    Text("Loading rates…").foregroundStyle(Palette.tertiary)
                }
                IconButton(symbol: "arrow.clockwise", size: 20, help: "Refresh rates") { rates.refresh() }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
    }

    private static func rateDate(_ s: String) -> String {
        let p = DateFormatter()
        p.dateFormat = "yyyy-MM-dd"
        p.locale = Locale(identifier: "en_US_POSIX")
        guard let d = p.date(from: s) else { return s }
        return Fmt.day(d, format: "d MMM")
    }
}

private struct ValuePane: View {
    @Binding var text: String
    let unit: UnitChoice?
    let units: [UnitChoice]
    let money: Bool
    let onPick: (UnitChoice) -> Void
    let onCopy: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(units) { u in
                    Button {
                        onPick(u)
                    } label: {
                        if u.id == unit?.id { Label("\(u.label) (\(u.symbol))", systemImage: "checkmark") }
                        else { Text("\(u.label) (\(u.symbol))") }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(unit?.label ?? "—").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField("", text: $text, prompt: Text("0").foregroundStyle(Palette.tertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.text)
                    .focused($focused)
                    .lineLimit(1)
                Text(unit?.symbol ?? "")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize()
            }
            HStack {
                if money, let code = unit?.id, let pretty = prettyMoney(code) {
                    Text(pretty).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
                Spacer()
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.tertiary)
                }
                .buttonStyle(.plain)
                .help("Copy value")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(focused ? Palette.cardHover : Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(focused ? Palette.accent.opacity(0.5) : Color.clear, lineWidth: 1)
        )
    }

    private func prettyMoney(_ code: String) -> String? {
        guard let v = UnitMath.parse(text) else { return nil }
        return Fmt.currency(v, code: code)
    }
}
