import Foundation

// MARK: - Model

/// A unit the calculator understands. Linear units carry a factor to their dimension's base
/// (seconds, bytes); Foundation dimensions use their own converters (handles °F ↔ °C).
struct CalcUnit {
    enum Dim: String { case length, mass, temperature, volume, data, speed, time, currency }
    enum Kind {
        case linear(Double)
        case dimension(Dimension)
        case currency(String)
    }
    let symbol: String
    let dim: Dim
    let kind: Kind

    func same(_ o: CalcUnit) -> Bool { o.dim == dim && o.symbol == symbol }
}

struct CalcResult: Equatable {
    var value: Double
    /// Pretty text: "40.8", "2h 15m", "3.10686 mi", "92.15 EUR", "25%".
    var display: String
    /// What the copy button puts on the clipboard (no grouping separators).
    var copyText: String
}

enum CalcOutcome: Equatable {
    /// Nothing worth showing (empty, a lone number, or prose the engine doesn't understand).
    case empty
    /// Looks like math that's still being typed ("3 +", "5 km in").
    case incomplete
    /// Looks like math but can't be evaluated; carries a short, gentle hint.
    case invalid(String)
    case value(CalcResult)

    var result: CalcResult? { if case .value(let r) = self { return r } else { return nil } }
}

// MARK: - Engine

/// Tokenizer + recursive-descent parser for the Units → Calc field.
///
/// Grammar (lowest to highest precedence):
///   statement  := percentPattern | expr (("in"|"to"|"as"|"into") unit)*
///   expr       := term (("+"|"-") term)*
///   term       := unary (("*"|"/"|"mod"|"of"|"off"|implicit×) unary)*
///   unary      := ("-"|"+") unary | power
///   power      := postfix ("^" unary)?
///   postfix    := primary unit? "%"? (number unit)*        // "3h 20m", "5 ft 3 in"
///   primary    := number | constant | function arg | "(" expr ")"? | currencySymbol primary
final class CalcEngine {
    /// Units of `code` per 1 USD (nil when unknown / not loaded).
    var rate: (String) -> Double?
    var locale: Locale

    private var exact: [String: [CalcUnit]] = [:]
    private var lower: [String: [CalcUnit]] = [:]
    private let currencyCodes: Set<String>

