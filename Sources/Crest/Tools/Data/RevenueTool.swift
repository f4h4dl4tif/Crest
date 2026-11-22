import SwiftUI

// MARK: - Store

@MainActor
final class RevenueStore: ObservableObject {
    static let shared = RevenueStore()

    struct Config: Codable {
        var currency = "USD"
        var connected: [RevenueProviderID] = []
        var shopifyDomain: String?
        var notify = false
        var flash = true
    }

    private struct Cache: Codable {
        var orders: [RevenueOrder] = []
        var lastUpdated: Date?
        var lastFull: Date?
        var baselined: [RevenueProviderID] = []
    }

    @Published var config: Config { didSet { Store.save(config, to: "revenue-config") } }
    @Published private(set) var orders: [RevenueOrder] = []
    @Published private(set) var rates: [String: Double] = [:]
    @Published private(set) var loading = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errors: [RevenueProviderID: String] = [:]

    private var lastFull: Date?
    private var baselined: Set<RevenueProviderID> = []
    private var pollTask: Task<Void, Never>?
    private static let historyDays = 60      // 30 days + the previous 30 for comparison
    private static let pollInterval: UInt64 = 300

    private init() {
        config = Store.load(Config.self, from: "revenue-config") ?? Config()
        if let c = Store.load(Cache.self, from: "revenue-cache") {
            orders = c.orders
            lastUpdated = c.lastUpdated
            lastFull = c.lastFull
            baselined = Set(c.baselined)
        }
    }

    var isConnected: Bool { !config.connected.isEmpty }

