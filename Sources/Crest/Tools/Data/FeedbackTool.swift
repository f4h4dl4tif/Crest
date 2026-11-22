import SwiftUI
import AppKit

/// Where feedback drafts are addressed. Change this to your own address.
let feedbackEmail = "feedback@example.com"

enum FeedbackKind: String, CaseIterable {
    case bug, feature
    var title: String { self == .bug ? "Bug" : "Feature" }
    var placeholder: String {
        self == .bug ? "What went wrong? What did you expect to happen?" : "What would you like Crest to do?"
    }
}

struct FeedbackToolView: View {
    @AppStorage("feedback.draft") private var message = ""
    @AppStorage("feedback.email") private var email = ""
    @State private var kind: FeedbackKind = .feature
    @State private var sent = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DataToolHeader {
                PillTabs(selection: $kind, options: FeedbackKind.allCases.map { ($0, $0.title) }, compact: true)
            } trailing: {
                Text("Opens a draft in your mail app").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }

            ZStack(alignment: .topLeading) {
                if message.isEmpty {
                    Text(kind.placeholder)
                        .font(.system(size: 12.5)).foregroundStyle(Palette.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6).padding(.vertical, 6)
            }
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))

            HStack(spacing: 8) {
                PanelTextField(placeholder: "Your email (optional, for a reply)", text: $email, symbol: "envelope")
                    .frame(maxWidth: 280)
                Spacer()
                if sent {
                    Label("Draft opened", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.green)
                        .transition(.opacity)
                } else if failed {
                    Label("No mail app found", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.orange)
                }
                PrimaryButton(title: "Send", symbol: "paperplane.fill", disabled: trimmed.isEmpty, action: send)
            }
        }
        .padding(.bottom, 4)
    }

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        guard !trimmed.isEmpty else { return }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let chip: String = {
            var size = 0
            sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
            guard size > 0 else { return "" }
            var buf = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
            return String(cString: buf)
        }()

        let firstLine = trimmed.components(separatedBy: .newlines).first ?? ""
        let summary = firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : firstLine
        let subject = "[Crest \(kind.title)] \(summary)"
        var body = trimmed + "\n\n---\n"
        body += "Crest \(version) (\(build))\nmacOS \(macOS)\n"
        if !chip.isEmpty { body += "\(chip)\n" }
        let reply = email.trimmingCharacters(in: .whitespaces)
        if !reply.isEmpty { body += "Reply to: \(reply)\n" }

        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = feedbackEmail
        comps.percentEncodedQuery = "subject=\(DataHTTP.enc(subject))&body=\(DataHTTP.enc(body))"
        guard let url = comps.url, NSWorkspace.shared.open(url) else {
            withAnimation { failed = true; sent = false }
            return
        }
        withAnimation { sent = true; failed = false }
        message = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { withAnimation { sent = false } }
    }
}
