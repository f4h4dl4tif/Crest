import SwiftUI
import AVFoundation
import AppKit

/// Owns the capture session. Runs only while the Mirror tab is on screen.
final class CameraController: ObservableObject {
    static let shared = CameraController()

    enum Access { case unknown, granted, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published private(set) var running = false
    @Published var selectedID: String? {
        didSet {
            guard selectedID != oldValue else { return }
            UserDefaults.standard.set(selectedID, forKey: "crest.mirror.camera")
            if running { configure() }
        }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "crest.camera")
    private var wanted = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        selectedID = UserDefaults.standard.string(forKey: "crest.mirror.camera")
        session.sessionPreset = .high
        let nc = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshDevices()
                if self?.running == true { self?.configure() }
            })
        }
        refreshAccess()
    }

    func refreshAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: access = .granted
        case .notDetermined: access = .unknown
        default: access = .denied
        }
    }

    func start() {
        wanted = true
        refreshAccess()
        switch access {
        case .granted:
            refreshDevices()
            configure()
        case .unknown:
            PanelCommands.shared.setHold(true)
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    PanelCommands.shared.setHold(false)
                    self.access = ok ? .granted : .denied
                    if ok && self.wanted { self.refreshDevices(); self.configure() }
                }
            }
        case .denied:
            break
        }
    }

    func stop() {
        wanted = false
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.running = false }
        }
    }

    private func refreshDevices() {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        types.append(.continuityCamera)
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        devices = found
        if let id = selectedID, found.contains(where: { $0.uniqueID == id }) { return }
        selectedID = (found.first { $0.deviceType == .builtInWideAngleCamera } ?? found.first)?.uniqueID
    }

    private var selectedDevice: AVCaptureDevice? {
        devices.first { $0.uniqueID == selectedID } ?? devices.first ?? AVCaptureDevice.default(for: .video)
    }

    private func configure() {
        guard let device = selectedDevice else { running = false; return }
        queue.async {
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            if let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input) {
                self.session.addInput(input)
            }
            self.session.commitConfiguration()
            guard self.wanted else { return }
            if !self.session.isRunning { self.session.startRunning() }
            let ok = self.session.isRunning
            DispatchQueue.main.async { self.running = ok && self.wanted }
        }
    }
}

struct MirrorToolView: View {
    @ObservedObject private var cam = CameraController.shared
    @AppStorage("crest.mirror.ring") private var lightRing = false
    @AppStorage("crest.mirror.ringLevel") private var ringLevel = 0.8
    @AppStorage("crest.mirror.flip") private var mirrored = true
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.gap) {
            preview
            sidebar.frame(width: 170)
        }
        .padding(.bottom, 4)
        .onAppear { cam.start() }
        .onDisappear { cam.stop() }
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card)
            switch cam.access {
            case .granted:
                if cam.devices.isEmpty && !cam.running {
                    EmptyStateView(symbol: "video.slash", title: "No camera found",
                                   message: "Connect a camera or open your MacBook's lid.")
                } else {
                    CameraPreview(session: cam.session, mirrored: mirrored)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                        .overlay(alignment: .topLeading) { liveBadge.padding(8) }
                        .opacity(cam.running ? 1 : 0.0)
                    if !cam.running {
                        ProgressView().controlSize(.small)
                    }
                }
            case .unknown:
                EmptyStateView(symbol: "camera", title: "Camera access",
                               message: "Allow camera access to check how you look before a call.",
                               actionTitle: "Allow") { cam.start() }
            case .denied:
                EmptyStateView(symbol: "video.slash.fill", title: "Camera access is off",
                               message: "Turn on Crest in Privacy & Security › Camera.",
                               actionTitle: "Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .overlay {
            if lightRing {
                RoundedRectangle(cornerRadius: Metrics.cardRadius + 4, style: .continuous)
                    .strokeBorder(Color.white.opacity(ringLevel), lineWidth: 9)
                    .shadow(color: Color(red: 1, green: 0.96, blue: 0.9).opacity(ringLevel), radius: 14)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var liveBadge: some View {
        HStack(spacing: 5) {
            Circle().fill(Palette.green).frame(width: 6, height: 6)
            Text("Camera on").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(.black.opacity(0.55)))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    toggleRow("Light ring", symbol: "circle.dashed", isOn: $lightRing)
                    if lightRing {
                        HStack(spacing: 5) {
                            Image(systemName: "sun.min").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                            Slider(value: $ringLevel, in: 0.25...1).controlSize(.mini).tint(Palette.yellow)
                            Image(systemName: "sun.max.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                        }
                    }
                    toggleRow("Mirror", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", isOn: $mirrored)
                }
            }
            if cam.devices.count > 1 {
                Menu {
                    ForEach(cam.devices, id: \.uniqueID) { d in
                        Button {
                            cam.selectedID = d.uniqueID
                        } label: {
                            if d.uniqueID == cam.selectedID { Label(d.localizedName, systemImage: "checkmark") } else { Text(d.localizedName) }
                        }
                    }
                } label: {
                    Label(cam.devices.first { $0.uniqueID == cam.selectedID }?.localizedName ?? "Camera", systemImage: "web.camera")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.card))
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary).padding(.top, 2)
                Text("The camera is on only while this tab is open. Nothing is recorded.")
                    .font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func toggleRow(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.secondary).frame(width: 14)
            Text(title).font(.system(size: 11.5)).foregroundStyle(Palette.text)
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }
}

/// AVCaptureVideoPreviewLayer hosted in an NSView.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    var mirrored: Bool

    func makeNSView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.setMirrored(mirrored)
        return v
    }

    func updateNSView(_ v: PreviewView, context: Context) {
        if v.previewLayer.session !== session { v.previewLayer.session = session }
        v.setMirrored(mirrored)
    }

    final class PreviewView: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()
        private var mirrored = true
        private var observation: NSKeyValueObservation?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(previewLayer)
            // The connection appears once the session has an input; apply mirroring then.
            observation = previewLayer.observe(\.connection, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.applyMirroring() }
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
            applyMirroring()
        }

        func setMirrored(_ m: Bool) {
            mirrored = m
            applyMirroring()
        }

        private func applyMirroring() {
            guard let c = previewLayer.connection, c.isVideoMirroringSupported else { return }
            if c.automaticallyAdjustsVideoMirroring { c.automaticallyAdjustsVideoMirroring = false }
            if c.isVideoMirrored != mirrored { c.isVideoMirrored = mirrored }
        }
    }
}
