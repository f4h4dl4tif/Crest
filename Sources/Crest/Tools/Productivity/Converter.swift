import SwiftUI
import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Formats

enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpeg, heic, tiff, webp, avif, pdf
    var id: String { rawValue }

    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        case .webp: "WebP"
        case .avif: "AVIF"
        case .pdf: "PDF"
        }
    }

    var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .tiff: .tiff
        case .webp: .webP
        case .avif: UTType("public.avif") ?? .image
        case .pdf: .pdf
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    var lossy: Bool { self == .jpeg || self == .heic || self == .webp || self == .avif }

    /// Formats this Mac's ImageIO can write (WebP/AVIF depend on the macOS version).
    static let available: [ImageFormat] = {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { $0 == .pdf || writable.contains($0.utType.identifier) }
    }()
}

enum ConverterDestination: String, CaseIterable {
    case original, downloads
    var title: String { self == .original ? "Next to originals" : "Downloads" }
}

// MARK: - Engine

enum ImageConverter {
    struct Options {
        var format: ImageFormat
        var quality: Double
        var maxDimension: Int?
        var destination: ConverterDestination
    }

    enum Failure: LocalizedError {
        case unreadable(String), unwritable(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let n): "Couldn't read \(n)"
            case .unwritable(let n): "Couldn't write \(n)"
            }
        }
    }

    static func outputFolder(for source: URL, _ dest: ConverterDestination) -> URL {
        switch dest {
        case .original:
            let dir = source.deletingLastPathComponent()
            return FileManager.default.isWritableFile(atPath: dir.path) ? dir : downloads
        case .downloads: return downloads
        }
    }

    static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    /// Decodes an image, honouring EXIF orientation, optionally scaled to fit `maxDimension`.
    static func loadImage(_ url: URL, maxDimension: Int?) -> (CGImage, CFDictionary?)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(w, h)
        let target = min(maxDimension ?? longest, longest > 0 ? longest : (maxDimension ?? 4096))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, target),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // Keep colour/metadata such as the colour profile, but drop orientation (already applied).
        var meta = props ?? [:]
        meta[kCGImagePropertyOrientation] = nil
        meta[kCGImagePropertyPixelWidth] = nil
        meta[kCGImagePropertyPixelHeight] = nil
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        return (img, meta as CFDictionary)
    }

    static func convert(_ url: URL, options: Options) throws -> URL {
        guard let (image, meta) = loadImage(url, maxDimension: options.maxDimension) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        let folder = outputFolder(for: url, options.destination)
        let base = url.deletingPathExtension().lastPathComponent
        let out = ProdFiles.unique(folder.appendingPathComponent(base).appendingPathExtension(options.format.fileExtension))
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, options.format.utType.identifier as CFString, 1, nil) else {
            throw Failure.unwritable(out.lastPathComponent)
        }
        var props = (meta as? [CFString: Any]) ?? [:]
        if options.format.lossy { props[kCGImageDestinationLossyCompressionQuality] = options.quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw Failure.unwritable(out.lastPathComponent)
        }
        return out
    }

    /// One page per image, in order, each page sized to its image (72 dpi points).
    static func makePDF(_ urls: [URL], options: Options, progress: (Int) -> Void) throws -> URL {
        let doc = PDFDocument()
        for (i, url) in urls.enumerated() {
            guard let (cg, _) = loadImage(url, maxDimension: options.maxDimension) else {
                throw Failure.unreadable(url.lastPathComponent)
            }
            var image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            // Re-encode as JPEG when a quality < 1 was chosen to keep PDFs small.
            if options.quality < 0.99,
               let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: options.quality]),
               let jpeg = NSImage(data: data) {
                jpeg.size = image.size
                image = jpeg
            }
            if let page = PDFPage(image: image) { doc.insert(page, at: doc.pageCount) }
            progress(i + 1)
        }
        guard let first = urls.first else { throw Failure.unreadable("images") }
        let folder = outputFolder(for: first, options.destination)
        let name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Combined Images"
        let out = ProdFiles.unique(folder.appendingPathComponent(name).appendingPathExtension("pdf"))
        guard doc.write(to: out) else { throw Failure.unwritable(out.lastPathComponent) }
        return out
    }
}

// MARK: - View model

