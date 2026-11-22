import Foundation
import Darwin
import IOKit
import IOKit.ps

/// Samples CPU, memory, disk, network and battery. Runs only while someone is watching
/// (reference counted via `start()` / `stop()`).
final class StatsMonitor: ObservableObject {
    static let shared = StatsMonitor()

    struct Battery: Equatable {
        var percent: Double          // 0...1
        var charging: Bool
        var pluggedIn: Bool
        var minutesRemaining: Int?   // to empty, or to full when charging
        var health: Double?          // 0...1 (max / design capacity)
        var cycles: Int?
        var condition: String?
    }

    struct Proc: Equatable, Identifiable {
        var id: String { name }
        var name: String
        var cpu: Double
    }

    enum Pressure { case normal, warning, critical }

    static let historyLength = 40

    @Published private(set) var cpu: Double = 0
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var userShare: Double = 0
    @Published private(set) var memUsed: Double = 0
    @Published private(set) var memTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var memHistory: [Double] = []
    @Published private(set) var pressure: Pressure = .normal
    @Published private(set) var diskFree: Double = 0
    @Published private(set) var diskTotal: Double = 0
    @Published private(set) var netDown: Double = 0
    @Published private(set) var netUp: Double = 0
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var upHistory: [Double] = []
    @Published private(set) var battery: Battery?
    @Published private(set) var topProcesses: [Proc] = []
    @Published private(set) var uptime: TimeInterval = 0

    private var watchers = 0
    private var timer: Timer?
    private var prevTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
    private var prevNet: (inB: UInt64, outB: UInt64, at: Date)?
    private var tickCount = 0
    private let queue = DispatchQueue(label: "crest.stats", qos: .utility)

