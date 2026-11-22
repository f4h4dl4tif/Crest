import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - Model

struct ShelfItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var fileName: String          // name inside Store.folder("Shelf")
    var originalPath: String
    var added = Date()
    var size: Int64 = 0
    var isDirectory = false

    var url: URL { ShelfStore.shared.folder.appendingPathComponent(fileName) }
    var displayName: String { fileName }
}

enum ShelfRetention: String, Codable, CaseIterable, Identifiable {
    case hour, day, week, forever
    var id: String { rawValue }
    var seconds: TimeInterval? {
        switch self {
        case .hour: 3600
        case .day: 86400
        case .week: 7 * 86400
        case .forever: nil
        }
    }
    var title: String {
        switch self {
        case .hour: "1 hour"
        case .day: "1 day"
        case .week: "1 week"
        case .forever: "Forever"
        }
    }
    var hint: String {
        switch self {
        case .hour: "Kept for an hour"
        case .day: "Kept for a day"
        case .week: "Kept for a week"
        case .forever: "Kept until removed"
        }
    }
}

// MARK: - Store

final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    @Published private(set) var items: [ShelfItem] = []
    @Published private(set) var copying = 0
    @Published var retention: ShelfRetention {
        didSet {
            UserDefaults.standard.set(retention.rawValue, forKey: "shelf.retention")
            cleanup()
        }
    }

    let folder = Store.folder("Shelf")
    private var timer: Timer?
    private let io = DispatchQueue(label: "crest.shelf.io", qos: .userInitiated)
    let thumbnails: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    private init() {
        retention = ShelfRetention(rawValue: UserDefaults.standard.string(forKey: "shelf.retention") ?? "") ?? .day
        let saved = Store.load([ShelfItem].self, from: "shelf") ?? []
        // Drop entries whose files have disappeared.
        items = saved.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.fileName).path) }
    }

    func startCleanup() {
        cleanup()
        removeOrphans()
        timer?.invalidate()
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.cleanup() }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Copies files into the shelf folder so they survive the originals moving.
    func add(_ urls: [URL]) {
        let folder = self.folder
        let incoming = urls.filter { $0.isFileURL }
        guard !incoming.isEmpty else { return }
        copying += incoming.count
        io.async { [weak self] in
            var added: [ShelfItem] = []
            let fm = FileManager.default
            for src in incoming {
                // Already on the shelf? Just bump it.
                if src.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path { continue }
                let dest = ProdFiles.unique(folder.appendingPathComponent(src.lastPathComponent))
                let accessing = src.startAccessingSecurityScopedResource()
                defer { if accessing { src.stopAccessingSecurityScopedResource() } }
                do {
                    try fm.copyItem(at: src, to: dest)
                    let values = try? dest.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey])
                    let isDir = values?.isDirectory ?? false
                    let size = isDir ? Self.directorySize(dest) : Int64(values?.fileSize ?? 0)
                    added.append(ShelfItem(fileName: dest.lastPathComponent, originalPath: src.path,
                                           size: size, isDirectory: isDir))
                } catch {
                    NSLog("Crest Shelf: couldn't copy \(src.path): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.copying = max(0, self.copying - incoming.count)
                guard !added.isEmpty else { return }
                withAnimation(.snappy(duration: 0.25)) { self.items.insert(contentsOf: added, at: 0) }
                self.save()
            }
        }
    }

    func remove(_ item: ShelfItem) { remove([item]) }

    func remove(_ list: [ShelfItem]) {
        let ids = Set(list.map(\.id))
        withAnimation(.snappy(duration: 0.22)) { items.removeAll { ids.contains($0.id) } }
        for item in list {
            thumbnails.removeObject(forKey: item.fileName as NSString)
            let url = item.url
            io.async { try? FileManager.default.removeItem(at: url) }
        }
        save()
    }

    func removeAll() { remove(items) }

    func cleanup() {
        guard let window = retention.seconds else { return }
        let cutoff = Date().addingTimeInterval(-window)
        let expired = items.filter { $0.added < cutoff }
        if !expired.isEmpty { remove(expired) }
    }

    /// Removes files in the folder that no item points to (e.g. after a crash mid-copy).
    private func removeOrphans() {
        let known = Set(items.map(\.fileName))
        let folder = self.folder
        io.async {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names where !known.contains(name) && name != ".DS_Store" {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    private func save() { Store.save(items, to: "shelf") }

    private static func directorySize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: Thumbnails

    func thumbnail(for item: ShelfItem, size: CGFloat, done: @escaping (NSImage) -> Void) {
        let key = item.fileName as NSString
        if let hit = thumbnails.object(forKey: key) { done(hit); return }
        let url = item.url
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                               scale: scale, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            let image = rep?.nsImage ?? NSWorkspace.shared.icon(forFile: url.path)
            DispatchQueue.main.async {
                self?.thumbnails.setObject(image, forKey: key)
                done(image)
            }
        }
    }
}

// MARK: - View

struct ShelfToolView: View {
    @ObservedObject private var store = ShelfStore.shared
    @StateObject private var toast = ToastModel()
    @State private var selection: Set<UUID> = []
    @State private var optionHeld = false
    @State private var dropTargeted = false
    @State private var modifierTimer: Timer?
    private let shareAnchor = ViewAnchor()

    private var selectedItems: [ShelfItem] {
        selection.isEmpty ? store.items : store.items.filter { selection.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 8) {
            if store.items.isEmpty && store.copying == 0 {
                dropZone
            } else {
                toolbar
                grid
            }
        }
        .padding(.bottom, 4)
        .overlay {
            if dropTargeted && !store.items.isEmpty {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: Metrics.cardRadius).fill(Palette.accent.opacity(0.08)))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            ProdFiles.loadURLs(providers) { store.add($0) }
            return true
        }
        .toast(toast)
        .onAppear {
            store.cleanup()
            let t = Timer(timeInterval: 0.12, repeats: true) { _ in
                let held = NSEvent.modifierFlags.contains(.option)
                if held != optionHeld { withAnimation(.easeOut(duration: 0.12)) { optionHeld = held } }
            }
            RunLoop.main.add(t, forMode: .common)
            modifierTimer = t
        }
        .onDisappear { modifierTimer?.invalidate(); modifierTimer = nil }
        .onChange(of: store.items) { _, items in
            let ids = Set(items.map(\.id))
            selection = selection.intersection(ids)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(dropTargeted ? Palette.accent : Palette.tertiary)
            Text("Drop files here").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
            Text("Park files here, then drag them out or AirDrop them. \(store.retention.hint).")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 340)
            HStack(spacing: 8) {
                SecondaryButton(title: "Choose Files…", symbol: "plus") {
                    let urls = ProdFiles.chooseFiles(types: [.item], prompt: "Add to Shelf")
                    store.add(urls)
                }
                retentionMenu
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(dropTargeted ? Palette.accent : Color.white.opacity(0.16),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(dropTargeted ? Palette.accent.opacity(0.08) : Color.white.opacity(0.02)))
        )
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(summary).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                Text(optionHeld ? "Click a file to remove it" : "\(store.retention.hint) · Hold ⌥ to remove")
                    .font(.system(size: 10.5)).foregroundStyle(optionHeld ? Palette.red : Palette.tertiary)
            }
            Spacer()
            if store.copying > 0 {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            }
            PrimaryButton(title: "AirDrop", symbol: "dot.radiowaves.left.and.right") { airDrop() }
                .help(selection.isEmpty ? "AirDrop all files" : "AirDrop selected files")
            IconButton(symbol: "square.and.arrow.up", size: 26, help: "Share") {
                SharePresenter.shared.show(selectedItems.map(\.url), from: shareAnchor)
            }
            .background(AnchorReader(anchor: shareAnchor))
            Menu {
                Button("Show in Finder") { ProdFiles.reveal(selectedItems.map(\.url)) }
                Button("Add Files…") { store.add(ProdFiles.chooseFiles(types: [.item], prompt: "Add to Shelf")) }
                if !selection.isEmpty {
                    Button("Deselect All") { selection.removeAll() }
                } else {
                    Button("Select All") { selection = Set(store.items.map(\.id)) }
                }
                Divider()
                Picker("Keep Files For", selection: $store.retention) {
                    ForEach(ShelfRetention.allCases) { Text($0.title).tag($0) }
                }
                Divider()
                if !selection.isEmpty {
                    Button("Remove Selected") { store.remove(selectedItems); selection.removeAll() }
                }
                Button("Clear Shelf") { store.removeAll(); selection.removeAll() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Palette.card))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var retentionMenu: some View {
        Menu {
            Picker("Keep Files For", selection: $store.retention) {
                ForEach(ShelfRetention.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 10.5, weight: .semibold))
                Text("Keep: \(store.retention.title)").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Palette.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var summary: String {
        let total = store.items.reduce(Int64(0)) { $0 + $1.size }
        let count = store.items.count
        let base = "\(count) \(count == 1 ? "file" : "files") · \(Fmt.bytes(Double(total)))"
        return selection.isEmpty ? base : "\(selection.count) selected · \(base)"
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 100), spacing: 8)], spacing: 8) {
                ForEach(store.items) { item in
                    ShelfTile(item: item, selected: selection.contains(item.id), removing: optionHeld)
                        .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
                        .simultaneousGesture(TapGesture().onEnded { tap(item) })
                        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                        .contextMenu { menu(for: item) }
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .padding(.vertical, 2)
        }
        .contentShape(Rectangle())
    }

    private func tap(_ item: ShelfItem) {
        if NSEvent.modifierFlags.contains(.option) {
            store.remove(item)
            selection.remove(item.id)
            return
        }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    @ViewBuilder private func menu(for item: ShelfItem) -> some View {
        Button("Open") { NSWorkspace.shared.open(item.url) }
        Button("Show in Finder") { ProdFiles.reveal([item.url]) }
        Button("AirDrop") { send([item.url]) }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item.url as NSURL])
            ClipboardStore.markOwnWrite()
            toast.show("Copied \(item.displayName)")
        }
        if FileManager.default.fileExists(atPath: item.originalPath) {
            Button("Show Original") { ProdFiles.reveal([URL(fileURLWithPath: item.originalPath)]) }
        }
        Divider()
        Button("Remove from Shelf", role: .destructive) { store.remove(item); selection.remove(item.id) }
    }

    private func airDrop() { send(selectedItems.map(\.url)) }

    private func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            toast.show("AirDrop isn't available", symbol: "exclamationmark.triangle.fill", tint: Palette.orange)
            return
        }
        PanelCommands.shared.setHold(true)
        service.perform(withItems: urls)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { PanelCommands.shared.setHold(false) }
    }
}

private struct ShelfTile: View {
    let item: ShelfItem
    let selected: Bool
    let removing: Bool
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 52, height: 52)
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .overlay(alignment: .topTrailing) {
                if removing {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Palette.red)
                        .offset(x: 8, y: -6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            Text(item.displayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(selected ? Color.white : Palette.text.opacity(0.9))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Palette.accent.opacity(0.9) : .clear))
            Text(Fmt.bytes(Double(item.size)))
                .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary)
        }
        .padding(.vertical, 7).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Metrics.smallRadius + 2, style: .continuous)
                .fill(selected ? Palette.accent.opacity(0.18) : (hover ? Palette.cardHover : Palette.card.opacity(0.55)))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help("\(item.displayName)\nDrag out to move it elsewhere · ⌥-click to remove")
        .onAppear {
            ShelfStore.shared.thumbnail(for: item, size: 104) { image = $0 }
        }
    }
}
