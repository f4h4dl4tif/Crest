import SwiftUI
import AppKit

/// Stats → Network: latency, speed test and connection (VPN, Wi-Fi, IPs).
struct NetworkPane: View {
    @ObservedObject private var net = NetworkTools.shared

    var body: some View {
        HStack(spacing: Metrics.gap) {
            LatencyCard()
            SpeedCard()
            ConnectionCard()
        }
        .onAppear { net.startWatchingPing() }
        .onDisappear { net.stopWatchingPing() }
    }

    static func latencyTint(_ ms: Double) -> Color {
        ms < 40 ? Palette.green : (ms < 100 ? Palette.yellow : Palette.red)
    }

    static func ms(_ v: Double) -> String {
        v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)
    }
}

/// Small header used by the three cards.
private struct NetCardHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    var tint: Color
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondary)
            Spacer(minLength: 4)
            trailing
        }
    }
}

// MARK: - Latency

private struct LatencyCard: View {
    @ObservedObject private var net = NetworkTools.shared
    @State private var editingHost = false
    @State private var hostDraft = ""

    var body: some View {
        let tint = net.ping?.avg.map(NetworkPane.latencyTint) ?? Palette.accent
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                NetCardHeader(title: "Latency", symbol: "dot.radiowaves.left.and.right", tint: tint) { targetMenu }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let avg = net.ping?.avg {
                        Text(NetworkPane.ms(avg))
                            .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(tint)
                            .contentTransition(.numericText())
                        Text("ms").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(Palette.secondary)
                    } else {
                        Text(net.pinging ? "…" : "—")
                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                            .foregroundStyle(Palette.tertiary)
                    }
                    Spacer(minLength: 0)
                    if let p = net.ping {
                        Text(p.loss == 0 ? "0% loss" : "\(Int((p.loss * 100).rounded()))% loss")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p.loss == 0 ? Palette.tertiary : (p.loss < 0.5 ? Palette.orange : Palette.red))
                    }
                }

                if editingHost {
                    PanelTextField(placeholder: "example.com or 192.168.1.10", text: $hostDraft, symbol: "server.rack") {
                        commitHost()
                    }
                    .onExitCommand { editingHost = false }
                } else if let p = net.ping, p.avg != nil {
                    Text("min \(fmt(p.min)) · max \(fmt(p.max)) · jitter \(fmt(p.stddev))")
                        .font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(Palette.tertiary).lineLimit(1).minimumScaleFactor(0.8)
                } else if let e = net.pingError {
                    Text(e).font(.system(size: 10.5)).foregroundStyle(Palette.orange).lineLimit(1)
                } else {
                    Text(net.pingHost.map { "Pings \($0) five times" } ?? " ")
                        .font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }

                Group {
                    if net.pingHistory.count > 1 {
                        Sparkline(values: net.pingHistory, tint: tint)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 6) {
                    Button { net.runPing() } label: {
                        HStack(spacing: 5) {
                            if net.pinging {
                                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11)
                            } else {
                                Image(systemName: "play.fill").font(.system(size: 9.5, weight: .bold))
                            }
                            Text("Ping").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Palette.cardHover))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(net.pinging)
                    Spacer(minLength: 0)
                    Toggle(isOn: $net.liveMode) {
                        Text("Live").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.secondary)
                    }
                    .toggleStyle(.switch).controlSize(.mini)
                    .help("Ping every 5 seconds while this is open")
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private var targetMenu: some View {
        Menu {
            ForEach(NetworkTools.PingTarget.allCases.filter { $0 != .custom }) { t in
                Button { editingHost = false; net.pingTarget = t } label: {
                    if net.pingTarget == t { Label(t.title, systemImage: "checkmark") } else { Text(t.title) }
                }
            }
            Divider()
            if let host = NetworkTools.validHost(net.customHost) {
                Button { editingHost = false; net.pingTarget = .custom } label: {
                    if net.pingTarget == .custom { Label(host, systemImage: "checkmark") } else { Text(host) }
                }
            }
            Button("Custom Host…") {
                hostDraft = net.customHost
                withAnimation(.snappy(duration: 0.2)) { editingHost = true }
            }
        } label: {
            HStack(spacing: 3) {
                Text(targetLabel).font(.system(size: 10, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(Palette.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Ping target")
    }

    private var targetLabel: String {
        switch net.pingTarget {
        case .cloudflare: "1.1.1.1"
        case .google: "8.8.8.8"
        case .gateway: net.gateway.map { "Router · \($0)" } ?? "Router"
        case .custom: NetworkTools.validHost(net.customHost) ?? "Custom"
        }
    }

    private func commitHost() {
        guard NetworkTools.validHost(hostDraft) != nil else { return }
        net.setCustomHost(hostDraft)
        withAnimation(.snappy(duration: 0.2)) { editingHost = false }
    }

    private func fmt(_ v: Double?) -> String { v.map { NetworkPane.ms($0) } ?? "—" }
}

// MARK: - Speed test

private struct SpeedCard: View {
    @ObservedObject private var net = NetworkTools.shared

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                NetCardHeader(title: "Speed test", symbol: "speedometer", tint: Palette.purple) {
                    if let s = net.lastSpeed, !net.speedRunning {
                        Text(Self.stamp(s.date)).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Palette.tertiary)
                    }
                }

                if !net.speedAvailable {
                    Spacer(minLength: 0)
                    Text("networkQuality isn't available on this Mac.")
                        .font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                    Spacer(minLength: 0)
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        throughput("Download", "arrow.down", Palette.accent, net.lastSpeed?.download)
                        throughput("Upload", "arrow.up", Palette.pink, net.lastSpeed?.upload)
                    }
                    .opacity(net.speedRunning ? 0.4 : 1)

                    responsiveness
                        .opacity(net.speedRunning ? 0.4 : 1)

                    Spacer(minLength: 0)
                    footer
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private func throughput(_ title: String, _ symbol: String, _ tint: Color, _ bps: Double?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.tertiary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(bps.map(Self.mbps) ?? "—")
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(bps == nil ? Palette.tertiary : Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if bps != nil {
                    Text("Mbps").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var responsiveness: some View {
        if let rpm = net.lastSpeed?.rpm {
            let (label, tint) = Self.rating(rpm)
            HStack(spacing: 4) {
                Text("Responsiveness").foregroundStyle(Palette.tertiary)
                Text("\(Int(rpm.rounded())) RPM").foregroundStyle(Palette.text).monospacedDigit()
                Text(label).foregroundStyle(tint)
            }
            .font(.system(size: 10.5, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.8)
            .help(net.lastSpeed?.baseRTT.map { "Round trips per minute under load. Idle latency \(Int($0.rounded())) ms." }
                  ?? "Round trips per minute under load")
        } else if net.lastSpeed == nil {
            Text("Measures download, upload and responsiveness with Apple's servers.")
                .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var footer: some View {
        switch net.speedState {
        case .running(let started):
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let elapsed = ctx.date.timeIntervalSince(started)
                VStack(alignment: .leading, spacing: 5) {
                    ProgressBar(value: min(0.95, elapsed / NetworkTools.speedExpectedDuration), tint: Palette.purple, height: 4)
                        .animation(.linear(duration: 0.5), value: elapsed)
                    HStack {
                        Text("Testing… \(Int(elapsed))s").font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                        Spacer()
                        SecondaryButton(title: "Cancel", symbol: "xmark") { net.cancelSpeedTest() }
                    }
                }
            }
        case .failed(let message):
            HStack {
                Text(message).font(.system(size: 10.5)).foregroundStyle(Palette.orange).lineLimit(2)
                Spacer(minLength: 4)
                PrimaryButton(title: "Retry", symbol: "arrow.clockwise", tint: Palette.purple) { net.startSpeedTest() }
            }
        case .idle:
            HStack {
                if let iface = net.lastSpeed?.interface {
                    Text("via \(iface)").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
                Spacer()
                PrimaryButton(title: net.lastSpeed == nil ? "Run test" : "Run again", symbol: "play.fill", tint: Palette.purple) {
                    net.startSpeedTest()
                }
            }
        }
    }

    static func mbps(_ bps: Double) -> String {
        let m = bps / 1_000_000
        return m >= 100 ? String(format: "%.0f", m) : String(format: "%.1f", m)
    }

    static func rating(_ rpm: Double) -> (String, Color) {
        rpm >= 800 ? ("High", Palette.green) : (rpm >= 200 ? ("Medium", Palette.yellow) : ("Low", Palette.red))
    }

    static func stamp(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "Today \(Fmt.time(d))" : Fmt.day(d, format: "d MMM HH:mm")
    }
}

// MARK: - Connection

private struct ConnectionCard: View {
    @ObservedObject private var net = NetworkTools.shared
    @StateObject private var toast = ToastModel()

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                NetCardHeader(title: "Connection", symbol: "network", tint: Palette.teal) {
                    if let i = net.primaryInterface {
                        Text(i).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Palette.tertiary)
                    }
                }
                vpnRow
                linkRow
                ipRow(title: "Local IP", value: net.localIP)
                publicIPRow
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
        .toast(toast)
    }

    private var vpnRow: some View {
        let on = net.vpn?.active == true
        return HStack(spacing: 7) {
            Image(systemName: on ? "lock.shield.fill" : "shield.slash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Palette.green : Palette.tertiary)
                .frame(width: 18)
            Group {
                if net.vpn == nil {
                    Text("VPN: …").foregroundStyle(Palette.tertiary)
                } else if on {
                    Text("VPN: On") .foregroundStyle(Palette.text)
                    + Text(net.vpn?.name.map { " · \($0)" } ?? "").foregroundStyle(Palette.secondary)
                } else {
                    Text("VPN: Off").foregroundStyle(Palette.secondary)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1).truncationMode(.tail)
        }
        .help(net.vpn?.interface.map { "Tunnel interface \($0)" } ?? "No VPN tunnel detected")
    }

    @ViewBuilder private var linkRow: some View {
        if let kind = net.linkKind {
            HStack(spacing: 7) {
                Image(systemName: symbol(kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(kind == .offline ? Palette.red : Palette.accent)
                    .frame(width: 18)
                Text(kind == .wifi ? (net.wifiSSID ?? "Wi-Fi") : kind.rawValue)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
    }

    private func symbol(_ k: NetworkTools.LinkKind) -> String {
        switch k {
        case .wifi: "wifi"
        case .ethernet: "cable.connector.horizontal"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .vpn: "lock.fill"
        case .other: "network"
        case .offline: "wifi.slash"
        }
    }

    private func ipRow(title: String, value: String?) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.tertiary)
            Spacer(minLength: 4)
            if let value {
                Button { copy(value) } label: {
                    Text(value).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
                }
                .buttonStyle(.plain)
                .help("Copy")
            } else {
                Text("—").font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
            }
        }
    }

    private var publicIPRow: some View {
        HStack(spacing: 6) {
            Text("Public IP").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.tertiary)
            Spacer(minLength: 4)
            if net.publicIPLoading {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 12, height: 12)
            } else if let ip = net.publicIP {
                Button { copy(ip) } label: {
                    Text(ip).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.6)
                }
                .buttonStyle(.plain)
                .help("Copy")
                IconButton(symbol: "arrow.clockwise", size: 18, help: "Look up again") { net.fetchPublicIP() }
            } else {
                if net.publicIPError != nil {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 10)).foregroundStyle(Palette.orange)
                        .help(net.publicIPError ?? "")
                }
                Button { net.fetchPublicIP() } label: {
                    Text(net.publicIPError == nil ? "Show" : "Retry")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 8).padding(.vertical, 2.5)
                        .background(Capsule().fill(Palette.cardHover))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Look up your public IP (asks api.ipify.org)")
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        ClipboardStore.markOwnWrite()
        toast.show("Copied \(s)")
    }
}
