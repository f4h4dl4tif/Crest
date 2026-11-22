import SwiftUI

/// Links the Pomodoro timer to a To-Do: which task is being worked on, how many focus
/// sessions each task has had, and what happens when a session ends.
final class PomodoroTaskLink: ObservableObject {
    static let shared = PomodoroTaskLink()

    private struct State: Codable {
        var taskID: UUID?
        var autoComplete: Bool?
    }

    @Published private(set) var taskID: UUID?
    /// Tick the linked to-do off automatically when a focus session completes.
    @Published var autoComplete = false {
        didSet { if autoComplete != oldValue { save() } }
    }

    private init() {
        let s = Store.load(State.self, from: "pomodoro-task")
        taskID = s?.taskID
        autoComplete = s?.autoComplete ?? false
    }

    /// The linked task, if it still exists and is still open.
    var task: TodoItem? {
        guard let t = TodosStore.shared.item(taskID), !t.done else { return nil }
        return t
    }

    func link(_ id: UUID?) {
        guard id != taskID else { return }
        taskID = id
        save()
    }

    /// "Focus on this" from To-Dos: link the task, start a focus session, jump to Timers.
    func focus(on id: UUID) {
        link(id)
        let timer = TimerService.shared
        if !(timer.phase == .focus && timer.pomoRunning) {
            if timer.phase != .focus { timer.selectPhase(.focus) }
            timer.startPomodoro()
        }
        UserDefaults.standard.set("pomodoro", forKey: "crest.timers.tab")
        PanelCommands.shared.open(.timers)
    }

    /// Called by TimerService when a focus session runs to completion. Credits the task,
    /// shows the banner (with "Mark done" or the auto-complete result) and returns its title.
    @discardableResult
    func focusCompleted() -> String? {
        guard let task else { return nil }
        let todos = TodosStore.shared
        todos.addPomodoro(task.id)
        let count = task.pomodoros + 1
        let tally = count == 1 ? "1st focus session" : "\(count) focus sessions"
        let id = task.id

        if autoComplete {
            todos.complete(id)
            link(nil)
            LiveActivityCenter.shared.show(banner: .init(
                icon: .symbol("checkmark.circle.fill", Palette.green),
                title: "Focus done · \(task.title)",
                subtitle: "Marked as done · 🍅 \(tally)",
                tint: Palette.green))
        } else {
            LiveActivityCenter.shared.show(banner: .init(
                icon: .symbol("brain.head.profile", Palette.red),
                title: "Focus done · \(task.title)",
                subtitle: "🍅 \(tally) · time for a break",
                tint: Palette.red,
                actionTitle: "Mark done",
                action: { [weak self] in
                    TodosStore.shared.complete(id)
                    if self?.taskID == id { self?.link(nil) }
                },
                duration: 10))
        }
        return task.title
    }

    private func save() {
        Store.save(State(taskID: taskID, autoComplete: autoComplete), to: "pomodoro-task")
    }
}

// MARK: - Picker

/// "Working on" menu for the Pomodoro pane: open to-dos (starred first), "New task…"
/// (inline field) and "No task".
struct PomodoroTaskPicker: View {
    @ObservedObject private var link = PomodoroTaskLink.shared
    @ObservedObject private var todos = TodosStore.shared
    @State private var adding = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if adding { newTaskField } else { menu }
    }

    private var menu: some View {
        let current = link.task
        return Menu {
            if todos.open.isEmpty {
                Text("No open to-dos")
            } else {
                Section("To-Dos") {
                    ForEach(todos.open.prefix(25)) { item in
                        Button {
                            link.link(item.id)
                        } label: {
                            let title = item.starred ? "★ \(item.title)" : item.title
                            if item.id == current?.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
            }
            Divider()
            Button("New Task…") {
                draft = ""
                withAnimation(.snappy(duration: 0.2)) { adding = true }
                DispatchQueue.main.async { focused = true }
            }
            Button("No Task") { link.link(nil) }.disabled(current == nil)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current == nil ? "scope" : "target")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(current == nil ? Palette.tertiary : Palette.red)
                Text(current == nil ? "Working on…" : "Working on")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                if let current {
                    Text(current.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1).truncationMode(.tail)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Palette.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Palette.card))
        .help("Link a to-do to this Pomodoro")
    }

    private var newTaskField: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.red)
            TextField("", text: $draft, prompt: Text("New task…").foregroundStyle(Palette.tertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.text)
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { cancel() }
            Button(action: commit) {
                Image(systemName: "return").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.secondary)
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            .help("Add and link")
            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Palette.tertiary)
            }
            .buttonStyle(.plain)
            .help("Cancel")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Palette.cardHover))
    }

    private func commit() {
        if let id = todos.add(draft) { link.link(id) }
        cancel()
    }

    private func cancel() {
        draft = ""
        withAnimation(.snappy(duration: 0.2)) { adding = false }
    }
}