    static let functions: Set<String> = ["sqrt", "sin", "cos", "tan", "log", "ln", "abs", "round", "floor", "ceil", "exp"]
    static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E, "tau": 2 * .pi]
    static let conversionWords: Set<String> = ["in", "to", "as", "into"]
    static let reserved: Set<String> = ["to", "as", "into", "of", "off", "mod", "is", "what", "percent", "pct", "x"]

    init(locale: Locale = .current, rate: @escaping (String) -> Double? = { $0 == "USD" ? 1 : nil }) {
        self.locale = locale
        self.rate = rate
        currencyCodes = Set(Locale.commonISOCurrencyCodes.map { $0.uppercased() })
        registerBuiltins()
    }

    // MARK: Registration

    /// Adds `names` for `unit`. Earlier registrations win ties (they come first in candidate lists).
    func register(_ unit: CalcUnit, _ names: [String], exactOnly: Bool = false) {
        for n in names {
            if !(exact[n]?.contains { $0.same(unit) } ?? false) { exact[n, default: []].append(unit) }
            guard !exactOnly else { continue }
            let l = n.lowercased()
            if !(lower[l]?.contains { $0.same(unit) } ?? false) { lower[l, default: []].append(unit) }
        }
    }

    /// Adds only the names that aren't known yet (used to merge in another unit table).
    func registerIfMissing(_ unit: CalcUnit, _ names: [String]) {
        for n in names where !n.isEmpty && exact[n] == nil && lower[n.lowercased()] == nil {
            register(unit, [n])
        }
    }

    func units(named name: String) -> [CalcUnit]? {
        if let u = exact[name] { return u }
        if let u = lower[name.lowercased()] { return u }
        let up = name.uppercased()
        if name.count == 3, name.allSatisfy(\.isLetter), currencyCodes.contains(up) || rate(up) != nil {
            return [CalcUnit(symbol: up, dim: .currency, kind: .currency(up))]
        }
        return nil
    }

    private func registerBuiltins() {
        func dim(_ s: String, _ d: CalcUnit.Dim, _ u: Dimension) -> CalcUnit { CalcUnit(symbol: s, dim: d, kind: .dimension(u)) }
        func lin(_ s: String, _ d: CalcUnit.Dim, _ f: Double) -> CalcUnit { CalcUnit(symbol: s, dim: d, kind: .linear(f)) }

        // Exact conversion factors are used where Foundation's are rounded (lb, fl oz, km/h).

        // Length ("m" is registered first as metres; minutes are a second candidate, see time).
        register(dim("mm", .length, UnitLength.millimeters), ["mm", "millimeter", "millimeters", "millimetre", "millimetres"])
        register(dim("cm", .length, UnitLength.centimeters), ["cm", "centimeter", "centimeters", "centimetre", "centimetres"])
        register(dim("m", .length, UnitLength.meters), ["m", "meter", "meters", "metre", "metres"])
        register(dim("km", .length, UnitLength.kilometers), ["km", "kms", "kilometer", "kilometers", "kilometre", "kilometres"])
        register(dim("in", .length, UnitLength.inches), ["in", "inch", "inches", "\""])
        register(dim("ft", .length, UnitLength.feet), ["ft", "foot", "feet", "'"])
        register(dim("yd", .length, UnitLength.yards), ["yd", "yds", "yard", "yards"])
        register(dim("mi", .length, UnitLength.miles), ["mi", "mile", "miles"])
        register(dim("nmi", .length, UnitLength.nauticalMiles), ["nmi", "nautical mile", "nautical miles"])

        // Mass
        register(dim("mg", .mass, UnitMass.milligrams), ["mg", "milligram", "milligrams"])
        register(dim("g", .mass, UnitMass.grams), ["g", "gram", "grams", "gramme", "grammes"])
        register(dim("kg", .mass, UnitMass.kilograms), ["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"])
        register(dim("t", .mass, UnitMass.metricTons), ["t", "tonne", "tonnes", "ton", "tons"])
        register(dim("oz", .mass, UnitMass(symbol: "oz", converter: UnitConverterLinear(coefficient: 0.028349523125))), ["oz", "ounce", "ounces"])
        register(dim("lb", .mass, UnitMass(symbol: "lb", converter: UnitConverterLinear(coefficient: 0.45359237))), ["lb", "lbs", "pound", "pounds"])
        register(dim("st", .mass, UnitMass(symbol: "st", converter: UnitConverterLinear(coefficient: 6.35029318))), ["st", "stone", "stones"])

        // Temperature
        register(dim("°C", .temperature, UnitTemperature.celsius), ["c", "°c", "celsius", "centigrade", "degc"])
        register(dim("°F", .temperature, UnitTemperature.fahrenheit), ["f", "°f", "fahrenheit", "degf"])
        register(dim("K", .temperature, UnitTemperature.kelvin), ["k", "kelvin", "kelvins"])

        // Volume ("oz" also resolves to fluid ounces when the other side is a volume)
        register(dim("mL", .volume, UnitVolume.milliliters), ["ml", "milliliter", "milliliters", "millilitre", "millilitres"])
        register(dim("L", .volume, UnitVolume.liters), ["l", "liter", "liters", "litre", "litres"])
        register(dim("m³", .volume, UnitVolume.cubicMeters), ["m3", "m³", "cubic meter", "cubic meters", "cubic metre", "cubic metres"])
        register(dim("tsp", .volume, UnitVolume(symbol: "tsp", converter: UnitConverterLinear(coefficient: 0.00492892159375))), ["tsp", "teaspoon", "teaspoons"])
        register(dim("tbsp", .volume, UnitVolume(symbol: "tbsp", converter: UnitConverterLinear(coefficient: 0.01478676478125))), ["tbsp", "tablespoon", "tablespoons"])
        register(dim("fl oz", .volume, UnitVolume(symbol: "fl oz", converter: UnitConverterLinear(coefficient: 0.0295735295625))), ["fl oz", "floz", "fluid ounce", "fluid ounces", "oz", "ounce", "ounces"])
        register(dim("cup", .volume, UnitVolume.cups), ["cup", "cups"])
        register(dim("pt", .volume, UnitVolume(symbol: "pt", converter: UnitConverterLinear(coefficient: 0.473176473))), ["pt", "pint", "pints"])
        register(dim("qt", .volume, UnitVolume(symbol: "qt", converter: UnitConverterLinear(coefficient: 0.946352946))), ["qt", "quart", "quarts"])
        register(dim("gal", .volume, UnitVolume(symbol: "gal", converter: UnitConverterLinear(coefficient: 3.785411784))), ["gal", "gallon", "gallons"])
        register(dim("UK gal", .volume, UnitVolume(symbol: "UK gal", converter: UnitConverterLinear(coefficient: 4.54609))), ["uk gal", "imperial gallon", "imperial gallons"])

        // Data (bytes are the base; bit spellings are case-sensitive)
        register(lin("B", .data, 1), ["B", "byte", "bytes"])
        register(lin("KB", .data, 1e3), ["KB", "kilobyte", "kilobytes"])
        register(lin("MB", .data, 1e6), ["MB", "megabyte", "megabytes"])
        register(lin("GB", .data, 1e9), ["GB", "gigabyte", "gigabytes"])
        register(lin("TB", .data, 1e12), ["TB", "terabyte", "terabytes"])
        register(lin("PB", .data, 1e15), ["PB", "petabyte", "petabytes"])
        register(lin("KiB", .data, 1024), ["KiB", "kibibyte", "kibibytes"])
        register(lin("MiB", .data, 1_048_576), ["MiB", "mebibyte", "mebibytes"])
        register(lin("GiB", .data, 1_073_741_824), ["GiB", "gibibyte", "gibibytes"])
        register(lin("TiB", .data, 1_099_511_627_776), ["TiB", "tebibyte", "tebibytes"])
        register(lin("bit", .data, 0.125), ["bit", "bits"])
        register(lin("bit", .data, 0.125), ["b"], exactOnly: true)
        register(lin("Kbit", .data, 125), ["kbit", "kilobit", "kilobits"])
        register(lin("Kbit", .data, 125), ["Kb"], exactOnly: true)
        register(lin("Mbit", .data, 125_000), ["mbit", "megabit", "megabits"])
        register(lin("Mbit", .data, 125_000), ["Mb"], exactOnly: true)
        register(lin("Gbit", .data, 125_000_000), ["gbit", "gigabit", "gigabits"])
        register(lin("Gbit", .data, 125_000_000), ["Gb"], exactOnly: true)

        // Speed
        register(dim("m/s", .speed, UnitSpeed.metersPerSecond), ["m/s", "mps", "meters per second", "metres per second"])
        register(dim("km/h", .speed, UnitSpeed(symbol: "km/h", converter: UnitConverterLinear(coefficient: 1 / 3.6))), ["km/h", "kmh", "kph", "kmph"])
        register(dim("mph", .speed, UnitSpeed(symbol: "mph", converter: UnitConverterLinear(coefficient: 0.44704))), ["mph", "mi/h", "miles per hour"])
        register(dim("kn", .speed, UnitSpeed(symbol: "kn", converter: UnitConverterLinear(coefficient: 1852.0 / 3600))), ["kn", "kt", "kts", "knot", "knots"])
        register(dim("ft/s", .speed, UnitSpeed(symbol: "ft/s", converter: UnitConverterLinear(coefficient: 0.3048))), ["ft/s", "fps"])

        // Time (seconds are the base)
        register(lin("ms", .time, 0.001), ["ms", "millisecond", "milliseconds"])
        register(lin("s", .time, 1), ["s", "sec", "secs", "second", "seconds"])
        register(lin("min", .time, 60), ["min", "mins", "minute", "minutes", "m"])
        register(lin("h", .time, 3600), ["h", "hr", "hrs", "hour", "hours"])
        register(lin("d", .time, 86400), ["d", "day", "days"])
        register(lin("wk", .time, 604_800), ["w", "wk", "wks", "week", "weeks"])
        register(lin("yr", .time, 31_557_600), ["yr", "yrs", "year", "years"])

        // Currency words
        let usd = CalcUnit(symbol: "USD", dim: .currency, kind: .currency("USD"))
        let eur = CalcUnit(symbol: "EUR", dim: .currency, kind: .currency("EUR"))
        register(usd, ["dollar", "dollars", "bucks"])
        register(eur, ["euro", "euros"])
        register(CalcUnit(symbol: "JPY", dim: .currency, kind: .currency("JPY")), ["yen"])
        register(CalcUnit(symbol: "INR", dim: .currency, kind: .currency("INR")), ["rupee", "rupees"])
    }

    // MARK: Evaluate

    func evaluate(_ raw: String) -> CalcOutcome {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, last == "=" || last == "?" { s.removeLast(); s = s.trimmingCharacters(in: .whitespaces) }
        guard !s.isEmpty else { return .empty }
        do {
            if let pattern = try percentPattern(s) { return format(pattern) }
            let p = try Parser(engine: self, text: s)
            let v = try p.statement()
            guard p.didWork else { return .empty }
            return format(v)
        } catch let e as CalcError {
            switch e {
            case .unknown: return .empty
            case .incomplete: return .incomplete
            case .invalid(let hint): return .invalid(hint)
            }
        } catch {
            return .empty
        }
    }

    /// "what % of 200 is 50", "50 is what % of 200", "50 as a % of 200" → 25%.
    private func percentPattern(_ s: String) throws -> CalcVal? {
        let patterns: [(String, Bool)] = [
            (#"^what\s*(?:%|percent)\s+of\s+(.+?)\s+is\s+(.+)$"#, true),
            (#"^(.+?)\s+is\s+what\s*(?:%|percent)\s+of\s+(.+)$"#, false),
            (#"^(.+?)\s+as\s+(?:a\s+)?(?:%|percent)\s+of\s+(.+)$"#, false),
        ]
        for (pattern, wholeFirst) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let r1 = Range(m.range(at: 1), in: s), let r2 = Range(m.range(at: 2), in: s) else { continue }
            let a = try Parser(engine: self, text: String(s[r1])).statement()
            let b = try Parser(engine: self, text: String(s[r2])).statement()
            let (whole, part) = wholeFirst ? (a, b) : (b, a)
            var partX = part.x
            if !part.units.isEmpty || !whole.units.isEmpty {
                guard let (wu, pu) = Self.unify(whole.units, part.units) else {
                    throw CalcError.invalid("Those can't be compared")
                }
                partX = try fromBase(toBase(part.x, pu), wu)
            }
            guard whole.x != 0 else { throw CalcError.invalid("Can't take a percentage of zero") }
            var out = CalcVal(partX / whole.x * 100)
            out.percent = true
            return out
        }
        return nil
    }

    // MARK: Unit math

    static func unify(_ a: [CalcUnit], _ b: [CalcUnit]) -> (CalcUnit, CalcUnit)? {
        for x in a { for y in b where x.dim == y.dim { return (x, y) } }
        return nil
    }

    func toBase(_ x: Double, _ u: CalcUnit) throws -> Double {
        switch u.kind {
        case .linear(let f): return x * f
        case .dimension(let d): return d.converter.baseUnitValue(fromValue: x)
        case .currency(let c):
            guard let r = rate(c), r > 0 else { throw CalcError.invalid(rateHint(c)) }
            return x / r
        }
    }

    func fromBase(_ x: Double, _ u: CalcUnit) throws -> Double {
        switch u.kind {
        case .linear(let f): return x / f
        case .dimension(let d): return d.converter.value(fromBaseUnitValue: x)
        case .currency(let c):
            guard let r = rate(c), r > 0 else { throw CalcError.invalid(rateHint(c)) }
            return x * r
        }
    }

    private func rateHint(_ code: String) -> String {
        rate("EUR") == nil ? "Exchange rates aren't loaded yet" : "No exchange rate for \(code)"
    }

    // MARK: Formatting

    private func format(_ v: CalcVal) -> CalcOutcome {
        guard v.x.isFinite else { return .invalid("That result is undefined") }
        if v.percent {
            let t = number(v.x, sig: 10)
            return .value(CalcResult(value: v.x, display: t + "%", copyText: number(v.x, sig: 10, grouping: false) + "%"))
        }
        guard let u = v.units.first else {
            return .value(CalcResult(value: v.x, display: number(v.x, sig: 10), copyText: number(v.x, sig: 10, grouping: false)))
        }
        switch u.dim {
        case .currency:
            let digits = abs(v.x) >= 1 || v.x == 0 ? 2 : 4
            let t = fixed(v.x, digits: digits)
            return .value(CalcResult(value: v.x, display: "\(t) \(u.symbol)", copyText: fixed(v.x, digits: digits, grouping: false)))
        case .time where !v.explicit:
            let secs = (try? toBase(v.x, u)) ?? v.x
            let t = Self.compoundDuration(secs, number: { self.number($0, sig: 6) })
            return .value(CalcResult(value: secs, display: t, copyText: t))
        default:
            return .value(CalcResult(value: v.x, display: "\(number(v.x, sig: 7)) \(u.symbol)",
                                     copyText: number(v.x, sig: 7, grouping: false)))
        }
    }

    /// 8100 → "2h 15m", 90061 → "1d 1h 1m 1s", 12.5 → "12.5 s".
    static func compoundDuration(_ seconds: Double, number: (Double) -> String) -> String {
        let sign = seconds < 0 ? "−" : ""
        let a = abs(seconds)
        if a < 60, a.rounded() != a { return sign + number(a) + " s" }
        let total = Int(a.rounded())
        if total == 0 { return "0 s" }
        let d = total / 86400, h = (total % 86400) / 3600, m = (total % 3600) / 60, s = total % 60
        var parts: [String] = []
        if d > 0 { parts.append("\(d)d") }
        if h > 0 { parts.append("\(h)h") }
        if m > 0 { parts.append("\(m)m") }
        if s > 0 { parts.append(parts.isEmpty ? "\(s) s" : "\(s)s") }
        return sign + parts.joined(separator: " ")
    }

    private var formatters: [String: NumberFormatter] = [:]

    private func formatter(maxFraction: Int, minFraction: Int = 0, grouping: Bool) -> NumberFormatter {
        let key = "\(maxFraction)-\(minFraction)-\(grouping)-\(locale.identifier)"
        if let f = formatters[key] { return f }
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.maximumFractionDigits = maxFraction
        f.minimumFractionDigits = minFraction
        f.roundingMode = .halfUp
        formatters[key] = f
        return f
    }

    /// Rounds to `sig` significant digits, trims trailing zeros, adds thousands separators.
    func number(_ x: Double, sig: Int, grouping: Bool = true) -> String {
        var r = Self.roundSig(x, sig)
        if r == 0 { r = 0 } // no "-0"
        let a = abs(r)
        if a >= 1e15 || (a > 0 && a < 1e-9) {
            let f = NumberFormatter()
            f.locale = locale
            f.numberStyle = .scientific
            f.maximumSignificantDigits = 6
            return f.string(from: NSNumber(value: r)) ?? "\(r)"
        }
        let magnitude = a > 0 ? Int(floor(log10(a))) : 0
        let maxFrac = min(14, max(0, sig - magnitude - 1))
        let s = formatter(maxFraction: maxFrac, grouping: grouping).string(from: NSNumber(value: r)) ?? "\(r)"
        return s.replacingOccurrences(of: "-", with: "−")
    }

    private func fixed(_ x: Double, digits: Int, grouping: Bool = true) -> String {
        let s = formatter(maxFraction: digits, minFraction: digits, grouping: grouping).string(from: NSNumber(value: x)) ?? "\(x)"
        return s.replacingOccurrences(of: "-", with: "−")
    }

    static func roundSig(_ x: Double, _ n: Int) -> Double {
        guard x != 0, x.isFinite else { return x }
        let d = Int(ceil(log10(abs(x))))
        let p = n - d
        if p > 300 || p < -300 { return x }
        let m = pow(10.0, Double(p))
        let r = (x * m).rounded() / m
        return r.isFinite ? r : x
    }
}

// MARK: - Values & errors

enum CalcError: Error {
    case unknown          // words the calculator doesn't know: show nothing
    case incomplete       // ran out of input mid-expression
    case invalid(String)  // malformed or impossible
}

/// A number with optional unit candidates ("m" could be metres or minutes; the first
/// candidate that fits the other operand wins) and a percent flag (x holds 12 for 12%).
struct CalcVal {
    var x: Double
    var units: [CalcUnit] = []
    var percent = false
    var explicit = false   // result of an explicit "in <unit>" conversion
    init(_ x: Double) { self.x = x }
    init(_ x: Double, units: [CalcUnit]) { self.x = x; self.units = units }
}

// MARK: - Tokenizer

enum CalcToken: Equatable {
    case num(Double)
    case ident(String)
    case op(Character)        // + - * / ^
    case percent
    case mod
    case lparen, rparen
    case currency(String)     // $ € £ ¥ ₹

    var text: String {
        switch self {
        case .num(let x): "\(x)"
        case .ident(let s): s
        case .op(let c): String(c)
        case .percent: "%"
        case .mod: "mod"
        case .lparen: "("
        case .rparen: ")"
        case .currency(let c): c
        }
    }
}

enum CalcTokenizer {
    /// `decimalComma`: also accept "3,5" as 3.5 (for locales that write decimals that way);
    /// "1,234" is still read as a thousands separator.
    static func tokenize(_ s: String, decimalComma: Bool = false) throws -> [CalcToken] {
        let chars = Array(s)
        var out: [CalcToken] = []
        var i = 0
        func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }

            if isDigit(c) || (c == "." && i + 1 < chars.count && isDigit(chars[i + 1])) {
                var text = ""
                var sawDot = false
                while i < chars.count {
                    let ch = chars[i]
                    if isDigit(ch) { text.append(ch); i += 1; continue }
                    if ch == "." && !sawDot { sawDot = true; text.append(ch); i += 1; continue }
                    // Thousands separator: a comma followed by exactly three digits.
                    if ch == ",", !sawDot, !text.isEmpty, i + 3 < chars.count,
                       isDigit(chars[i + 1]), isDigit(chars[i + 2]), isDigit(chars[i + 3]),
                       i + 4 >= chars.count || !isDigit(chars[i + 4]) {
                        i += 1; continue
                    }
                    if ch == ",", decimalComma, !sawDot, !text.isEmpty, i + 1 < chars.count, isDigit(chars[i + 1]) {
                        sawDot = true; text.append("."); i += 1; continue
                    }
                    // Exponent: 1e6, 2.5E-3 (but "2e" alone is 2 × e).
                    if ch == "e" || ch == "E" {
                        var j = i + 1
                        if j < chars.count, chars[j] == "+" || chars[j] == "-" { j += 1 }
                        if j < chars.count, isDigit(chars[j]) {
                            text.append("e")
                            if chars[i + 1] == "-" { text.append("-") }
                            i = j
                            while i < chars.count, isDigit(chars[i]) { text.append(chars[i]); i += 1 }
                        }
                    }
                    break
                }
                guard let v = Double(text) else { throw CalcError.invalid("Check that number") }
                out.append(.num(v))
                continue
            }

            if c.isLetter || c == "°" || c == "_" {
                var word = ""
                while i < chars.count, chars[i].isLetter || chars[i] == "°" || chars[i] == "_" { word.append(chars[i]); i += 1 }
                switch word.lowercased() {
                case "percent", "pct": out.append(.percent)
                case "mod": out.append(.mod)
                case "x" where word == "x": out.append(.op("*"))
                case "plus": out.append(.op("+"))
                case "minus": out.append(.op("-"))
                case "times": out.append(.op("*"))
                default: out.append(.ident(word))
                }
                continue
            }

            switch c {
            case "+": out.append(.op("+"))
            case "-", "−", "–": out.append(.op("-"))
            case "*", "×", "·", "∙":
                if c == "*", i + 1 < chars.count, chars[i + 1] == "*" { out.append(.op("^")); i += 1 }
                else { out.append(.op("*")) }
            case "/", "÷": out.append(.op("/"))
            case "^": out.append(.op("^"))
            case "%": out.append(.percent)
            case "(", "[": out.append(.lparen)
            case ")", "]": out.append(.rparen)
            case "$": out.append(.currency("USD"))
            case "€": out.append(.currency("EUR"))
            case "£": out.append(.currency("GBP"))
            case "¥": out.append(.currency("JPY"))
            case "₹": out.append(.currency("INR"))
            case "'", "\"": out.append(.ident(String(c)))
            default: throw CalcError.unknown
            }
            i += 1
        }
        return out
    }
}

