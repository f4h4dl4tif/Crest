import SwiftUI
import UniformTypeIdentifiers

struct NotchRootView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var live = LiveActivityCenter.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let size = vm.currentSize
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(topRadius: vm.topRadius, bottomRadius: vm.bottomRadius)
                    .fill(Color.black)
                    .overlay {
                        if vm.dropTargeted {
                            NotchShape(topRadius: vm.topRadius, bottomRadius: vm.bottomRadius)
                                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                .padding(1)
                        }
                    }

                if vm.isOpen {
                    OpenPanelView()
                        .padding(.horizontal, vm.topRadius)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)).animation(.easeOut(duration: 0.22).delay(0.06)),
                            removal: .opacity.animation(.easeIn(duration: 0.1))))
                } else if vm.snapping {
                    SnapPickerView()
                        .padding(.horizontal, vm.topRadius)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .transition(.opacity.animation(.easeOut(duration: 0.15)))
                } else if vm.bannerActive, let banner = live.banner {
                    BannerView(banner: banner)
                        .padding(.horizontal, vm.topRadius)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .id(banner.id)
                        .transition(.opacity.animation(.easeOut(duration: 0.18).delay(0.08)))
                } else {
                    ClosedNotchView()
                        .padding(.horizontal, vm.topRadius)
                        .frame(width: size.width, height: size.height)
                        .transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(NotchShape(topRadius: vm.topRadius, bottomRadius: vm.bottomRadius))
            .shadow(color: .black.opacity(vm.isOpen ? 0.55 : 0), radius: 18, y: 8)
            .contentShape(NotchShape(topRadius: vm.topRadius, bottomRadius: vm.bottomRadius))
            .onTapGesture { if !vm.isOpen { PanelCommands.shared.open(ScreenRecorder.shared.isRecording ? .capture : nil) } }
            .onDrop(of: [.fileURL], isTargeted: $vm.dropTargeted) { providers in
                loadURLs(providers) { urls in
                    ShelfStore.shared.add(urls)
                    vm.select(.shelf)
                }
                return true
            }
            Spacer(minLength: 0)
        }
        .frame(width: NotchViewModel.windowSize.width, height: NotchViewModel.windowSize.height, alignment: .top)
        .preferredColorScheme(.dark)
        .onChange(of: wingTarget) { _, w in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { vm.wingWidth = w }
        }
        .onAppear { vm.wingWidth = wingTarget }
        .onChange(of: live.banner?.id) { _, id in
            let show = id != nil && settings.closedStyle == .live
            if show != vm.bannerActive {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { vm.bannerActive = show }
            }
        }
    }

    private var wingTarget: CGFloat {
        guard settings.closedStyle == .live else { return 0 }
        if live.hud != nil { return 96 }
        if live.flash != nil { return 92 }
        if live.timer != nil { return 70 }
        if live.nowPlaying?.isPlaying == true { return 40 }
        if !live.privacy.isEmpty { return 28 }
        return 0
    }

    private func loadURLs(_ providers: [NSItemProvider], done: @escaping ([URL]) -> Void) {
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) { if !urls.isEmpty { done(urls) } }
    }
}

// MARK: - Closed notch (live activities)

