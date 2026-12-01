import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import IOKit.ps
import SystemConfiguration

// MARK: - Telemetry Snapshot Models

public enum NetworkInterfaceKind: String, Equatable, Sendable {
    case wifi
    case ethernet
    case other
    case offline

    public var displayName: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .ethernet: return "Ethernet"
        case .other: return "Network"
        case .offline: return "Offline"
        }
    }

    public var symbolName: String {
        switch self {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector.horizontal"
        case .other: return "network"
        case .offline: return "wifi.slash"
        }
    }
}

public struct BatteryTelemetry: Equatable, Sendable {
    public let hasBattery: Bool
    public let percentage: Int?
    public let isCharging: Bool
    public let isCharged: Bool
    public let isOnACPower: Bool
    public let minutesRemaining: Int?
    public let isLowPowerMode: Bool

    public static let unavailable = BatteryTelemetry(
        hasBattery: false,
        percentage: nil,
        isCharging: false,
        isCharged: false,
        isOnACPower: true,
        minutesRemaining: nil,
        isLowPowerMode: false
    )
}

public struct CPUTelemetry: Equatable, Sendable {
    public let usagePercent: Double?
    public let userPercent: Double?
    public let systemPercent: Double?
    public let activeCores: Int
    public let loadAverage1m: Double
}

public struct MemoryTelemetry: Equatable, Sendable {
    public let usedBytes: UInt64
    public let totalBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64

