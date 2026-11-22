import SwiftUI

// MARK: - Plan limits

/// Claude doesn't publish exact plan limits, so these are editable estimates expressed
/// as API-equivalent dollars per 5-hour session and per week.
struct ClaudePlan: Codable, Equatable {
    var name: String
    var sessionLimit: Double
    var weeklyLimit: Double

    static let presets: [ClaudePlan] = [
        ClaudePlan(name: "Pro", sessionLimit: 10, weeklyLimit: 70),
        ClaudePlan(name: "Max 5x", sessionLimit: 50, weeklyLimit: 350),
        ClaudePlan(name: "Max 20x", sessionLimit: 200, weeklyLimit: 1400),
    ]
}

// MARK: - Store

@MainActor
final class AIUsageStore: ObservableObject {
    static let shared = AIUsageStore()
    static let openRouterAccount = "aiusage.openrouter"

    struct OpenRouterInfo {
        var label: String?
        var usage: Double
        var limit: Double?
        var daily: Double?
        var weekly: Double?
        var monthly: Double?
        var totalCredits: Double?
        var totalUsage: Double?
        var isFree: Bool
    }

    @Published private(set) var claude: ClaudeUsageSummary?
    @Published private(set) var codex: CodexUsageSummary?
    @Published private(set) var scanning = false
    @Published private(set) var lastScan: Date?
    @Published var plan: ClaudePlan { didSet { Store.save(plan, to: "ai-usage-plan") } }

    @Published private(set) var openRouter: OpenRouterInfo?
    @Published private(set) var openRouterLoading = false
    @Published var openRouterError: String?
    @Published private(set) var openRouterConnected = Keychain.get(AIUsageStore.openRouterAccount) != nil

    private init() {
        plan = Store.load(ClaudePlan.self, from: "ai-usage-plan") ?? ClaudePlan.presets[1]
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        async let c = AIUsageScanner.shared.scanClaude()
        async let x = AIUsageScanner.shared.scanCodex()
        let (cs, xs) = await (c, x)
        claude = cs
        codex = xs
        lastScan = Date()
    }

    // MARK: OpenRouter

    static func fetchOpenRouter(key: String) async throws -> OpenRouterInfo {
        let headers = ["Authorization": "Bearer \(key)"]
        let k = try await DataHTTP.json(URL(string: "https://openrouter.ai/api/v1/key")!, headers: headers, service: "OpenRouter")
        let d = k["data"]
        guard d.exists else { throw DataError("OpenRouter didn't recognise that key.") }
        var info = OpenRouterInfo(label: d["label"].string, usage: d["usage"].double ?? 0, limit: d["limit"].double,
                                  daily: d["usage_daily"].double, weekly: d["usage_weekly"].double,
                                  monthly: d["usage_monthly"].double, isFree: d["is_free_tier"].bool ?? false)
        if let c = try? await DataHTTP.json(URL(string: "https://openrouter.ai/api/v1/credits")!, headers: headers, service: "OpenRouter") {
            info.totalCredits = c["data"]["total_credits"].double
            info.totalUsage = c["data"]["total_usage"].double
        }
        return info
    }

    func refreshOpenRouter() async {
        guard let key = Keychain.get(Self.openRouterAccount), !openRouterLoading else { return }
        openRouterLoading = true
        defer { openRouterLoading = false }
        do { openRouter = try await Self.fetchOpenRouter(key: key); openRouterError = nil }
        catch { openRouterError = DataError.describe(error) }
    }

    func connectOpenRouter(_ key: String) async throws {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = try await Self.fetchOpenRouter(key: k)
        Keychain.set(k, for: Self.openRouterAccount)
        openRouter = info
        openRouterConnected = true
        openRouterError = nil
    }

    func disconnectOpenRouter() {
        Keychain.set(nil, for: Self.openRouterAccount)
        openRouter = nil
        openRouterConnected = false
        openRouterError = nil
    }
}

// MARK: - View

enum AIUsageTab: String, CaseIterable { case claude, codex, openRouter, other
    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .openRouter: "OpenRouter"
        case .other: "More"
        }
    }
}

struct AIUsageToolView: View {
    @ObservedObject private var store = AIUsageStore.shared
    @AppStorage("aiusage.tab") private var tabRaw = AIUsageTab.claude.rawValue
    @State private var editingPlan = false

