import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import AVFoundation

// MARK: - Service

final class CaptureService: ObservableObject {
    static let shared = CaptureService()

    enum Mode { case area, window, screen }

    struct Settings: Codable, Equatable {
        var folderPath: String?
        var toClipboard = false
        var delay = 0
        var systemAudio = false
        var microphone = false
        var showCursor = true
        var displayID: UInt32?   // nil = the display under the pointer
    }

    @Published var settings: Settings { didSet { if settings != oldValue { Store.save(settings, to: "capture") } } }
    @Published private(set) var recents: [URL] = []
    @Published private(set) var busy = false

    private init() {
        settings = Store.load(Settings.self, from: "capture") ?? Settings()
        let saved = Store.load([String].self, from: "capture-recents") ?? []
        recents = saved.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static let defaultFolder: URL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")

    var folder: URL {
        if let p = settings.folderPath { return URL(fileURLWithPath: p, isDirectory: true) }
        return Self.defaultFolder
    }

    var folderName: String { FileManager.default.displayName(atPath: folder.path) }

    // MARK: Screenshots

    func screenshot(_ mode: Mode) {
        guard !busy else { return }
        busy = true
        let settings = self.settings
        let url = settings.toClipboard ? nil : nextURL(kind: "Screenshot", ext: "png")
        var args: [String] = []
        switch mode {
        case .area: args += ["-i", "-s"]
        case .window: args += ["-i", "-W"]
        case .screen:
            if let index = displayIndex(for: targetDisplay()) { args += ["-D", "\(index)"] }
            if settings.showCursor { args.append("-C") }
        }
        if settings.delay > 0 { args += ["-T", "\(settings.delay)"] }
        if let url { args.append(url.path) } else { args.insert("-c", at: 0) }

        // Get the notch out of the shot first.
        PanelCommands.shared.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Shell.run("/usr/sbin/screencapture", args)
                DispatchQueue.main.async {
                    self.busy = false
                    if let url {
                        if FileManager.default.fileExists(atPath: url.path) { self.didSave(url) }
                    } else if result.status == 0 {
                        LiveActivityCenter.shared.show(flash: .init(symbol: "doc.on.clipboard.fill", tint: Palette.accent, text: "Copied"), for: 2.5)
                    }
                }
            }
        }
    }

    // MARK: Recording

    func toggleRecording() {
        let rec = ScreenRecorder.shared
        if rec.isRecording {
            rec.stop { url in if let url { self.didSave(url) } }
            return
        }
        let url = nextURL(kind: "Recording", ext: "mov")
        let s = settings
        if s.microphone { requestMicIfNeeded() }
        PanelCommands.shared.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            rec.start(displayID: self.targetDisplay(), systemAudio: s.systemAudio, microphone: s.microphone,
                      showCursor: s.showCursor, to: url)
        }
    }

    private func requestMicIfNeeded() {
        if AVCaptureDeviceAuthorization.status == .notDetermined { AVCaptureDeviceAuthorization.request() }
    }

    // MARK: Files

    func didSave(_ url: URL) {
        recents.removeAll { $0 == url }
        recents.insert(url, at: 0)
        if recents.count > 20 { recents = Array(recents.prefix(20)) }
        Store.save(recents.map(\.path), to: "capture-recents")
        let isMovie = url.pathExtension.lowercased() == "mov"
        LiveActivityCenter.shared.show(flash: .init(symbol: isMovie ? "video.fill" : "photo.fill", tint: Palette.green, text: "Saved"), for: 2.5)
    }

    func pruneMissing() {
        let before = recents.count
        recents = recents.filter { FileManager.default.fileExists(atPath: $0.path) }
        if recents.count != before { Store.save(recents.map(\.path), to: "capture-recents") }
    }

    func remove(_ url: URL) {
        recents.removeAll { $0 == url }
        Store.save(recents.map(\.path), to: "capture-recents")
    }

    func trash(_ url: URL) {
        NSWorkspace.shared.recycle([url]) { _, _ in }
        remove(url)
    }

    func copy(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if url.pathExtension.lowercased() != "mov", let img = NSImage(contentsOf: url) {
            pb.writeObjects([url as NSURL, img])
        } else {
            pb.writeObjects([url as NSURL])
        }
    }

    func chooseFolder() {
        // The notch sits above normal windows, so get it out of the way first.
        PanelCommands.shared.close()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should Crest save screenshots and recordings?"
        panel.directoryURL = folder
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { resp in
            if resp == .OK, let url = panel.url {
                self.settings.folderPath = url.path
                self.settings.toClipboard = false
            }
        }
    }

    private func nextURL(kind: String, ext: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Crest \(kind) \(f.string(from: Date()))"
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    // MARK: Displays

    func targetDisplay() -> CGDirectDisplayID {
        if let id = settings.displayID, NSScreen.screens.contains(where: { $0.displayID == id }) { return id }
        let mouse = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.displayID ?? CGMainDisplayID()
    }

    /// screencapture's -D index is 1-based in the active display list order.
    private func displayIndex(for id: CGDirectDisplayID) -> Int? {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.firstIndex(of: id).map { $0 + 1 }
    }
}

