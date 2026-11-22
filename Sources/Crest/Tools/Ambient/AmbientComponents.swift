import SwiftUI

/// A compact settings row: icon, title, optional detail, and a mini switch.
struct AmbientToggleRow<Accessory: View>: View {
    let symbol: String
    var tint: Color = Palette.accent
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(0.16)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            accessory
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Palette.accent)
                .labelsHidden()
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

extension AmbientToggleRow where Accessory == EmptyView {
    init(symbol: String, tint: Color = Palette.accent, title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.init(symbol: symbol, tint: tint, title: title, detail: detail, isOn: isOn) { EmptyView() }
    }
}

/// Small capsule status tag ("Granted", "Best-effort").
struct StatusTag: View {
    let text: String
    var tint: Color = Palette.secondary
    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.15)))
    }
}

/// A labelled mini battery bar ("L", 80%).
struct MiniBattery: View {
    let label: String?
    let level: Int
    var body: some View {
        HStack(spacing: 4) {
            if let label {
                Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Palette.tertiary)
            }
            ProgressBar(value: Double(level) / 100, tint: MiniBattery.tint(level), height: 4)
                .frame(width: 34)
            Text("\(level)%").font(.system(size: 10.5, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.secondary)
                .frame(minWidth: 28, alignment: .trailing)
        }
    }

    static func tint(_ level: Int) -> Color {
        level <= 10 ? Palette.red : (level <= 20 ? Palette.orange : Palette.green)
    }
}
