import SwiftUI

// MARK: - Model

/// One sale, normalised across providers. `amount` is in major units of `currency`.
struct RevenueOrder: Codable, Hashable, Identifiable {
    var id: String          // "<provider>:<provider id>"
    var provider: RevenueProviderID
    var date: Date
    var amount: Double
    var currency: String    // ISO 4217, uppercase
    var refunded: Bool
}

enum RevenueProviderID: String, Codable, CaseIterable, Identifiable {
    case stripe, polar, dodo, lemonSqueezy, gumroad, paddle, shopify
    var id: String { rawValue }

    var name: String {
        switch self {
        case .stripe: "Stripe"
        case .polar: "Polar"
        case .dodo: "Dodo Payments"
        case .lemonSqueezy: "Lemon Squeezy"
        case .gumroad: "Gumroad"
        case .paddle: "Paddle"
        case .shopify: "Shopify"
        }
    }
    var shortName: String { self == .dodo ? "Dodo" : (self == .lemonSqueezy ? "Lemon" : name) }
    var letter: String { String(name.prefix(1)) }

    var tint: Color {
        switch self {
        case .stripe: Color(red: 0.39, green: 0.36, blue: 1.0)
        case .polar: Color(red: 0.25, green: 0.55, blue: 1.0)
        case .dodo: Color(red: 0.95, green: 0.55, blue: 0.20)
        case .lemonSqueezy: Color(red: 1.0, green: 0.78, blue: 0.20)
        case .gumroad: Color(red: 1.0, green: 0.44, blue: 0.80)
        case .paddle: Color(red: 0.30, green: 0.80, blue: 0.62)
        case .shopify: Color(red: 0.45, green: 0.75, blue: 0.30)
        }
    }

    var keychainAccount: String { "revenue.\(rawValue)" }

    var keyPlaceholder: String {
        switch self {
        case .stripe: "Restricted key (rk_live_…)"
        case .polar: "Organization access token (polar_oat_…)"
        case .dodo: "API key"
        case .lemonSqueezy: "API key"
        case .gumroad: "Access token"
        case .paddle: "API key (pdl_live_apikey_…)"
        case .shopify: "Admin API access token (shpat_…)"
        }
    }

    /// Where to create a read-only key.
    var keyURL: URL {
        switch self {
        case .stripe: URL(string: "https://dashboard.stripe.com/apikeys/create?name=Crest&permissions%5B%5D=rak_charge_read")!
        case .polar: URL(string: "https://polar.sh/dashboard")!
        case .dodo: URL(string: "https://app.dodopayments.com/developer/api-keys")!
        case .lemonSqueezy: URL(string: "https://app.lemonsqueezy.com/settings/api")!
        case .gumroad: URL(string: "https://app.gumroad.com/settings/advanced#application-form")!
        case .paddle: URL(string: "https://vendors.paddle.com/authentication-v2")!
        case .shopify: URL(string: "https://help.shopify.com/en/manual/apps/app-types/custom-apps")!
        }
    }

    var keyHelp: String {
        switch self {
        case .stripe: "Create a restricted key with read access to Charges."
        case .polar: "Settings → Developers → New token with the orders:read scope."
        case .dodo: "Developer → API Keys. Crest only reads payments."
        case .lemonSqueezy: "Settings → API → create a key."
        case .gumroad: "Settings → Advanced → create an application, then generate an access token."
        case .paddle: "Developer tools → Authentication → API key with transaction read permission."
        case .shopify: "Create a custom app with the read_orders scope and paste its Admin API token."
        }
    }

    var needsDomain: Bool { self == .shopify }

    var provider: RevenueProvider {
        switch self {
        case .stripe: StripeProvider()
        case .polar: PolarProvider()
        case .dodo: DodoProvider()
        case .lemonSqueezy: LemonSqueezyProvider()
        case .gumroad: GumroadProvider()
        case .paddle: PaddleProvider()
        case .shopify: ShopifyProvider()
        }
    }
}

struct RevenueCredentials {
    var token: String
    var domain: String?
}

protocol RevenueProvider {
    var id: RevenueProviderID { get }
    /// Orders created at or after `since`, newest data first is not required.
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder]
}

extension RevenueProvider {
    /// A cheap call that proves the key works.
    func validate(_ credentials: RevenueCredentials) async throws {
        _ = try await fetchOrders(since: Date().addingTimeInterval(-86400 * 2), credentials: credentials)
    }
}

// MARK: - RevenueMoney helpers