    public var usagePercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct StorageTelemetry: Equatable, Sendable {
    public let volumeName: String
    public let freeBytes: UInt64
    public let totalBytes: UInt64

    public var usedBytes: UInt64 {
        totalBytes >= freeBytes ? (totalBytes - freeBytes) : 0
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct NetworkTelemetry: Equatable, Sendable {
    public let isConnected: Bool
    public let interfaceKind: NetworkInterfaceKind
    public let interfaceName: String?
    public let localIPAddress: String?
    public let downloadBytesPerSec: Double?
    public let uploadBytesPerSec: Double?
}

public struct AudioTelemetry: Equatable, Sendable {
    public let isAvailable: Bool
    public let deviceName: String
    public let volume: Float
    public let isMuted: Bool
    public let canSetVolume: Bool
    public let canSetMute: Bool

    public var percentage: Int {
        Int((min(1, max(0, volume)) * 100).rounded())
    }

    public var symbolName: String {
        if !isAvailable || isMuted || percentage == 0 {
            return "speaker.slash.fill"
        }
        if percentage < 34 {
            return "speaker.wave.1.fill"
        }
        if percentage < 67 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    public static let unavailable = AudioTelemetry(
        isAvailable: false,
        deviceName: "No Output",
        volume: 0,
        isMuted: true,
        canSetVolume: false,
        canSetMute: false
    )
}

public struct UptimeTelemetry: Equatable, Sendable {
    public let uptimeSeconds: TimeInterval
    public let thermalState: ProcessInfo.ThermalState
    public let isLowPowerMode: Bool
    public let runningAppCount: Int

    public var thermalDisplayName: String {
        switch thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Nominal"
        }
    }
}

public struct SystemTelemetrySnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let battery: BatteryTelemetry
    public let cpu: CPUTelemetry
    public let memory: MemoryTelemetry
    public let storage: StorageTelemetry
    public let network: NetworkTelemetry
    public let audio: AudioTelemetry
    public let uptime: UptimeTelemetry

    /// Copy with selected sections replaced (used when a background read finishes between ticks).
    func replacing(storage: StorageTelemetry? = nil, audio: AudioTelemetry? = nil) -> SystemTelemetrySnapshot {
        SystemTelemetrySnapshot(
            timestamp: Date(),
            battery: battery,
            cpu: cpu,
            memory: memory,
            storage: storage ?? self.storage,
            network: network,
            audio: audio ?? self.audio,
            uptime: uptime
        )
    }

    /// Static placeholder used only before a first live sample arrives or in pure unit tests.
    public static let placeholder = SystemTelemetrySnapshot(
        timestamp: Date(),
        battery: BatteryTelemetry(
            hasBattery: true,
            percentage: 84,
            isCharging: true,
            isCharged: false,
            isOnACPower: true,
            minutesRemaining: nil,
            isLowPowerMode: false
        ),
        cpu: CPUTelemetry(
            usagePercent: 12,
            userPercent: 8,
            systemPercent: 4,
            activeCores: ProcessInfo.processInfo.activeProcessorCount,
            loadAverage1m: 1.2
        ),
        memory: MemoryTelemetry(
            usedBytes: 14 * 1024 * 1024 * 1024,
            totalBytes: 24 * 1024 * 1024 * 1024,
            wiredBytes: 3 * 1024 * 1024 * 1024,
            compressedBytes: 2 * 1024 * 1024 * 1024
        ),
        storage: StorageTelemetry(
            volumeName: "Macintosh HD",
            freeBytes: 312_000_000_000,
            totalBytes: 1_000_000_000_000
        ),
        network: NetworkTelemetry(
            isConnected: true,
            interfaceKind: .wifi,
            interfaceName: "en0",
            localIPAddress: nil,
            downloadBytesPerSec: 1_800_000,
            uploadBytesPerSec: 320_000
        ),
        audio: AudioTelemetry(
            isAvailable: true,
            deviceName: "Speakers",
            volume: 0.65,
            isMuted: false,
            canSetVolume: true,
            canSetMute: true
        ),
        uptime: UptimeTelemetry(
            uptimeSeconds: 3 * 86400 + 4 * 3600,
            thermalState: .nominal,
            isLowPowerMode: false,
            runningAppCount: 8
        )
    )
}

// MARK: - Formatting Helpers

public enum WidgetTelemetryFormatter {
    /// Clean decimal disk capacity matching macOS Storage Settings (e.g. "631 GB", "1 TB").
    public static func formatByteCapacity(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if value >= 990_000_000_000 {
            let tb = value / 1_000_000_000_000.0
            let rounded = (tb * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                return "\(Int(rounded.rounded())) TB"
            }
            return String(format: "%.1f TB", rounded)
        }
        if value >= 1_000_000_000 {
            let gb = value / 1_000_000_000.0
            if gb >= 10 {
                return "\(Int(gb.rounded())) GB"
            }
            return String(format: "%.1f GB", gb)
        }
        let mb = value / 1_000_000.0
        return "\(Int(mb.rounded())) MB"
    }

    /// Binary RAM capacity matching Activity Monitor (1 GB = 2^30 bytes).
    public static func formatMemoryBytes(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824.0
        if gib >= 100 {
            return String(format: "%.0f GB", gib)
        }
        if gib >= 10 {
            return String(format: "%.1f GB", gib)
        }
        if gib >= 1 {
            return String(format: "%.1f GB", gib)
        }
        let mib = Double(bytes) / 1_048_576.0
        return String(format: "%.0f MB", mib)
    }

    /// CPU usage as 0...1 for the System and CPU widgets' usage bars (estimated from the load average when the
    /// usage sample is not available yet).
    public static func cpuFraction(_ cpu: CPUTelemetry) -> Double {
        if let usage = cpu.usagePercent {
            return min(1, max(0, usage / 100.0))
        }
        return min(1, max(0, cpu.loadAverage1m / Double(max(1, cpu.activeCores))))
    }

    /// Log-scaled 0...1 activity for one direction of network traffic, for the Network widget's arrows:
    /// 0 below ~0.5 KB/s (idle background chatter), ~0.25 at 1 KB/s, ~0.55 at 100 KB/s, 1 at ~10 MB/s.
    public static func networkActivityLevel(bytesPerSecond: Double?) -> Double {
        guard let rate = bytesPerSecond, rate >= 512 else { return 0 }
        return min(1.0, max(0.15, log10(rate / 500.0) / 4.5))
    }

    public static func formatNetworkSpeed(_ bytesPerSec: Double) -> String {
        let clamped = max(0, bytesPerSec)
        if clamped < 1_000 {
            return "\(Int(clamped.rounded())) B/s"
        }
        if clamped < 1_000_000 {
            let kb = clamped / 1_000.0
            return kb >= 100 ? String(format: "%.0f KB/s", kb) : String(format: "%.1f KB/s", kb)
        }
        if clamped < 1_000_000_000 {
            let mb = clamped / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f MB/s", mb) : String(format: "%.1f MB/s", mb)
        }
        let gb = clamped / 1_000_000_000.0
        return String(format: "%.2f GB/s", gb)
    }

    public static func formatTimeRemaining(minutes: Int) -> String {
        let m = max(0, minutes)
        let hours = m / 60
        let mins = m % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }

    public static func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds / 60))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let mins = totalMinutes % 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(max(1, mins))m"
    }

    public static func batterySubtitle(for battery: BatteryTelemetry) -> String {
        if !battery.hasBattery {
            return battery.isLowPowerMode ? "AC Power · Low Power" : "AC Power · Desktop"
        }
        let pct = "\(battery.percentage ?? 0)%"
        if battery.isCharged && battery.isOnACPower {
            return "\(pct) · Charged"
        }
        if battery.isCharging {
            if let mins = battery.minutesRemaining, mins > 0 && mins < 24 * 60 {
                return "\(pct) · Charging (\(formatTimeRemaining(minutes: mins)))"
            }
            return "\(pct) · Charging"
        }
        if battery.isOnACPower {
            return "\(pct) · Plugged In"
        }
        if battery.isLowPowerMode {
            return "\(pct) · Low Power"
        }
        if let mins = battery.minutesRemaining, mins > 0 && mins < 48 * 60 {
            return "\(pct) · \(formatTimeRemaining(minutes: mins)) left"
        }
        return "\(pct) · On Battery"
    }
}