    private var tab: Binding<AIUsageTab> {
        Binding(get: { AIUsageTab(rawValue: tabRaw) ?? .claude }, set: { tabRaw = $0.rawValue })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DataToolHeader {
                PillTabs(selection: tab, options: AIUsageTab.allCases.map { ($0, $0.title) }, compact: true)
            } trailing: {
                switch tab.wrappedValue {
                case .claude, .codex:
                    DataUpdatedLabel(date: store.lastScan, loading: store.scanning && store.claude == nil)
                    DataRefreshButton(loading: store.scanning) { Task { await store.scan() } }
                case .openRouter:
                    if store.openRouterConnected {
                        DataRefreshButton(loading: store.openRouterLoading) { Task { await store.refreshOpenRouter() } }
                        IconButton(symbol: "rectangle.portrait.and.arrow.right", size: 24, help: "Disconnect OpenRouter") {
                            store.disconnectOpenRouter()
                        }
                    }
                case .other:
                    EmptyView()
                }
            }
            Group {
                switch tab.wrappedValue {
                case .claude: ClaudeUsageView(editingPlan: $editingPlan)
                case .codex: CodexUsageView()
                case .openRouter: OpenRouterUsageView()
                case .other: OtherUsageView()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.bottom, 4)
        .task {
            await store.scan()
            if store.openRouterConnected { await store.refreshOpenRouter() }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await store.scan()
            }
        }
    }
}

// MARK: Claude

private struct ClaudeUsageView: View {
    @ObservedObject private var store = AIUsageStore.shared
    @Binding var editingPlan: Bool

    var body: some View {
        if let s = store.claude {
            if !s.available {
                EmptyStateView(symbol: "terminal", title: "No Claude Code logs found",
                               message: "Usage appears here once you've used Claude Code on this Mac (~/.claude/projects).")
            } else {
                content(s)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ s: ClaudeUsageSummary) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatTile(title: "Today", value: Fmt.currency(s.todayCost), detail: "\(Fmt.compact(Double(s.todayTokens))) tokens · est.")
                StatTile(title: "30 days", value: Fmt.currency(s.monthCost),
                         detail: s.topModel.map { "\($0) \(Fmt.percent(s.topModelShare)) · est." } ?? "Estimated")
                StatTile(title: "Messages", value: Fmt.number(Double(s.todayMessages)), detail: "\(Fmt.compact(Double(s.monthMessages))) in 30 days")
                StatTile(title: "Streak", value: "\(s.streak) day\(s.streak == 1 ? "" : "s")",
                         detail: s.streak > 0 ? "Keep it going" : "Use it today", tint: s.streak > 0 ? Palette.orange : Palette.text)
            }
            HStack(spacing: 8) {
                Card(padding: 10) {
                    if editingPlan { PlanEditor(plan: $store.plan) { editingPlan = false } } else { limits(s) }
                }
                .frame(maxWidth: 270, maxHeight: .infinity)
                Card(padding: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Daily cost · 30 days", symbol: "chart.bar.fill")
                        DataBarChart(values: s.dailyCost, labels: s.dailyLabels, tint: Palette.orange,
                                        highlightIndex: 29, valueFormatter: { Fmt.currency($0) })
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func limits(_ s: ClaudeUsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                SectionLabel(text: "Plan limits", symbol: "gauge.with.dots.needle.33percent")
                Spacer()
                Menu {
                    ForEach(ClaudePlan.presets, id: \.name) { p in Button(p.name) { store.plan = p } }
                    Divider()
                    Button("Edit limits…") { editingPlan = true }
                } label: {
                    HStack(spacing: 3) {
                        Text(store.plan.name).font(.system(size: 10.5, weight: .semibold))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 7.5, weight: .bold))
                    }
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Capsule().fill(Palette.card))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let resets: String = {
                    guard let end = s.sessionEnd, end > ctx.date else { return "Not started" }
                    return "Resets in " + Fmt.duration(end.timeIntervalSince(ctx.date))
                }()
                let active = (s.sessionEnd ?? .distantPast) > ctx.date
                limitBar(title: "Session", used: active ? s.sessionCost : 0, limit: store.plan.sessionLimit, detail: resets)
            }
            limitBar(title: "Weekly", used: s.weekCost, limit: store.plan.weeklyLimit, detail: "Last 7 days")
            Spacer(minLength: 0)
            Text("Estimated from local logs at API prices")
                .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
        }
    }

    private func limitBar(title: String, used: Double, limit: Double, detail: String) -> some View {
        let frac = limit > 0 ? used / limit : 0
        let tint = frac >= 0.9 ? Palette.red : (frac >= 0.7 ? Palette.orange : Palette.accent)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.text)
                Text(Fmt.percent(min(frac, 9.99))).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
                Spacer()
                Text(detail).font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
            }
            ProgressBar(value: frac, tint: tint, height: 5)
        }
    }
}