// MARK: - Parser

private final class Parser {
    let engine: CalcEngine
    let tokens: [CalcToken]
    var pos = 0
    /// Set once anything beyond "a number with a unit" happens; a lone "42" shows nothing.
    private(set) var didWork = false

    init(engine: CalcEngine, text: String) throws {
        self.engine = engine
        tokens = try CalcTokenizer.tokenize(text, decimalComma: engine.locale.decimalSeparator == ",")
    }

    // MARK: Helpers

    var atEnd: Bool { pos >= tokens.count }
    func peek(_ offset: Int = 0) -> CalcToken? { pos + offset < tokens.count ? tokens[pos + offset] : nil }

    func peekWord(_ offset: Int = 0) -> String? {
        if case .ident(let w) = peek(offset) { return w.lowercased() }
        return nil
    }

    func isFunction(_ t: CalcToken?) -> Bool {
        if case .ident(let w) = t { return CalcEngine.functions.contains(w.lowercased()) }
        return false
    }

    func isConstant(_ t: CalcToken?) -> Bool {
        if case .ident(let w) = t { return CalcEngine.constants[w.lowercased()] != nil }
        return false
    }

    /// Whether the token at `offset` can begin an operand (used to tell "10 % 3" from "12% of").
    func startsOperand(_ offset: Int) -> Bool {
        switch peek(offset) {
        case .num, .lparen, .currency: return true
        case let t where isFunction(t) || isConstant(t): return true
        default: return false
        }
    }