final class ConverterModel: ObservableObject {
    @Published var inputs: [URL] = []
    @Published var format: ImageFormat {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "converter.format") }
    }
    @Published var quality: Double = 0.85
    @Published var resize = false
    @Published var maxDimension = 2048
    @Published var destination: ConverterDestination {
        didSet { UserDefaults.standard.set(destination.rawValue, forKey: "converter.destination") }
    }
    @Published var running = false
    @Published var done = 0
    @Published var outputs: [URL] = []
    @Published var errors: [String] = []
    @Published var finished = false

    static let dimensions = [512, 1024, 1600, 2048, 3000, 4096]

    init() {
        let f = ImageFormat(rawValue: UserDefaults.standard.string(forKey: "converter.format") ?? "") ?? .png
        format = ImageFormat.available.contains(f) ? f : .png
        destination = ConverterDestination(rawValue: UserDefaults.standard.string(forKey: "converter.destination") ?? "") ?? .original
    }

    var total: Int { inputs.count }

    func add(_ urls: [URL]) {
        let images = urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image)
        }
        let existing = Set(inputs)
        inputs.append(contentsOf: images.filter { !existing.contains($0) })
        finished = false
        outputs = []
        errors = []
    }

    func remove(_ url: URL) { inputs.removeAll { $0 == url }; finished = false }
    func clear() { inputs = []; outputs = []; errors = []; finished = false; done = 0 }

    func run() {
        guard !inputs.isEmpty, !running else { return }
        running = true
        finished = false
        done = 0
        outputs = []
        errors = []
        let urls = inputs
        let opts = ImageConverter.Options(format: format, quality: quality,
                                          maxDimension: resize ? maxDimension : nil, destination: destination)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var outs: [URL] = []
            var errs: [String] = []
            if opts.format == .pdf {
                do {
                    outs.append(try ImageConverter.makePDF(urls, options: opts) { n in
                        DispatchQueue.main.async { self?.done = n }
                    })
                } catch { errs.append(error.localizedDescription) }
            } else {
                for (i, url) in urls.enumerated() {
                    let accessing = url.startAccessingSecurityScopedResource()
                    do { outs.append(try ImageConverter.convert(url, options: opts)) }
                    catch { errs.append(error.localizedDescription) }
                    if accessing { url.stopAccessingSecurityScopedResource() }
                    DispatchQueue.main.async { self?.done = i + 1 }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.done = urls.count
                self.outputs = outs
                self.errors = errs
                self.running = false
                withAnimation(.snappy) { self.finished = true }
                if !outs.isEmpty { ProdFiles.reveal(outs) }
            }
        }
    }
}

// MARK: - View

