import SwiftUI
import Security

// MARK: - Model

enum AnalyticsSource: String, Codable, CaseIterable {
    case datafast, google
    var title: String { self == .datafast ? "DataFast" : "Google Analytics" }
}

enum AnalyticsRange: Int, Codable, CaseIterable {
    case week = 7, month = 30
    var label: String { self == .week ? "7d" : "30d" }
}

struct AnalyticsItem: Codable, Hashable { var label: String; var value: Double }

struct AnalyticsSnapshot: Codable {
    var online: Int?
    var visitors: Double
    var pageviews: Double
    var bounceRate: Double?      // 0...1
    var avgDuration: Double?     // seconds
    var topPages: [AnalyticsItem]
    var referrers: [AnalyticsItem]
    var fetched: Date
}

// MARK: - DataFast client

enum DataFastClient {
    static let base = "https://datafa.st/api/v1/analytics"

    static func fetch(key: String, days: Int) async throws -> AnalyticsSnapshot {
        let headers = ["Authorization": "Bearer \(key)"]
        let end = Date()
        let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: end)!
        let range = ["startAt": DataDates.ymd(start), "endAt": DataDates.ymd(end),
                     "timezone": TimeZone.current.identifier]

        @Sendable func get(_ path: String, _ extra: [String: String] = [:]) async throws -> J {
            let url = URL(string: "\(base)/\(path)?" + DataHTTP.query(range.merging(extra) { $1 }))!
            let j = try await DataHTTP.json(url, headers: headers, service: "DataFast")
            if j["status"].string == "error" {
                throw DataError(j["error"]["message"].string ?? "DataFast returned an error.")
            }
            return j
        }
        @Sendable func getRealtime() async throws -> J {
            try await DataHTTP.json(URL(string: "\(base)/realtime")!, headers: headers, service: "DataFast")
        }

        async let overview = get("overview", ["fields": "visitors,pageviews,bounce_rate,avg_session_duration"])
        async let pages = get("pages", ["limit": "8"])
        async let refs = get("referrers", ["limit": "8"])
        async let realtime = try? getRealtime()

        let o = try await overview
        let row = o["data"].array.first ?? o["data"]
        let bounce = row["bounce_rate"].double.map { $0 > 1 ? $0 / 100 : $0 }
        var duration = row["avg_session_duration"].double
        if let d = duration, d > 36_000 { duration = d / 1000 } // tolerate milliseconds

        let p = try await pages
        let r = try await refs
        let rt = await realtime

        let topPages = p["data"].array.compactMap { i -> AnalyticsItem? in
            guard let path = i["path"].string ?? i["page"].string, let v = i["visitors"].double else { return nil }
            return AnalyticsItem(label: path, value: v)
        }
        let referrers = r["data"].array.compactMap { i -> AnalyticsItem? in
            guard let name = i["referrer"].string ?? i["source"].string, let v = i["visitors"].double else { return nil }
            return AnalyticsItem(label: name.isEmpty ? "Direct/None" : name, value: v)
        }
        let online = rt.flatMap { ($0["data"].array.first ?? $0["data"])["visitors"].int }

        return AnalyticsSnapshot(online: online, visitors: row["visitors"].double ?? 0,
                                 pageviews: row["pageviews"].double ?? 0, bounceRate: bounce,
                                 avgDuration: duration, topPages: topPages, referrers: referrers, fetched: Date())
    }
}

// MARK: - Google Analytics 4 client (service account → JWT → OAuth token → Data API)