    /// A unit starting at token `i`: tries "a/b", three/two-word names, then one word.
    func unit(at i: Int) -> (units: [CalcUnit], length: Int)? {
        guard i < tokens.count, case .ident(let first) = tokens[i] else { return nil }
        let lw = first.lowercased()
        if CalcEngine.reserved.contains(lw) || CalcEngine.functions.contains(lw) { return nil }
        if CalcEngine.constants[lw] != nil, engine.units(named: first) == nil { return nil }

        // km/h, m/s, ft/s
        if i + 2 < tokens.count, tokens[i + 1] == .op("/"), case .ident(let second) = tokens[i + 2],
           let u = engine.units(named: first + "/" + second) {
            return (u, 3)
        }
        // "fl oz", "nautical miles", "cubic metres"
        for n in [3, 2] where i + n <= tokens.count {
            var words: [String] = []
            for k in 0..<n {
                guard case .ident(let w) = tokens[i + k] else { break }
                words.append(w)
            }
            if words.count == n, let u = engine.units(named: words.joined(separator: " ")) { return (u, n) }
        }
        // "in" is inches only when it isn't introducing a conversion target ("5 km in mi").
        if lw == "in", let next = (i + 1 < tokens.count ? tokens[i + 1] : nil), case .ident(let w) = next,
           !CalcEngine.conversionWords.contains(w.lowercased()) {
            return nil
        }
        if CalcEngine.conversionWords.contains(lw) && lw != "in" { return nil }
        guard let u = engine.units(named: first) else { return nil }
        return (u, 1)
    }