enum RevenueMoney {
    /// Currencies whose smallest unit is the major unit.
    static let zeroDecimal: Set<String> = ["BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA", "PYG",
                                           "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF", "ISK", "HUF", "TWD"]
    static let threeDecimal: Set<String> = ["BHD", "JOD", "KWD", "OMR", "TND"]

    static func fromMinor(_ minor: Double, currency: String) -> Double {
        let c = currency.uppercased()
        if zeroDecimal.contains(c) { return minor }
        if threeDecimal.contains(c) { return minor / 1000 }
        return minor / 100
    }

    static func currencyFromSymbol(_ s: String?) -> String {
        switch s ?? "" {
        case "€": "EUR"
        case "£": "GBP"
        case "¥": "JPY"
        case "₹": "INR"
        case "A$": "AUD"
        case "C$", "CA$": "CAD"
        default: "USD"
        }
    }
}

private let maxPages = 25

// MARK: - Stripe

struct StripeProvider: RevenueProvider {
    let id = RevenueProviderID.stripe
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        var startingAfter: String?
        for _ in 0..<maxPages {
            var q = ["limit": "100", "created[gte]": String(Int(since.timeIntervalSince1970))]
            if let s = startingAfter { q["starting_after"] = s }
            let url = URL(string: "https://api.stripe.com/v1/charges?" + DataHTTP.query(q))!
            let j = try await DataHTTP.json(url, headers: ["Authorization": "Bearer \(credentials.token)"], service: "Stripe")
            let items = j["data"].array
            for c in items {
                guard c["status"].string == "succeeded" || c["paid"].bool == true,
                      let rawID = c["id"].string, let created = c["created"].double else { continue }
                let currency = (c["currency"].string ?? "usd").uppercased()
                let gross = c["amount"].double ?? 0
                let refundedMinor = c["amount_refunded"].double ?? 0
                let fully = c["refunded"].bool ?? false
                out.append(RevenueOrder(id: "stripe:\(rawID)", provider: id,
                                        date: Date(timeIntervalSince1970: created),
                                        amount: RevenueMoney.fromMinor(fully ? gross : gross - refundedMinor, currency: currency),
                                        currency: currency, refunded: fully))
            }
            guard j["has_more"].bool == true, let last = items.last?["id"].string else { break }
            startingAfter = last
        }
        return out
    }
}

// MARK: - Polar

struct PolarProvider: RevenueProvider {
    let id = RevenueProviderID.polar
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        for page in 1...maxPages {
            let url = URL(string: "https://api.polar.sh/v1/orders/?" + DataHTTP.query(["limit": "100", "page": "\(page)", "sorting": "-created_at"]))!
            let j = try await DataHTTP.json(url, headers: ["Authorization": "Bearer \(credentials.token)"], service: "Polar")
            let items = j["items"].array
            var reachedOld = false
            for o in items {
                guard let rawID = o["id"].string, let date = o["created_at"].date else { continue }
                if date < since { reachedOld = true; continue }
                let status = o["status"].string ?? "paid"
                if status == "pending" || o["paid"].bool == false { continue }
                let currency = (o["currency"].string ?? "usd").uppercased()
                let total = o["total_amount"].double ?? o["net_amount"].double ?? o["amount"].double ?? 0
                let refundedAmt = o["refunded_amount"].double ?? 0
                let refunded = status == "refunded"
                out.append(RevenueOrder(id: "polar:\(rawID)", provider: id, date: date,
                                        amount: RevenueMoney.fromMinor(refunded ? total : total - refundedAmt, currency: currency),
                                        currency: currency, refunded: refunded))
            }
            let maxPage = j["pagination"]["max_page"].int ?? page
            if reachedOld || items.isEmpty || page >= maxPage { break }
        }
        return out
    }
}

// MARK: - Dodo Payments

struct DodoProvider: RevenueProvider {
    let id = RevenueProviderID.dodo
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        let base = credentials.token.lowercased().contains("test") ? "https://test.dodopayments.com" : "https://live.dodopayments.com"
        for page in 0..<maxPages {
            let q = ["page_size": "100", "page_number": "\(page)", "created_at_gte": DataDates.isoString(since)]
            let url = URL(string: "\(base)/payments?" + DataHTTP.query(q))!
            let j = try await DataHTTP.json(url, headers: ["Authorization": "Bearer \(credentials.token)"], service: "Dodo Payments")
            let items = j["items"].array
            for p in items {
                guard let rawID = p["payment_id"].string ?? p["id"].string, let date = p["created_at"].date else { continue }
                if date < since { continue }
                let status = (p["status"].string ?? "succeeded").lowercased()
                guard status == "succeeded" || status == "refunded" || status == "partially_refunded" else { continue }
                let currency = (p["currency"].string ?? "USD").uppercased()
                let total = p["total_amount"].double ?? 0
                out.append(RevenueOrder(id: "dodo:\(rawID)", provider: id, date: date,
                                        amount: RevenueMoney.fromMinor(total, currency: currency),
                                        currency: currency, refunded: status == "refunded"))
            }
            if items.count < 100 { break }
        }
        return out
    }
}

