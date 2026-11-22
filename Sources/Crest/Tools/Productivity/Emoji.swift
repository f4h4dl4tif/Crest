import SwiftUI
import AppKit

// MARK: - Catalog

struct EmojiEntry: Identifiable, Hashable {
    let emoji: String
    let name: String
    let group: EmojiGroup
    let tonable: Bool
    let words: [Substring]
    var id: String { emoji }
}

enum EmojiGroup: Int, CaseIterable, Identifiable {
    case smileys, people, animals, food, travel, activities, objects, symbols, flags
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .smileys: "Smileys"
        case .people: "People"
        case .animals: "Animals"
        case .food: "Food"
        case .travel: "Travel"
        case .activities: "Activities"
        case .objects: "Objects"
        case .symbols: "Symbols"
        case .flags: "Flags"
        }
    }

    var symbol: String {
        switch self {
        case .smileys: "face.smiling"
        case .people: "hand.wave"
        case .animals: "pawprint"
        case .food: "fork.knife"
        case .travel: "car"
        case .activities: "soccerball"
        case .objects: "lightbulb"
        case .symbols: "heart"
        case .flags: "flag"
        }
    }
}

enum EmojiCatalog {
    static let all: [EmojiEntry] = {
        var out: [EmojiEntry] = []
        out.reserveCapacity(1900)
        for line in EmojiRawData.lines.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 3, let g = Int(parts[0]), let group = EmojiGroup(rawValue: g) else { continue }
            let name = String(parts[2])
            let lower = name.lowercased()
            let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            out.append(EmojiEntry(emoji: String(parts[1]), name: name, group: group,
                                  tonable: parts.count > 3 && parts[3] == "1", words: words))
        }
        return out
    }()

    static let byEmoji: [String: EmojiEntry] = Dictionary(all.map { ($0.emoji, $0) }, uniquingKeysWith: { a, _ in a })

    static func entries(in group: EmojiGroup) -> [EmojiEntry] { all.filter { $0.group == group } }

    /// Every query word must prefix a word of the name; whole-name prefix matches rank first.
    static func search(_ query: String) -> [EmojiEntry] {
        let q = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !q.isEmpty else { return [] }
        let joined = q.joined(separator: " ")
        var scored: [(Int, Int, EmojiEntry)] = []
        for (i, e) in all.enumerated() {
            guard q.allSatisfy({ term in e.words.contains { $0.hasPrefix(term) } }) else { continue }
            let name = e.name.lowercased()
            let tier: Int
            if name == joined { tier = 0 }
            else if name.hasPrefix(joined) { tier = 1 }
            else if q.allSatisfy({ term in e.words.contains { $0 == term } }) { tier = 2 }
            else { tier = 3 }
            scored.append((tier * 1000 + min(name.count, 999), i, e))
        }
        var result = scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        // Common nicknames float their best match to the front.
        if let picks = aliases[joined] {
            let front = picks.compactMap { byEmoji[$0] }
            let set = Set(front.map(\.emoji))
            result = front + result.filter { !set.contains($0.emoji) }
        }
        return result
    }

    static let aliases: [String: [String]] = [
        "heart": ["❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍"], "love": ["❤️", "😍", "🥰", "😘"],
        "smile": ["😄", "😊", "🙂", "😁"], "happy": ["😄", "😊", "🥳"], "laugh": ["😂", "🤣", "😆"],
        "lol": ["😂", "🤣"], "sad": ["😢", "😞", "😭"], "cry": ["😭", "😢"], "angry": ["😠", "😡", "🤬"],
        "ok": ["👌", "👍", "🆗"], "yes": ["👍", "✅"], "no": ["👎", "❌", "🙅"], "thanks": ["🙏"],
        "pray": ["🙏"], "clap": ["👏"], "wave": ["👋"], "party": ["🎉", "🥳", "🎊"], "fire": ["🔥"],
        "lit": ["🔥"], "cool": ["😎", "🆒"], "think": ["🤔"], "shrug": ["🤷"], "eyes": ["👀"],
        "check": ["✅", "✔️", "☑️"], "done": ["✅"], "star": ["⭐", "🌟", "✨"], "sparkle": ["✨"],
        "rocket": ["🚀"], "ship": ["🚀", "🚢"], "money": ["💰", "💵", "🤑"], "skull": ["💀"], "dead": ["💀"],
        "100": ["💯"], "poop": ["💩"], "sun": ["☀️", "🌞"], "rain": ["🌧️", "☔"], "coffee": ["☕"],
        "beer": ["🍺", "🍻"], "cake": ["🎂", "🍰"], "dog": ["🐶", "🐕"], "cat": ["🐱", "🐈"],
        "us": ["🇺🇸"], "usa": ["🇺🇸"], "america": ["🇺🇸"], "uk": ["🇬🇧"], "britain": ["🇬🇧"], "eu": ["🇪🇺"],
        "bug": ["🐛", "🐞"], "warning": ["⚠️"], "idea": ["💡"], "muscle": ["💪"], "strong": ["💪"],
        "kiss": ["😘", "💋"], "wink": ["😉"], "sleep": ["😴", "💤"], "sick": ["🤒", "🤢"], "mind blown": ["🤯"],
    ]

    // MARK: Skin tones

    static let tones: [(String, String)] = [
        ("", "Default"), ("\u{1F3FB}", "Light"), ("\u{1F3FC}", "Medium-Light"),
        ("\u{1F3FD}", "Medium"), ("\u{1F3FE}", "Medium-Dark"), ("\u{1F3FF}", "Dark"),
    ]

    /// Inserts a Fitzpatrick modifier after the first scalar (dropping a following VS16).
    static func apply(tone: String, to entry: EmojiEntry) -> String {
        guard entry.tonable, let mod = tone.unicodeScalars.first else { return entry.emoji }
        var scalars = Array(entry.emoji.unicodeScalars)
        guard !scalars.isEmpty else { return entry.emoji }
        if scalars.count > 1, scalars[1].value == 0xFE0F { scalars.remove(at: 1) }
        scalars.insert(mod, at: 1)
        var s = String.UnicodeScalarView()
        s.append(contentsOf: scalars)
        return String(s)
    }
}

