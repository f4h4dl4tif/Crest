import Foundation

// MARK: - Pricing

/// Per-million-token API prices used to *estimate* what Claude Code usage would cost.
struct ModelPrice {
    var input: Double
    var output: Double
    var cacheWrite5m: Double
    var cacheWrite1h: Double
    var cacheRead: Double

    init(_ input: Double, _ output: Double, cacheRead: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheWrite5m = input * 1.25
        self.cacheWrite1h = input * 2
        self.cacheRead = cacheRead ?? input * 0.1
    }

    static func forModel(_ raw: String) -> ModelPrice {
        let m = raw.lowercased().replacingOccurrences(of: ".", with: "-")
        func has(_ s: String) -> Bool { m.contains(s) }
        // Most specific first.
        if has("fable-5-2") || has("mythos-5-2") { return ModelPrice(8, 40, cacheRead: 0.20) }
        if has("fable") || has("mythos") { return ModelPrice(10, 50) }
        if has("opus-5-5") { return ModelPrice(4, 20, cacheRead: 0.20) }
        if has("opus-5") || has("opus-4-8") || has("opus-4-7") || has("opus-4-6") || has("opus-4-5") { return ModelPrice(5, 25) }
        if has("opus") { return ModelPrice(15, 75) }                       // Opus 4 / 4.1 / 3
        if has("sonnet-5-5") { return ModelPrice(2, 10, cacheRead: 0.10) }
        if has("sonnet-5") { return ModelPrice(2, 10) }
        if has("sonnet") { return ModelPrice(3, 15) }                      // Sonnet 4.6 / 4.5 / 4 / 3.x
        if has("haiku-5-5") { return ModelPrice(0.10, 0.50) }
        if has("haiku-4-5") { return ModelPrice(1, 5) }
        if has("3-5-haiku") || has("haiku-3-5") { return ModelPrice(0.8, 4) }
        if has("haiku") { return ModelPrice(0.25, 1.25) }
        return ModelPrice(3, 15)
    }

    static func family(_ raw: String) -> String {
        let m = raw.lowercased()
        for f in ["fable", "mythos", "opus", "sonnet", "haiku"] where m.contains(f) { return f.capitalized }
        return "Other"
    }
}

// MARK: - Cached records

struct ClaudeRecord: Codable {
    var t: Double      // unix seconds
    var m: String      // model
    var i: Int         // input
    var o: Int         // output
    var w5: Int        // cache write (5m)
    var w1: Int        // cache write (1h)
    var r: Int         // cache read

    var tokens: Int { i + o + w5 + w1 + r }
    var cost: Double {
        let p = ModelPrice.forModel(m)
        return (Double(i) * p.input + Double(o) * p.output + Double(w5) * p.cacheWrite5m
                + Double(w1) * p.cacheWrite1h + Double(r) * p.cacheRead) / 1_000_000
    }
}

struct CodexRecord: Codable {
    var t: Double
    var i: Int     // input (incl. cached)
    var c: Int     // cached input
    var o: Int     // output (incl. reasoning)
    var tokens: Int { i + o }
}

struct CodexRateWindow: Codable, Equatable {
    var usedPercent: Double
    var windowMinutes: Int?
    var resetsAt: Double?
}

struct CodexRateSnapshot: Codable {
    var t: Double
    var primary: CodexRateWindow?
    var secondary: CodexRateWindow?
}

private struct FileState<R: Codable>: Codable {
    var size: Int64 = 0
    var mtime: Double = 0
    var offset: Int64 = 0
    var records: [String: R] = [:]
    // Codex only
    var lastTotals: [Int]? = nil
    var rate: CodexRateSnapshot? = nil
    var model: String? = nil
}

// MARK: - Summaries handed to the UI

struct ClaudeUsageSummary {
    var available: Bool
    var todayCost = 0.0
    var monthCost = 0.0
    var todayTokens = 0
    var monthTokens = 0
    var todayMessages = 0
    var monthMessages = 0
    var dailyCost: [Double] = []        // 30 entries, oldest first
    var dailyLabels: [String] = []
    var streak = 0
    var sessionStart: Date?
    var sessionEnd: Date?
    var sessionCost = 0.0
    var sessionTokens = 0
    var weekCost = 0.0
    var weekTokens = 0
    var topModel: String?
    var topModelShare = 0.0
}

struct CodexUsageSummary {
    var available: Bool
    var todayTokens = 0
    var monthTokens = 0
    var sessionsToday = 0
    var monthSessions = 0
    var dailyTokens: [Double] = []
    var dailyLabels: [String] = []
    var rate: CodexRateSnapshot?
    var model: String?
}

