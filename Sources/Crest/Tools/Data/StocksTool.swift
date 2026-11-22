import SwiftUI

// MARK: - Model

enum StockRange: String, CaseIterable, Codable {
    case d1 = "1D", d5 = "5D", m1 = "1M", m6 = "6M", y1 = "1Y"
    var query: (range: String, interval: String) {
        switch self {
        case .d1: ("1d", "5m")
        case .d5: ("5d", "30m")
        case .m1: ("1mo", "1d")
        case .m6: ("6mo", "1d")
        case .y1: ("1y", "1wk")
        }
    }
}

struct StockChart: Codable {
    var symbol: String
    var name: String?
    var price: Double
    var previousClose: Double?
    var currency: String?
    var closes: [Double]
    var timestamps: [Double]
    var fetched: Date

    var change: Double? { previousClose.map { price - $0 } }
    var changePercent: Double? {
        guard let p = previousClose, p != 0 else { return nil }
        return (price - p) / p
    }
}

struct SymbolSuggestion: Identifiable, Hashable {
    var id: String { symbol }
    let symbol: String
    let name: String
    let detail: String
}

// MARK: - Yahoo Finance client

enum YahooFinance {
    static var headers: [String: String] { ["User-Agent": DataHTTP.browserUA, "Accept": "application/json,text/plain,*/*"] }

    static func chart(_ symbol: String, range: StockRange) async throws -> StockChart {
        let q = range.query
        let s = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
        let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(s)?range=\(q.range)&interval=\(q.interval)&includePrePost=false")!
        let j = try await DataHTTP.json(url, headers: headers, service: "Yahoo Finance")
        if let err = j["chart"]["error"]["description"].string { throw DataError(err) }
        let r = j["chart"]["result"][0]
        let meta = r["meta"]
        guard let price = meta["regularMarketPrice"].double else { throw DataError("No quote for \(symbol).") }
        let rawCloses = r["indicators"]["quote"][0]["close"].array
        let rawTimes = r["timestamp"].array
        var closes: [Double] = [], times: [Double] = []
        for (i, c) in rawCloses.enumerated() {
            if let v = c.double { closes.append(v); times.append(rawTimes[dataSafe: i]?.double ?? 0) }
        }
        let prev = range == .d1 ? (meta["chartPreviousClose"].double ?? meta["previousClose"].double)
                                : (meta["chartPreviousClose"].double ?? closes.first)
        return StockChart(symbol: meta["symbol"].string ?? symbol,
                          name: meta["shortName"].string ?? meta["longName"].string,
                          price: price, previousClose: prev, currency: meta["currency"].string,
                          closes: closes, timestamps: times, fetched: Date())
    }

    static func search(_ query: String) async throws -> [SymbolSuggestion] {
        let url = URL(string: "https://query1.finance.yahoo.com/v1/finance/search?" +
                      DataHTTP.query(["q": query, "quotesCount": "7", "newsCount": "0", "listsCount": "0"]))!
        let j = try await DataHTTP.json(url, headers: headers, service: "Yahoo Finance")
        return j["quotes"].array.compactMap { q in
            guard let s = q["symbol"].string else { return nil }
            let name = q["shortname"].string ?? q["longname"].string ?? s
            let detail = [q["typeDisp"].string ?? q["quoteType"].string, q["exchDisp"].string].compactMap { $0 }.joined(separator: " · ")
            return SymbolSuggestion(symbol: s, name: name, detail: detail)
        }
    }
}

// MARK: - Store

@MainActor
final class StocksStore: ObservableObject {
    static let shared = StocksStore()

    @Published var watchlist: [String] { didSet { Store.save(watchlist, to: "stocks-watchlist") } }
    @Published private(set) var quotes: [String: StockChart] = [:]
    @Published private(set) var details: [String: StockChart] = [:]   // "<symbol>|<range>"
    @Published private(set) var loading = false
    @Published private(set) var lastUpdated: Date?
    @Published var error: String?

    private init() {
        watchlist = Store.load([String].self, from: "stocks-watchlist") ?? ["AAPL", "MSFT", "TSLA"]
        quotes = Store.load([String: StockChart].self, from: "stocks-quotes") ?? [:]
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let symbols = watchlist
        let results = await withTaskGroup(of: (String, Result<StockChart, Error>).self) { g in
            for s in symbols {
                g.addTask {
                    do { return (s, .success(try await YahooFinance.chart(s, range: .d1))) }
                    catch { return (s, .failure(error)) }
                }
            }
            var out: [(String, Result<StockChart, Error>)] = []
            for await r in g { out.append(r) }
            return out
        }
        var failures: [String] = []
        var lastError: Error?
        for (s, r) in results {
            switch r {
            case .success(let c): quotes[s] = c; details["\(s)|\(StockRange.d1.rawValue)"] = c
            case .failure(let e): failures.append(s); lastError = e
            }
        }
        if failures.count == symbols.count, let e = lastError, !symbols.isEmpty {
            error = DataError.describe(e)
        } else if !failures.isEmpty {
            error = "Couldn't update \(failures.sorted().joined(separator: ", "))."
        } else {
            error = nil
        }
        if failures.count < symbols.count { lastUpdated = Date() }
        Store.save(quotes, to: "stocks-quotes")
    }