// MARK: - Live Telemetry Service (Zero Background Polling When Stopped)

/// `mach_host_self()` hands out a new send-right reference on every call, so calling it per sample leaks
/// port references (the kernel caps them at ~65k). Fetch it once for the life of the process instead.
private let orbitalHostPort: mach_port_t = mach_host_self()

private let orbitalKernelPageSize: UInt64 = {
    var size: vm_size_t = 0
    host_page_size(orbitalHostPort, &size)
    return size > 0 ? UInt64(size) : 16_384
}()

/// Collects live, permission-free macOS system telemetry strictly on demand while visible.
/// Stops all timers immediately when `stopMonitoring()` is called so idle CPU remains 0%.
@MainActor
public final class SystemWidgetTelemetryService {
    private struct CPUTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private struct NetworkCounters {
        let inBytes: UInt64
        let outBytes: UInt64
        let uptime: TimeInterval
    }

    /// Free disk space changes slowly and is comparatively expensive to read (several ms), so it is refreshed
    /// off the main thread at most this often while widgets are visible.
    public static let storageRefreshInterval: TimeInterval = 20

    /// Number of monitoring sessions currently running across all instances (diagnostics & tests).
    public private(set) static var activeMonitoringSessionCount = 0

    private var previousCPUTicks: CPUTicks?
    private var previousNetworkCounters: NetworkCounters?
    private var lastKnownCPUPercent: (usage: Double, user: Double, system: Double)?
    private var lastKnownNetworkRates: (down: Double, up: Double)?
    private var lastSnapshot: SystemTelemetrySnapshot?
    private var cachedInterfaceKinds: [String: NetworkInterfaceKind]?
    private var cachedStorage: (value: StorageTelemetry, sampledAt: TimeInterval)?
    private var storageRefreshTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?
    /// CoreAudio's first call in a process initialises the HAL (~30 ms); after that reads are sub-millisecond.
    private var isAudioWarm = false
    private var isUptimeWarm = false
    /// PIDs of running regular (Dock) apps. Scanning `runningApplications` for `activationPolicy` costs 5–20 ms
    /// whenever the list has changed, so it is scanned once and then kept current from launch/quit notifications.
    private var regularAppPIDs: Set<pid_t>?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var monitorTask: Task<Void, Never>?
    private var activeKinds: Set<WidgetKind> = []
    private var onUpdate: ((SystemTelemetrySnapshot) -> Void)?

    public private(set) var isMonitoring: Bool = false {
        didSet {
            guard isMonitoring != oldValue else { return }
            Self.activeMonitoringSessionCount += isMonitoring ? 1 : -1
        }
    }

    public init() {}

    isolated deinit {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        monitorTask?.cancel()
        storageRefreshTask?.cancel()
        prewarmTask?.cancel()
        if isMonitoring {
            Self.activeMonitoringSessionCount -= 1
        }
    }