private struct PlanEditor: View {
    @Binding var plan: ClaudePlan
    let done: () -> Void
    @State private var session = ""
    @State private var weekly = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Custom limits (estimated $)", symbol: "pencil")
            HStack(spacing: 6) {
                Text("Session").font(.system(size: 11)).foregroundStyle(Palette.secondary).frame(width: 50, alignment: .leading)
                PanelTextField(placeholder: "e.g. 50", text: $session, onSubmit: save)
            }
            HStack(spacing: 6) {
                Text("Weekly").font(.system(size: 11)).foregroundStyle(Palette.secondary).frame(width: 50, alignment: .leading)
                PanelTextField(placeholder: "e.g. 350", text: $weekly, onSubmit: save)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                SecondaryButton(title: "Cancel", action: done)
                PrimaryButton(title: "Save", action: save)
            }
        }
        .onAppear {
            session = Fmt.number(plan.sessionLimit, decimals: 0).replacingOccurrences(of: ",", with: "")
            weekly = Fmt.number(plan.weeklyLimit, decimals: 0).replacingOccurrences(of: ",", with: "")
        }
    }

    private func save() {
        let s = Double(session.filter { $0.isNumber || $0 == "." }) ?? plan.sessionLimit
        let w = Double(weekly.filter { $0.isNumber || $0 == "." }) ?? plan.weeklyLimit
        let preset = ClaudePlan.presets.first { $0.sessionLimit == s && $0.weeklyLimit == w }
        plan = ClaudePlan(name: preset?.name ?? "Custom", sessionLimit: max(s, 0.01), weeklyLimit: max(w, 0.01))
        done()
    }
}

// MARK: Codex

private struct CodexUsageView: View {
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        if let s = store.codex {
            if !s.available {
                EmptyStateView(symbol: "chevron.left.forwardslash.chevron.right", title: "No Codex sessions found",
                               message: "Usage and rate limits appear here once you've used the Codex CLI on this Mac (~/.codex/sessions).")
            } else {
                content(s)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ s: CodexUsageSummary) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatTile(title: "Today", value: Fmt.compact(Double(s.todayTokens)), detail: "tokens")
                StatTile(title: "30 days", value: Fmt.compact(Double(s.monthTokens)), detail: "tokens")
                StatTile(title: "Sessions", value: "\(s.sessionsToday)", detail: "\(s.monthSessions) in 30 days")
                StatTile(title: "Model", value: s.model ?? "—")
            }
            HStack(spacing: 8) {
                Card(padding: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: "Rate limits", symbol: "gauge.with.dots.needle.33percent")
                        if let r = s.rate {
                            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                                VStack(alignment: .leading, spacing: 8) {
                                    if let p = r.primary { bar(p, fallbackTitle: "5-hour", now: ctx.date) }
                                    if let w = r.secondary { bar(w, fallbackTitle: "Weekly", now: ctx.date) }
                                }
                            }
                            Spacer(minLength: 0)
                            Text("As of \(Fmt.age(Date(timeIntervalSince1970: r.t))) ago · from Codex logs")
                                .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary)
                        } else {
                            Text("Codex hasn't logged rate-limit data yet. It appears after your next Codex session.")
                                .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: 270, maxHeight: .infinity)
                Card(padding: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Daily tokens · 30 days", symbol: "chart.bar.fill")
                        DataBarChart(values: s.dailyTokens, labels: s.dailyLabels, tint: Palette.teal, highlightIndex: 29)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func bar(_ w: CodexRateWindow, fallbackTitle: String, now: Date) -> some View {
        let title: String = {
            guard let m = w.windowMinutes else { return fallbackTitle }
            if m >= 10_000 { return "Weekly" }
            if m % 60 == 0 { return "\(m / 60)-hour" }
            return "\(m)-minute"
        }()
        let expired = (w.resetsAt ?? .infinity) < now.timeIntervalSince1970
        let frac = expired ? 0 : w.usedPercent / 100
        let tint = frac >= 0.9 ? Palette.red : (frac >= 0.7 ? Palette.orange : Palette.teal)
        let detail: String = {
            guard let at = w.resetsAt else { return "" }
            return expired ? "Reset" : "Resets in " + Fmt.duration(at - now.timeIntervalSince1970)
        }()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.text)
                Text(Fmt.percent(frac)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
                Spacer()
                Text(detail).font(.system(size: 10)).foregroundStyle(Palette.tertiary)
            }
            ProgressBar(value: frac, tint: tint, height: 5)
        }
    }
}