actor GoogleAnalyticsClient {
    static let shared = GoogleAnalyticsClient()

    struct ServiceAccount {
        let email: String
        let privateKeyPEM: String
        let tokenURI: String

        init(json: String) throws {
            guard let data = json.data(using: .utf8), let j = try? J.parse(data),
                  let email = j["client_email"].string, let pem = j["private_key"].string else {
                throw DataError("That isn't a service-account JSON key. Download one from Google Cloud → IAM → Service accounts → Keys.")
            }
            self.email = email
            self.privateKeyPEM = pem
            self.tokenURI = j["token_uri"].string ?? "https://oauth2.googleapis.com/token"
        }
    }

    private var cachedToken: (email: String, token: String, expires: Date)?

    func accessToken(_ sa: ServiceAccount) async throws -> String {
        if let c = cachedToken, c.email == sa.email, c.expires > Date().addingTimeInterval(60) { return c.token }
        let now = Int(Date().timeIntervalSince1970)
        let header = #"{"alg":"RS256","typ":"JWT"}"#
        let claims: [String: Any] = [
            "iss": sa.email,
            "scope": "https://www.googleapis.com/auth/analytics.readonly",
            "aud": sa.tokenURI,
            "iat": now,
            "exp": now + 3600,
        ]
        let claimsData = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
        let signingInput = Self.base64url(Data(header.utf8)) + "." + Self.base64url(claimsData)
        let signature = try Self.sign(Data(signingInput.utf8), pem: sa.privateKeyPEM)
        let jwt = signingInput + "." + Self.base64url(signature)

        let body = "grant_type=\(DataHTTP.enc("urn:ietf:params:oauth:grant-type:jwt-bearer"))&assertion=\(jwt)"
        guard let url = URL(string: sa.tokenURI) else { throw DataError("Invalid token URI in the key.") }
        let j = try await DataHTTP.json(url, method: "POST",
                                    headers: ["Content-Type": "application/x-www-form-urlencoded"],
                                    body: Data(body.utf8), service: "Google")
        guard let token = j["access_token"].string else { throw DataError("Google didn't return an access token.") }
        let expiresIn = j["expires_in"].double ?? 3600
        cachedToken = (sa.email, token, Date().addingTimeInterval(expiresIn))
        return token
    }

    func clearToken() { cachedToken = nil }

    func fetch(serviceAccountJSON: String, propertyID: String, days: Int) async throws -> AnalyticsSnapshot {
        let sa = try ServiceAccount(json: serviceAccountJSON)
        let token = try await accessToken(sa)
        let prop = Self.normalize(propertyID: propertyID)
        let headers = ["Authorization": "Bearer \(token)", "Content-Type": "application/json"]
        let dateRanges: [[String: String]] = [["startDate": "\(days - 1)daysAgo", "endDate": "today"]]

        @Sendable func run(_ method: String, _ body: [String: Any]) async throws -> J {
            let url = URL(string: "https://analyticsdata.googleapis.com/v1beta/properties/\(prop):\(method)")!
            let data = try JSONSerialization.data(withJSONObject: body)
            return try await DataHTTP.json(url, method: "POST", headers: headers, body: data, service: "Google Analytics")
        }

        async let totals = run("runReport", [
            "dateRanges": dateRanges,
            "metrics": [["name": "activeUsers"], ["name": "screenPageViews"], ["name": "bounceRate"], ["name": "averageSessionDuration"]],
        ])
        async let pages = run("runReport", [
            "dateRanges": dateRanges,
            "dimensions": [["name": "pagePath"]],
            "metrics": [["name": "screenPageViews"]],
            "orderBys": [["metric": ["metricName": "screenPageViews"], "desc": true]],
            "limit": 8,
        ])
        async let refs = run("runReport", [
            "dateRanges": dateRanges,
            "dimensions": [["name": "sessionSource"]],
            "metrics": [["name": "sessions"]],
            "orderBys": [["metric": ["metricName": "sessions"], "desc": true]],
            "limit": 8,
        ])
        async let realtime = try? run("runRealtimeReport", ["metrics": [["name": "activeUsers"]]])

        let t = try await totals
        let m = t["rows"][0]["metricValues"]
        func items(_ j: J, rename: (String) -> String = { $0 }) -> [AnalyticsItem] {
            j["rows"].array.compactMap { row in
                guard let label = row["dimensionValues"][0]["value"].string,
                      let v = row["metricValues"][0]["value"].double else { return nil }
                return AnalyticsItem(label: rename(label), value: v)
            }
        }
        let p = try await pages
        let r = try await refs
        let rt = await realtime
        let online = rt.map { $0["rows"][0]["metricValues"][0]["value"].int ?? 0 }

        return AnalyticsSnapshot(online: online, visitors: m[0]["value"].double ?? 0,
                                 pageviews: m[1]["value"].double ?? 0,
                                 bounceRate: m[2]["value"].double, avgDuration: m[3]["value"].double,
                                 topPages: items(p),
                                 referrers: items(r) { $0 == "(direct)" ? "Direct" : $0 },
                                 fetched: Date())
    }

    static func normalize(propertyID: String) -> String {
        propertyID.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "properties/", with: "")
            .filter(\.isNumber)
    }

    // MARK: Crypto

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sign(_ message: Data, pem: String) throws -> Data {
        let b64 = pem.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .replacingOccurrences(of: "\\n", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let der = Data(base64Encoded: b64) else { throw DataError("The private key in the JSON couldn't be read.") }
        let pkcs1 = try pkcs1(fromDER: der)
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err) else {
            throw DataError("The private key couldn't be loaded.")
        }
        guard let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, &err) else {
            throw DataError("Signing the token failed.")
        }
        return sig as Data
    }

    /// Unwraps a PKCS#8 PrivateKeyInfo to the PKCS#1 RSAPrivateKey the Security framework expects.
    static func pkcs1(fromDER der: Data) throws -> Data {
        let b = [UInt8](der)
        func tlv(_ i: Int) throws -> (tag: UInt8, start: Int, len: Int) {
            guard i + 1 < b.count else { throw DataError("Malformed private key.") }
            let tag = b[i]
            var len = Int(b[i + 1])
            var start = i + 2
            if len & 0x80 != 0 {
                let n = len & 0x7f
                guard n > 0, n <= 4, start + n <= b.count else { throw DataError("Malformed private key.") }
                len = 0
                for k in 0..<n { len = (len << 8) | Int(b[start + k]) }
                start += n
            }
            guard start + len <= b.count else { throw DataError("Malformed private key.") }
            return (tag, start, len)
        }
        let outer = try tlv(0)
        guard outer.tag == 0x30 else { throw DataError("Malformed private key.") }
        let version = try tlv(outer.start)
        guard version.tag == 0x02 else { throw DataError("Malformed private key.") }
        let next = try tlv(version.start + version.len)
        if next.tag == 0x02 { return der } // already PKCS#1
        guard next.tag == 0x30 else { throw DataError("Unsupported private key format.") }
        let octet = try tlv(next.start + next.len)
        guard octet.tag == 0x04 else { throw DataError("Unsupported private key format.") }
        return Data(b[octet.start..<(octet.start + octet.len)])
    }
}

