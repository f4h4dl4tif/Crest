import SwiftUI

struct StatsToolView: View {
    enum Tab: String { case overview, network }
    @ObservedObject private var m = StatsMonitor.shared
    @ObservedObject private var net = NetworkTools.shared
    @AppStorage("crest.stats.tab") private var tab: Tab = .overview

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PillTabs(selection: $tab, options: [(.overview, "Overview"), (.network, "Network")], compact: true)
                Spacer(minLength: 0)
                statusBadges
            }
            switch tab {
            case .overview: overview
            case .network: NetworkPane()
            }
        }
        .onAppear { m.start(); net.startWatchingConnection() }
        .onDisappear { m.stop(); net.stopWatchingConnection() }
    }

    /// Compact live status on the right of the tabs: VPN shield and the last ping.
    @ViewBuilder private var statusBadges: some View {
        HStack(spacing: 6) {
            if let avg = net.ping?.avg {
                badge(symbol: "dot.radiowaves.left.and.right", text: "\(NetworkPane.ms(avg)) ms",
                      tint: NetworkPane.latencyTint(avg))
                    .help("Latency to \(net.ping?.host ?? "")")
            }
            if let vpn = net.vpn, vpn.active {
                badge(symbol: "lock.shield.fill", text: vpn.name.map { "VPN · \($0)" } ?? "VPN", tint: Palette.green)
                    .help("VPN connected")
            }
        }
        .onTapGesture { withAnimation(.snappy(duration: 0.22)) { tab = .network } }
    }

    private func badge(symbol: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
            Text(text).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(Capsule().fill(Palette.card))
        .frame(maxWidth: 180)
    }

    private var overview: some View {
        Grid(horizontalSpacing: Metrics.gap, verticalSpacing: Metrics.gap) {
            GridRow {
                cpuTile
                memoryTile
                networkTile
            }
            GridRow {
                diskTile
                if let b = m.battery { batteryTile(b) } else { systemTile }
                processesTile
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: Tiles

    private var cpuTile: some View {
        MetricTile(symbol: "cpu", title: "CPU", tint: cpuTint,
                   detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                BigNumber(text: Fmt.percent(m.cpu), size: 22)
                Text("user \(Fmt.percent(m.cpu * m.userShare))").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
            }
        } chart: {
            FixedSparkline(values: m.cpuHistory, maxValue: 1, tint: cpuTint)
        }
    }

    private var memoryTile: some View {
        MetricTile(symbol: "memorychip", title: "Memory", tint: pressureTint, detail: pressureText) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                BigNumber(text: Self.gb(m.memUsed), size: 22)
                Text("of \(Self.gb(m.memTotal))").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }
        } chart: {
            VStack(spacing: 6) {
                FixedSparkline(values: m.memHistory, maxValue: 1, tint: pressureTint)
                ProgressBar(value: m.memUsed / max(1, m.memTotal), tint: pressureTint, height: 4)
            }
        }
    }

    private var networkTile: some View {
        MetricTile(symbol: "network", title: "Network", tint: Palette.accent, detail: nil) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.accent)
                    Text(Self.rate(m.netDown)).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.pink)
                    Text(Self.rate(m.netUp)).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Palette.secondary).lineLimit(1)
                }
            }
        } chart: {
            ZStack {
                let peak = max(20_000, (m.downHistory + m.upHistory).max() ?? 0) * 1.1
                FixedSparkline(values: m.downHistory, maxValue: peak, tint: Palette.accent)
                FixedSparkline(values: m.upHistory, maxValue: peak, tint: Palette.pink, fill: false)
                    .opacity(0.8)
            }
        }
    }

    private var diskTile: some View {
        let used = m.diskTotal > 0 ? 1 - m.diskFree / m.diskTotal : 0
        let tint = used > 0.92 ? Palette.red : (used > 0.8 ? Palette.orange : Palette.green)
        return MetricTile(symbol: "internaldrive", title: "Disk", tint: tint,
                          detail: m.diskTotal > 0 ? "\(Self.gb(m.diskTotal, decimals: 0)) total" : nil) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                BigNumber(text: m.diskTotal > 0 ? Self.gb(m.diskFree, decimals: m.diskFree > 100e9 ? 0 : 1) : "—", size: 22)
                Text("free").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }
        } chart: {
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                ProgressBar(value: used, tint: tint, height: 6)
                Text("\(Fmt.percent(used)) used").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
            }
        }
    }

    private func batteryTile(_ b: StatsMonitor.Battery) -> some View {
        let tint = b.charging || b.pluggedIn ? Palette.green : (b.percent < 0.2 ? Palette.red : (b.percent < 0.4 ? Palette.orange : Palette.text))
        let symbol: String = {
            if b.charging { return "battery.100percent.bolt" }
            switch b.percent {
            case ..<0.13: return "battery.0percent"
            case ..<0.38: return "battery.25percent"
            case ..<0.63: return "battery.50percent"
            case ..<0.88: return "battery.75percent"
            default: return "battery.100percent"
            }
        }()
        return MetricTile(symbol: symbol, title: "Battery", tint: tint, detail: batteryState(b)) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                BigNumber(text: Fmt.percent(b.percent), size: 22)
                if let mins = b.minutesRemaining {
                    Text(b.charging ? "full in \(Fmt.duration(TimeInterval(mins * 60)))" : "\(Fmt.duration(TimeInterval(mins * 60))) left")
                        .font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
            }
        } chart: {
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                ProgressBar(value: b.percent, tint: tint == Palette.text ? Palette.green : tint, height: 6)
                HStack(spacing: 8) {
                    if let h = b.health {
                        Text("Health \(Fmt.percent(h))").foregroundStyle(h < 0.8 ? Palette.orange : Palette.tertiary)
                    } else if let c = b.condition {
                        Text(c).foregroundStyle(Palette.tertiary)
                    }
                    if let c = b.cycles { Text("\(c) cycles").foregroundStyle(Palette.tertiary) }
                }
                .font(.system(size: 10))
                .lineLimit(1)
            }
        }
    }

    private var systemTile: some View {
        MetricTile(symbol: "desktopcomputer", title: "System", tint: Palette.purple, detail: "on power adapter") {
            VStack(alignment: .leading, spacing: 1) {
                BigNumber(text: Fmt.duration(m.uptime), size: 22)
                Text("uptime").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }
        } chart: {
            VStack(alignment: .leading, spacing: 2) {
                Spacer(minLength: 0)
                Text(ProcessInfo.processInfo.operatingSystemVersionString)
                    .font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
            }
        }
    }

    private var processesTile: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "list.number").font(.system(size: 10, weight: .semibold))
                    Text("Top processes").font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text("CPU").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Palette.tertiary)
                }
                .foregroundStyle(Palette.secondary)
                if m.topProcesses.isEmpty {
                    Text("Measuring…").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                }
                ForEach(m.topProcesses.prefix(4)) { p in
                    HStack(spacing: 6) {
                        Text(p.name).font(.system(size: 11)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(String(format: "%.0f%%", p.cpu)).font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(p.cpu > 80 ? Palette.orange : Palette.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Helpers

    private var cpuTint: Color { m.cpu > 0.85 ? Palette.red : (m.cpu > 0.6 ? Palette.orange : Palette.accent) }

    private var pressureTint: Color {
        switch m.pressure {
        case .normal: Palette.green
        case .warning: Palette.yellow
        case .critical: Palette.red
        }
    }

    private var pressureText: String {
        switch m.pressure {
        case .normal: "Pressure normal"
        case .warning: "Pressure high"
        case .critical: "Pressure critical"
        }
    }

    private func batteryState(_ b: StatsMonitor.Battery) -> String {
        if b.charging { return "Charging" }
        if b.pluggedIn { return b.percent >= 0.99 ? "Charged" : "Not charging" }
        return "On battery"
    }

    static func gb(_ bytes: Double, decimals: Int = 1) -> String {
        let gb = bytes / 1_000_000_000
        if gb >= 1000 { return String(format: "%.1f TB", gb / 1000) }
        return String(format: "%.\(decimals)f GB", gb)
    }

    static func rate(_ bps: Double) -> String {
        switch bps {
        case ..<1_000: return String(format: "%.0f B/s", bps)
        case ..<1_000_000: return String(format: "%.0f KB/s", bps / 1_000)
        case ..<1_000_000_000: return String(format: "%.1f MB/s", bps / 1_000_000)
        default: return String(format: "%.2f GB/s", bps / 1_000_000_000)
        }
    }
}

/// Header (icon, title, detail) + value + chart area filling the rest of the tile.
private struct MetricTile<Value: View, Chart: View>: View {
    let symbol: String
    let title: String
    var tint: Color
    var detail: String?
    @ViewBuilder var value: Value
    @ViewBuilder var chart: Chart

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondary)
                    Spacer(minLength: 4)
                    if let detail {
                        Text(detail).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Palette.tertiary).lineLimit(1)
                    }
                }
                value
                chart.frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }
}

/// Line chart on a fixed 0...max scale, right-aligned so it scrolls in from the right.
private struct FixedSparkline: View {
    let values: [Double]
    var maxValue: Double
    var tint: Color
    var fill = true
    var capacity = StatsMonitor.historyLength

    var body: some View {
        GeometryReader { geo in
            let pts = points(geo.size)
            ZStack {
                if fill, pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [tint.opacity(0.32), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func points(_ size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let step = size.width / CGFloat(max(1, capacity - 1))
        let startX = size.width - step * CGFloat(values.count - 1)
        let top = max(maxValue, 0.000_1)
        return values.enumerated().map { i, v in
            let y = size.height - 1.5 - (size.height - 3) * CGFloat(min(1, max(0, v / top)))
            return CGPoint(x: startX + step * CGFloat(i), y: y)
        }
    }
}