struct ClosedNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var live = LiveActivityCenter.shared

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(width: vm.wingWidth, alignment: .leading)
                .padding(.leading, vm.wingWidth > 0 ? 8 : 0)
            Spacer(minLength: vm.notch.width - 16)
            trailing
                .frame(width: vm.wingWidth, alignment: .trailing)
                .padding(.trailing, vm.wingWidth > 0 ? 8 : 0)
        }
        .frame(height: vm.notch.height)
        .opacity(vm.wingWidth > 0 ? 1 : 0)
    }

    @ViewBuilder private var leading: some View {
        if let h = live.hud {
            Image(systemName: h.muted ? "speaker.slash.fill" : h.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(h.tint)
                .contentTransition(.symbolEffect(.replace))
        } else if let f = live.flash {
            Image(systemName: f.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(f.tint)
        } else if let t = live.timer {
            Image(systemName: t.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(t.tint)
        } else if let np = live.nowPlaying, np.isPlaying {
            Group {
                if let art = np.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Palette.purple.overlay(Image(systemName: "music.note").font(.system(size: 9, weight: .bold)))
                }
            }
            .frame(width: 20, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }

    @ViewBuilder private var trailing: some View {
        HStack(spacing: 5) {
            trailingActivity
            PrivacyDots()
        }
    }

    @ViewBuilder private var trailingActivity: some View {
        if let h = live.hud {
            ProgressBar(value: h.muted ? 0 : h.value, tint: h.tint, height: 5)
                .frame(width: 62)
                .animation(.snappy(duration: 0.15), value: h.value)
        } else if let f = live.flash {
            Text(f.text).font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(f.tint).lineLimit(1).minimumScaleFactor(0.6)
        } else if let t = live.timer {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                Text(timerText(t, now: ctx.date))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(t.pausedText != nil ? Palette.secondary : t.tint)
            }
        } else if let np = live.nowPlaying, np.isPlaying {
            EqualizerView(tint: Palette.purple)
                .frame(width: 18, height: 14)
        }
    }

    private func timerText(_ t: LiveActivityCenter.TimerActivity, now: Date) -> String {
        if let p = t.pausedText { return p }
        if let end = t.endDate { return Fmt.clock(end.timeIntervalSince(now)) }
        if let start = t.startDate { return Fmt.clock(now.timeIntervalSince(start)) }
        return ""
    }
}

/// Green (camera) and orange (microphone) dots, like the menu bar privacy indicator.
struct PrivacyDots: View {
    @ObservedObject private var live = LiveActivityCenter.shared
    var body: some View {
        HStack(spacing: 3) {
            if live.privacy[.camera] != nil { Circle().fill(Palette.green).frame(width: 6, height: 6) }
            if live.privacy[.microphone] != nil { Circle().fill(Palette.orange).frame(width: 6, height: 6) }
        }
        .help(live.privacy.map { "\($0.key.rawValue.capitalized) in use\($0.value.isEmpty ? "" : " by \($0.value)")" }.joined(separator: "\n"))
    }
}

/// A notice under the closed notch: icon, title, subtitle, optional trailing value and action.
struct BannerView: View {
    @EnvironmentObject var vm: NotchViewModel
    let banner: LiveActivityCenter.BannerActivity

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: vm.notch.height)
            HStack(spacing: 10) {
                icon.frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(banner.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    if let sub = banner.subtitle {
                        Text(sub).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let t = banner.trailing {
                    Text(t).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(banner.tint)
                }
                if let title = banner.actionTitle, let action = banner.action {
                    PrimaryButton(title: title, tint: banner.tint) {
                        action()
                        LiveActivityCenter.shared.dismissBanner()
                    }
                }
                IconButton(symbol: "xmark", size: 20, tint: Palette.tertiary) { LiveActivityCenter.shared.dismissBanner() }
            }
            .padding(.horizontal, 14)
            .frame(height: NotchViewModel.bannerHeight - 8)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var icon: some View {
        ZStack {
            switch banner.icon {
            case .symbol(let name, let color):
                Circle().fill(color.opacity(0.2))
                Image(systemName: name).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
            case .image(let img):
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            case .app(let bundleID):
                if let img = AppIcons.icon(bundleID: bundleID) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "app.fill").foregroundStyle(Palette.secondary)
                }
            }
            if let p = banner.progress {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 2.5)
                Circle().trim(from: 0, to: p).stroke(banner.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

/// Bouncing bars that show music is playing.
struct EqualizerView: View {
    var tint: Color = Palette.purple
    var bars = 4
    var animating = true
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !animating)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                HStack(alignment: .center, spacing: geo.size.width / CGFloat(bars * 3)) {
                    ForEach(0..<bars, id: \.self) { i in
                        let phase = sin(t * (5.2 + Double(i) * 1.7) + Double(i) * 1.3)
                        let h = animating ? 0.3 + 0.7 * abs(phase) : 0.25
                        Capsule().fill(tint)
                            .frame(height: geo.size.height * h)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Open panel

struct OpenPanelView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: vm.headerHeight)
            Group {
                if vm.showingSettings {
                    SettingsPanelView()
                } else {
                    vm.selected.view
                        .id(vm.selected)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 16)
            .padding(.top, 2)
            TabBarView()
                .frame(height: NotchViewModel.tabBarHeight)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(vm.showingSettings ? "Settings" : vm.selected.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .contentTransition(.opacity)
            Spacer()
            // Leave the physical notch area empty.
            Color.clear.frame(width: vm.notch.width)
            Spacer()
            IconButton(symbol: vm.pinned ? "pin.fill" : "pin", size: 24, active: vm.pinned, help: "Keep the panel open") {
                vm.pinned.toggle()
            }
            IconButton(symbol: "gearshape.fill", size: 24, active: vm.showingSettings, help: "Settings") {
                withAnimation(.snappy(duration: 0.25)) { vm.showingSettings.toggle() }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 2)
    }
}

struct TabBarView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var settings = AppSettings.shared
    @Namespace private var ns

    var body: some View {
        let tools = settings.visibleTools
        GeometryReader { geo in
            let item = min(30, max(21, (geo.size.width - 8) / CGFloat(max(tools.count, 1))))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(tools) { tool in
                        TabItem(tool: tool, selected: tool == vm.selected && !vm.showingSettings, width: item, ns: ns) {
                            vm.select(tool)
                        }
                    }
                }
                .frame(minWidth: geo.size.width)
            }
            .padding(4)
            .background(Capsule().fill(Color.white.opacity(0.05)))
        }
        .frame(height: 38)
    }
}

private struct TabItem: View {
    let tool: ToolID
    let selected: Bool
    let width: CGFloat
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Color.black : (hover ? Palette.text : Palette.secondary))
                .frame(width: width, height: 30)
                .background {
                    if selected {
                        Circle().fill(Color.white).frame(width: 27, height: 27)
                            .matchedGeometryEffect(id: "tab", in: ns)
                    } else if hover {
                        Circle().fill(Palette.cardHover).frame(width: 27, height: 27)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tool.title)
    }
}
