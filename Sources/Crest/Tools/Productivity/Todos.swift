import SwiftUI

struct TodoItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var done = false
    var starred = false
    var created = Date()
    var completed: Date?
    /// Completed Pomodoro focus sessions spent on this task.
    var pomodoros = 0

    init(id: UUID = UUID(), title: String, done: Bool = false, starred: Bool = false,
         created: Date = Date(), completed: Date? = nil, pomodoros: Int = 0) {
        self.id = id; self.title = title; self.done = done; self.starred = starred
        self.created = created; self.completed = completed; self.pomodoros = pomodoros
    }

    /// Tolerant decoding so lists saved before a field existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        completed = try c.decodeIfPresent(Date.self, forKey: .completed)
        pomodoros = try c.decodeIfPresent(Int.self, forKey: .pomodoros) ?? 0
    }
}

final class TodosStore: ObservableObject {
    static let shared = TodosStore()
    @Published private(set) var items: [TodoItem]

    private init() { items = Store.load([TodoItem].self, from: "todos") ?? [] }

    /// Starred first, then the rest in the order added; completed sink to the bottom.
    var sorted: [TodoItem] {
        let open = items.filter { !$0.done }
        let done = items.filter(\.done).sorted { ($0.completed ?? $0.created) > ($1.completed ?? $1.created) }
        return open.filter(\.starred) + open.filter { !$0.starred } + done
    }

    /// Open tasks only, starred first (for pickers such as Pomodoro's "Working on").
    var open: [TodoItem] {
        let open = items.filter { !$0.done }
        return open.filter(\.starred) + open.filter { !$0.starred }
    }

    func item(_ id: UUID?) -> TodoItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    var remaining: Int { items.filter { !$0.done }.count }
    var completedCount: Int { items.filter(\.done).count }

    /// Adds a task; returns its id (nil when the title was empty).
    @discardableResult
    func add(_ raw: String) -> UUID? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var starred = false
        if title.hasPrefix("!") {
            starred = true
            title = String(title.drop(while: { $0 == "!" })).trimmingCharacters(in: .whitespaces)
        }
        guard !title.isEmpty else { return nil }
        let item = TodoItem(title: title, starred: starred)
        mutate { $0.append(item) }
        return item.id
    }

    /// Ticks a task off (no-op if it's already done).
    func complete(_ id: UUID) {
        guard let item = item(id), !item.done else { return }
        toggle(id)
    }

    /// Records one finished focus session on the task.
    func addPomodoro(_ id: UUID) {
        mutate { items in
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].pomodoros += 1
        }
    }

    func toggle(_ id: UUID) {
        mutate { items in
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].done.toggle()
            items[i].completed = items[i].done ? Date() : nil
        }
    }

    func toggleStar(_ id: UUID) {
        mutate { items in
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].starred.toggle()
        }
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        mutate { items in
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            if t.isEmpty { items.remove(at: i) } else { items[i].title = t }
        }
    }

    func delete(_ id: UUID) { mutate { $0.removeAll { $0.id == id } } }
    func clearCompleted() { mutate { $0.removeAll(where: \.done) } }

    private func mutate(_ change: (inout [TodoItem]) -> Void) {
        withAnimation(.snappy(duration: 0.25)) { change(&items) }
        Store.save(items, to: "todos")
    }
}

struct TodosToolView: View {
    @ObservedObject private var store = TodosStore.shared
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Add a to-do (start with ! to star it)", text: $draft, symbol: "plus") {
                    store.add(draft)
                    draft = ""
                }
                PrimaryButton(title: "Add", disabled: draft.trimmingCharacters(in: .whitespaces).isEmpty) {
                    store.add(draft)
                    draft = ""
                }
            }

            if store.items.isEmpty {
                EmptyStateView(symbol: "checklist", title: "Nothing to do",
                               message: "Add a task above. Your list stays on your Mac.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.sorted) { item in
                            TodoRow(item: item, store: store)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
            }

            footer
        }
        .padding(.bottom, 4)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 9))
            Text(store.items.isEmpty ? "Stays on your Mac"
                 : "\(store.remaining) left · Stays on your Mac")
            Spacer()
            if store.completedCount > 0 {
                Button {
                    store.clearCompleted()
                } label: {
                    Text("Clear completed (\(store.completedCount))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .hoverHighlight(radius: 10)
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Palette.tertiary)
    }
}

private struct TodoRow: View {
    let item: TodoItem
    @ObservedObject var store: TodosStore
    @State private var hover = false
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 9) {
            CheckCircle(checked: item.done, tint: Palette.accent) { store.toggle(item.id) }
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.text)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onChange(of: focused) { _, f in if !f { commit() } }
            } else {
                Text(item.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(item.done ? Palette.tertiary : Palette.text)
                    .strikethrough(item.done, color: Palette.tertiary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        text = item.title
                        editing = true
                        DispatchQueue.main.async { focused = true }
                    }
            }
            if item.pomodoros > 0 && !editing {
                Text("🍅 \(item.pomodoros)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(item.done ? Palette.tertiary : Palette.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Palette.red.opacity(item.done ? 0.08 : 0.16)))
                    .help(item.pomodoros == 1 ? "1 focus session" : "\(item.pomodoros) focus sessions")
            }
            if hover && !editing {
                Button { store.delete(item.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Delete")
                .transition(.opacity)
            }
            Button { store.toggleStar(item.id) } label: {
                Image(systemName: item.starred ? "star.fill" : "star")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.starred ? Palette.yellow : (hover ? Palette.secondary : Palette.tertiary.opacity(0.6)))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.starred ? "Unstar" : "Star")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous)
            .fill(hover ? Palette.cardHover : Palette.card.opacity(0.6)))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .contextMenu {
            if !item.done {
                Button("Focus on This") { PomodoroTaskLink.shared.focus(on: item.id) }
                Divider()
            }
            Button(item.done ? "Mark as Not Done" : "Mark as Done") { store.toggle(item.id) }
            Button(item.starred ? "Unstar" : "Star") { store.toggleStar(item.id) }
            Button("Rename") { text = item.title; editing = true; DispatchQueue.main.async { focused = true } }
            Divider()
            Button("Delete", role: .destructive) { store.delete(item.id) }
        }
    }

    private func commit() {
        guard editing else { return }
        editing = false
        store.rename(item.id, to: text)
    }
}
