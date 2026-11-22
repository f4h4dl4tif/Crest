import SwiftUI
import AppKit
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Model

struct AskMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var isError = false
    var streaming = false
}

enum AskAvailability: Equatable {
    case checking
    case available
    case deviceNotEligible
    case intelligenceOff
    case modelDownloading
    case unsupportedOS
    case unavailable(String)
}

// MARK: - Store

@MainActor
final class AskStore: ObservableObject {
    static let shared = AskStore()

    @Published private(set) var messages: [AskMessage] = []
    @Published private(set) var generating = false
    @Published private(set) var availability: AskAvailability = .checking

    private var session: AnyObject?          // LanguageModelSession on macOS 26+
    private var task: Task<Void, Never>?

    private static let instructions = """
    You are Crest, a helpful assistant that lives in the Mac's notch. Be concise and friendly. \
    Prefer short paragraphs and brief lists. Use plain text with light Markdown (bold, italics, lists) only when it helps.
    """

    func checkAvailability() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: availability = .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: availability = .deviceNotEligible
                case .appleIntelligenceNotEnabled: availability = .intelligenceOff
                case .modelNotReady: availability = .modelDownloading
                @unknown default: availability = .unavailable("Apple Intelligence isn't available right now.")
                }
            @unknown default:
                availability = .unavailable("Apple Intelligence isn't available right now.")
            }
            return
        }
        #endif
        availability = .unsupportedOS
    }

    func send(_ raw: String) {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !generating, availability == .available else { return }
        messages.append(AskMessage(role: .user, text: prompt))
        messages.append(AskMessage(role: .assistant, text: "", streaming: true))
        let replyID = messages[messages.count - 1].id
        generating = true

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let s = (session as? LanguageModelSession) ?? LanguageModelSession(instructions: Self.instructions)
            session = s
            task = Task { [weak self] in
                do {
                    for try await snapshot in s.streamResponse(to: prompt) {
                        if Task.isCancelled { break }
                        self?.update(replyID) { $0.text = snapshot.content }
                    }
                    self?.finish(replyID, cancelled: Task.isCancelled)
                } catch is CancellationError {
                    self?.finish(replyID, cancelled: true)
                } catch {
                    self?.fail(replyID, error)
                }
            }
            return
        }
        #endif
        fail(replyID, DataError("Ask Crest needs macOS 26 with Apple Intelligence."))
    }

    func stop() {
        task?.cancel()
        task = nil
        if let last = messages.last, last.streaming { finish(last.id, cancelled: true) }
        resetSessionKeepingTranscript()
    }

    func newChat() {
        task?.cancel()
        task = nil
        messages = []
        generating = false
        session = nil
    }

    // MARK: Helpers

    private func update(_ id: UUID, _ change: (inout AskMessage) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i])
    }

    private func finish(_ id: UUID, cancelled: Bool) {
        update(id) { m in
            m.streaming = false
            if m.text.isEmpty { m.text = cancelled ? "Stopped." : "No response."; m.isError = true }
        }
        generating = false
        task = nil
    }

    private func fail(_ id: UUID, _ error: Error) {
        var message = error.localizedDescription
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), let g = error as? LanguageModelSession.GenerationError {
            switch g {
            case .exceededContextWindowSize:
                message = "This conversation got too long for the on-device model. Start a new chat to continue."
                session = nil
            case .guardrailViolation:
                message = "Apple Intelligence can't help with that request."
            case .unsupportedLanguageOrLocale:
                message = "That language isn't supported by the on-device model yet."
            case .assetsUnavailable:
                message = "The model is still downloading. Try again in a little while."
            case .rateLimited:
                message = "The model is busy. Try again in a moment."
            default:
                break
            }
        }
        #endif
        update(id) { m in
            m.streaming = false
            if m.text.isEmpty { m.text = message } else { m.text += "\n\n⚠︎ " + message }
            m.isError = true
        }
        generating = false
        task = nil
    }

    /// After cancelling a stream, continue in a fresh session that keeps the conversation so far.
    private func resetSessionKeepingTranscript() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), let s = session as? LanguageModelSession {
            session = LanguageModelSession(transcript: s.transcript)
        }
        #endif
    }
}

// MARK: - View

struct AskToolView: View {
    @ObservedObject private var store = AskStore.shared
    @State private var input = ""
    @FocusState private var focused: Bool

    private let suggestions = ["Explain something simply", "Draft a short reply", "Help me plan my day"]

    var body: some View {
        Group {
            switch store.availability {
            case .checking:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .available:
                chat
            default:
                unavailable
            }
        }
        .onAppear { store.checkAvailability() }
    }

