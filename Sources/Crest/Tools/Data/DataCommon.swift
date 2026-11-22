import SwiftUI
import AppKit

// MARK: - Entry point

/// Background work for the data tools (revenue polling for new-sale flashes).
enum DataServices {
    static func start() {
        Task { @MainActor in
            RevenueStore.shared.startPolling()
        }
    }
}

// MARK: - Errors

struct DataError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static func describe(_ error: Error) -> String {
        if let e = error as? DataError { return e.message }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost: return "You're offline."
            case .timedOut: return "The request timed out."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "Couldn't reach the server."
            case .cancelled: return "Cancelled."
            default: return u.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

// MARK: - DataHTTP

enum DataHTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 60
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpAdditionalHeaders = ["Accept-Encoding": "gzip, deflate"]
        return URLSession(configuration: c)
    }()

    static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Performs a request and returns the body. Non-2xx responses throw a readable DataError.
    @discardableResult
    static func send(_ url: URL, method: String = "GET", headers: [String: String] = [:],
                     body: Data? = nil, service: String = "The server") async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        if headers["Accept"] == nil { req.setValue("application/json", forHTTPHeaderField: "Accept") }
        if headers["User-Agent"] == nil { req.setValue("Crest/1.0 (macOS)", forHTTPHeaderField: "User-Agent") }
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw DataError("\(service) sent an invalid response.") }
        guard (200..<300).contains(http.statusCode) else {
            throw DataError(statusMessage(http.statusCode, data: data, service: service))
        }
        return (data, http)
    }

    static func json(_ url: URL, method: String = "GET", headers: [String: String] = [:],
                     body: Data? = nil, service: String = "The server") async throws -> J {
        let (data, _) = try await send(url, method: method, headers: headers, body: body, service: service)
        return try J.parse(data)
    }

    static func statusMessage(_ code: Int, data: Data, service: String) -> String {
        let detail = serverMessage(data).map { " (\($0))" } ?? ""
        switch code {
        case 401: return "\(service) rejected the key\(detail). Check that it's correct and active."
        case 403: return "The key doesn't have permission for this\(detail)."
        case 404: return "\(service) couldn't find that resource\(detail)."
        case 429: return "\(service) is rate limiting requests. Try again in a minute."
        case 500...599: return "\(service) is having problems (\(code)). Try again later."
        default: return "\(service) returned an error \(code)\(detail)."
        }
    }

    /// Tries the common error envelopes ("error.message", "message", "errors[0].detail" ...).
    static func serverMessage(_ data: Data) -> String? {
        guard let j = try? J.parse(data) else { return nil }
        let candidates: [String?] = [
            j["error"]["message"].string, j["error"]["detail"].string, j["error_description"].string,
            j["error"].string, j["message"].string, j["detail"].string,
            j["errors"][0]["detail"].string, j["errors"][0]["message"].string, j["errors"].string,
        ]
        guard let m = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        return m.count > 140 ? String(m.prefix(140)) + "…" : m
    }

    static func query(_ items: [String: String]) -> String {
        items.sorted { $0.key < $1.key }.map { "\(enc($0.key))=\(enc($0.value))" }.joined(separator: "&")
    }

    static func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

// MARK: - Tolerant JSON

/// A small dynamic JSON wrapper so provider responses can be read tolerantly
/// (numbers that arrive as strings, missing keys, null).
struct J {
    let raw: Any?
    init(_ raw: Any?) { self.raw = raw }

    static func parse(_ data: Data) throws -> J {
        do { return J(try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) }
        catch { throw DataError("The server sent data Crest couldn't read.") }
    }

    subscript(key: String) -> J { J((raw as? [String: Any])?[key]) }
    subscript(index: Int) -> J {
        guard let a = raw as? [Any], index >= 0, index < a.count else { return J(nil) }
        return J(a[index])
    }

    var exists: Bool { raw != nil && !(raw is NSNull) }
    var array: [J] { (raw as? [Any])?.map { J($0) } ?? [] }
    var dict: [String: J] { (raw as? [String: Any])?.mapValues { J($0) } ?? [:] }