private enum AVCaptureDeviceAuthorization {
    static var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static func request() { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
}

// MARK: - Thumbnails

private final class CaptureThumbnails: ObservableObject {
    static let shared = CaptureThumbnails()
    @Published private(set) var images: [URL: NSImage] = [:]
    private var pending: Set<URL> = []

    func image(for url: URL) -> NSImage? {
        if let img = images[url] { return img }
        load(url)
        return nil
    }

    private func load(_ url: URL) {
        guard !pending.contains(url) else { return }
        pending.insert(url)
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 240, height: 150),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            DispatchQueue.main.async {
                self.pending.remove(url)
                if let rep { self.images[url] = rep.nsImage }
            }
        }
    }
}

// MARK: - View

struct CaptureToolView: View {
    @ObservedObject private var svc = CaptureService.shared
    @ObservedObject private var rec = ScreenRecorder.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CaptureTile(symbol: "rectangle.dashed", title: "Area", subtitle: "Drag to select") { svc.screenshot(.area) }
                CaptureTile(symbol: "macwindow", title: "Window", subtitle: "Click a window") { svc.screenshot(.window) }
                CaptureTile(symbol: "display", title: "Full screen", subtitle: displayName) { svc.screenshot(.screen) }
                recordTile
            }
            .frame(height: 74)
            .disabled(svc.busy)

            optionsBar

            if let err = rec.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.orange)
                    Text(err).foregroundStyle(Palette.secondary).lineLimit(1)
                    Spacer()
                    if rec.needsPermission {
                        SecondaryButton(title: "Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    IconButton(symbol: "xmark", size: 20) { rec.errorMessage = nil }
                }
                .font(.system(size: 11))
            }

            recentsStrip
        }
        .padding(.bottom, 4)
        .onAppear { svc.pruneMissing() }
    }

    private var displayName: String {
        guard NSScreen.screens.count > 1 else { return "Whole display" }
        if let id = svc.settings.displayID, let s = NSScreen.screens.first(where: { $0.displayID == id }) { return s.localizedName }
        return "Display under pointer"
    }

    private var recordTile: some View {
        Button { svc.toggleRecording() } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Image(systemName: rec.isRecording ? "stop.fill" : "record.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(rec.isRecording ? .white : Palette.red)
                    Spacer()
                    if rec.isStarting { ProgressView().controlSize(.mini) }
                }
                Spacer(minLength: 0)
                if rec.isRecording, let start = rec.startDate {
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        Text(Fmt.clock(ctx.date.timeIntervalSince(start)))
                            .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    Text("Click to stop").font(.system(size: 10)).foregroundStyle(.white.opacity(0.75))
                } else {
                    Text("Record").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(recordSubtitle).font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(rec.isRecording ? Palette.red.opacity(0.85) : Palette.card))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .disabled(rec.isStarting)
    }

    private var recordSubtitle: String {
        var parts: [String] = []
        if svc.settings.systemAudio { parts.append("sound") }
        if svc.settings.microphone { parts.append("mic") }
        return parts.isEmpty ? "Screen to .mov" : "Screen + " + parts.joined(separator: " + ")
    }

    private var optionsBar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach([0, 3, 5, 10], id: \.self) { d in
                    Button(d == 0 ? "No delay" : "\(d) seconds") { svc.settings.delay = d }
                }
            } label: {
                chip(symbol: "timer", text: svc.settings.delay == 0 ? "No delay" : "\(svc.settings.delay)s delay")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()

            Menu {
                Button { svc.settings.toClipboard = false } label: {
                    Label("Save to \(svc.folderName)", systemImage: svc.settings.toClipboard ? "folder" : "checkmark")
                }
                Button { svc.settings.toClipboard = true } label: {
                    Label("Copy to clipboard", systemImage: svc.settings.toClipboard ? "checkmark" : "doc.on.clipboard")
                }
                Divider()
                Button("Choose folder…") { svc.chooseFolder() }
                Button("Show folder in Finder") { NSWorkspace.shared.open(svc.folder) }
                if svc.settings.folderPath != nil {
                    Button("Reset to Desktop") { svc.settings.folderPath = nil }
                }
            } label: {
                chip(symbol: svc.settings.toClipboard ? "doc.on.clipboard" : "folder",
                     text: svc.settings.toClipboard ? "Clipboard" : svc.folderName)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()

            if NSScreen.screens.count > 1 {
                Menu {
                    Button("Display under pointer") { svc.settings.displayID = nil }
                    Divider()
                    ForEach(NSScreen.screens, id: \.displayID) { s in
                        Button(s.localizedName) { svc.settings.displayID = s.displayID }
                    }
                } label: {
                    chip(symbol: "display.2", text: "Display")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }

            Spacer(minLength: 4)

            toggleChip(symbol: "cursorarrow", on: svc.settings.showCursor, help: "Show the pointer in full-screen shots and recordings") {
                svc.settings.showCursor.toggle()
            }
            toggleChip(symbol: "speaker.wave.2.fill", on: svc.settings.systemAudio, help: "Record system audio") {
                svc.settings.systemAudio.toggle()
            }
            if #available(macOS 15.0, *) {
                toggleChip(symbol: "mic.fill", on: svc.settings.microphone, help: "Record the microphone") {
                    svc.settings.microphone.toggle()
                }
            }
        }
        .disabled(rec.isRecording)
    }

    private func chip(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Palette.tertiary)
        }
        .foregroundStyle(Palette.text.opacity(0.85))
        .padding(.horizontal, 9).padding(.vertical, 4.5)
        .background(Capsule().fill(Palette.card))
    }

    private func toggleChip(symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(on ? Palette.text : Palette.tertiary)
                .frame(width: 28, height: 22)
                .background(Capsule().fill(on ? Palette.accent.opacity(0.75) : Palette.card))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder private var recentsStrip: some View {
        if svc.recents.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 16, weight: .light)).foregroundStyle(Palette.tertiary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("No captures yet").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("Screenshots and recordings you take here show up for quick drag and drop.")
                        .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Color.white.opacity(0.03)))
        } else {
            GeometryReader { geo in
                let h = geo.size.height
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(svc.recents, id: \.self) { url in
                            RecentCaptureItem(url: url, height: h)
                        }
                    }
                }
            }
        }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