// MARK: - Recents

final class EmojiRecents: ObservableObject {
    static let shared = EmojiRecents()
    @Published private(set) var items: [String]
    @Published var tone: String { didSet { UserDefaults.standard.set(tone, forKey: "emoji.tone") } }

    private init() {
        items = Store.load([String].self, from: "emoji-recents") ?? []
        tone = UserDefaults.standard.string(forKey: "emoji.tone") ?? ""
    }

    func use(_ emoji: String) {
        items.removeAll { $0 == emoji }
        items.insert(emoji, at: 0)
        if items.count > 24 { items.removeLast(items.count - 24) }
        Store.save(items, to: "emoji-recents")
    }

    func clear() {
        items = []
        Store.save(items, to: "emoji-recents")
    }
}

// MARK: - View

struct EmojiToolView: View {
    @ObservedObject private var recents = EmojiRecents.shared
    @StateObject private var toast = ToastModel()
    @State private var query = ""
    @State private var group: EmojiGroup = .smileys
    // Held without observing so hovering only redraws the footer, not the grid.
    @State private var hover = EmojiHoverModel()
    @State private var results: [EmojiEntry] = []

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Search emoji", text: $query, symbol: "magnifyingglass") {
                    if let first = results.first { copy(first) }
                }
                .frame(minWidth: 150)
                categoryTabs
                toneMenu
            }
            grid
            footer
        }
        .padding(.bottom, 2)
        .toast(toast)
        .onChange(of: query) { _, q in results = EmojiCatalog.search(q) }
    }

    private var categoryTabs: some View {
        HStack(spacing: 1) {
            ForEach(EmojiGroup.allCases) { g in
                let selected = g == group && !searching
                Button {
                    query = ""
                    withAnimation(.snappy(duration: 0.2)) { group = g }
                } label: {
                    Image(systemName: g.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(selected ? Palette.text : Palette.tertiary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(selected ? Color.white.opacity(0.16) : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(g.title)
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.card))
        .fixedSize()
    }

    private var toneMenu: some View {
        Menu {
            ForEach(EmojiCatalog.tones, id: \.0) { tone in
                Button {
                    recents.tone = tone.0
                } label: {
                    Text("\(sample(tone.0))  \(tone.1)")
                }
            }
        } label: {
            Text(sample(recents.tone)).font(.system(size: 15))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Skin tone")
    }

    private func sample(_ tone: String) -> String { "\u{1F44B}" + tone }

    @ViewBuilder private var grid: some View {
        let entries = searching ? results : EmojiCatalog.entries(in: group)
        if searching && entries.isEmpty {
            EmptyStateView(symbol: "face.dashed", title: "No emoji found", message: "Try another word, like “heart” or “party”.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !searching && !recents.items.isEmpty {
                        SectionLabel(text: "Recently used")
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(recents.items, id: \.self) { e in
                                cell(e, entry: EmojiCatalog.byEmoji[e])
                            }
                        }
                        SectionLabel(text: group.title).padding(.top, 2)
                    }
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(entries) { e in
                            cell(EmojiCatalog.apply(tone: recents.tone, to: e), entry: e)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            .id(searching ? "search" : "group-\(group.rawValue)")
        }
    }

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 32, maximum: 40), spacing: 2)] }

    private func cell(_ emoji: String, entry: EmojiEntry?) -> some View {
        EmojiCell(emoji: emoji) {
            copy(emoji)
        } onHover: { inside in
            if inside { hover.entry = entry } else if hover.entry?.id == entry?.id { hover.entry = nil }
        }
        .help(entry?.name.capitalized ?? emoji)
    }

    private var footer: some View {
        EmojiFooter(hover: hover, recents: recents, searching: searching, resultCount: results.count)
    }

    private func copy(_ entry: EmojiEntry) { copy(EmojiCatalog.apply(tone: recents.tone, to: entry)) }

    private func copy(_ emoji: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(emoji, forType: .string)
        ClipboardStore.markOwnWrite()
        recents.use(emoji)
        toast.show("Copied \(emoji)")
    }
}

final class EmojiHoverModel: ObservableObject {
    @Published var entry: EmojiEntry?
}

private struct EmojiFooter: View {
    @ObservedObject var hover: EmojiHoverModel
    @ObservedObject var recents: EmojiRecents
    let searching: Bool
    let resultCount: Int

    var body: some View {
        HStack(spacing: 6) {
            if let h = hover.entry {
                Text(EmojiCatalog.apply(tone: recents.tone, to: h)).font(.system(size: 13))
                Text(h.name.capitalized).foregroundStyle(Palette.secondary).lineLimit(1)
            } else if searching {
                Text("\(resultCount) results · Return copies the first").foregroundStyle(Palette.tertiary)
            } else {
                Text("Click to copy").foregroundStyle(Palette.tertiary)
            }
            Spacer()
            if !searching && !recents.items.isEmpty {
                Button("Clear recents") { recents.clear() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.tertiary)
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .frame(height: 16)
    }
}

private struct EmojiCell: View {
    let emoji: String
    let action: () -> Void
    let onHover: (Bool) -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(emoji)
                .font(.system(size: 21))
                .frame(width: 34, height: 32)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hover ? Palette.cardHover : Color.clear))
                .scaleEffect(hover ? 1.12 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.1)) { hover = h }
            onHover(h)
        }
    }
}