    func unexpected(_ t: CalcToken) -> CalcError {
        // Words the calculator doesn't know mean this is probably prose: stay quiet.
        if case .ident(let w) = t, engine.units(named: w) == nil { return .unknown }
        return .invalid("Unexpected “\(t.text)”")
    }

    // MARK: Grammar

    func statement() throws -> CalcVal {
        var v = try expr()
        while let w = peekWord(), CalcEngine.conversionWords.contains(w) {
            pos += 1
            guard !atEnd else { throw CalcError.incomplete }
            guard let (target, len) = unit(at: pos) else {
                if case .ident(let name) = peek()!, engine.units(named: name) == nil { throw CalcError.unknown }
                throw CalcError.invalid("Convert to a unit, e.g. “in km”")
            }
            pos += len
            v = try convert(v, to: target)
            didWork = true
        }
        if let t = peek() { throw unexpected(t) }
        return v
    }

    func expr() throws -> CalcVal {
        var l = try term()
        while case .op(let c) = peek(), c == "+" || c == "-" {
            pos += 1
            let r = try term()
            l = try addSub(l, r, sign: c == "+" ? 1 : -1)
            didWork = true
        }
        return l
    }

    func term() throws -> CalcVal {
        var l = try unary()
        while let t = peek() {
            switch t {
            case .op("*"):
                pos += 1; l = try mul(l, try unary())
            case .op("/"):
                pos += 1; l = try div(l, try unary())
            case .mod:
                pos += 1; l = try modulo(l, try unary())
            case .percent where startsOperand(1):
                pos += 1; l = try modulo(l, try unary())
            case .ident(let w) where w.lowercased() == "of":
                pos += 1
                let r = try unary()
                guard l.percent else { throw CalcError.invalid("Use a percentage before “of”, e.g. 12% of 340") }
                l = CalcVal(r.x * l.x / 100, units: r.units)
            case .ident(let w) where w.lowercased() == "off":
                pos += 1
                let r = try unary()
                guard l.percent else { throw CalcError.invalid("Use a percentage before “off”, e.g. 15% off 80") }
                l = CalcVal(r.x * (1 - l.x / 100), units: r.units)
            case .lparen:
                l = try mul(l, try power())   // 2(3 + 4)
            case _ where isFunction(t) || isConstant(t):
                l = try mul(l, try power())   // 2pi, 3 sqrt 2
            default:
                return l
            }
            didWork = true
        }
        return l
    }