    // MARK: Chat

    private var chat: some View {
        VStack(spacing: 8) {
            if store.messages.isEmpty {
                welcome
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(store.messages) { m in AskBubble(message: m).id(m.id) }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.top, 2)
                    }
                    .onChange(of: store.messages) { _, _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            inputBar
        }
        .padding(.bottom, 4)
    }

    private var welcome: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(LinearGradient(colors: [Palette.purple, Palette.pink, Palette.orange], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("Private, on-device chat").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
            Text("Nothing you type leaves your Mac · Powered by Apple Intelligence")
                .font(.system(size: 11)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            HStack(spacing: 6) {
                ForEach(suggestions, id: \.self) { s in
                    SecondaryButton(title: s) { input = s; focused = true }
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inputBar: some View {
        HStack(spacing: 6) {
            IconButton(symbol: "square.and.pencil", size: 26, help: "New chat") {
                store.newChat(); input = ""
            }
            .disabled(store.messages.isEmpty)
            .opacity(store.messages.isEmpty ? 0.4 : 1)

            HStack(spacing: 6) {
                TextField("", text: $input, prompt: Text("Ask anything…").foregroundStyle(Palette.tertiary), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1...3)
                    .focused($focused)
                    .onSubmit(submit)
                if store.generating {
                    Button(action: store.stop) {
                        Image(systemName: "stop.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.text)
                    }
                    .buttonStyle(.plain).help("Stop generating")
                } else {
                    Button(action: submit) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
                            .foregroundStyle(canSend ? Palette.accent : Palette.tertiary)
                    }
                    .buttonStyle(.plain).disabled(!canSend).help("Send")
                }
            }
            .padding(.leading, 11).padding(.trailing, 5).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Palette.card))
        }
    }

    private var canSend: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.generating }

    private func submit() {
        guard canSend else { return }
        store.send(input)
        input = ""
    }

    // MARK: Unavailable

    @ViewBuilder private var unavailable: some View {
        switch store.availability {
        case .deviceNotEligible:
            EmptyStateView(symbol: "desktopcomputer.trianglebadge.exclamationmark", title: "This Mac can't run Apple Intelligence",
                           message: "Ask Crest uses the on-device model, which needs a Mac with Apple silicon that supports Apple Intelligence.")
        case .intelligenceOff:
            EmptyStateView(symbol: "sparkles", title: "Turn on Apple Intelligence",
                           message: "Ask Crest runs privately on your Mac using Apple Intelligence. Turn it on in System Settings.",
                           actionTitle: "Open Settings") {
                if let u = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { NSWorkspace.shared.open(u) }
            }
        case .modelDownloading:
            EmptyStateView(symbol: "arrow.down.circle", title: "Getting the model ready",
                           message: "Apple Intelligence is still downloading its model. This can take a while on first setup.",
                           actionTitle: "Check again") { store.checkAvailability() }
        case .unsupportedOS:
            EmptyStateView(symbol: "sparkles", title: "Requires macOS 26",
                           message: "Ask Crest uses Apple's on-device model, available on macOS Tahoe 26 or later with Apple Intelligence.")
        case .unavailable(let m):
            EmptyStateView(symbol: "exclamationmark.triangle", title: "Unavailable", message: m,
                           actionTitle: "Check again") { store.checkAvailability() }
        default:
            EmptyView()
        }
    }
}

private struct AskBubble: View {
    let message: AskMessage
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.role == .user { Spacer(minLength: 60) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 3) {
                Group {
                    if message.role == .assistant && message.text.isEmpty && message.streaming {
                        AskTypingDots()
                    } else {
                        Text(rendered)
                            .font(.system(size: 12.5))
                            .foregroundStyle(message.isError ? Palette.secondary : Palette.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(message.role == .user ? Palette.accent.opacity(0.85) : Palette.card)
                )
                if message.role == .assistant && !message.streaming && !message.isError && !message.text.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(copied ? Palette.green : Palette.tertiary)
                    }
                    .buttonStyle(.plain)
                    .opacity(hover || copied ? 1 : 0.55)
                    .padding(.leading, 4)
                }
            }
            if message.role == .assistant { Spacer(minLength: 60) }
        }
        .onHover { hover = $0 }
    }

    private var rendered: AttributedString {
        (try? AttributedString(markdown: message.text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(message.text)
    }
}

private struct AskTypingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Palette.secondary)
                        .frame(width: 5, height: 5)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 5 - Double(i) * 0.8)))
                }
            }
            .frame(height: 14)
        }
    }
}