// MARK: - Scanner

/// Parses Claude Code and Codex JSONL logs off the main thread, incrementally
/// (per-file offsets and mtimes are cached in the Store).
actor AIUsageScanner {
    static let shared = AIUsageScanner()
    private static let usageMarker = Data("\"usage\"".utf8)

    private let fm = FileManager.default
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let keepDays: Double = 35

    private var claude: [String: FileState<ClaudeRecord>] = [:]
    private var codex: [String: FileState<CodexRecord>] = [:]
    private var loadedClaude = false
    private var loadedCodex = false

    // MARK: Claude

    private var claudeRoots: [URL] {
        var roots = [home.appendingPathComponent(".claude/projects")]
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            for p in env.split(separator: ",") {
                roots.append(URL(fileURLWithPath: String(p)).appendingPathComponent("projects"))
            }
        }
        roots.append(home.appendingPathComponent(".config/claude/projects"))
        return roots.filter { fm.fileExists(atPath: $0.path) }
    }

    func scanClaude(now: Date = Date()) -> ClaudeUsageSummary {
        if !loadedClaude {
            claude = Store.load([String: FileState<ClaudeRecord>].self, from: "ai-usage-claude") ?? [:]
            loadedClaude = true
        }
        let roots = claudeRoots
        guard !roots.isEmpty else { return ClaudeUsageSummary(available: false) }
        let cutoff = now.timeIntervalSince1970 - keepDays * 86400
        var seen = Set<String>()
        var changed = false
        for root in roots {
            for url in jsonlFiles(under: root) {
                let path = url.path
                seen.insert(path)
                guard let (size, mtime) = attributes(url) else { continue }
                var state = claude[path] ?? FileState<ClaudeRecord>()
                if state.size == size && state.mtime == mtime { continue }
                changed = true
                if mtime < cutoff && state.offset == 0 {
                    // Old file: remember it so it isn't re-read, but keep no records.
                    state = FileState(size: size, mtime: mtime, offset: size)
                    claude[path] = state
                    continue
                }
                if size < state.offset { state = FileState() } // truncated or rewritten
                var records = state.records
                state.records = [:]
                let consumed = forEachNewLine(url, from: state.offset) { parseClaudeLine($0, into: &records, cutoff: cutoff) }
                state.records = records
                state.offset += consumed
                state.size = size
                state.mtime = mtime
                state.records = state.records.filter { $0.value.t >= cutoff }
                claude[path] = state
            }
        }
        for k in claude.keys where !seen.contains(k) { claude[k] = nil; changed = true }
        if changed { Store.save(claude, to: "ai-usage-claude") }

        // Merge with global de-duplication (message.id + requestId), keeping the largest output.
        var merged: [String: ClaudeRecord] = [:]
        for s in claude.values {
            for (k, r) in s.records {
                if let e = merged[k], e.o >= r.o { continue }
                merged[k] = r
            }
        }
        let summary = summarizeClaude(Array(merged.values), now: now)
        if changed { MemoryRelief.soon() }
        return summary
    }

    private func parseClaudeLine(_ line: Data, into records: inout [String: ClaudeRecord], cutoff: Double) {
        // Cheap pre-filter before JSON parsing.
        guard line.count > 50, line.range(of: Self.usageMarker) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let j = J(obj)
        let msg = j["message"]
        let usage = msg["usage"]
        guard usage.exists, let ts = j["timestamp"].string, let date = DataDates.iso(ts) else { return }
        let t = date.timeIntervalSince1970
        guard t >= cutoff else { return }
        let model = msg["model"].string ?? "unknown"
        if model == "<synthetic>" { return }
        let id = msg["id"].string ?? j["uuid"].string ?? UUID().uuidString
        let key = id + ":" + (j["requestId"].string ?? "")
        let input = usage["input_tokens"].int ?? 0
        let output = usage["output_tokens"].int ?? 0
        let read = usage["cache_read_input_tokens"].int ?? 0
        let creation = usage["cache_creation_input_tokens"].int ?? 0
        let w1 = usage["cache_creation"]["ephemeral_1h_input_tokens"].int ?? 0
        let w5 = usage["cache_creation"].exists ? (usage["cache_creation"]["ephemeral_5m_input_tokens"].int ?? max(0, creation - w1)) : creation
        let rec = ClaudeRecord(t: t, m: model, i: input, o: output, w5: w5, w1: w1, r: read)
        if let e = records[key], e.o >= rec.o { return }
        records[key] = rec
    }

    private func summarizeClaude(_ records: [ClaudeRecord], now: Date) -> ClaudeUsageSummary {
        var s = ClaudeUsageSummary(available: true)
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start30 = cal.date(byAdding: .day, value: -29, to: today)!
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        var daily = Array(repeating: 0.0, count: 30)
        var activeDays = Set<Int>()   // day offsets from today (0 = today)
        var byFamily: [String: Double] = [:]

        for r in records {
            let d = Date(timeIntervalSince1970: r.t)
            let cost = r.cost
            let dayOffset = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: today).day ?? 999
            activeDays.insert(dayOffset)
            if d >= start30 {
                s.monthCost += cost
                s.monthTokens += r.tokens
                s.monthMessages += 1
                byFamily[ModelPrice.family(r.m), default: 0] += cost
                let idx = 29 - dayOffset
                if idx >= 0 && idx < 30 { daily[idx] += cost }
            }
            if d >= today {
                s.todayCost += cost
                s.todayTokens += r.tokens
                s.todayMessages += 1
            }
            if d >= weekAgo {
                s.weekCost += cost
                s.weekTokens += r.tokens
            }
        }
        s.dailyCost = daily
        s.dailyLabels = (0..<30).map { Fmt.day(cal.date(byAdding: .day, value: $0, to: start30)!, format: "d MMM") }

        var streak = 0
        var day = activeDays.contains(0) ? 0 : 1
        while activeDays.contains(day) { streak += 1; day += 1 }
        s.streak = streak

        if let top = byFamily.max(by: { $0.value < $1.value }), s.monthCost > 0 {
            s.topModel = top.key
            s.topModelShare = top.value / s.monthCost
        }

        // 5-hour session blocks: a block starts at the hour of its first message and lasts 5h.
        let recent = records.filter { $0.t >= now.timeIntervalSince1970 - 24 * 3600 }.sorted { $0.t < $1.t }
        var blockStart: Double?
        var blockCost = 0.0
        var blockTokens = 0
        for r in recent {
            if let b = blockStart, r.t < b + 5 * 3600 {
                blockCost += r.cost; blockTokens += r.tokens
            } else {
                blockStart = floor(r.t / 3600) * 3600
                blockCost = r.cost; blockTokens = r.tokens
            }
        }
        if let b = blockStart, now.timeIntervalSince1970 < b + 5 * 3600 {
            s.sessionStart = Date(timeIntervalSince1970: b)
            s.sessionEnd = Date(timeIntervalSince1970: b + 5 * 3600)
            s.sessionCost = blockCost
            s.sessionTokens = blockTokens
        }
        return s
    }

    // MARK: Codex

    private var codexRoot: URL {
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"] {
            return URL(fileURLWithPath: env).appendingPathComponent("sessions")
        }
        return home.appendingPathComponent(".codex/sessions")
    }

    func scanCodex(now: Date = Date()) -> CodexUsageSummary {
        if !loadedCodex {
            codex = Store.load([String: FileState<CodexRecord>].self, from: "ai-usage-codex") ?? [:]
            loadedCodex = true
        }
        let root = codexRoot
        guard fm.fileExists(atPath: root.path) else { return CodexUsageSummary(available: false) }
        let cutoff = now.timeIntervalSince1970 - keepDays * 86400
        var seen = Set<String>()
        var changed = false
        for url in jsonlFiles(under: root) {
            let path = url.path
            seen.insert(path)
            guard let (size, mtime) = attributes(url) else { continue }
            var state = codex[path] ?? FileState<CodexRecord>()
            if state.size == size && state.mtime == mtime { continue }
            changed = true
            if mtime < cutoff && state.offset == 0 {
                codex[path] = FileState(size: size, mtime: mtime, offset: size)
                continue
            }
            if size < state.offset { state = FileState() }
            let consumed = forEachNewLine(url, from: state.offset) { parseCodexLine($0, state: &state) }
            state.offset += consumed
            state.size = size
            state.mtime = mtime
            state.records = state.records.filter { $0.value.t >= cutoff }
            codex[path] = state
        }
        for k in codex.keys where !seen.contains(k) { codex[k] = nil; changed = true }
        if changed { Store.save(codex, to: "ai-usage-codex") }
        return summarizeCodex(now: now)
    }

    private func parseCodexLine(_ line: Data, state: inout FileState<CodexRecord>) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let j = J(obj)
        let p = j["payload"].exists ? j["payload"] : j
        let t = (j["timestamp"].string.flatMap(DataDates.iso) ?? Date()).timeIntervalSince1970

        if let model = p["model"].string, !model.isEmpty { state.model = model }
        guard p["type"].string == "token_count" else { return }

        let rl = p["rate_limits"].exists ? p["rate_limits"] : p["info"]["rate_limits"]
        if rl.exists {
            func window(_ w: J) -> CodexRateWindow? {
                guard let used = w["used_percent"].double else { return nil }
                var resets: Double?
                if let at = w["resets_at"].double { resets = at > 10_000_000_000 ? at / 1000 : at }
                else if let s = w["resets_in_seconds"].double { resets = t + s }
                return CodexRateWindow(usedPercent: used, windowMinutes: w["window_minutes"].int, resetsAt: resets)
            }
            let snap = CodexRateSnapshot(t: t, primary: window(rl["primary"]) ?? state.rate?.primary,
                                         secondary: window(rl["secondary"]) ?? state.rate?.secondary)
            if snap.primary != nil || snap.secondary != nil, (state.rate?.t ?? 0) <= t { state.rate = snap }
        }

        let total = p["info"]["total_token_usage"]
        guard total.exists else { return }
        let now = [total["input_tokens"].int ?? 0, total["cached_input_tokens"].int ?? 0,
                   total["output_tokens"].int ?? 0, total["total_tokens"].int ?? 0]
        let last = state.lastTotals ?? [0, 0, 0, 0]
        // token_count is re-emitted on rate-limit updates; only count real growth.
        guard now[3] > last[3] || (now[3] == 0 && now[0] + now[2] > last[0] + last[2]) else { return }
        let rec = CodexRecord(t: t, i: max(0, now[0] - last[0]), c: max(0, now[1] - last[1]), o: max(0, now[2] - last[2]))
        state.lastTotals = now
        state.records["\(Int(t * 1000))-\(now[3])"] = rec
    }

    private func summarizeCodex(now: Date) -> CodexUsageSummary {
        var s = CodexUsageSummary(available: true)
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let start30 = cal.date(byAdding: .day, value: -29, to: today)!
        var daily = Array(repeating: 0.0, count: 30)
        var latestRate: CodexRateSnapshot?
        for (_, f) in codex {
            if let r = f.rate, r.t > (latestRate?.t ?? 0) { latestRate = r; s.model = f.model ?? s.model }
            var usedToday = false, usedMonth = false
            for r in f.records.values {
                let d = Date(timeIntervalSince1970: r.t)
                guard d >= start30 else { continue }
                usedMonth = true
                s.monthTokens += r.tokens
                let off = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: today).day ?? 99
                if off >= 0 && off < 30 { daily[29 - off] += Double(r.tokens) }
                if d >= today { s.todayTokens += r.tokens; usedToday = true }
            }
            if usedToday { s.sessionsToday += 1 }
            if usedMonth { s.monthSessions += 1 }
        }
        s.rate = latestRate
        s.dailyTokens = daily
        s.dailyLabels = (0..<30).map { Fmt.day(cal.date(byAdding: .day, value: $0, to: start30)!, format: "d MMM") }
        return s
    }

    // MARK: File helpers

    private func jsonlFiles(under root: URL) -> [URL] {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let url as URL in e where url.pathExtension == "jsonl" { out.append(url) }
        return out
    }

    private func attributes(_ url: URL) -> (Int64, Double)? {
        guard let a = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (size, mtime)
    }

    /// Streams the complete lines appended since `offset` to `body`, reading 1 MB at a time so
    /// memory stays flat no matter how large the log is. Returns the bytes consumed (a trailing
    /// partial line is left for the next scan).
    private func forEachNewLine(_ url: URL, from offset: Int64, _ body: (Data) -> Void) -> Int64 {
        guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        do { try h.seek(toOffset: UInt64(offset)) } catch { return 0 }
        let chunkSize = 1 << 20
        var carry = Data()
        var consumed: Int64 = 0
        while true {
            let more: Bool = autoreleasepool {
                guard let chunk = try? h.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
                var buffer: Data
                if carry.isEmpty { buffer = chunk } else { carry.append(chunk); buffer = carry }
                var start = buffer.startIndex
                while let nl = buffer[start...].firstIndex(of: 0x0A) {
                    if nl > start { body(buffer[start..<nl]) }
                    consumed += Int64(nl - start + 1)
                    start = nl + 1
                }
                // Keep only the unfinished tail (copied so the big buffer can be freed).
                carry = start < buffer.endIndex ? Data(buffer[start...]) : Data()
                buffer = Data()
                return chunk.count == chunkSize
            }
            if !more { break }
        }
        return consumed
    }
}