    func unary() throws -> CalcVal {
        if case .op(let c) = peek(), c == "-" || c == "+" {
            pos += 1
            var v = try unary()
            if c == "-" { v.x = -v.x }
            return v
        }
        return try power()
    }

    func power() throws -> CalcVal {
        let base = try postfix()
        guard peek() == .op("^") else { return base }
        pos += 1
        let e = try unary()
        guard base.units.isEmpty, e.units.isEmpty else { throw CalcError.invalid("Powers work on plain numbers") }
        didWork = true
        let b = base.percent ? base.x / 100 : base.x
        return CalcVal(pow(b, e.percent ? e.x / 100 : e.x))
    }

    func postfix() throws -> CalcVal {
        var v = try primary()
        if v.units.isEmpty, !v.percent, let (u, len) = unit(at: pos) {
            pos += len
            v.units = u
        }
        if peek() == .percent, !startsOperand(1) {
            pos += 1
            guard v.units.isEmpty, !v.percent else { throw CalcError.invalid("Percent of a unit doesn't make sense") }
            v.percent = true
        }
        // Compound quantities: "3h 20m", "5 ft 3 in", "1 kg 200 g".
        while !v.units.isEmpty, case .num(let n) = peek(), let (u, len) = unit(at: pos + 1),
              let (a, b) = CalcEngine.unify(v.units, u), a.dim != .currency, a.dim != .temperature {
            pos += 1 + len
            let add = try engine.fromBase(engine.toBase(n, b), a)
            v = CalcVal(v.x + add, units: [a])
            didWork = true
        }
        return v
    }