// MARK: OpenRouter

private struct OpenRouterUsageView: View {
    @ObservedObject private var store = AIUsageStore.shared
    @State private var values: [String: String] = [:]
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        if store.openRouterConnected {
            VStack(alignment: .leading, spacing: 8) {
                if let e = store.openRouterError { DataErrorBanner(message: e) { Task { await store.refreshOpenRouter() } } }
                if let i = store.openRouter {
                    HStack(spacing: 8) {
                        StatTile(title: "Today", value: Fmt.currency(i.daily ?? 0))
                        StatTile(title: "This week", value: Fmt.currency(i.weekly ?? 0))
                        StatTile(title: "This month", value: Fmt.currency(i.monthly ?? 0))
                        StatTile(title: "All time", value: Fmt.currency(i.usage), detail: i.label)
                    }
                    Card(padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let credits = i.totalCredits, let used = i.totalUsage {
                                let remaining = max(0, credits - used)
                                HStack {
                                    SectionLabel(text: "Credits", symbol: "creditcard.fill")
                                    Spacer()
                                    Text("\(Fmt.currency(remaining)) left of \(Fmt.currency(credits))")
                                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Palette.text)
                                }
                                ProgressBar(value: credits > 0 ? used / credits : 0, tint: Palette.purple)
                            }
                            if let limit = i.limit {
                                HStack {
                                    SectionLabel(text: "Key limit", symbol: "key.fill")
                                    Spacer()
                                    Text("\(Fmt.currency(i.usage)) of \(Fmt.currency(limit))")
                                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Palette.text)
                                }
                                ProgressBar(value: limit > 0 ? i.usage / limit : 0, tint: Palette.accent)
                            } else if i.totalCredits == nil {
                                Text(i.isFree ? "Free tier key · no spending limit set" : "No spending limit set on this key")
                                    .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                            }
                            Spacer(minLength: 0)
                            Button { NSWorkspace.shared.open(URL(string: "https://openrouter.ai/activity")!) } label: {
                                HStack(spacing: 3) {
                                    Text("Open activity on OpenRouter")
                                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold))
                                }
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                            }.buttonStyle(.plain)
                        }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                Card(padding: 12) {
                    DataConnectorForm(title: "Connect OpenRouter", symbol: "arrow.triangle.branch", tint: Palette.purple,
                                  message: "Paste an API key. Crest reads its usage and your credit balance.",
                                  fields: [DataConnectorField(id: "key", placeholder: "sk-or-v1-…")],
                                  values: $values, linkTitle: "Create a key",
                                  linkURL: URL(string: "https://openrouter.ai/settings/keys"),
                                  connecting: connecting, error: error) {
                        connecting = true
                        error = nil
                        Task {
                            do { try await store.connectOpenRouter(values["key"] ?? ""); values = [:] }
                            catch { self.error = DataError.describe(error) }
                            connecting = false
                        }
                    }
                }
            }
        }
    }
}

// MARK: Other assistants

private struct OtherUsageView: View {
    private struct Service: Identifiable {
        let id: String
        let letter: String
        let tint: Color
        let blurb: String
        let url: String
    }

    private let services = [
        Service(id: "GitHub Copilot", letter: "C", tint: Color(white: 0.45),
                blurb: "Premium requests and limits live in your GitHub account.",
                url: "https://github.com/settings/copilot/features"),
        Service(id: "Cursor", letter: "C", tint: Color(red: 0.25, green: 0.25, blue: 0.30),
                blurb: "Requests and spend are shown on your Cursor dashboard.",
                url: "https://cursor.com/dashboard?tab=usage"),
        Service(id: "Antigravity", letter: "A", tint: Color(red: 0.26, green: 0.52, blue: 0.96),
                blurb: "Quota is tied to your Google account and plan.",
                url: "https://antigravity.google"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("These tools don't keep usage on your Mac. Open their usage pages instead.")
                .font(.system(size: 11)).foregroundStyle(Palette.secondary)
            HStack(alignment: .top, spacing: 8) {
                ForEach(services) { s in
                    Card(padding: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 7) {
                                DataMonogram(letter: s.letter, tint: s.tint, size: 22)
                                Text(s.id).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                            }
                            Text(s.blurb).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            SecondaryButton(title: "Open usage", symbol: "arrow.up.right") {
                                if let u = URL(string: s.url) { NSWorkspace.shared.open(u) }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}