    /// Performs the slow one-time reads (startup-disk capacity, CoreAudio HAL start-up, network interface
    /// types) on a background thread so the first launcher open never stalls the main thread.
    public func prewarm(for kinds: Set<WidgetKind>) {
        if kinds.contains(.uptime) && !isUptimeWarm {
            // The first `NSWorkspace.runningApplications` read in a process costs ~10 ms and belongs on the main
            // thread, so do it once in a deferred main-actor task (at app start-up, long before the first open).
            isUptimeWarm = true
            Task { [weak self] in
                _ = self?.readUptimeTelemetry()
            }
        }
        let wantsStorage = kinds.contains(.storage) && cachedStorage == nil
        let wantsAudio = !isAudioWarm && (kinds.contains(.audio) || kinds.contains(.quickControls))
        let wantsInterfaces = cachedInterfaceKinds == nil && (kinds.contains(.network) || kinds.contains(.quickControls))
        guard wantsStorage || wantsAudio || wantsInterfaces, prewarmTask == nil else { return }

        prewarmTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                (
                    storage: wantsStorage ? SystemWidgetTelemetryService.readStorageTelemetry() : nil,
                    audio: wantsAudio ? SystemWidgetTelemetryService.readAudioTelemetry() : nil,
                    interfaces: wantsInterfaces ? SystemWidgetTelemetryService.readInterfaceKinds() : nil
                )
            }.value
            guard let self else { return }
            self.prewarmTask = nil
            if let storage = result.storage, self.cachedStorage == nil {
                self.cachedStorage = (storage, ProcessInfo.processInfo.systemUptime)
            }
            if result.audio != nil {
                self.isAudioWarm = true
            }
            if let interfaces = result.interfaces, self.cachedInterfaceKinds == nil {
                self.cachedInterfaceKinds = interfaces
            }
        }
    }

    /// Starts live telemetry updates strictly for the configured widgets.
    /// Takes an immediate snapshot, a quick 220 ms delta sample so CPU % and Network speed appear promptly,
    /// and then refreshes every `interval` seconds while visible.
    public func startMonitoring(
        for kinds: Set<WidgetKind>,
        interval: Duration = .milliseconds(1250),
        onUpdate: @escaping @MainActor (SystemTelemetrySnapshot) -> Void
    ) {
        stopMonitoring()
        guard !kinds.isEmpty else { return }

        self.activeKinds = kinds
        self.onUpdate = onUpdate
        self.isMonitoring = true

        // Immediate synchronous sample (< 1 ms) so the panel opens with real data on Frame 0.
        let initial = sampleNow(for: kinds)
        onUpdate(initial)

        let needsDeltaFollowUp = kinds.contains(.system) || kinds.contains(.cpu) || kinds.contains(.network)
        monitorTask = Task { @MainActor [weak self] in
            if needsDeltaFollowUp {
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isMonitoring else { return }
                let deltaSnap = self.sampleNow(for: self.activeKinds)
                self.onUpdate?(deltaSnap)
            }

            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.isMonitoring else { return }
                let snap = self.sampleNow(for: self.activeKinds)
                self.onUpdate?(snap)
            }
        }
    }

    /// Updates which widgets are actively sampled without tearing down the current monitoring loop.
    public func updateMonitoredKinds(_ kinds: Set<WidgetKind>) {
        activeKinds = kinds
        if isMonitoring {
            if kinds.isEmpty {
                stopMonitoring()
            } else {
                let snap = sampleNow(for: kinds)
                onUpdate?(snap)
            }
        }
    }

    /// Stops all scheduled sampling immediately. Zero background work runs while hidden.
    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        onUpdate = nil
        isMonitoring = false
        // Reset delta anchors so the next session measures fresh rates rather than averaging across idle sleep.
        previousCPUTicks = nil
        previousNetworkCounters = nil
    }

    /// Performs one immediate synchronous telemetry read for the specified widgets.
    public func sampleNow(for kinds: Set<WidgetKind> = Set(WidgetKind.allCases)) -> SystemTelemetrySnapshot {
        let prev = lastSnapshot ?? .placeholder

        let battery = kinds.contains(.battery)
            ? readBatteryTelemetry()
            : prev.battery

        let cpu = (kinds.contains(.system) || kinds.contains(.cpu))
            ? readCPUTelemetry()
            : prev.cpu

        let memory = (kinds.contains(.system) || kinds.contains(.memory))
            ? readMemoryTelemetry()
            : prev.memory

        let storage = kinds.contains(.storage)
            ? currentStorageTelemetry()
            : prev.storage

        let network = (kinds.contains(.network) || kinds.contains(.quickControls))
            ? readNetworkTelemetry(includeThroughput: kinds.contains(.network))
            : prev.network

        let audio = (kinds.contains(.audio) || kinds.contains(.quickControls))
            ? readAudioTelemetryOnMain()
            : prev.audio

        let uptime = kinds.contains(.uptime)
            ? readUptimeTelemetry()
            : prev.uptime

        let snapshot = SystemTelemetrySnapshot(
            timestamp: Date(),
            battery: battery,
            cpu: cpu,
            memory: memory,
            storage: storage,
            network: network,
            audio: audio,
            uptime: uptime
        )
        lastSnapshot = snapshot
        return snapshot
    }

    // MARK: - Interactive Audio Controls (Public CoreAudio)

    @discardableResult
    public func toggleMute() -> AudioTelemetry {
        let current = readAudioTelemetryOnMain()
        guard current.isAvailable else { return current }
        if let deviceID = Self.defaultOutputAudioDeviceID() {
            Self.setDeviceMute(deviceID: deviceID, muted: !current.isMuted)
        }
        let updated = readAudioTelemetryOnMain()
        publishMerged(audio: updated)
        return updated
    }

    @discardableResult
    public func setOutputVolume(_ volume: Float) -> AudioTelemetry {
        let clamped = min(1.0, max(0.0, volume))
        if let deviceID = Self.defaultOutputAudioDeviceID() {
            Self.setDeviceVolume(deviceID: deviceID, volume: clamped)
            if clamped > 0.01 {
                Self.setDeviceMute(deviceID: deviceID, muted: false)
            }
        }
        let updated = readAudioTelemetryOnMain()
        publishMerged(audio: updated)
        return updated
    }

    /// Folds a single updated section into the latest snapshot and notifies the visible panel.
    private func publishMerged(storage: StorageTelemetry? = nil, audio: AudioTelemetry? = nil) {
        guard let existing = lastSnapshot else { return }
        let updated = existing.replacing(storage: storage, audio: audio)
        lastSnapshot = updated
        if isMonitoring {
            onUpdate?(updated)
        }
    }

    private func readAudioTelemetryOnMain() -> AudioTelemetry {
        let audio = Self.readAudioTelemetry()
        isAudioWarm = true
        return audio
    }

    // MARK: - Battery (IOKit Power Sources)

    private func readBatteryTelemetry() -> BatteryTelemetry {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return BatteryTelemetry(
                hasBattery: false,
                percentage: nil,
                isCharging: false,
                isCharged: false,
                isOnACPower: true,
                minutesRemaining: nil,
                isLowPowerMode: lowPower
            )
        }

        // Prefer the internal battery entry if multiple power sources (e.g., UPS) exist.
        var batteryDesc: [String: Any]?
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if (desc[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String) {
                batteryDesc = desc
                break
            }
            if batteryDesc == nil {
                batteryDesc = desc
            }
        }

        guard let desc = batteryDesc,
              let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
              let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
              maxCap > 0 else {
            return BatteryTelemetry(
                hasBattery: false,
                percentage: nil,
                isCharging: false,
                isCharged: false,
                isOnACPower: true,
                minutesRemaining: nil,
                isLowPowerMode: lowPower
            )
        }

        let percentage = min(100, max(0, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
        let powerState = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
        let isOnAC = (powerState == (kIOPSACPowerValue as String))
        let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
        let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) ?? (isOnAC && percentage >= 100 && !isCharging)

        var minutes: Int?
        if isCharging {
            if let toFull = desc[kIOPSTimeToFullChargeKey as String] as? Int, toFull > 0 {
                minutes = toFull
            }
        } else if !isOnAC {
            if let toEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int, toEmpty > 0 {
                minutes = toEmpty
            } else {
                let estimate = IOPSGetTimeRemainingEstimate()
                if estimate > 0 && estimate != kIOPSTimeRemainingUnknown && estimate != kIOPSTimeRemainingUnlimited {
                    minutes = Int((estimate / 60.0).rounded())
                }
            }
        }

        return BatteryTelemetry(
            hasBattery: true,
            percentage: percentage,
            isCharging: isCharging,
            isCharged: isCharged,
            isOnACPower: isOnAC,
            minutesRemaining: minutes,
            isLowPowerMode: lowPower
        )
    }

    // MARK: - CPU (Mach HOST_CPU_LOAD_INFO + getloadavg)

    private func readCPUTelemetry() -> CPUTelemetry {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        var loads: [Double] = [0, 0, 0]
        _ = getloadavg(&loads, 3)
        let load1m = max(0, loads[0])

        var loadInfo = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let kr = withUnsafeMutablePointer(to: &loadInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(orbitalHostPort, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }

        if kr == KERN_SUCCESS {
            let current = CPUTicks(
                user: loadInfo.cpu_ticks.0,
                system: loadInfo.cpu_ticks.1,
                idle: loadInfo.cpu_ticks.2,
                nice: loadInfo.cpu_ticks.3
            )
            if let prev = previousCPUTicks {
                let dUser = Double(current.user &- prev.user)
                let dSys = Double(current.system &- prev.system)
                let dIdle = Double(current.idle &- prev.idle)
                let dNice = Double(current.nice &- prev.nice)
                let total = dUser + dSys + dIdle + dNice
                if total > 0 {
                    let userPct = min(100, max(0, ((dUser + dNice) / total) * 100.0))
                    let sysPct = min(100, max(0, (dSys / total) * 100.0))
                    let totalPct = min(100, max(0, userPct + sysPct))
                    lastKnownCPUPercent = (totalPct, userPct, sysPct)
                }
            }
            previousCPUTicks = current
        }

        return CPUTelemetry(
            usagePercent: lastKnownCPUPercent?.usage,
            userPercent: lastKnownCPUPercent?.user,
            systemPercent: lastKnownCPUPercent?.system,
            activeCores: cores,
            loadAverage1m: load1m
        )
    }

    // MARK: - Memory (Mach HOST_VM_INFO64)

    private func readMemoryTelemetry() -> MemoryTelemetry {
        let total = ProcessInfo.processInfo.physicalMemory

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(orbitalHostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            return MemoryTelemetry(usedBytes: 0, totalBytes: total, wiredBytes: 0, compressedBytes: 0)
        }

        let ps = orbitalKernelPageSize
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : internalPages
        let wiredBytes = UInt64(vmStats.wire_count) * ps
        let compressedBytes = UInt64(vmStats.compressor_page_count) * ps
        let usedBytes = min(total, appPages * ps + wiredBytes + compressedBytes)

        return MemoryTelemetry(
            usedBytes: usedBytes,
            totalBytes: total,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes
        )
    }

    // MARK: - Storage (Startup Volume Capacity)

    /// Cached startup-disk capacity, refreshed in the background once it is older than `storageRefreshInterval`.
    /// Only the very first read (when `prewarm` has not run yet) happens synchronously.
    private func currentStorageTelemetry() -> StorageTelemetry {
        let now = ProcessInfo.processInfo.systemUptime
        guard let cached = cachedStorage else {
            let value = Self.readStorageTelemetry()
            cachedStorage = (value, now)
            return value
        }
        if now - cached.sampledAt >= Self.storageRefreshInterval {
            refreshStorageInBackground()
        }
        return cached.value
    }

    private func refreshStorageInBackground() {
        guard storageRefreshTask == nil else { return }
        storageRefreshTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) {
                SystemWidgetTelemetryService.readStorageTelemetry()
            }.value
            guard let self else { return }
            self.storageRefreshTask = nil
            self.cachedStorage = (value, ProcessInfo.processInfo.systemUptime)
            if self.activeKinds.contains(.storage) {
                self.publishMerged(storage: value)
            }
        }
    }

    nonisolated private static func readStorageTelemetry() -> StorageTelemetry {
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? rootURL.resourceValues(forKeys: keys) else {
            return StorageTelemetry(volumeName: "Macintosh HD", freeBytes: 0, totalBytes: 0)
        }
        let name = values.volumeName ?? "Macintosh HD"
        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        let free: UInt64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            free = UInt64(important)
        } else {
            free = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
        }
        return StorageTelemetry(volumeName: name, freeBytes: min(free, total), totalBytes: total)
    }

    // MARK: - Network (getifaddrs + 64-bit IFMIB_IFDATA + SystemConfiguration)

    private func interfaceKindsLookup() -> [String: NetworkInterfaceKind] {
        if let cached = cachedInterfaceKinds {
            return cached
        }
        let map = Self.readInterfaceKinds()
        cachedInterfaceKinds = map
        return map
    }

    nonisolated private static func readInterfaceKinds() -> [String: NetworkInterfaceKind] {
        var map: [String: NetworkInterfaceKind] = [:]
        if let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for iface in interfaces {
                guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
                      let type = SCNetworkInterfaceGetInterfaceType(iface) else {
                    continue
                }
                if type == kSCNetworkInterfaceTypeIEEE80211 {
                    map[bsd] = .wifi
                } else if type == kSCNetworkInterfaceTypeEthernet || type == kSCNetworkInterfaceTypeFireWire {
                    map[bsd] = .ethernet
                } else {
                    map[bsd] = .other
                }
            }
        }
        return map
    }

    private func readNetworkTelemetry(includeThroughput: Bool) -> NetworkTelemetry {
        let kindMap = interfaceKindsLookup()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return NetworkTelemetry(
                isConnected: false,
                interfaceKind: .offline,
                interfaceName: nil,
                localIPAddress: nil,
                downloadBytesPerSec: nil,
                uploadBytesPerSec: nil
            )
        }
        defer { freeifaddrs(firstAddr) }

        var activeInterface: String?
        var activeIP: String?
        var activeKind: NetworkInterfaceKind = .offline
        var physicalNames = Set<String>()
        var fallbackInBytes: UInt64 = 0
        var fallbackOutBytes: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let iface = current.pointee
            cursor = iface.ifa_next

            let flags = Int32(iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback, let namePtr = iface.ifa_name else { continue }

            let name = String(cString: namePtr)
            guard let addr = iface.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)

            if family == AF_INET {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostBuffer)
                    // Skip link-local self-assigned 169.254.x.x addresses when selecting primary interface.
                    if !ip.hasPrefix("169.254.") {
                        let candidateKind = kindMap[name] ?? (name.hasPrefix("en") ? .ethernet : .other)
                        let shouldReplace = activeInterface == nil
                            || (activeKind == .other && candidateKind != .other)
                            || (name == "en0" && activeInterface != "en0")
                        if shouldReplace {
                            activeInterface = name
                            activeIP = ip
                            activeKind = candidateKind
                        }
                    }
                }
            } else if includeThroughput && family == AF_LINK && Self.isPhysicalInterfaceName(name) {
                physicalNames.insert(name)
                if let dataPtr = iface.ifa_data {
                    let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    fallbackInBytes &+= UInt64(data.ifi_ibytes)
                    fallbackOutBytes &+= UInt64(data.ifi_obytes)
                }
            }
        }

        let isConnected = (activeInterface != nil)
        var downRate = lastKnownNetworkRates?.down
        var upRate = lastKnownNetworkRates?.up

        if includeThroughput {
            let (totalIn, totalOut) = read64BitInterfaceBytes(for: physicalNames) ?? (fallbackInBytes, fallbackOutBytes)
            let now = ProcessInfo.processInfo.systemUptime
            if let prev = previousNetworkCounters {
                let dt = now - prev.uptime
                if dt >= 0.05 {
                    let dIn = totalIn >= prev.inBytes ? Double(totalIn - prev.inBytes) : 0
                    let dOut = totalOut >= prev.outBytes ? Double(totalOut - prev.outBytes) : 0
                    downRate = dIn / dt
                    upRate = dOut / dt
                    lastKnownNetworkRates = (dIn / dt, dOut / dt)
                }
            }
            previousNetworkCounters = NetworkCounters(inBytes: totalIn, outBytes: totalOut, uptime: now)
        }

        if !isConnected {
            downRate = 0
            upRate = 0
        }

        return NetworkTelemetry(
            isConnected: isConnected,
            interfaceKind: isConnected ? activeKind : .offline,
            interfaceName: activeInterface,
            localIPAddress: activeIP,
            downloadBytesPerSec: downRate,
            uploadBytesPerSec: upRate
        )
    }

    private static func isPhysicalInterfaceName(_ name: String) -> Bool {
        // Count real hardware interfaces (Wi-Fi, Ethernet, cellular bridge) and exclude VPN/virtual tunnels to avoid double-counting.
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private func read64BitInterfaceBytes(for names: Set<String>) -> (UInt64, UInt64)? {
        guard !names.isEmpty else { return (0, 0) }
        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var matchedAny = false

        for name in names {
            let idx = if_nametoindex(name)
            guard idx > 0 else { continue }
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(idx), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            let status = sysctl(&mib, u_int(mib.count), &data, &size, nil, 0)
            if status == 0 {
                totalIn &+= data.ifmd_data.ifi_ibytes
                totalOut &+= data.ifmd_data.ifi_obytes
                matchedAny = true
            }
        }
        return matchedAny ? (totalIn, totalOut) : nil
    }

    // MARK: - Audio (Public CoreAudio + AudioToolbox)

    nonisolated private static func defaultOutputAudioDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    nonisolated private static func readAudioTelemetry() -> AudioTelemetry {
        guard let deviceID = defaultOutputAudioDeviceID() else {
            return .unavailable
        }

        let name = readAudioDeviceName(deviceID) ?? "Output"
        let (volume, canSetVol) = readDeviceVolume(deviceID: deviceID)
        let (muted, canSetMute) = readDeviceMute(deviceID: deviceID)

        return AudioTelemetry(
            isAvailable: true,
            deviceName: name,
            volume: volume,
            isMuted: muted,
            canSetVolume: canSetVol,
            canSetMute: canSetMute
        )
    }

    nonisolated private static func readAudioDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfName)
        guard status == noErr, let cfName else { return nil }
        return cfName.takeRetainedValue() as String
    }

    nonisolated private static func readDeviceVolume(deviceID: AudioDeviceID) -> (Float, Bool) {
        let candidates: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, 1)
        ]
        for (selector, element) in candidates {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var vol: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &vol) == noErr {
                var settable: DarwinBoolean = false
                _ = AudioObjectIsPropertySettable(deviceID, &address, &settable)
                return (min(1, max(0, vol)), settable.boolValue)
            }
        }
        return (1.0, false)
    }

    nonisolated private static func setDeviceVolume(deviceID: AudioDeviceID, volume: Float) {
        var value = Float32(min(1, max(0, volume)))
        let size = UInt32(MemoryLayout<Float32>.size)

        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &virtualAddr, &settable) == noErr, settable.boolValue {
                _ = AudioObjectSetPropertyData(deviceID, &virtualAddr, 0, nil, size, &value)
                return
            }
        }

        // Fallback to direct channel scalar properties (0 = main, 1 = left, 2 = right).
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue {
                _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &value)
            }
        }
    }

    nonisolated private static func readDeviceMute(deviceID: AudioDeviceID) -> (Bool, Bool) {
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr {
                var settable: DarwinBoolean = false
                _ = AudioObjectIsPropertySettable(deviceID, &address, &settable)
                return (muted != 0, settable.boolValue)
            }
        }
        return (false, false)
    }

    nonisolated private static func setDeviceMute(deviceID: AudioDeviceID, muted: Bool) {
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue {
                _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &value)
                if element == kAudioObjectPropertyElementMain { return }
            }
        }
    }

    // MARK: - Uptime & Thermal

    private func readUptimeTelemetry() -> UptimeTelemetry {
        let pi = ProcessInfo.processInfo
        return UptimeTelemetry(
            uptimeSeconds: pi.systemUptime,
            thermalState: pi.thermalState,
            isLowPowerMode: pi.isLowPowerModeEnabled,
            runningAppCount: runningRegularAppCount()
        )
    }

    private func runningRegularAppCount() -> Int {
        if let pids = regularAppPIDs {
            return pids.count
        }
        let pids = Set(
            NSWorkspace.shared.runningApplications
                .lazy
                .filter { $0.activationPolicy == .regular && !$0.isTerminated }
                .map(\.processIdentifier)
        )
        regularAppPIDs = pids
        observeApplicationLaunchesIfNeeded()
        return pids.count
    }

    /// Event-driven (no polling): keeps `regularAppPIDs` current while Orbital runs.
    private func observeApplicationLaunchesIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let isRegular = app.activationPolicy == .regular
            MainActor.assumeIsolated {
                if isRegular {
                    self?.regularAppPIDs?.insert(pid)
                }
            }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                _ = self?.regularAppPIDs?.remove(pid)
            }
        })
    }
}