    func primary() throws -> CalcVal {
        guard let t = peek() else { throw CalcError.incomplete }
        switch t {
        case .num(let x):
            pos += 1
            return CalcVal(x)
        case .lparen:
            pos += 1
            let v = try expr()
            if peek() == .rparen { pos += 1 }
            else if !atEnd { throw unexpected(peek()!) }   // unclosed at end of input: auto-close
            return v
        case .currency(let code):
            pos += 1
            var v = try primary()
            guard v.units.isEmpty else { throw CalcError.invalid("Unexpected currency symbol") }
            v.units = [CalcUnit(symbol: code, dim: .currency, kind: .currency(code))]
            return v
        case .ident(let name):
            let w = name.lowercased()
            if let c = CalcEngine.constants[w] {
                pos += 1
                didWork = true
                return CalcVal(c)
            }
            if CalcEngine.functions.contains(w) {
                pos += 1
                guard !atEnd else { throw CalcError.incomplete }
                let arg = try power()
                didWork = true
                return try apply(w, arg)
            }
            throw unexpected(t)
        case .op, .percent, .mod, .rparen:
            throw CalcError.invalid("Unexpected “\(t.text)”")
        }
    }

    // MARK: Operations

    func apply(_ f: String, _ a: CalcVal) throws -> CalcVal {
        if f == "abs" || f == "round" || f == "floor" || f == "ceil" {
            var v = a
            switch f {
            case "abs": v.x = abs(a.x)
            case "round": v.x = a.x.rounded()
            case "floor": v.x = a.x.rounded(.down)
            default: v.x = a.x.rounded(.up)
            }
            return v
        }
        guard a.units.isEmpty else { throw CalcError.invalid("\(f) works on plain numbers") }
        let x = a.percent ? a.x / 100 : a.x
        switch f {
        case "sqrt":
            guard x >= 0 else { throw CalcError.invalid("Square root of a negative number") }
            return CalcVal(x.squareRoot())
        case "sin": return CalcVal(Self.clean(sin(x)))
        case "cos": return CalcVal(Self.clean(cos(x)))
        case "tan": return CalcVal(Self.clean(tan(x)))
        case "log":
            guard x > 0 else { throw CalcError.invalid("log needs a positive number") }
            return CalcVal(log10(x))
        case "ln":
            guard x > 0 else { throw CalcError.invalid("ln needs a positive number") }
            return CalcVal(Foundation.log(x))
        case "exp": return CalcVal(Foundation.exp(x))
        default: throw CalcError.unknown
        }
    }