// MARK: - Lemon Squeezy

struct LemonSqueezyProvider: RevenueProvider {
    let id = RevenueProviderID.lemonSqueezy
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        let headers = ["Authorization": "Bearer \(credentials.token)", "Accept": "application/vnd.api+json"]
        for page in 1...maxPages {
            let url = URL(string: "https://api.lemonsqueezy.com/v1/orders?page%5Bsize%5D=100&page%5Bnumber%5D=\(page)")!
            let j = try await DataHTTP.json(url, headers: headers, service: "Lemon Squeezy")
            let items = j["data"].array
            var reachedOld = false
            for o in items {
                let a = o["attributes"]
                guard let rawID = o["id"].string, let date = a["created_at"].date else { continue }
                if date < since { reachedOld = true; continue }
                let status = a["status"].string ?? "paid"
                guard status == "paid" || status == "refunded" || status == "partial_refund" else { continue }
                let currency = (a["currency"].string ?? "USD").uppercased()
                let total = a["total"].double ?? 0
                let refundedAmt = a["refunded_amount"].double ?? 0
                let refunded = a["refunded"].bool ?? (status == "refunded")
                out.append(RevenueOrder(id: "ls:\(rawID)", provider: id, date: date,
                                        amount: RevenueMoney.fromMinor(refunded ? total : total - refundedAmt, currency: currency),
                                        currency: currency, refunded: refunded))
            }
            let last = j["meta"]["page"]["lastPage"].int ?? page
            // Only stop early when the list is newest-first.
            let descending = (items.first?["attributes"]["created_at"].date ?? .distantFuture)
                >= (items.last?["attributes"]["created_at"].date ?? .distantPast)
            if (reachedOld && descending) || items.isEmpty || page >= last { break }
        }
        return out
    }
}

// MARK: - Gumroad

struct GumroadProvider: RevenueProvider {
    let id = RevenueProviderID.gumroad
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        var pageKey: String?
        // Gumroad's `after` is a date (inclusive), so go one day earlier and filter locally.
        let after = DataDates.ymd(since.addingTimeInterval(-86400), utc: true)
        for _ in 0..<maxPages {
            var q = ["access_token": credentials.token, "after": after]
            if let k = pageKey { q["page_key"] = k }
            let url = URL(string: "https://api.gumroad.com/v2/sales?" + DataHTTP.query(q))!
            let j = try await DataHTTP.json(url, service: "Gumroad")
            if j["success"].bool == false { throw DataError(j["message"].string ?? "Gumroad rejected the token.") }
            for s in j["sales"].array {
                guard let rawID = s["id"].string, let date = s["created_at"].date, date >= since else { continue }
                let currency = (s["currency"].string?.uppercased()).flatMap { $0.count == 3 ? $0 : nil }
                    ?? RevenueMoney.currencyFromSymbol(s["currency_symbol"].string)
                let price = s["price"].double ?? 0
                let refunded = (s["refunded"].bool ?? false) || (s["chargedback"].bool ?? false)
                out.append(RevenueOrder(id: "gumroad:\(rawID)", provider: id, date: date,
                                        amount: RevenueMoney.fromMinor(price, currency: currency),
                                        currency: currency, refunded: refunded))
            }
            guard let next = j["next_page_key"].string, !next.isEmpty else { break }
            pageKey = next
        }
        return out
    }
}

// MARK: - Paddle Billing

struct PaddleProvider: RevenueProvider {
    let id = RevenueProviderID.paddle
    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        var out: [RevenueOrder] = []
        let host = credentials.token.contains("_sdbx") ? "https://sandbox-api.paddle.com" : "https://api.paddle.com"
        let first = "\(host)/transactions?status=completed,paid&per_page=200&order_by=created_at%5BDESC%5D&created_at%5BGTE%5D=\(DataHTTP.enc(DataDates.isoString(since)))"
        var next: URL? = URL(string: first)
        var pages = 0
        while let url = next, pages < maxPages {
            pages += 1
            let j = try await DataHTTP.json(url, headers: ["Authorization": "Bearer \(credentials.token)"], service: "Paddle")
            for t in j["data"].array {
                guard let rawID = t["id"].string, let date = (t["billed_at"].date ?? t["created_at"].date) else { continue }
                let currency = (t["currency_code"].string ?? "USD").uppercased()
                let totals = t["details"]["totals"]
                let total = totals["grand_total"].double ?? totals["total"].double ?? 0
                out.append(RevenueOrder(id: "paddle:\(rawID)", provider: id, date: date,
                                        amount: RevenueMoney.fromMinor(total, currency: currency),
                                        currency: currency, refunded: false))
            }
            let p = j["meta"]["pagination"]
            next = (p["has_more"].bool == true) ? p["next"].string.flatMap(URL.init(string:)) : nil
        }
        return out
    }
}