    // MARK: Polling

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.isConnected { await self.refresh(full: self.needsFullRefresh) }
                try? await Task.sleep(nanoseconds: Self.pollInterval * 1_000_000_000)
            }
        }
    }

    private var needsFullRefresh: Bool {
        guard let lastFull else { return true }
        return Date().timeIntervalSince(lastFull) > 6 * 3600
    }

    /// Called when the tool appears: refresh if data is older than a minute.
    func refreshIfStale() {
        guard isConnected, !loading else { return }
        if let l = lastUpdated, Date().timeIntervalSince(l) < 60 { return }
        Task { await refresh(full: needsFullRefresh) }
    }

    func refresh(full: Bool, only: RevenueProviderID? = nil) async {
        guard !loading || only != nil else { return }
        let providers = only.map { [$0] } ?? config.connected
        guard !providers.isEmpty else { return }
        loading = true
        defer { loading = false }

        let now = Date()
        let cal = Calendar.current
        let since = full
            ? cal.startOfDay(for: now.addingTimeInterval(-Double(Self.historyDays) * 86400))
            : now.addingTimeInterval(-2 * 86400)
        let domain = config.shopifyDomain

        let results: [(RevenueProviderID, Result<[RevenueOrder], Error>)] = await withTaskGroup(of: (RevenueProviderID, Result<[RevenueOrder], Error>).self) { group in
            for p in providers {
                guard let token = Keychain.get(p.keychainAccount) else {
                    group.addTask { (p, .failure(DataError("Key missing from Keychain. Reconnect \(p.name)."))) }
                    continue
                }
                let creds = RevenueCredentials(token: token, domain: domain)
                group.addTask {
                    do { return (p, .success(try await p.provider.fetchOrders(since: since, credentials: creds))) }
                    catch { return (p, .failure(error)) }
                }
            }
            var all: [(RevenueProviderID, Result<[RevenueOrder], Error>)] = []
            for await r in group { all.append(r) }
            return all
        }

        rates = await FXRates.shared.rates(base: config.currency)

        let knownIDs = Set(orders.map(\.id))
        var byID = Dictionary(orders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [RevenueOrder] = []
        for (p, result) in results {
            switch result {
            case .success(let list):
                errors[p] = nil
                if full {
                    // Replace this provider's window so deletions/refunds are reflected.
                    for (k, o) in byID where o.provider == p && o.date >= since { byID[k] = nil }
                }
                for o in list { byID[o.id] = o }
                if baselined.contains(p) {
                    fresh += list.filter { !knownIDs.contains($0.id) && !$0.refunded && $0.date > now.addingTimeInterval(-86400) }
                } else {
                    baselined.insert(p)
                }
            case .failure(let e):
                errors[p] = DataError.describe(e)
            }
        }

        let cutoff = cal.startOfDay(for: now.addingTimeInterval(-Double(Self.historyDays + 2) * 86400))
        orders = byID.values.filter { $0.date >= cutoff && config.connected.contains($0.provider) }
            .sorted { $0.date > $1.date }
        if results.contains(where: { if case .success = $0.1 { return true }; return false }) {
            lastUpdated = now
            if full && only == nil { lastFull = now }
        }
        save()
        announce(fresh)
    }

    private func save() {
        Store.save(Cache(orders: orders, lastUpdated: lastUpdated, lastFull: lastFull, baselined: Array(baselined)), to: "revenue-cache")
    }

    private func announce(_ fresh: [RevenueOrder]) {
        guard !fresh.isEmpty else { return }
        let total = fresh.reduce(0) { $0 + convert($1) }
        let text = "+" + Fmt.currency(total, code: config.currency)
        if config.flash {
            LiveActivityCenter.shared.show(flash: .init(symbol: "dollarsign.circle.fill", tint: Palette.green, text: text), for: 6)
        }
        if config.notify {
            let providers = Set(fresh.map(\.provider.name)).sorted().joined(separator: ", ")
            let title = fresh.count == 1 ? "New sale" : "\(fresh.count) new sales"
            Notifier.post(title: title, body: "\(text) via \(providers)")
        }
    }

    // MARK: Connect

    func connect(_ p: RevenueProviderID, token: String, domain: String?) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var creds = RevenueCredentials(token: token, domain: nil)
        if p.needsDomain {
            guard let d = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else {
                throw DataError("Enter your store domain.")
            }
            creds.domain = ShopifyProvider.normalize(domain: d)
        }
        try await p.provider.validate(creds)
        Keychain.set(token, for: p.keychainAccount)
        if p.needsDomain { config.shopifyDomain = creds.domain }
        if !config.connected.contains(p) { config.connected.append(p) }
        if config.notify { Notifier.requestAuthorization() }
        startPolling()
        await refresh(full: true, only: p)
    }

    func disconnect(_ p: RevenueProviderID) {
        Keychain.set(nil, for: p.keychainAccount)
        config.connected.removeAll { $0 == p }
        if p == .shopify { config.shopifyDomain = nil }
        orders.removeAll { $0.provider == p }
        baselined.remove(p)
        errors[p] = nil
        save()
    }

    func setCurrency(_ code: String) {
        config.currency = code
        Task { rates = await FXRates.shared.rates(base: code) }
    }

    // MARK: Math

    func convert(_ o: RevenueOrder) -> Double {
        if o.refunded { return 0 }
        let c = o.currency.uppercased()
        if c == config.currency { return o.amount }
        guard let r = rates[c], r > 0 else { return o.amount }
        return o.amount / r
    }

    var unconvertedCurrencies: [String] {
        Set(orders.map { $0.currency.uppercased() }).filter { $0 != config.currency && rates[$0] == nil }.sorted()
    }

    func summary(for range: RevenueRange, now: Date = Date()) -> RevenueSummary {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start: Date, prevStart: Date
        switch range {
        case .today: start = today; prevStart = cal.date(byAdding: .day, value: -1, to: today)!
        case .week: start = cal.date(byAdding: .day, value: -6, to: today)!; prevStart = cal.date(byAdding: .day, value: -7, to: start)!
        case .month: start = cal.date(byAdding: .day, value: -29, to: today)!; prevStart = cal.date(byAdding: .day, value: -30, to: start)!
        }
        let current = orders.filter { $0.date >= start && $0.date <= now && !$0.refunded }
        let previous = orders.filter { $0.date >= prevStart && $0.date < start && !$0.refunded }
        let total = current.reduce(0) { $0 + convert($1) }
        let prevTotal = previous.reduce(0) { $0 + convert($1) }

        var bars: [Double] = []
        var labels: [String] = []
        var bestLabel: String?
        var bestValue = 0.0
        var highlight: Int?
        if range == .today {
            bars = Array(repeating: 0, count: 24)
            for o in current { bars[cal.component(.hour, from: o.date)] += convert(o) }
            labels = (0..<24).map { String(format: "%02d:00", $0) }
            highlight = cal.component(.hour, from: now)
            if let i = bars.indices.max(by: { bars[$0] < bars[$1] }), bars[i] > 0 {
                bestLabel = "Best hour " + labels[i]; bestValue = bars[i]
            }
        } else {
            let days = range == .week ? 7 : 30
            bars = Array(repeating: 0, count: days)
            for o in current {
                let d = cal.dateComponents([.day], from: start, to: cal.startOfDay(for: o.date)).day ?? 0
                if d >= 0 && d < days { bars[d] += convert(o) }
            }
            let fmt = range == .week ? "EEE" : "d MMM"
            labels = (0..<days).map { Fmt.day(cal.date(byAdding: .day, value: $0, to: start)!, format: fmt) }
            highlight = days - 1
            if let i = bars.indices.max(by: { bars[$0] < bars[$1] }), bars[i] > 0 {
                bestLabel = "Best day " + Fmt.day(cal.date(byAdding: .day, value: i, to: start)!)
                bestValue = bars[i]
            }
        }
        return RevenueSummary(total: total, previousTotal: prevTotal, orderCount: current.count,
                              bars: bars, labels: labels, highlightIndex: highlight,
                              bestLabel: bestLabel, bestValue: bestValue,
                              providers: Array(Set(current.map(\.provider))).sorted { $0.rawValue < $1.rawValue })
    }
}

