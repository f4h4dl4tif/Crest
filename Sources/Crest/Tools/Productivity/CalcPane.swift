import SwiftUI
import AppKit

// MARK: - Shared engine

extension CalcEngine {
    /// The app's calculator: live exchange rates from the Units tool, plus every unit the
    /// Units converter knows (its ids, symbols and names become extra aliases).
    static let shared: CalcEngine = {
        let engine = CalcEngine(rate: { CurrencyRates.shared.rate($0) })
        engine.mergeUnitCategories()
        return engine
    }()

    func mergeUnitCategories() {
        for category in UnitCategory.allCases {
            let dim: CalcUnit.Dim
            switch category {
            case .money: continue
            case .length: dim = .length
            case .mass: dim = .mass
            case .temp: dim = .temperature
            case .data: dim = .data
            case .volume: dim = .volume
            case .speed: dim = .speed
            }
            for choice in category.units {
                let kind: CalcUnit.Kind
                switch choice.kind {
                case .dimension(let d): kind = .dimension(d)
                case .factor(let f): kind = .linear(f)
                case .currency: continue
                }
                let unit = CalcUnit(symbol: choice.symbol, dim: dim, kind: kind)
                // "Fluid ounces (US)" → "fluid ounces"
                let label = choice.label.replacingOccurrences(of: #"\s*\(.*\)"#, with: "", options: .regularExpression)
                registerIfMissing(unit, [choice.id, choice.symbol, label])
            }
        }
    }
}

// MARK: - History

final class CalcHistory: ObservableObject {
    static let shared = CalcHistory()

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var expression: String
        var result: String
        var copyText: String
        var date = Date()
    }

    @Published private(set) var items: [Entry]
    static let limit = 30

    private init() { items = Store.load([Entry].self, from: "calc-history") ?? [] }

    func add(expression: String, result: CalcResult) {
        let expr = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return }
        if items.first?.expression == expr && items.first?.result == result.display { return }
        items.removeAll { $0.expression == expr }
        items.insert(Entry(expression: expr, result: result.display, copyText: result.copyText), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ id: UUID) { items.removeAll { $0.id == id }; save() }
    func clear() { items = []; save() }

    private func save() { Store.save(items, to: "calc-history") }
}

// MARK: - View

/// Units → Calc: one expression field that evaluates as you type.
struct CalcPane: View {
    @ObservedObject private var rates = CurrencyRates.shared
    @ObservedObject private var history = CalcHistory.shared
    @AppStorage("units.calc.expression") private var expression = ""
    @State private var lastGood: CalcResult?
    @State private var copiedPulse = false
    @StateObject private var toast = ToastModel()
    @FocusState private var focused: Bool

    private static let examples = ["12% of 340", "3h 20m in minutes", "5 km in mi", "100 usd in eur", "72 f to c", "sqrt(2) * 10"]

    var body: some View {
        let outcome = CalcEngine.shared.evaluate(expression)
        HStack(alignment: .top, spacing: Metrics.gap) {
            VStack(alignment: .leading, spacing: 10) {
                inputField
                resultArea(outcome)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            historyCard.frame(width: 196)
        }
        .toast(toast)
        .onAppear {
            DispatchQueue.main.async { focused = true }
            rates.refreshIfStale()
        }
        .onChange(of: outcome) { _, new in
            if let r = new.result { lastGood = r } else if new == .empty { lastGood = nil }
        }
    }

    // MARK: Input

    private var inputField: some View {
        HStack(spacing: 8) {
            Image(systemName: "equal.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(focused ? Palette.accent : Palette.tertiary)
            TextField("", text: $expression,
                      prompt: Text("12% of 340 · 3h 20m in min · 5 km in mi").foregroundStyle(Palette.tertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(Palette.text)
                .focused($focused)
                .onSubmit { commit() }
            if !expression.isEmpty {
                Button { expression = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .fill(focused ? Palette.cardHover : Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .strokeBorder(focused ? Palette.accent.opacity(0.5) : Color.clear, lineWidth: 1))
    }

    // MARK: Result

    @ViewBuilder private func resultArea(_ outcome: CalcOutcome) -> some View {
        switch outcome {
        case .value(let r):
            resultView(r, dimmed: false)
        case .incomplete:
            if let r = lastGood { resultView(r, dimmed: true) } else { Color.clear }
        case .invalid(let hint):
            VStack(alignment: .leading, spacing: 8) {
                if let r = lastGood { resultView(r, dimmed: true) }
                Label(hint, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.tertiary)
                    .padding(.leading, 4)
            }
        case .empty:
            if expression.trimmingCharacters(in: .whitespaces).isEmpty { examples } else { Color.clear }
        }
    }

    private func resultView(_ r: CalcResult, dimmed: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(r.display)
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(dimmed ? Palette.tertiary : Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .textSelection(.enabled)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.18), value: r.display)
            Spacer(minLength: 4)
            if !dimmed {
                Button { copy(r) } label: {
                    Image(systemName: copiedPulse ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copiedPulse ? Palette.green : Palette.text)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Palette.cardHover))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Copy result")
            }
        }
        .padding(.horizontal, 6)
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Try").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.tertiary)
            FlowRows(items: Self.examples) { ex in
                Button { expression = ex; focused = true } label: {
                    Text(ex)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 4.5)
                        .background(Capsule().fill(Palette.card))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: History

    private var historyCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionLabel(text: "History", symbol: "clock.arrow.circlepath")
                    Spacer()
                    if !history.items.isEmpty {
                        Button("Clear") { withAnimation(.snappy(duration: 0.2)) { history.clear() } }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.tertiary)
                    }
                }
                if history.items.isEmpty {
                    Text("Press Return or copy a result to keep it here.")
                        .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 1) {
                            ForEach(history.items) { e in historyRow(e) }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private func historyRow(_ e: CalcHistory.Entry) -> some View {
        Button {
            expression = e.expression
            focused = true
        } label: {
            VStack(alignment: .trailing, spacing: 1) {
                Text(e.expression)
                    .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                Text(e.result)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: 7)
        .help("Use this calculation")
        .contextMenu {
            Button("Copy Result") { writePasteboard(e.copyText); toast.show("Copied \(e.result)") }
            Button("Copy Calculation") { writePasteboard("\(e.expression) = \(e.result)"); toast.show("Copied") }
            Divider()
            Button("Remove", role: .destructive) { withAnimation(.snappy(duration: 0.2)) { history.remove(e.id) } }
        }
    }

    // MARK: Actions

    private func commit() {
        guard let r = CalcEngine.shared.evaluate(expression).result else { return }
        withAnimation(.snappy(duration: 0.2)) { history.add(expression: expression, result: r) }
    }

    private func copy(_ r: CalcResult) {
        writePasteboard(r.copyText)
        withAnimation(.snappy(duration: 0.2)) { history.add(expression: expression, result: r) }
        toast.show("Copied \(r.copyText)")
        withAnimation(.easeOut(duration: 0.15)) { copiedPulse = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeOut(duration: 0.2)) { copiedPulse = false }
        }
    }

    private func writePasteboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        ClipboardStore.markOwnWrite()
    }
}

/// Lays chips out left-to-right, wrapping onto new rows.
private struct FlowRows<Item: Hashable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        CalcFlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

private struct CalcFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxX, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