// MARK: - Shopify

struct ShopifyProvider: RevenueProvider {
    let id = RevenueProviderID.shopify

    static func normalize(domain: String) -> String {
        var d = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where d.hasPrefix(p) { d.removeFirst(p.count) }
        if let slash = d.firstIndex(of: "/") { d = String(d[..<slash]) }
        if !d.contains(".") { d += ".myshopify.com" }
        return d
    }

    func fetchOrders(since: Date, credentials: RevenueCredentials) async throws -> [RevenueOrder] {
        guard let raw = credentials.domain, !raw.isEmpty else { throw DataError("Enter your store domain.") }
        let domain = Self.normalize(domain: raw)
        var out: [RevenueOrder] = []
        let q = ["status": "any", "limit": "250", "created_at_min": DataDates.isoString(since),
                 "fields": "id,created_at,total_price,currency,financial_status,cancelled_at"]
        var next = URL(string: "https://\(domain)/admin/api/2025-01/orders.json?" + DataHTTP.query(q))
        var pages = 0
        while let url = next, pages < maxPages {
            pages += 1
            let (data, resp) = try await DataHTTP.send(url, headers: ["X-Shopify-Access-Token": credentials.token], service: "Shopify")
            let j = try J.parse(data)
            for o in j["orders"].array {
                guard let rawID = o["id"].string, let date = o["created_at"].date else { continue }
                if o["cancelled_at"].exists { continue }
                let status = o["financial_status"].string ?? "paid"
                guard ["paid", "partially_paid", "partially_refunded", "refunded", "authorized"].contains(status) else { continue }
                out.append(RevenueOrder(id: "shopify:\(rawID)", provider: id, date: date,
                                        amount: o["total_price"].double ?? 0,
                                        currency: (o["currency"].string ?? "USD").uppercased(),
                                        refunded: status == "refunded"))
            }
            next = Self.nextLink(resp.value(forHTTPHeaderField: "Link"))
        }
        return out
    }

    static func nextLink(_ header: String?) -> URL? {
        guard let header else { return nil }
        for part in header.components(separatedBy: ",") where part.contains("rel=\"next\"") {
            if let s = part.firstIndex(of: "<"), let e = part.firstIndex(of: ">"), s < e {
                return URL(string: String(part[part.index(after: s)..<e]))
            }
        }
        return nil
    }
}

// MARK: - Currency conversion (Frankfurter, cached)

actor FXRates {
    static let shared = FXRates()

    private struct Cache: Codable { var base: String; var fetched: Date; var rates: [String: Double] }
    private var cache: [String: Cache] = Store.load([String: Cache].self, from: "fx-rates") ?? [:]

    /// Rates expressed as "units of X per 1 base". Cached for 12 hours; stale cache used offline.
    func rates(base: String) async -> [String: Double] {
        let base = base.uppercased()
        if let c = cache[base], Date().timeIntervalSince(c.fetched) < 12 * 3600 { return c.rates }
        do {
            let url = URL(string: "https://api.frankfurter.dev/v1/latest?from=\(base)")!  // api.frankfurter.app redirects here
            let j = try await DataHTTP.json(url, service: "Frankfurter")
            var r: [String: Double] = [:]
            for (k, v) in j["rates"].dict { if let d = v.double { r[k] = d } }
            r[base] = 1
            cache[base] = Cache(base: base, fetched: Date(), rates: r)
            Store.save(cache, to: "fx-rates")
            return r
        } catch {
            return cache[base]?.rates ?? [base: 1]
        }
    }
}

enum RevenueCurrencies {
    static let common = ["USD", "EUR", "GBP", "CAD", "AUD", "JPY", "CHF", "SEK", "NOK", "DKK", "PLN",
                         "INR", "BRL", "MXN", "SGD", "HKD", "NZD", "ZAR", "TRY", "KRW", "CZK", "ILS"]
}