enum RevenueRange: String, CaseIterable {
    case today, week, month
    var label: String { self == .today ? "Today" : (self == .week ? "7D" : "30D") }
    var previousPhrase: String {
        switch self {
        case .today: "yesterday"
        case .week: "the previous 7 days"
        case .month: "the previous 30 days"
        }
    }
}

struct RevenueSummary {
    var total: Double
    var previousTotal: Double
    var orderCount: Int
    var bars: [Double]
    var labels: [String]
    var highlightIndex: Int?
    var bestLabel: String?
    var bestValue: Double
    var providers: [RevenueProviderID]
    var average: Double { orderCount > 0 ? total / Double(orderCount) : 0 }
}

// MARK: - View

struct RevenueToolView: View {
    @ObservedObject private var store = RevenueStore.shared
    @AppStorage("revenue.range") private var rangeRaw = RevenueRange.month.rawValue
    @State private var managing = false

    private var range: Binding<RevenueRange> {
        Binding(get: { RevenueRange(rawValue: rangeRaw) ?? .month }, set: { rangeRaw = $0.rawValue })
    }

    var body: some View {
        Group {
            if managing || !store.isConnected {
                RevenueProvidersView(showBack: store.isConnected) { withAnimation(.snappy(duration: 0.25)) { managing = false } }
            } else {
                dashboard
            }
        }
        .onAppear { store.refreshIfStale() }
    }