    func start() {
        watchers += 1
        guard watchers == 1 else { return }
        sample(full: true)
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.sample(full: false) }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
        prevNet = nil
    }

    private func sample(full: Bool) {
        tickCount += 1
        let slow = full || tickCount % 4 == 0 // battery, disk and processes every ~6s
        queue.async { [weak self] in
            guard let self else { return }
            let cpu = self.readCPU()
            let mem = Self.readMemory()
            let net = self.readNetwork()
            let disk = slow ? Self.readDisk() : nil
            let batt = slow ? Self.readBattery() : nil
            let procs = slow ? Self.readTopProcesses() : nil
            let up = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                if let cpu {
                    self.cpu = cpu.total
                    self.userShare = cpu.user
                    self.cpuHistory = Self.push(self.cpuHistory, cpu.total)
                }
                self.memUsed = mem.used
                self.memTotal = mem.total
                self.pressure = mem.pressure
                self.memHistory = Self.push(self.memHistory, mem.used / max(1, mem.total))
                if let net {
                    self.netDown = net.down
                    self.netUp = net.up
                    self.downHistory = Self.push(self.downHistory, net.down)
                    self.upHistory = Self.push(self.upHistory, net.up)
                }
                if let disk { self.diskFree = disk.free; self.diskTotal = disk.total }
                if slow { self.battery = batt }
                if let procs { self.topProcesses = procs }
                self.uptime = up
            }
        }
    }

    private static func push(_ arr: [Double], _ v: Double) -> [Double] {
        var a = arr
        a.append(v)
        if a.count > historyLength { a.removeFirst(a.count - historyLength) }
        return a
    }

    // MARK: CPU (host_processor_info deltas)

    private func readCPU() -> (total: Double, user: Double)? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var ticks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
        for i in 0..<Int(count) {
            let base = Int(CPU_STATE_MAX) * i
            ticks.append((UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                          UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))))
        }
        defer { prevTicks = ticks }
        guard prevTicks.count == ticks.count else { return nil }
        var used: UInt64 = 0, total: UInt64 = 0, user: UInt64 = 0
        for (a, b) in zip(ticks, prevTicks) {
            let du = a.user &- b.user, ds = a.system &- b.system, di = a.idle &- b.idle, dn = a.nice &- b.nice
            // Counters are 32-bit and may wrap; skip absurd deltas.
            guard du < 1 << 31, ds < 1 << 31, di < 1 << 31, dn < 1 << 31 else { continue }
            used += du + ds + dn
            user += du + dn
            total += du + ds + di + dn
        }
        guard total > 0 else { return nil }
        return (Double(used) / Double(total), used > 0 ? Double(user) / Double(used) : 0)
    }

    // MARK: Memory (host_statistics64)

    private static func readMemory() -> (used: Double, total: Double, pressure: Pressure) {
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var used: Double = 0
        if kr == KERN_SUCCESS {
            // Matches Activity Monitor's "Memory Used": app memory + wired + compressed.
            let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
            let pages = max(0, app) + Double(stats.wire_count) + Double(stats.compressor_page_count)
            used = pages * Double(pageSize)
        }
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let pressure: Pressure = level >= 4 ? .critical : (level >= 2 ? .warning : .normal)
        return (min(used, total), total, pressure)
    }

    // MARK: Disk

    private static func readDisk() -> (free: Double, total: Double)? {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity else { return nil }
        return (Double(free), Double(total))
    }

    // MARK: Network (getifaddrs byte counters)

    private func readNetwork() -> (down: Double, up: Double)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var inB: UInt64 = 0, outB: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            guard let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = p.pointee.ifa_data else { continue }
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: p.pointee.ifa_name)
            // Physical interfaces only (Wi-Fi/Ethernet/cellular). VPN tunnels and bridges
            // would double-count traffic that also crosses the physical link.
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            inB += UInt64(d.ifi_ibytes)
            outB += UInt64(d.ifi_obytes)
        }
        let now = Date()
        defer { prevNet = (inB, outB, now) }
        guard let prev = prevNet else { return nil }
        let dt = now.timeIntervalSince(prev.at)
        guard dt > 0.2 else { return nil }
        // 32-bit counters can wrap; treat a negative delta as zero for this sample.
        let dIn = inB >= prev.inB ? Double(inB - prev.inB) : 0
        let dOut = outB >= prev.outB ? Double(outB - prev.outB) : 0
        return (dIn / dt, dOut / dt)
    }

    // MARK: Battery (IOPowerSources + AppleSmartBattery)

    private static func readBattery() -> Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cap = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maxCap = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = desc[kIOPSIsChargingKey] as? Bool ?? false
            let plugged = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            var minutes: Int?
            if charging, let t = desc[kIOPSTimeToFullChargeKey] as? Int, t > 0 { minutes = t }
            if !plugged, let t = desc[kIOPSTimeToEmptyKey] as? Int, t > 0 { minutes = t }
            var b = Battery(percent: Double(cap) / Double(max(1, maxCap)), charging: charging, pluggedIn: plugged,
                            minutesRemaining: minutes, health: nil, cycles: nil,
                            condition: desc[kIOPSBatteryHealthKey] as? String)
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                var props: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = props?.takeRetainedValue() as? [String: Any] {
                    let design = (dict["DesignCapacity"] as? Int) ?? 0
                    // Apple silicon reports MaxCapacity as a percentage; the raw mAh lives here.
                    let raw = (dict["AppleRawMaxCapacity"] as? Int) ?? (dict["NominalChargeCapacity"] as? Int) ?? (dict["MaxCapacity"] as? Int) ?? 0
                    if design > 0, raw > 100 { b.health = min(1, Double(raw) / Double(design)) }
                    b.cycles = dict["CycleCount"] as? Int
                }
            }
            return b
        }
        return nil
    }

    // MARK: Top processes

    private static func readTopProcesses() -> [Proc] {
        let out = Shell.run("/bin/ps", ["-Aceo", "pcpu,comm", "-r"]).output
        var procs: [Proc] = []
        for line in out.split(separator: "\n").dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let space = trimmed.firstIndex(of: " ") else { continue }
            let cpu = Double(trimmed[..<space].replacingOccurrences(of: ",", with: ".")) ?? 0
            let name = trimmed[space...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            if let i = procs.firstIndex(where: { $0.name == name }) {
                procs[i].cpu += cpu
            } else {
                procs.append(Proc(name: name, cpu: cpu))
            }
            if procs.count >= 12 { break }
        }
        return Array(procs.sorted { $0.cpu > $1.cpu }.prefix(5))
    }
}