    func refreshIfStale() {
        if let l = lastUpdated, Date().timeIntervalSince(l) < 45 { return }
        Task { await refresh() }
    }

    func detail(_ symbol: String, _ range: StockRange) -> StockChart? { details["\(symbol)|\(range.rawValue)"] }

    func loadDetail(_ symbol: String, _ range: StockRange) async {
        if let d = detail(symbol, range), Date().timeIntervalSince(d.fetched) < 60 { return }
        if let c = try? await YahooFinance.chart(symbol, range: range) { details["\(symbol)|\(range.rawValue)"] = c }
    }

    func add(_ symbol: String) {
        let s = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        if !watchlist.contains(s) { watchlist.append(s) }
        Task {
            if let c = try? await YahooFinance.chart(s, range: .d1) {
                quotes[s] = c
                Store.save(quotes, to: "stocks-quotes")
            }
        }
    }

    func remove(_ symbol: String) {
        watchlist.removeAll { $0 == symbol }
        quotes[symbol] = nil
    }

    func move(_ symbol: String, by delta: Int) {
        guard let i = watchlist.firstIndex(of: symbol) else { return }
        let j = i + delta
        guard j >= 0, j < watchlist.count else { return }
        watchlist.swapAt(i, j)
    }
}

// MARK: - View

struct StocksToolView: View {
    @ObservedObject private var store = StocksStore.shared
    @State private var query = ""
    @State private var suggestions: [SymbolSuggestion] = []
    @State private var searching = false
    @State private var expanded: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PanelTextField(placeholder: "Search symbol (AAPL, TSLA, BTC-USD)", text: $query, symbol: "magnifyingglass") {
                    if let first = suggestions.first { add(first.symbol) } else if !query.isEmpty { add(query) }
                }
                DataUpdatedLabel(date: store.lastUpdated, loading: store.loading && store.quotes.isEmpty)
                DataRefreshButton(loading: store.loading) { Task { await store.refresh() } }
            }
            if let e = store.error, query.isEmpty { DataErrorBanner(message: e) { Task { await store.refresh() } } }

            if !query.isEmpty {
                suggestionList
            } else if store.watchlist.isEmpty {
                EmptyStateView(symbol: "chart.line.uptrend.xyaxis", title: "Your watchlist is empty",
                               message: "Search for a stock, ETF or crypto pair to add it.")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(store.watchlist, id: \.self) { s in
                            StockRow(symbol: s, quote: store.quotes[s], expanded: expanded == s,
                                     isFirst: s == store.watchlist.first, isLast: s == store.watchlist.last) {
                                withAnimation(.snappy(duration: 0.25)) { expanded = expanded == s ? nil : s }
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
        .onChange(of: query) { _, q in scheduleSearch(q) }
        .task {
            store.refreshIfStale()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await store.refresh()
            }
        }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            if searching && suggestions.isEmpty {
                HStack { ProgressView().controlSize(.small).scaleEffect(0.7); Text("Searching…").font(.system(size: 11)).foregroundStyle(Palette.secondary) }
                    .padding(8)
            } else if suggestions.isEmpty {
                Button { add(query) } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill").foregroundStyle(Palette.accent)
                        Text("Add \"\(query.uppercased())\"").foregroundStyle(Palette.text)
                        Spacer()
                    }
                    .font(.system(size: 12)).padding(8).contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverHighlight()
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 1) {
                    ForEach(suggestions) { s in
                        Button { add(s.symbol) } label: {
                            HStack(spacing: 8) {
                                Text(s.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                                    .frame(minWidth: 64, alignment: .leading)
                                Text(s.name).font(.system(size: 11.5)).foregroundStyle(Palette.secondary).lineLimit(1)
                                Spacer()
                                Text(s.detail).font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
                                Image(systemName: store.watchlist.contains(s.symbol) ? "checkmark" : "plus")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(store.watchlist.contains(s.symbol) ? Palette.green : Palette.accent)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHighlight()
                    }
                }
            }
        }
    }

    private func scheduleSearch(_ q: String) {
        searchTask?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { suggestions = []; searching = false; return }
        searching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let results = (try? await YahooFinance.search(trimmed)) ?? []
            if Task.isCancelled { return }
            suggestions = results
            searching = false
        }
    }

    private func add(_ symbol: String) {
        store.add(symbol)
        query = ""
        suggestions = []
    }
}