    private var dashboard: some View {
        let s = store.summary(for: range.wrappedValue)
        let currency = store.config.currency
        return VStack(alignment: .leading, spacing: 8) {
            DataToolHeader {
                PillTabs(selection: range, options: RevenueRange.allCases.map { ($0, $0.label) }, compact: true)
                ForEach(store.config.connected.prefix(3)) { p in
                    DataDotBadge(text: p.shortName, tint: store.errors[p] == nil ? p.tint : Palette.orange)
                }
                if store.config.connected.count > 3 {
                    Text("+\(store.config.connected.count - 3)").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
            } trailing: {
                DataUpdatedLabel(date: store.lastUpdated, loading: store.loading)
                DataRefreshButton(loading: store.loading) { Task { await store.refresh(full: true) } }
                IconButton(symbol: "slider.horizontal.3", size: 24, help: "Providers & currency") {
                    withAnimation(.snappy(duration: 0.25)) { managing = true }
                }
            }

            if let (p, msg) = store.errors.sorted(by: { $0.key.rawValue < $1.key.rawValue }).first {
                DataErrorBanner(message: "\(p.name): \(msg)") { Task { await store.refresh(full: true) } }
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    BigNumber(text: Fmt.currency(s.total, code: currency), size: 30)
                        .contentTransition(.numericText())
                    changeLine(s)
                    Spacer(minLength: 2)
                    infoLine(symbol: "bag.fill",
                             text: "\(s.orderCount) order\(s.orderCount == 1 ? "" : "s") · \(Fmt.currency(s.average, code: currency)) avg")
                    if let best = s.bestLabel {
                        infoLine(symbol: "trophy.fill", text: "\(best) · \(Fmt.currency(s.bestValue, code: currency))")
                    } else {
                        infoLine(symbol: "trophy", text: "No sales in this period yet")
                    }
                    if !store.unconvertedCurrencies.isEmpty {
                        infoLine(symbol: "exclamationmark.circle",
                                 text: "No rate for \(store.unconvertedCurrencies.joined(separator: ", ")); shown unconverted")
                    }
                }
                .frame(width: 215, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)

                Card(padding: 10) {
                    DataBarChart(values: s.bars, labels: s.labels, tint: Palette.green,
                                    highlightIndex: s.highlightIndex,
                                    valueFormatter: { Fmt.currency($0, code: currency, decimals: $0 >= 1000 ? 0 : 2) })
                }
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.bottom, 4)
        .animation(.snappy(duration: 0.25), value: rangeRaw)
    }

    @ViewBuilder private func changeLine(_ s: RevenueSummary) -> some View {
        let r = range.wrappedValue
        if s.previousTotal <= 0 {
            Text(s.total > 0 ? "No sales \(r == .today ? "yesterday" : "in \(r.previousPhrase)")" : "No sales yet")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
        } else {
            let pct = (s.total - s.previousTotal) / s.previousTotal
            let up = pct >= 0
            HStack(spacing: 4) {
                Image(systemName: up ? "arrow.up.right" : "arrow.down.right").font(.system(size: 9.5, weight: .bold))
                Text(Fmt.percent(abs(pct), decimals: abs(pct) < 0.1 ? 1 : 0)).monospacedDigit()
                Text("vs \(r.previousPhrase)").foregroundStyle(Palette.secondary)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(up ? Palette.green : Palette.red)
        }
    }

    private func infoLine(symbol: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 9.5)).foregroundStyle(Palette.tertiary).frame(width: 13)
            Text(text).font(.system(size: 11.5)).foregroundStyle(Palette.text.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Provider management

struct RevenueProvidersView: View {
    @ObservedObject private var store = RevenueStore.shared
    let showBack: Bool
    let back: () -> Void
    @State private var expanded: RevenueProviderID?
    @State private var values: [String: String] = [:]
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DataToolHeader {
                if showBack { IconButton(symbol: "chevron.left", size: 24, help: "Back", action: back) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(showBack ? "Providers" : "Connect your store").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("Read-only keys, stored in your Keychain").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                }
            } trailing: {
                Menu {
                    ForEach(RevenueCurrencies.common, id: \.self) { c in
                        Button(c) { store.setCurrency(c) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(store.config.currency).font(.system(size: 11, weight: .semibold))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Palette.card))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Show totals in this currency")
                DataToggle(title: "Notify", isOn: Binding(get: { store.config.notify }, set: { v in
                    store.config.notify = v
                    if v { Notifier.requestAuthorization() }
                }))
                .help("Post a notification for each new sale")
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(RevenueProviderID.allCases) { p in row(p) }
                }
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private func row(_ p: RevenueProviderID) -> some View {
        let connected = store.config.connected.contains(p)
        let open = expanded == p && !connected
        Card(padding: 9, highlight: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    DataMonogram(letter: p.letter, tint: p.tint, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                        if connected {
                            Text(store.errors[p] ?? (p == .shopify ? (store.config.shopifyDomain ?? "Connected") : "Connected"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(store.errors[p] == nil ? Palette.green : Palette.orange).lineLimit(1)
                        } else {
                            Text(p.keyHelp).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                        }
                    }
                    Spacer()
                    if connected {
                        SecondaryButton(title: "Disconnect") { store.disconnect(p) }
                    } else {
                        IconButton(symbol: open ? "chevron.up" : "chevron.down", size: 22) { toggle(p) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if !connected { toggle(p) } }

                if open {
                    VStack(alignment: .leading, spacing: 7) {
                        if p.needsDomain {
                            PanelTextField(placeholder: "your-store.myshopify.com", text: bind("domain"), symbol: "globe")
                        }
                        PanelTextField(placeholder: p.keyPlaceholder, text: bind("token"), symbol: "key.fill", secure: true) { submit(p) }
                        if let error { DataErrorBanner(message: error) }
                        HStack {
                            Button { NSWorkspace.shared.open(p.keyURL) } label: {
                                HStack(spacing: 3) {
                                    Text("Create a read-only key")
                                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold))
                                }
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                            }.buttonStyle(.plain)
                            Spacer()
                            if connecting { ProgressView().controlSize(.small).scaleEffect(0.75) }
                            PrimaryButton(title: connecting ? "Checking…" : "Connect", symbol: "link",
                                          disabled: connecting || !canSubmit(p)) { submit(p) }
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    private func toggle(_ p: RevenueProviderID) {
        withAnimation(.snappy(duration: 0.22)) {
            expanded = expanded == p ? nil : p
            values = [:]
            error = nil
        }
    }

    private func bind(_ k: String) -> Binding<String> {
        Binding(get: { values[k] ?? "" }, set: { values[k] = $0 })
    }

    private func canSubmit(_ p: RevenueProviderID) -> Bool {
        !(values["token"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && (!p.needsDomain || !(values["domain"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func submit(_ p: RevenueProviderID) {
        guard canSubmit(p), !connecting else { return }
        connecting = true
        error = nil
        Task {
            do {
                try await store.connect(p, token: values["token"] ?? "", domain: values["domain"])
                withAnimation { expanded = nil; values = [:] }
                if showBack == false { back() }
            } catch {
                self.error = DataError.describe(error)
            }
            connecting = false
        }
    }
}
