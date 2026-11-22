import SwiftUI
import AppKit

// MARK: - Artwork

struct MediaArtwork: View {
    let image: NSImage?
    var radius: CGFloat = 10
    var tint: Color = Palette.purple
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    )
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 0.5))
    }
}

/// The small app badge ("Spotify" / "Music") with the app's real icon.
struct MediaSourceBadge: View {
    let source: MediaSource
    var showName = true
    var size: CGFloat = 14
    @State private var hover = false
    var body: some View {
        Button { NowPlayingService.shared.openSourceApp(source) } label: {
            HStack(spacing: 4) {
                if let icon = AppIcons.icon(bundleID: source.bundleID) {
                    Image(nsImage: icon).resizable().frame(width: size, height: size)
                } else {
                    Circle().fill(source.tint).frame(width: size * 0.7, height: size * 0.7)
                }
                if showName {
                    Text(source.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hover ? Palette.text : Palette.secondary)
                }
            }
            .padding(.horizontal, showName ? 6 : 3).padding(.vertical, 2.5)
            .background(Capsule().fill(Color.white.opacity(hover ? 0.14 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open \(source.displayName)")
    }
}

// MARK: - Sliders

/// Thin capsule slider that grows on hover. Calls `onCommit` when a drag ends
/// (seek) and `onChange` continuously (volume).
struct MediaSlider: View {
    let value: Double                 // 0...1
    var tint: Color = .white
    var height: CGFloat = 4
    var onChange: ((Double) -> Void)? = nil
    var onCommit: ((Double) -> Void)? = nil
    @Binding var dragValue: Double?
    @State private var hover = false

    init(value: Double, tint: Color = .white, height: CGFloat = 4, dragValue: Binding<Double?> = .constant(nil),
         onChange: ((Double) -> Void)? = nil, onCommit: ((Double) -> Void)? = nil) {
        self.value = value
        self.tint = tint
        self.height = height
        self._dragValue = dragValue
        self.onChange = onChange
        self.onCommit = onCommit
    }

    @State private var localDrag: Double?

    var body: some View {
        GeometryReader { geo in
            let shown = min(max(localDrag ?? value, 0), 1)
            let h = (hover || localDrag != nil) ? height + 2 : height
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(height: h)
                Capsule().fill(tint).frame(width: max(h, geo.size.width * shown), height: h)
                if hover || localDrag != nil {
                    Circle().fill(.white)
                        .frame(width: h + 6, height: h + 6)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: min(max(geo.size.width * shown - (h + 6) / 2, 0), geo.size.width - h - 6))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let v = min(max(g.location.x / max(geo.size.width, 1), 0), 1)
                        localDrag = v
                        dragValue = v
                        onChange?(v)
                    }
                    .onEnded { g in
                        let v = min(max(g.location.x / max(geo.size.width, 1), 0), 1)
                        onCommit?(v)
                        localDrag = nil
                        dragValue = nil
                    }
            )
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
            .animation(.easeOut(duration: 0.12), value: hover)
        }
        .frame(height: 14)
    }
}

/// Scrubbable progress with elapsed / total labels; ticks smoothly between polls.
struct MediaProgress: View {
    let track: NowPlayingTrack
    var tint: Color = .white
    var labelsBelow = true
    @State private var drag: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let p = drag ?? track.progress(at: ctx.date)
            let elapsed = track.duration > 0 ? p * track.duration : track.elapsed(at: ctx.date)
            let slider = MediaSlider(value: p, tint: tint, dragValue: $drag, onCommit: { v in
                NowPlayingService.shared.seek(to: v * track.duration)
            })
            .disabled(track.duration <= 0)
            let elapsedLabel = Text(Fmt.clock(elapsed))
            let totalLabel = Text(track.duration > 0 ? "-" + Fmt.clock(max(track.duration - elapsed, 0)) : "--:--")
            if labelsBelow {
                VStack(spacing: 1) {
                    slider
                    HStack {
                        elapsedLabel
                        Spacer()
                        totalLabel
                    }
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.tertiary)
                }
            } else {
                HStack(spacing: 8) {
                    elapsedLabel.frame(minWidth: 30, alignment: .leading)
                    slider
                    totalLabel.frame(minWidth: 34, alignment: .trailing)
                }
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.tertiary)
            }
        }
    }
}

// MARK: - Transport

struct MediaTransportButton: View {
    let symbol: String
    var size: CGFloat = 16
    var frame: CGFloat = 30
    var tint: Color = Palette.text
    let action: () -> Void
    @State private var hover = false
    @State private var pressed = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace.downUp))
                .foregroundStyle(tint.opacity(hover ? 1 : 0.88))
                .frame(width: frame, height: frame)
                .background(Circle().fill(hover ? Palette.cardHover : .clear))
                .contentShape(Circle())
                .scaleEffect(pressed ? 0.88 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in withAnimation(.easeOut(duration: 0.08)) { pressed = true } }
            .onEnded { _ in withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { pressed = false } })
    }
}

struct MediaTransportControls: View {
    let track: NowPlayingTrack
    var scale: CGFloat = 1
    var body: some View {
        let s = NowPlayingService.shared
        HStack(spacing: 6 * scale) {
            MediaTransportButton(symbol: "backward.fill", size: 13 * scale, frame: 28 * scale) { s.previous() }
            MediaTransportButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 19 * scale, frame: 34 * scale) { s.togglePlayPause() }
            MediaTransportButton(symbol: "forward.fill", size: 13 * scale, frame: 28 * scale) { s.next() }
        }
    }
}

/// Shown when Crest has not been allowed to control a player.
struct MediaAutomationDeniedView: View {
    let source: MediaSource
    var compact = false
    var body: some View {
        EmptyStateView(
            symbol: "lock.shield",
            title: "Allow Crest to control \(source.displayName)",
            message: compact ? nil : "Turn on \(source.displayName) for Crest in System Settings › Privacy & Security › Automation.",
            actionTitle: "Open Settings",
            action: { NowPlayingService.shared.openAutomationSettings() })
    }
}

/// Nothing playing: quick launchers for whichever players are installed.
struct MediaNothingPlayingView: View {
    var compact = false
    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            Image(systemName: "music.note")
                .font(.system(size: compact ? 18 : 22, weight: .light))
                .foregroundStyle(Palette.tertiary)
            Text("Nothing playing")
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .foregroundStyle(Palette.text)
            if !compact {
                Text("Play something in Spotify or Music.")
                    .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
            }
            HStack(spacing: 6) {
                ForEach(MediaSource.allCases.filter(\.isInstalled), id: \.self) { src in
                    SecondaryButton(title: src.displayName) { NowPlayingService.shared.openSourceApp(src) }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
