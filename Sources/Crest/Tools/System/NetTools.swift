import Foundation
import AppKit
import SystemConfiguration
import CoreWLAN
import Darwin

/// Network diagnostics for Stats → Network: ping, speed test (networkQuality), VPN and
/// connection details. All slow work runs off the main thread; results publish on main.
final class NetworkTools: ObservableObject {
    static let shared = NetworkTools()

    // MARK: - Ping

    enum PingTarget: String, CaseIterable, Identifiable {
        case cloudflare, google, gateway, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cloudflare: "Cloudflare · 1.1.1.1"
            case .google: "Google · 8.8.8.8"
            case .gateway: "Router (gateway)"
            case .custom: "Custom host"
            }
        }
    }

    struct PingResult: Equatable {
        var host: String
        var sent: Int
        var received: Int
        var loss: Double            // 0...1
        var min: Double?
        var avg: Double?
        var max: Double?
        var stddev: Double?
        var date = Date()
    }

    @Published var pingTarget: PingTarget {
        didSet {
            guard pingTarget != oldValue else { return }
            UserDefaults.standard.set(pingTarget.rawValue, forKey: "net.ping.target")
            targetChanged()
        }
    }
    @Published var customHost: String {
        didSet { UserDefaults.standard.set(customHost, forKey: "net.ping.custom") }
    }
    @Published var liveMode: Bool {
        didSet {
            guard liveMode != oldValue else { return }
            UserDefaults.standard.set(liveMode, forKey: "net.ping.live")
            updateTimers()
            if liveMode && pingWatchers > 0 { runPing() }
        }
    }
    @Published private(set) var ping: PingResult?
    @Published private(set) var pingError: String?
    @Published private(set) var pinging = false
    /// Recent average latencies (ms), oldest first.
    @Published private(set) var pingHistory: [Double] = []
    static let pingHistoryLength = 24

    // MARK: - Speed test

    struct SpeedResult: Codable, Equatable {
        var download: Double        // bits per second
        var upload: Double?         // bits per second
        var rpm: Double?            // round trips per minute under load
        var baseRTT: Double?        // ms
        var interface: String?
        var date: Date
    }

    enum SpeedState: Equatable {
        case idle
        case running(started: Date)
        case failed(String)
    }

    static let speedToolPath = "/usr/bin/networkQuality"
    /// Typical networkQuality run time, for the progress estimate.
    static let speedExpectedDuration: TimeInterval = 25

    let speedAvailable = FileManager.default.isExecutableFile(atPath: NetworkTools.speedToolPath)
    @Published private(set) var speedState: SpeedState = .idle
    @Published private(set) var lastSpeed: SpeedResult?
    private var speedProcess: Process?

    // MARK: - Connection

    struct VPNStatus: Equatable {
        var active: Bool
        var name: String?
        var interface: String?
    }

    enum LinkKind: String { case wifi = "Wi-Fi", ethernet = "Ethernet", cellular = "Cellular", vpn = "VPN", other = "Network", offline = "Offline" }

    @Published private(set) var vpn: VPNStatus?
    @Published private(set) var wifiSSID: String?
    @Published private(set) var linkKind: LinkKind?
    @Published private(set) var primaryInterface: String?
    @Published private(set) var localIP: String?
    @Published private(set) var gateway: String?
    @Published private(set) var publicIP: String?
    @Published private(set) var publicIPLoading = false
    @Published private(set) var publicIPError: String?

    // MARK: - Lifecycle

    private let queue = DispatchQueue(label: "crest.net", qos: .userInitiated, attributes: .concurrent)
    private var pingWatchers = 0
    private var connectionWatchers = 0
    private var liveTimer: Timer?
    private var connectionTimer: Timer?
    private var refreshingConnection = false

    private init() {
        let d = UserDefaults.standard
        pingTarget = PingTarget(rawValue: d.string(forKey: "net.ping.target") ?? "") ?? .cloudflare
        customHost = d.string(forKey: "net.ping.custom") ?? ""
        liveMode = d.bool(forKey: "net.ping.live")
        lastSpeed = Store.load(SpeedResult.self, from: "speedtest")
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.speedProcess?.terminate()
        }
    }

    /// Network tab visible: enables live ping and periodic connection refresh.
    func startWatchingPing() {
        pingWatchers += 1
        if pingWatchers == 1 {
            updateTimers()
            if liveMode || ping == nil { runPing() }
        }
    }

    func stopWatchingPing() {
        pingWatchers = max(0, pingWatchers - 1)
        if pingWatchers == 0 { updateTimers() }
    }

    /// Stats visible: keeps VPN / Wi-Fi / IP details fresh (every 10 s).
    func startWatchingConnection() {
        connectionWatchers += 1
        if connectionWatchers == 1 {
            refreshConnection()
            updateTimers()
        }
    }

    func stopWatchingConnection() {
        connectionWatchers = max(0, connectionWatchers - 1)
        if connectionWatchers == 0 { updateTimers() }
    }

    private func updateTimers() {
        let wantLive = liveMode && pingWatchers > 0
        if wantLive, liveTimer == nil {
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.runPing() }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            liveTimer = t
        } else if !wantLive {
            liveTimer?.invalidate()
            liveTimer = nil
        }
        let wantConn = connectionWatchers > 0
        if wantConn, connectionTimer == nil {
            let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.refreshConnection() }
            t.tolerance = 2
            RunLoop.main.add(t, forMode: .common)
            connectionTimer = t
        } else if !wantConn {
            connectionTimer?.invalidate()
            connectionTimer = nil
        }
    }

    // MARK: - Ping

    /// The host the current target resolves to (nil when it can't be determined).
    var pingHost: String? {
        switch pingTarget {
        case .cloudflare: return "1.1.1.1"
        case .google: return "8.8.8.8"
        case .gateway: return gateway
        case .custom: return Self.validHost(customHost)
        }
    }

    static func validHost(_ raw: String) -> String? {
        let h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !h.hasPrefix("-"), h.count <= 253,
              h.range(of: #"^[A-Za-z0-9.\-]+$"#, options: .regularExpression) != nil else { return nil }
        return h
    }

    func setCustomHost(_ host: String) {
        customHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if pingTarget != .custom { pingTarget = .custom } else { targetChanged() }
    }

    private func targetChanged() {
        ping = nil
        pingError = nil
        pingHistory = []
        if pingWatchers > 0 { runPing() }
    }

    func runPing() {
        guard !pinging else { return }
        if pingTarget == .gateway && gateway == nil {
            // Resolve the router first, then ping it.
            pinging = true
            queue.async { [weak self] in
                let info = Self.readConnection(runningBundleIDs: [])
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.gateway = info.gateway
                    self.pinging = false
                    if info.gateway == nil { self.pingError = "No router found" } else { self.runPing() }
                }
            }
            return
        }
        guard let host = pingHost else {
            pingError = pingTarget == .custom ? "Enter a host name or IP address" : "No router found"
            return
        }
        pinging = true
        let target = pingTarget
        queue.async { [weak self] in
            let run = Shell.run("/sbin/ping", ["-c", "5", "-i", "0.2", "-t", "4", host])
            let parsed = Self.parsePing(run.output, host: host)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pinging = false
                guard self.pingTarget == target, self.pingHost == host else { return } // target changed meanwhile
                if let r = parsed, r.sent > 0 {
                    self.ping = r
                    if let avg = r.avg {
                        self.pingError = nil
                        self.pingHistory.append(avg)
                        if self.pingHistory.count > Self.pingHistoryLength {
                            self.pingHistory.removeFirst(self.pingHistory.count - Self.pingHistoryLength)
                        }
                    } else {
                        self.pingError = "No reply from \(host)"
                    }
                } else {
                    self.ping = nil
                    switch run.status {
                    case 68: self.pingError = "Unknown host"
                    case -1: self.pingError = "Ping isn't available"
                    default: self.pingError = "No reply from \(host)"
                    }
                }
            }
        }
    }

    /// Parses macOS ping's summary lines:
    ///   5 packets transmitted, 5 packets received, 0.0% packet loss
    ///   round-trip min/avg/max/stddev = 8.308/8.541/9.116/0.302 ms
    static func parsePing(_ out: String, host: String) -> PingResult? {
        func groups(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) else { return nil }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: out).map { String(out[$0]) } }
        }
        guard let counts = groups(#"(\d+) packets transmitted, (\d+) (?:packets )?received,(?: \+\d+ duplicates,)? ([\d.]+)% packet loss"#),
              counts.count == 3, let sent = Int(counts[0]), let received = Int(counts[1]),
              let loss = Double(counts[2]) else { return nil }
        var r = PingResult(host: host, sent: sent, received: received, loss: loss / 100)
        if let rtt = groups(#"= ([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+) ms"#), rtt.count == 4 {
            r.min = Double(rtt[0]); r.avg = Double(rtt[1]); r.max = Double(rtt[2]); r.stddev = Double(rtt[3])
        }
        return r
    }

    // MARK: - Speed test

    var speedRunning: Bool { if case .running = speedState { return true } else { return false } }

    func startSpeedTest() {
        guard speedAvailable, !speedRunning else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.speedToolPath)
        p.arguments = ["-c"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            speedState = .failed("Couldn't start the speed test")
            return
        }
        speedProcess = p
        speedState = .running(started: Date())
        queue.async { [weak self] in
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let result = Self.parseSpeed(data)
            DispatchQueue.main.async {
                // Ignore a run that was cancelled (or replaced by a newer one).
                guard let self, self.speedProcess === p else { return }
                self.speedProcess = nil
                if let result {
                    self.lastSpeed = result
                    self.speedState = .idle
                    Store.save(result, to: "speedtest")
                } else {
                    self.speedState = .failed(p.terminationStatus == 0 ? "No results — are you online?" : "Speed test failed")
                }
            }
        }
    }

    func cancelSpeedTest() {
        guard let p = speedProcess else { return }
        speedProcess = nil
        if p.isRunning { p.terminate() }
        speedState = .idle
    }

    /// networkQuality -c JSON: dl_throughput / ul_throughput (bits/s), responsiveness (RPM),
    /// base_rtt (ms), interface_name.
    static func parseSpeed(_ data: Data) -> SpeedResult? {
        var data = data
        if let start = data.firstIndex(of: UInt8(ascii: "{")) { data = data.subdata(in: start..<data.endIndex) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func num(_ k: String) -> Double? { (json[k] as? NSNumber)?.doubleValue }
        guard let dl = num("dl_throughput"), dl > 0 else { return nil }
        return SpeedResult(download: dl, upload: num("ul_throughput"), rpm: num("responsiveness"),
                           baseRTT: num("base_rtt"), interface: json["interface_name"] as? String, date: Date())
    }

    // MARK: - Connection

    struct ConnectionInfo {
        var primary: String?
        var gateway: String?
        var localIP: String?
        var ssid: String?
        var kind: LinkKind
        var vpn: VPNStatus
    }

    func refreshConnection() {
        guard !refreshingConnection else { return }
        refreshingConnection = true
        // NSWorkspace is read on main; the rest runs in the background.
        let bundleIDs = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        queue.async { [weak self] in
            let info = Self.readConnection(runningBundleIDs: bundleIDs)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshingConnection = false
                let routeChanged = self.vpn != nil && (self.vpn != info.vpn || self.primaryInterface != info.primary)
                if routeChanged { self.publicIP = nil; self.publicIPError = nil } // likely a new exit IP
                if self.vpn != info.vpn { self.vpn = info.vpn }
                if self.wifiSSID != info.ssid { self.wifiSSID = info.ssid }
                if self.linkKind != info.kind { self.linkKind = info.kind }
                if self.primaryInterface != info.primary { self.primaryInterface = info.primary }
                if self.localIP != info.localIP { self.localIP = info.localIP }
                if self.gateway != info.gateway { self.gateway = info.gateway }
            }
        }
    }

    private static let tunnelPrefixes = ["utun", "ipsec", "ppp", "tap", "tun", "wg"]

    /// Known app VPNs: bundle-identifier prefix → display name.
    private static let vpnApps: [(String, String)] = [
        ("io.tailscale.ipn", "Tailscale"),
        ("com.wireguard", "WireGuard"),
        ("net.mullvad", "Mullvad"),
        ("com.nordvpn", "NordVPN"),
        ("ch.protonvpn", "ProtonVPN"),
        ("ch.protonmail.vpn", "ProtonVPN"),
        ("com.cloudflare.1dot1dot1dot1", "Cloudflare WARP"),
        ("com.surfshark", "Surfshark"),
        ("com.expressvpn", "ExpressVPN"),
        ("com.privateinternetaccess", "PIA"),
        ("com.cisco.anyconnect", "Cisco AnyConnect"),
        ("com.cisco.secureclient", "Cisco Secure Client"),
        ("com.paloaltonetworks.GlobalProtect", "GlobalProtect"),
        ("net.openvpn.connect", "OpenVPN"),
        ("com.fortinet", "FortiClient"),
    ]

    static func readConnection(runningBundleIDs: [String]) -> ConnectionInfo {
        // Primary interface + router from the dynamic store.
        var primary: String?
        var router: String?
        if let store = SCDynamicStoreCreate(nil, "Crest" as CFString, nil, nil),
           let v4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            primary = v4["PrimaryInterface"] as? String
            router = v4["Router"] as? String
        }

        let addrs = ipv4Addresses()
        func isTunnel(_ name: String) -> Bool { tunnelPrefixes.contains { name.hasPrefix($0) } }
        // macOS keeps several utun interfaces around for system services; only ones with an
        // IPv4 address are real VPN tunnels.
        let tunnels = addrs.filter { isTunnel($0.key) && !$0.value.isEmpty }

        // Configured VPN services (System Settings → VPN) and their state.
        var connectedServices: [String] = []
        let nc = Shell.run("/usr/sbin/scutil", ["--nc", "list"]).output
        for line in nc.split(separator: "\n") where line.contains("(Connected)") {
            if let q1 = line.firstIndex(of: "\""), let q2 = line[line.index(after: q1)...].firstIndex(of: "\"") {
                connectedServices.append(String(line[line.index(after: q1)..<q2]))
            }
        }

        let runningApp = vpnApps.first { app in runningBundleIDs.contains { $0.hasPrefix(app.0) } }?.1
        let tailscaleIP = tunnels.values.joined().contains { ip in
            // Tailscale uses the 100.64.0.0/10 CGNAT range.
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
        }

        let primaryIsTunnel = primary.map(isTunnel) ?? false
        let active = primaryIsTunnel || !connectedServices.isEmpty || !tunnels.isEmpty
        var name: String?
        if active {
            name = connectedServices.first
                ?? runningApp
                ?? (tailscaleIP ? "Tailscale" : nil)
        }
        let tunnelIF = primaryIsTunnel ? primary : tunnels.keys.sorted().first
        let vpn = VPNStatus(active: active, name: cleanVPNName(name), interface: active ? tunnelIF : nil)

        // Wi-Fi details (SSID needs Location access on recent macOS; nil otherwise).
        let wifi = CWWiFiClient.shared().interface()
        let wifiIF = wifi?.interfaceName
        let wifiUp = wifiIF.map { !(addrs[$0] ?? []).isEmpty } ?? false
        let ssid = wifiUp ? wifi?.ssid() : nil

        let kind: LinkKind
        switch primary {
        case nil: kind = .offline
        case let p? where p == wifiIF: kind = .wifi
        case let p? where isTunnel(p): kind = wifiUp ? .wifi : .vpn
        case let p? where p.hasPrefix("en"): kind = .ethernet
        case let p? where p.hasPrefix("pdp_ip"): kind = .cellular
        default: kind = .other
        }

        // Local IP: the physical interface's address (not the tunnel's).
        var local = primary.flatMap { addrs[$0]?.first }
        if primaryIsTunnel || local == nil {
            local = (wifiIF.flatMap { addrs[$0]?.first }) ?? addrs.first { $0.key.hasPrefix("en") && !$0.value.isEmpty }?.value.first
        }
        return ConnectionInfo(primary: primary, gateway: router, localIP: local, ssid: ssid, kind: kind, vpn: vpn)
    }

    /// "Surfshark. WireGuard®" → "Surfshark WireGuard"
    private static func cleanVPNName(_ s: String?) -> String? {
        guard var s, !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "®", with: "").replacingOccurrences(of: "™", with: "")
            .replacingOccurrences(of: ". ", with: " ")
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Interface name → IPv4 addresses (up interfaces, no loopback / link-local).
    static func ipv4Addresses() -> [String: [String]] {
        var result: [String: [String]] = [:]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard !ip.hasPrefix("169.254.") else { continue }
            result[String(cString: p.pointee.ifa_name), default: []].append(ip)
        }
        return result
    }

    // MARK: - Public IP

    /// Looks up the public IP on request only (never automatically).
    func fetchPublicIP() {
        guard !publicIPLoading, let url = URL(string: "https://api.ipify.org") else { return }
        publicIPLoading = true
        publicIPError = nil
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            let text = data.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
                && text.map { !$0.isEmpty && $0.count <= 45 && $0.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" } } == true
            DispatchQueue.main.async {
                guard let self else { return }
                self.publicIPLoading = false
                if ok, let text { self.publicIP = text } else { self.publicIPError = "Couldn't look it up" }
            }
        }.resume()
    }
}