// MARK: - Store

@MainActor
final class AnalyticsStore: ObservableObject {
    static let shared = AnalyticsStore()

    private struct Config: Codable {
        var source: AnalyticsSource = .datafast
        var range: AnalyticsRange = .week
        var gaPropertyID: String?
    }

    static let datafastAccount = "analytics.datafast"
    static let googleAccount = "analytics.google.serviceAccount"

    @Published var source: AnalyticsSource { didSet { save(); if oldValue != source { error = nil; refreshIfStale(force: true) } } }
    @Published var range: AnalyticsRange { didSet { save(); if oldValue != range { refreshIfStale(force: true) } } }
    @Published private(set) var gaPropertyID: String?
    @Published private(set) var snapshots: [String: AnalyticsSnapshot] = [:]
    @Published private(set) var loading = false
    @Published var error: String?
    @Published private(set) var connectedDataFast = Keychain.get(AnalyticsStore.datafastAccount) != nil
    @Published private(set) var connectedGoogle = Keychain.get(AnalyticsStore.googleAccount) != nil

    private init() {
        let c = Store.load(Config.self, from: "analytics-config") ?? Config()
        source = c.source
        range = c.range
        gaPropertyID = c.gaPropertyID
        snapshots = Store.load([String: AnalyticsSnapshot].self, from: "analytics-cache") ?? [:]
    }

    private func save() {
        Store.save(Config(source: source, range: range, gaPropertyID: gaPropertyID), to: "analytics-config")
    }

