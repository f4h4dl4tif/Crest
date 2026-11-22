import SwiftUI
import AppKit

/// Developer aid: `Crest --snapshot <dir> [tool…]` renders the open panel for each tool
/// (and the closed notch) to PNG files without showing any windows.
enum Snapshot {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 else { return false }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let only = Set(args.dropFirst(i + 2).compactMap(ToolID.init(rawValue:)))
        let wait = Double(ProcessInfo.processInfo.environment["CREST_SNAPSHOT_WAIT"] ?? "") ?? 2.5

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Services.startBackground()
        guard let screen = NSScreen.screens.first(where: \.hasNotch) ?? NSScreen.main else { return true }

        let tools = only.isEmpty ? ToolID.allCases : ToolID.allCases.filter(only.contains)
        var models: [(String, NotchViewModel)] = []
        for tool in tools {
            let vm = NotchViewModel(screen: screen)
            vm.selected = tool
            vm.setOpen(true)
            models.append((tool.rawValue, vm))
        }
        if only.isEmpty {
            let settingsVM = NotchViewModel(screen: screen)
            settingsVM.setOpen(true); settingsVM.showingSettings = true
            models.append(("settings", settingsVM))
            models.append(("closed", NotchViewModel(screen: screen)))
            let snapVM = NotchViewModel(screen: screen)
            snapVM.snapping = true; snapVM.snapZone = .leftHalf
            models.append(("snap", snapVM))
            let bannerVM = NotchViewModel(screen: screen)
            bannerVM.bannerActive = true
            models.append(("banner", bannerVM))
            if ProcessInfo.processInfo.environment["CREST_SNAP_NOBANNER"] == nil { LiveActivityCenter.shared.show(banner: .init(icon: .symbol("video.fill", Palette.green), title: "Design review",
                subtitle: "Starts at 14:00 · Work", trailing: "in 5 min", tint: Palette.green, actionTitle: "Join", action: {}, duration: 60)) }
            LiveActivityCenter.shared.show(hud: .init(symbol: "speaker.wave.2.fill", value: 0.6), for: 60)
            LiveActivityCenter.shared.privacy = [.microphone: "Zoom"]
        }

        // Host each view in an offscreen window so .task/.onAppear run and data can load.
        var windows: [NSWindow] = []
        for (_, vm) in models {
            let host = NSHostingView(rootView: NotchRootView().environmentObject(vm))
            host.frame = NSRect(origin: .zero, size: NotchViewModel.windowSize)
            let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: host.frame.width, height: host.frame.height),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = host
            w.backgroundColor = NSColor(white: 0.85, alpha: 1)
            w.orderBack(nil)
            windows.append(w)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            for ((name, _), w) in zip(models, windows) {
                guard let view = w.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent(name + ".png"))
                }
            }
            print("Snapshots written to \(dir.path)")
            exit(0)
        }
        NSApp.run()
        return true
    }
}