private struct CaptureTile: View {
    let symbol: String
    let title: String
    let subtitle: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Palette.text)
                Spacer(minLength: 0)
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(Palette.tertiary).lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(hover ? Palette.cardHover : Palette.card))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hover = $0 }
    }
}

private struct RecentCaptureItem: View {
    let url: URL
    let height: CGFloat
    @ObservedObject private var thumbs = CaptureThumbnails.shared
    @State private var hover = false

    var body: some View {
        let isMovie = url.pathExtension.lowercased() == "mov"
        let thumbH = max(40, height - 18)
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.card)
                if let img = thumbs.image(for: url) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: isMovie ? "film" : "photo").foregroundStyle(Palette.tertiary)
                }
                if isMovie {
                    Image(systemName: "play.circle.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 3)
                }
            }
            .frame(width: thumbH * 1.6, height: thumbH)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(hover ? Palette.accent : Palette.stroke, lineWidth: hover ? 1.5 : 1))
            Text(label).font(.system(size: 10)).foregroundStyle(hover ? Palette.text : Palette.secondary).lineLimit(1)
                .frame(width: thumbH * 1.6, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL) }
        .help(url.lastPathComponent)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy") { CaptureService.shared.copy(url) }
            Divider()
            Button("Remove from list") { CaptureService.shared.remove(url) }
            Button("Move to Trash") { CaptureService.shared.trash(url) }
        }
    }

    private var label: String {
        let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let kind = url.pathExtension.lowercased() == "mov" ? "Recording" : "Screenshot"
        return "\(kind) · \(Fmt.age(date))"
    }
}
