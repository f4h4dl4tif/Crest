import SwiftUI

struct NowPlayingToolView: View {
    @ObservedObject private var np = NowPlayingService.shared
    @State private var showLyrics = false

    var body: some View {
        Group {
            if let t = np.track {
                player(t)
            } else if let denied = np.automationDenied {
                MediaAutomationDeniedView(source: denied)
            } else {
                MediaNothingPlayingView()
            }
        }
        .animation(.snappy(duration: 0.25), value: np.track?.id)
    }

    private func player(_ t: NowPlayingTrack) -> some View {
        GeometryReader { geo in
            let cover = min(geo.size.height - 8, geo.size.width * 0.34)
            HStack(alignment: .center, spacing: 18) {
                ZStack(alignment: .bottomLeading) {
                    MediaArtwork(image: np.artwork, radius: 14, tint: np.accent)
                        .frame(width: cover, height: cover)
                        .shadow(color: np.accent.opacity(0.35), radius: 18, y: 6)
                        .scaleEffect(t.isPlaying ? 1 : 0.94)
                        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: t.isPlaying)
                    MediaSourceBadge(source: t.source)
                        .background(Capsule().fill(.black.opacity(0.45)))
                        .padding(8)
                }
                .frame(width: cover, height: cover)

                VStack(alignment: .leading, spacing: 0) {
                    if showLyrics {
                        LyricsPanel(track: t, accent: np.accent) {
                            withAnimation(.snappy(duration: 0.25)) { showLyrics = false }
                        }
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    } else {
                        controls(t)
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.vertical, 4)
    }

    private func controls(_ t: NowPlayingTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(t.artist.isEmpty ? t.source.displayName : t.artist)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                    if !t.album.isEmpty {
                        Text(t.album)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Palette.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                EqualizerView(tint: np.accent, bars: 4, animating: t.isPlaying)
                    .frame(width: 20, height: 16)
                    .padding(.top, 4)
                    .opacity(t.isPlaying ? 1 : 0.45)
            }
            Spacer(minLength: 6)
            MediaProgress(track: t, tint: np.accent)
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                toggle(symbol: "shuffle", active: t.shuffle == true, help: "Shuffle") { np.toggleShuffle() }
                Spacer()
                MediaTransportControls(track: t, scale: 1.2)
                Spacer()
                toggle(symbol: t.repeatMode == .one ? "repeat.1" : "repeat", active: (t.repeatMode ?? .off) != .off, help: "Repeat") { np.cycleRepeat() }
            }
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                MediaSlider(value: t.volume, tint: Palette.secondary, height: 3, onChange: { np.setVolume($0) })
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                Spacer().frame(width: 6)
                SecondaryButton(title: "Lyrics", symbol: "quote.bubble.fill") {
                    LyricsService.shared.load(for: t)
                    withAnimation(.snappy(duration: 0.25)) { showLyrics = true }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func toggle(symbol: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? np.accent : Palette.tertiary)
                .frame(width: 28, height: 28)
                .overlay(alignment: .bottom) {
                    Circle().fill(active ? np.accent : .clear).frame(width: 3, height: 3).offset(y: -2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: 14)
        .help(help)
    }
}

// MARK: - Lyrics

private struct LyricsPanel: View {
    let track: NowPlayingTrack
    let accent: Color
    let close: () -> Void
    @ObservedObject private var lyrics = LyricsService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text(track.artist).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer()
                MediaTransportControls(track: track, scale: 0.8)
                IconButton(symbol: "xmark", size: 22, help: "Hide lyrics", action: close)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            MediaProgress(track: track, tint: accent, labelsBelow: false)
        }
        .onAppear { lyrics.load(for: track) }
        .onChange(of: track.id) { _, _ in lyrics.load(for: track) }
    }

    @ViewBuilder private var content: some View {
        switch lyrics.state {
        case .idle, .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .synced(let lines):
            SyncedLyricsView(lines: lines, track: track, accent: accent)
        case .plain(let text):
            ScrollView(showsIndicators: false) {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.text.opacity(0.85))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .textSelection(.enabled)
            }
            .mask(fadeMask)
        case .instrumental:
            EmptyStateView(symbol: "pianokeys", title: "Instrumental", message: "Just vibes, no words.")
        case .notFound:
            EmptyStateView(symbol: "text.quote", title: "No lyrics found", message: "LRCLIB doesn't have lyrics for this track yet.")
        case .failed:
            EmptyStateView(symbol: "wifi.exclamationmark", title: "Couldn't load lyrics", actionTitle: "Try Again") {
                lyrics.load(for: track, force: true)
            }
        }
    }

    private var fadeMask: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                               .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

private struct SyncedLyricsView: View {
    let lines: [LyricLine]
    let track: NowPlayingTrack
    let accent: Color
    @State private var current: Int = -1

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 9) {
                    Color.clear.frame(height: 30)
                    ForEach(lines) { line in
                        let isCurrent = line.id == current
                        let isPast = line.id < current
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: isCurrent ? 15.5 : 13.5, weight: isCurrent ? .bold : .semibold))
                            .foregroundStyle(isCurrent ? Palette.text : (isPast ? Palette.text.opacity(0.32) : Palette.text.opacity(0.5)))
                            .shadow(color: isCurrent ? accent.opacity(0.5) : .clear, radius: 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { NowPlayingService.shared.seek(to: line.time) }
                            .id(line.id)
                    }
                    Color.clear.frame(height: 60)
                }
                .animation(.easeOut(duration: 0.25), value: current)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .background(TimelineView(.periodic(from: .now, by: 0.2)) { ctx in
                Color.clear.onChange(of: index(at: ctx.date)) { _, i in
                    current = i
                    if i >= 0 {
                        withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(i, anchor: UnitPoint(x: 0.5, y: 0.35)) }
                    }
                }
            })
            .onAppear {
                current = index(at: Date())
                if current >= 0 { proxy.scrollTo(current, anchor: UnitPoint(x: 0.5, y: 0.35)) }
            }
        }
    }

    private func index(at date: Date) -> Int {
        let t = track.elapsed(at: date) + 0.25
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }
}