struct ConverterToolView: View {
    @StateObject private var model = ConverterModel()
    @State private var dropTargeted = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            inputArea
            settings.frame(width: 236)
        }
        .padding(.bottom, 4)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            ProdFiles.loadURLs(providers) { model.add($0) }
            return true
        }
    }

    // MARK: Inputs

    @ViewBuilder private var inputArea: some View {
        Group {
            if model.inputs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 24, weight: .light))
                        .foregroundStyle(dropTargeted ? Palette.accent : Palette.tertiary)
                    Text("Drop images here").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("PNG, JPEG, HEIC, TIFF, WebP, GIF, RAW…").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    SecondaryButton(title: "Choose Images…", symbol: "plus") { choose() }.padding(.top, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    HStack {
                        Text("\(model.inputs.count) \(model.inputs.count == 1 ? "image" : "images")")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                        if model.format == .pdf {
                            Text("· pages in this order").font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                        }
                        Spacer()
                        IconButton(symbol: "plus", size: 22, help: "Add images") { choose() }
                        IconButton(symbol: "xmark", size: 22, help: "Clear") { model.clear() }
                            .disabled(model.running)
                    }
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74, maximum: 92), spacing: 8)], spacing: 8) {
                            ForEach(Array(model.inputs.enumerated()), id: \.element) { idx, url in
                                ConverterThumb(url: url, index: model.format == .pdf ? idx + 1 : nil) {
                                    model.remove(url)
                                }
                            }
                        }
                        .padding(2)
                    }
                }
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(dropTargeted ? Palette.accent : Color.white.opacity(model.inputs.isEmpty ? 0.16 : 0),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(dropTargeted ? Palette.accent.opacity(0.08) : Palette.card.opacity(model.inputs.isEmpty ? 0.4 : 1)))
        )
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Convert to")
            FlowChips(formats: ImageFormat.available, selection: $model.format)

            if model.format.lossy || model.format == .pdf {
                HStack(spacing: 8) {
                    Text("Quality").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                    Slider(value: $model.quality, in: 0.3...1).controlSize(.mini).tint(Palette.accent)
                    Text("\(Int(model.quality * 100))%").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(Palette.text).frame(width: 34, alignment: .trailing)
                }
            }

            HStack(spacing: 8) {
                Toggle(isOn: $model.resize) {
                    Text("Resize to").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                }
                .toggleStyle(.checkbox).controlSize(.small)
                Spacer()
                Menu {
                    ForEach(ConverterModel.dimensions, id: \.self) { d in
                        Button("\(d) px") { model.maxDimension = d; model.resize = true }
                    }
                } label: {
                    Text("\(model.maxDimension) px max").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.resize ? Palette.text : Palette.tertiary)
                }
                .menuStyle(.borderlessButton).fixedSize()
            }

            HStack(spacing: 8) {
                Text("Save to").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                Spacer()
                PillTabs(selection: $model.destination,
                         options: [(.original, "Originals"), (.downloads, "Downloads")], compact: true)
            }

            Spacer(minLength: 0)
            status
            HStack {
                Spacer()
                PrimaryButton(title: model.running ? "Converting…" : (model.format == .pdf ? "Create PDF" : "Convert"),
                              symbol: model.format == .pdf ? "doc.richtext" : "arrow.triangle.2.circlepath",
                              disabled: model.inputs.isEmpty || model.running) {
                    model.run()
                }
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
    }

    @ViewBuilder private var status: some View {
        if model.running {
            VStack(alignment: .leading, spacing: 4) {
                ProgressBar(value: Double(model.done) / Double(max(model.total, 1)))
                Text("\(model.done) of \(model.total)").font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(Palette.tertiary)
            }
        } else if model.finished {
            VStack(alignment: .leading, spacing: 3) {
                if !model.outputs.isEmpty {
                    Button {
                        ProdFiles.reveal(model.outputs)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                            Text(model.format == .pdf ? "Saved \(model.outputs[0].lastPathComponent)"
                                 : "Converted \(model.outputs.count) \(model.outputs.count == 1 ? "image" : "images")")
                                .foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                            Text("Show").foregroundStyle(Palette.accent)
                        }
                        .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                }
                if let err = model.errors.first {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.orange)
                        Text(model.errors.count > 1 ? "\(err) (+\(model.errors.count - 1) more)" : err)
                            .foregroundStyle(Palette.secondary).lineLimit(2)
                    }
                    .font(.system(size: 10.5))
                }
            }
            .transition(.opacity)
        }
    }

    private func choose() {
        model.add(ProdFiles.chooseFiles(types: [.image], prompt: "Add"))
    }
}

private struct FlowChips: View {
    let formats: [ImageFormat]
    @Binding var selection: ImageFormat
    var body: some View {
        let rows = stride(from: 0, to: formats.count, by: 4).map { Array(formats[$0..<min($0 + 4, formats.count)]) }
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 5) {
                    ForEach(rows[r]) { f in
                        ProdChip(title: f.title, selected: selection == f) {
                            withAnimation(.snappy(duration: 0.2)) { selection = f }
                        }
                    }
                }
            }
        }
    }
}

private struct ConverterThumb: View {
    let url: URL
    let index: Int?
    let onRemove: () -> Void
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Palette.card
                }
            }
            .frame(width: 62, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .topLeading) {
                if let index {
                    Text("\(index)").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Palette.accent))
                        .offset(x: -4, y: -4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if hover {
                    Button(action: onRemove) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 5, y: -5)
                }
            }
            Text(url.lastPathComponent).font(.system(size: 9.5)).foregroundStyle(Palette.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .onHover { hover = $0 }
        .help(url.path)
        .task(id: url) {
            let u = url
            let img = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let (cg, _) = ImageConverter.loadImage(u, maxDimension: 160) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            image = img
        }
    }
}