    var string: String? {
        switch raw {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }
    var double: Double? {
        switch raw {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }
    var int: Int? { double.map { Int($0) } }
    var bool: Bool? {
        switch raw {
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["true", "1", "yes"].contains(s.lowercased())
        default: return nil
        }
    }
    var date: Date? {
        if let s = string, let d = DataDates.iso(s) { return d }
        if let n = double { return Date(timeIntervalSince1970: n > 10_000_000_000 ? n / 1000 : n) }
        return nil
    }
}

enum DataDates {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let lock = NSLock()

    static func iso(_ s: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        if let d = fractional.date(from: s) ?? plain.date(from: s) { return d }
        // Strip over-long fractional seconds ("…:00.123456Z") and missing zones.
        var t = s.replacingOccurrences(of: " ", with: "T")
        if let dot = t.firstIndex(of: ".") {
            var end = t.index(after: dot)
            while end < t.endIndex, t[end].isNumber { end = t.index(after: end) }
            t.removeSubrange(dot..<end)
        }
        if let d = plain.date(from: t) { return d }
        if let d = plain.date(from: t + "Z") { return d }
        return nil
    }

    static func isoString(_ d: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return plain.string(from: d)
    }

    static func ymd(_ d: Date, utc: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}

// MARK: - Shared UI

/// "Updated just now" / "Updated 4m ago", refreshing itself.
struct DataUpdatedLabel: View {
    let date: Date?
    var loading = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            Text(text(now: ctx.date))
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.tertiary)
                .lineLimit(1)
        }
    }
    private func text(now: Date) -> String {
        if loading { return "Updating…" }
        guard let date else { return "" }
        let s = now.timeIntervalSince(date)
        if s < 60 { return "Updated just now" }
        return "Updated \(Fmt.age(date, now: now)) ago"
    }
}

/// A refresh button that spins while loading.
struct DataRefreshButton: View {
    let loading: Bool
    let action: () -> Void
    var body: some View {
        IconButton(symbol: "arrow.clockwise", size: 24, help: "Refresh", action: action)
            .rotationEffect(.degrees(loading ? 360 : 0))
            .animation(loading ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: loading)
            .disabled(loading)
    }
}

/// Inline error line with an optional retry.
struct DataErrorBanner: View {
    let message: String
    var retry: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(Palette.orange)
            Text(message).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(2)
            Spacer(minLength: 0)
            if let retry {
                Button("Retry", action: retry).buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.orange.opacity(0.10)))
    }
}

/// A capsule badge with a coloured dot ("● Stripe").
struct DataDotBadge: View {
    let text: String
    let tint: Color
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Palette.card))
    }
}

/// Rounded-square monogram used in place of brand logos.
struct DataMonogram: View {
    let letter: String
    let tint: Color
    var size: CGFloat = 22
    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(tint.gradient))
    }
}

/// Pulsing live dot ("● 12 online now").
struct LivePulseDot: View {
    var tint: Color = Palette.green
    @State private var pulse = false
    var body: some View {
        ZStack {
            Circle().fill(tint.opacity(0.35)).frame(width: 14, height: 14)
                .scaleEffect(pulse ? 1.0 : 0.4).opacity(pulse ? 0 : 1)
            Circle().fill(tint).frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// A ranked list row with a proportional bar behind it (Top pages, Referrers).
struct DataRankedRow: View {
    let label: String
    let value: Double
    let maxValue: Double
    var tint: Color = Palette.accent
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundStyle(Palette.text.opacity(0.9))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(Fmt.compact(value)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 3.5)
        .background(alignment: .leading) {
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tint.opacity(0.16))
                    .frame(width: max(4, geo.size.width * CGFloat(maxValue > 0 ? value / maxValue : 0)))
            }
        }
    }
}

/// A labelled secure/plain field used inside connector forms.
struct DataConnectorField: Identifiable {
    let id: String
    let placeholder: String
    var secure = true
}

