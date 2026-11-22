import SwiftUI
import AppKit

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var created = Date()
    var modified = Date()

    private var lines: [Substring] {
        text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    var title: String {
        lines.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "New Note"
    }
    var preview: String {
        lines.dropFirst().first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "No additional text"
    }
    var wordCount: Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }
}

final class NotesStore: ObservableObject {
    static let shared = NotesStore()
    @Published private(set) var notes: [Note]
    @Published var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: "notes.selected") }
    }
    private let saver = Debouncer(delay: 0.6)

    private init() {
        notes = (Store.load([Note].self, from: "notes") ?? []).sorted { $0.modified > $1.modified }
        if let s = UserDefaults.standard.string(forKey: "notes.selected"), let id = UUID(uuidString: s),
           notes.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = notes.first?.id
        }
    }

    var selected: Note? { notes.first { $0.id == selectedID } }

    @discardableResult
    func create() -> Note {
        // Reuse an existing empty note instead of piling them up.
        if let empty = notes.first(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            selectedID = empty.id
            return empty
        }
        let n = Note()
        withAnimation(.snappy(duration: 0.2)) { notes.insert(n, at: 0) }
        selectedID = n.id
        save()
        return n
    }

    func update(_ id: UUID, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        notes[i].text = text
        notes[i].modified = Date()
        if i != 0 {
            let n = notes.remove(at: i)
            notes.insert(n, at: 0)
        }
        save()
    }

    func delete(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.snappy(duration: 0.2)) { _ = notes.remove(at: i) }
        if selectedID == id { selectedID = notes.indices.contains(i) ? notes[i].id : notes.last?.id }
        save()
    }

    /// Debounced autosave.
    func save() {
        saver.run { [weak self] in
            guard let self else { return }
            Store.save(self.notes, to: "notes")
        }
    }
}

struct NotesToolView: View {
    @ObservedObject private var store = NotesStore.shared
    @State private var query = ""
    @FocusState private var editorFocused: Bool

    private var filtered: [Note] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.notes }
        return store.notes.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        HStack(spacing: 10) {
            sidebar.frame(width: 178)
            editor
        }
        .padding(.bottom, 4)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                PanelTextField(placeholder: "Search", text: $query, symbol: "magnifyingglass")
                IconButton(symbol: "square.and.pencil", size: 26, help: "New note") {
                    query = ""
                    store.create()
                    DispatchQueue.main.async { editorFocused = true }
                }
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filtered) { note in
                        NoteRow(note: note, selected: note.id == store.selectedID)
                            .onTapGesture { store.selectedID = note.id }
                            .contextMenu {
                                Button("Delete Note", role: .destructive) { store.delete(note.id) }
                            }
                    }
                    if filtered.isEmpty {
                        Text(store.notes.isEmpty ? "No notes yet" : "No matches")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
                            .padding(.top, 20)
                    }
                }
            }
        }
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        if let note = store.selected {
            VStack(alignment: .leading, spacing: 0) {
                TextEditor(text: Binding(
                    get: { store.selected?.text ?? "" },
                    set: { store.update(note.id, text: $0) }))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.text)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .focused($editorFocused)
                    .padding(.horizontal, 6).padding(.top, 8)
                    .overlay(alignment: .topLeading) {
                        if note.text.isEmpty {
                            Text("Start typing…").font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                                .padding(.leading, 11).padding(.top, 8).allowsHitTesting(false)
                        }
                    }
                footer(note)
            }
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
            .id(note.id)
        } else {
            Card {
                EmptyStateView(symbol: "note.text", title: "No note selected",
                               message: "Jot something down. Notes save automatically and stay on your Mac.",
                               actionTitle: "New Note") {
                    store.create()
                    DispatchQueue.main.async { editorFocused = true }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func footer(_ note: Note) -> some View {
        TimelineView(.periodic(from: .now, by: 20)) { ctx in
            HStack(spacing: 6) {
                Text("\(note.wordCount) \(note.wordCount == 1 ? "word" : "words")")
                Text("·")
                Text("Edited \(ProdRelative.edited(note.modified, now: ctx.date))")
                Spacer()
                IconButton(symbol: "doc.on.doc", size: 22, help: "Copy note") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.text, forType: .string)
                    ClipboardStore.markOwnWrite()
                }
                ConfirmButton(symbol: "trash", title: "", size: 22) { store.delete(note.id) }
                    .help("Delete note")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Palette.tertiary)
            .padding(.horizontal, 10).padding(.vertical, 4)
        }
    }
}

private struct NoteRow: View {
    let note: Note
    let selected: Bool
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(note.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
            HStack(spacing: 5) {
                Text(Fmt.age(note.modified)).foregroundStyle(Palette.secondary)
                Text(note.preview).foregroundStyle(Palette.tertiary).lineLimit(1)
            }
            .font(.system(size: 10.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous)
                .fill(selected ? Palette.accent.opacity(0.35) : (hover ? Palette.cardHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