private struct StockRow: View {
    @ObservedObject private var store = StocksStore.shared
    let symbol: String
    let quote: StockChart?
    let expanded: Bool
    let isFirst: Bool
    let isLast: Bool
    let toggle: () -> Void
    @State private var hover = false
    @State private var range: StockRange = .d1

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(symbol).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(quote?.name ?? "—").font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if hover && !expanded {
                    HStack(spacing: 0) {
                        IconButton(symbol: "chevron.up", size: 20, help: "Move up") { store.move(symbol, by: -1) }.disabled(isFirst).opacity(isFirst ? 0.3 : 1)
                        IconButton(symbol: "chevron.down", size: 20, help: "Move down") { store.move(symbol, by: 1) }.disabled(isLast).opacity(isLast ? 0.3 : 1)
                        IconButton(symbol: "minus.circle", size: 20, tint: Palette.red, help: "Remove") {
                            withAnimation { store.remove(symbol) }
                        }
                    }
                } else if let q = quote, q.closes.count > 1 {
                    Sparkline(values: q.closes, tint: tint, fill: false).frame(width: 74, height: 22)
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text(quote.map { price($0.price, $0.currency) } ?? "—")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Palette.text)
                    Text(quote?.changePercent.map { ($0 >= 0 ? "+" : "") + Fmt.percent($0, decimals: 2) } ?? "")
                        .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tint.opacity(0.85)))
                }
                .frame(minWidth: 78, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)

            if expanded { detail.transition(.opacity) }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous)
            .fill(expanded ? Palette.card : (hover ? Palette.cardHover.opacity(0.7) : .clear)))
        .onHover { hover = $0 }
        .contextMenu {
            Button("Move Up") { store.move(symbol, by: -1) }.disabled(isFirst)
            Button("Move Down") { store.move(symbol, by: 1) }.disabled(isLast)
            Divider()
            Button("Open in Yahoo Finance") {
                if let u = URL(string: "https://finance.yahoo.com/quote/\(symbol)") { NSWorkspace.shared.open(u) }
            }
            Button("Remove", role: .destructive) { store.remove(symbol) }
        }
    }

    private var tint: Color { (quote?.changePercent ?? 0) >= 0 ? Palette.green : Palette.red }

    private func price(_ v: Double, _ currency: String?) -> String {
        let decimals = v < 1 ? 4 : 2
        if let c = currency, c.count == 3 { return Fmt.currency(v, code: c, decimals: decimals) }
        return Fmt.number(v, decimals: decimals)
    }

    @ViewBuilder private var detail: some View {
        let d = store.detail(symbol, range)
        let up = (d?.changePercent ?? 0) >= 0
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                PillTabs(selection: $range, options: StockRange.allCases.map { ($0, $0.rawValue) }, compact: true)
                Spacer()
                if let d, let ch = d.change, let pct = d.changePercent {
                    Text("\(ch >= 0 ? "+" : "")\(Fmt.number(ch, decimals: 2)) (\(Fmt.percent(pct, decimals: 2))) · \(range.rawValue)")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(up ? Palette.green : Palette.red)
                }
            }
            ZStack(alignment: .topTrailing) {
                if let d, d.closes.count > 1 {
                    Sparkline(values: d.closes, tint: up ? Palette.green : Palette.red, fill: true)
                    VStack(alignment: .trailing) {
                        Text(Fmt.number(d.closes.max() ?? 0, decimals: 2))
                        Spacer()
                        Text(Fmt.number(d.closes.min() ?? 0, decimals: 2))
                    }
                    .font(.system(size: 9.5)).monospacedDigit().foregroundStyle(Palette.tertiary)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 96)
            if let d, let first = d.timestamps.first, let last = d.timestamps.last {
                HStack {
                    Text(axisLabel(first)); Spacer(); Text(axisLabel(last))
                }
                .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary)
            }
        }
        .task(id: range) { await store.loadDetail(symbol, range) }
    }

    private func axisLabel(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        switch range {
        case .d1: return Fmt.time(d)
        case .d5: return Fmt.day(d, format: "EEE HH:mm")
        case .m1, .m6: return Fmt.day(d, format: "d MMM")
        case .y1: return Fmt.day(d, format: "MMM yyyy")
        }
    }
}