    private func key(_ s: AnalyticsSource, _ r: AnalyticsRange) -> String { "\(s.rawValue)-\(r.rawValue)" }

    var current: AnalyticsSnapshot? { snapshots[key(source, range)] }
    var isConnected: Bool { source == .datafast ? connectedDataFast : (connectedGoogle && gaPropertyID != nil) }

    func refreshIfStale(force: Bool = false) {
        guard isConnected else { return }
        if !force, let c = current, Date().timeIntervalSince(c.fetched) < 50 { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard isConnected, !loading else { return }
        loading = true
        defer { loading = false }
        let s = source, r = range
        do {
            let snap = try await fetch(s, r)
            snapshots[key(s, r)] = snap
            Store.save(snapshots, to: "analytics-cache")
            error = nil
        } catch {
            if s == source { self.error = DataError.describe(error) }
        }
    }

    private func fetch(_ s: AnalyticsSource, _ r: AnalyticsRange) async throws -> AnalyticsSnapshot {
        switch s {
        case .datafast:
            guard let k = Keychain.get(Self.datafastAccount) else { throw DataError("Reconnect DataFast.") }
            return try await DataFastClient.fetch(key: k, days: r.rawValue)
        case .google:
            guard let json = Keychain.get(Self.googleAccount), let pid = gaPropertyID else { throw DataError("Reconnect Google Analytics.") }
            return try await GoogleAnalyticsClient.shared.fetch(serviceAccountJSON: json, propertyID: pid, days: r.rawValue)
        }
    }

    func connectDataFast(key: String) async throws {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let snap = try await DataFastClient.fetch(key: k, days: range.rawValue)
        Keychain.set(k, for: Self.datafastAccount)
        connectedDataFast = true
        snapshots[self.key(.datafast, range)] = snap
        Store.save(snapshots, to: "analytics-cache")
        error = nil
    }

    func connectGoogle(json: String, propertyID: String) async throws {
        let pid = GoogleAnalyticsClient.normalize(propertyID: propertyID)
        guard !pid.isEmpty else { throw DataError("Enter the numeric GA4 property ID (Admin → Property details).") }
        await GoogleAnalyticsClient.shared.clearToken()
        let snap = try await GoogleAnalyticsClient.shared.fetch(serviceAccountJSON: json, propertyID: pid, days: range.rawValue)
        Keychain.set(json.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.googleAccount)
        gaPropertyID = pid
        connectedGoogle = true
        save()
        snapshots[key(.google, range)] = snap
        Store.save(snapshots, to: "analytics-cache")
        error = nil
    }

    func disconnect() {
        switch source {
        case .datafast:
            Keychain.set(nil, for: Self.datafastAccount)
            connectedDataFast = false
        case .google:
            Keychain.set(nil, for: Self.googleAccount)
            connectedGoogle = false
            gaPropertyID = nil
            Task { await GoogleAnalyticsClient.shared.clearToken() }
        }
        for r in AnalyticsRange.allCases { snapshots[key(source, r)] = nil }
        Store.save(snapshots, to: "analytics-cache")
        error = nil
        save()
    }
}

// MARK: - View

struct AnalyticsToolView: View {
    @ObservedObject private var store = AnalyticsStore.shared
    @State private var values: [String: String] = [:]
    @State private var connecting = false
    @State private var connectError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DataToolHeader {
                PillTabs(selection: $store.source, options: AnalyticsSource.allCases.map { ($0, $0.title) }, compact: true)
            } trailing: {
                if store.isConnected {
                    if let online = store.current?.online {
                        HStack(spacing: 4) {
                            LivePulseDot()
                            Text("\(online) online now").font(.system(size: 11, weight: .medium)).monospacedDigit()
                                .foregroundStyle(Palette.text.opacity(0.9))
                        }
                        .padding(.trailing, 4)
                    }
                    PillTabs(selection: $store.range, options: AnalyticsRange.allCases.map { ($0, $0.label) }, compact: true)
                    DataRefreshButton(loading: store.loading) { Task { await store.refresh() } }
                    IconButton(symbol: "rectangle.portrait.and.arrow.right", size: 24, help: "Disconnect \(store.source.title)") {
                        store.disconnect()
                    }
                }
            }
            if store.isConnected {
                dashboard
            } else {
                connectForm
            }
        }
        .padding(.bottom, 4)
        .task(id: store.source) {
            store.refreshIfStale()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await store.refresh()
            }
        }
        .onChange(of: store.source) { _, _ in values = [:]; connectError = nil }
    }

    // MARK: Dashboard

    @ViewBuilder private var dashboard: some View {
        if let err = store.error { DataErrorBanner(message: err) { Task { await store.refresh() } } }
        if let s = store.current {
            HStack(spacing: 8) {
                StatTile(title: "Visitors", value: Fmt.compact(s.visitors))
                StatTile(title: "Pageviews", value: Fmt.compact(s.pageviews))
                StatTile(title: "Bounce", value: s.bounceRate.map { Fmt.percent($0) } ?? "—")
                StatTile(title: "Avg time", value: s.avgDuration.map(Self.duration) ?? "—")
            }
            GeometryReader { geo in
                let rows = max(2, min(8, Int((geo.size.height - 30) / 21)))
                HStack(alignment: .top, spacing: 8) {
                    list("Top pages", symbol: "doc.text", items: s.topPages, rows: rows, tint: Palette.accent)
                    list("Referrers", symbol: "arrow.turn.down.right", items: s.referrers, rows: rows, tint: Palette.purple)
                }
            }
        } else if store.loading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(symbol: "chart.xyaxis.line", title: "No data yet", message: "Pull to refresh once your site has visitors.",
                           actionTitle: "Refresh") { Task { await store.refresh() } }
        }
    }

    private func list(_ title: String, symbol: String, items: [AnalyticsItem], rows: Int, tint: Color) -> some View {
        Card(padding: 9) {
            VStack(alignment: .leading, spacing: 3) {
                SectionLabel(text: title, symbol: symbol).padding(.bottom, 2)
                if items.isEmpty {
                    Text("Nothing yet").font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                } else {
                    let maxV = items.map(\.value).max() ?? 1
                    ForEach(items.prefix(rows), id: \.self) { i in
                        DataRankedRow(label: i.label, value: i.value, maxValue: maxV, tint: tint)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity)
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 60 ? "\(t / 60)m \(t % 60)s" : "\(t)s"
    }

    // MARK: Connect

    @ViewBuilder private var connectForm: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Card(padding: 12) {
                if store.source == .datafast {
                    DataConnectorForm(title: "Connect DataFast", symbol: "bolt.horizontal.fill", tint: Palette.orange,
                                  message: "Paste a website API key (df_…). Crest reads visitors, pages and referrers.",
                                  fields: [DataConnectorField(id: "key", placeholder: "df_…")],
                                  values: $values, linkTitle: "Website settings → API",
                                  linkURL: URL(string: "https://datafa.st/dashboard"),
                                  connecting: connecting, error: connectError) {
                        connect { try await store.connectDataFast(key: values["key"] ?? "") }
                    }
                } else {
                    DataConnectorForm(title: "Connect Google Analytics", symbol: "chart.bar.xaxis", tint: Palette.yellow,
                                  message: "Create a service account, add its email as a Viewer in GA → Admin → Property access, then paste its JSON key.",
                                  fields: [DataConnectorField(id: "property", placeholder: "GA4 property ID (e.g. 412345678)", secure: false),
                                           DataConnectorField(id: "json", placeholder: "Paste the service-account JSON key")],
                                  values: $values, linkTitle: "Create a service account",
                                  linkURL: URL(string: "https://console.cloud.google.com/iam-admin/serviceaccounts"),
                                  connecting: connecting, error: connectError, multilineField: "json") {
                        connect { try await store.connectGoogle(json: values["json"] ?? "", propertyID: values["property"] ?? "") }
                    }
                }
            }
        }
    }

    private func connect(_ op: @escaping () async throws -> Void) {
        connecting = true
        connectError = nil
        Task {
            do { try await op(); values = [:] } catch { connectError = DataError.describe(error) }
            connecting = false
        }
    }
}