    /// sin(pi) is 1.2e-16 in floating point; show it as 0.
    static func clean(_ x: Double) -> Double { abs(x) < 1e-12 ? 0 : x }

    func addSub(_ l: CalcVal, _ r: CalcVal, sign: Double) throws -> CalcVal {
        // 340 + 12% → 380.8
        if r.percent && !l.percent {
            var v = l
            v.x = l.x * (1 + sign * r.x / 100)
            return v
        }
        if l.percent && r.percent {
            var v = CalcVal(l.x + sign * r.x)
            v.percent = true
            return v
        }
        let lx = l.percent ? l.x / 100 : l.x
        if l.units.isEmpty && r.units.isEmpty { return CalcVal(lx + sign * r.x) }
        if l.units.isEmpty { return CalcVal(lx + sign * r.x, units: r.units) }
        if r.units.isEmpty { return CalcVal(lx + sign * r.x, units: l.units) }
        guard let (a, b) = CalcEngine.unify(l.units, r.units) else {
            throw CalcError.invalid("Can't combine \(l.units[0].dim.rawValue) and \(r.units[0].dim.rawValue)")
        }
        let rx: Double
        if a.dim == .temperature {
            // Adding temperatures adds a difference: 20 °C + 9 °F = 25 °C.
            let scale = (try engine.fromBase(engine.toBase(r.x + 1, b), a)) - (try engine.fromBase(engine.toBase(r.x, b), a))
            rx = r.x * scale
        } else {
            rx = try engine.fromBase(engine.toBase(r.x, b), a)
        }
        return CalcVal(lx + sign * rx, units: [a])
    }

    func mul(_ l: CalcVal, _ r: CalcVal) throws -> CalcVal {
        if l.percent && r.percent { var v = CalcVal(l.x * r.x / 100); v.percent = true; return v }
        let lx = l.percent ? l.x / 100 : l.x
        let rx = r.percent ? r.x / 100 : r.x
        if !l.units.isEmpty && !r.units.isEmpty { throw CalcError.invalid("Can't multiply two units") }
        return CalcVal(lx * rx, units: l.units.isEmpty ? r.units : l.units)
    }

    func div(_ l: CalcVal, _ r: CalcVal) throws -> CalcVal {
        guard r.x != 0 else { throw CalcError.invalid("Can't divide by zero") }
        if l.percent && !r.percent && r.units.isEmpty { var v = CalcVal(l.x / r.x); v.percent = true; return v }
        let lx = l.percent ? l.x / 100 : l.x
        let rx = r.percent ? r.x / 100 : r.x
        if !l.units.isEmpty && !r.units.isEmpty {
            guard let (a, b) = CalcEngine.unify(l.units, r.units) else { throw CalcError.invalid("Can't divide different units") }
            return CalcVal(lx / (try engine.fromBase(engine.toBase(rx, b), a)))
        }
        if !r.units.isEmpty { throw CalcError.invalid("Can't divide by a unit") }
        return CalcVal(lx / rx, units: l.units)
    }

    func modulo(_ l: CalcVal, _ r: CalcVal) throws -> CalcVal {
        guard l.units.isEmpty, r.units.isEmpty else { throw CalcError.invalid("Modulo works on plain numbers") }
        guard r.x != 0 else { throw CalcError.invalid("Can't divide by zero") }
        return CalcVal(fmod(l.x, r.x))
    }

    func convert(_ v: CalcVal, to target: [CalcUnit]) throws -> CalcVal {
        guard !v.percent else { throw CalcError.invalid("Percentages don't have units") }
        if v.units.isEmpty {
            var out = CalcVal(v.x, units: [target[0]])
            out.explicit = true
            return out
        }
        guard let (a, b) = CalcEngine.unify(v.units, target) else {
            throw CalcError.invalid("Can't convert \(v.units[0].dim.rawValue) to \(target[0].dim.rawValue)")
        }
        var out = CalcVal(try engine.fromBase(engine.toBase(v.x, a), b), units: [b])
        out.explicit = true
        return out
    }
}