/// The reusable "connect" form: explanation, fields, link to create a key, Connect button.
struct DataConnectorForm: View {
    let title: String
    let symbol: String
    let tint: Color
    let message: String
    let fields: [DataConnectorField]
    @Binding var values: [String: String]
    var linkTitle: String? = nil
    var linkURL: URL? = nil
    var connecting = false
    var error: String? = nil
    var multilineField: String? = nil
    let connect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(tint.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(message).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(fields) { f in
                if f.id == multilineField {
                    DataMultilineField(placeholder: f.placeholder, text: binding(f.id))
                } else {
                    PanelTextField(placeholder: f.placeholder, text: binding(f.id),
                                   symbol: f.secure ? "key.fill" : "globe", secure: f.secure, onSubmit: submit)
                }
            }
            if let error { DataErrorBanner(message: error) }
            HStack(spacing: 8) {
                if let linkTitle, let linkURL {
                    Button { NSWorkspace.shared.open(linkURL) } label: {
                        HStack(spacing: 3) {
                            Text(linkTitle)
                            Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if connecting { ProgressView().controlSize(.small).scaleEffect(0.8) }
                PrimaryButton(title: connecting ? "Connecting…" : "Connect", symbol: "link",
                              disabled: connecting || !canSubmit, action: submit)
            }
        }
    }

    private var canSubmit: Bool {
        fields.allSatisfy { !(values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private func submit() { if canSubmit && !connecting { connect() } }
    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { values[id] ?? "" }, set: { values[id] = $0 })
    }
}

/// A small multi-line field for pasting JSON keys.
struct DataMultilineField: View {
    let placeholder: String
    @Binding var text: String
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder).font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
                    .padding(.horizontal, 10).padding(.vertical, 7)
            }
            TextEditor(text: $text)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Palette.text)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 5).padding(.vertical, 4)
        }
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.card))
    }
}

/// Bars with a few date labels underneath.
struct DataBarChart: View {
    let values: [Double]
    let labels: [String]   // same count as values; only a few are shown
    var tint: Color = Palette.green
    var highlightIndex: Int? = nil
    var valueFormatter: (Double) -> String = { Fmt.compact($0) }
    @State private var hover: Int?

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let maxV = max(values.max() ?? 0, 0.0001)
                let n = max(values.count, 1)
                let spacing = min(4, max(1, geo.size.width / CGFloat(n) * 0.22))
                ZStack(alignment: .topLeading) {
                    // baseline
                    Rectangle().fill(Palette.stroke).frame(height: 1)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    HStack(alignment: .bottom, spacing: spacing) {
                        ForEach(values.indices, id: \.self) { i in
                            let v = values[i]
                            let active = hover == i || (hover == nil && i == highlightIndex)
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(tint.opacity(v == 0 ? 0.18 : (active ? 1 : 0.62)))
                                .frame(height: v == 0 ? 2 : max(3, (geo.size.height - 14) * CGFloat(v / maxV)))
                                .frame(maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in hover = inside ? i : (hover == i ? nil : hover) }
                        }
                    }
                    if let h = hover, h < values.count {
                        let x = (CGFloat(h) + 0.5) * geo.size.width / CGFloat(n)
                        Text("\(labels[dataSafe: h] ?? "") · \(valueFormatter(values[h]))")
                            .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color(white: 0.2)))
                            .fixedSize()
                            .position(x: min(max(x, 60), geo.size.width - 60), y: 6)
                            .allowsHitTesting(false)
                    }
                }
            }
            HStack(spacing: 0) {
                ForEach(labelIndices, id: \.self) { i in
                    Text(labels[dataSafe: i] ?? "")
                        .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                    if i != labelIndices.last { Spacer(minLength: 0) }
                }
            }
        }
    }

    private var labelIndices: [Int] {
        let n = labels.count
        guard n > 0 else { return [] }
        if n <= 2 { return Array(0..<n) }
        if n <= 8 { return Array(0..<n) }
        let picks = [0, n / 4, n / 2, (3 * n) / 4, n - 1]
        return Array(Set(picks)).sorted()
    }
}

extension Array {
    subscript(dataSafe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

/// Header strip used by most data tools: leading content, spacer, trailing content.
struct DataToolHeader<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 6) {
            leading
            Spacer(minLength: 4)
            trailing
        }
        .frame(height: 26)
    }
}

/// A simple on/off switch styled for the panel.
struct DataToggle: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Palette.text.opacity(0.9))
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .tint(Palette.accent)
    }
}
