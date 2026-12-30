import Foundation

public struct FleetSnapshot: Codable, Sendable, Equatable {
    public var hosts: [HostTelemetry]
    public var collectedAt: Date
    public var history: [String: [Double]]
    public init(
        hosts: [HostTelemetry] = [],
        collectedAt: Date = .now,
        history: [String: [Double]] = [:]
    ) {
        self.hosts = hosts
        self.collectedAt = collectedAt
        self.history = history
    }
}

public struct HostAlert: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        "\(name)-\(chart)-\(status)"
    }

    public var name: String
    public var status: String
    public var summary: String
    public var chart: String
    public init(name: String, status: String, summary: String, chart: String) {
        self.name = name
        self.status = status
        self.summary = summary
        self.chart = chart
    }
}

public struct HostTelemetry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nodeName: String
    public var displayName: String
    public var operatingSystem: HostOS
    public var osDisplay: String
    public var formFactor: FormFactor
    public var hardware: HardwareInfo
    public var status: HostStatus
    public var cpu: Metric
    public var memory: MemoryMetric
    public var disk: DiskMetric
    public var sensors: Sensors
    public var sparkline: Sparkline
    public var processes: [ProcessInfo]
    public var links: DeepLinkSet
    public var tailscaleDNS: String?
    public var tailscaleIP: String?
    public var alerts: [HostAlert]

    public init(id: String, nodeName: String? = nil, displayName: String? = nil,
                operatingSystem: HostOS = .unknown, osDisplay: String = "",
                formFactor: FormFactor = .miniPC, hardware: HardwareInfo = .init(),
                status: HostStatus = .unknown, cpu: Metric = .init(),
                memory: MemoryMetric = .init(), disk: DiskMetric = .init(),
                sensors: Sensors = .init(), sparkline: Sparkline = .init(),
                processes: [ProcessInfo] = [], links: DeepLinkSet = .init(),
                tailscaleDNS: String? = nil, tailscaleIP: String? = nil,
                alerts: [HostAlert] = [])
    {
        self.id = id
        self.nodeName = nodeName ?? id
        self.displayName = displayName ?? id
        self.operatingSystem = operatingSystem
        self.osDisplay = osDisplay
        self.formFactor = formFactor
        self.hardware = hardware
        self.status = status
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.sensors = sensors
        self.sparkline = sparkline
        self.processes = processes
        self.links = links
        self.tailscaleDNS = tailscaleDNS
        self.tailscaleIP = tailscaleIP
        self.alerts = alerts
    }
}

public enum HostOS: String, Codable, Sendable { case macOS, linux, unknown }
public enum HostStatus: String, Codable, Sendable { case reachable, stale, offline, unknown }
public enum FormFactor: String, Codable,
    Sendable { case mac, linux, macStudio, macMini, macBookPro, miniPC }

public struct HardwareInfo: Codable, Sendable, Equatable {
    public var model: String?
    public var productCode: String?
    public var chip: String?
    public var cores: Int?
    public var totalMemoryGB: Double?
    public init(
        model: String? = nil,
        productCode: String? = nil,
        chip: String? = nil,
        cores: Int? = nil,
        totalMemoryGB: Double? = nil
    ) {
        self.model = model
        self.productCode = productCode
        self.chip = chip
        self.cores = cores
        self.totalMemoryGB = totalMemoryGB
    }
}

public struct Metric: Codable, Sendable, Equatable {
    public var percent: Double?
    public var value: Double?
    public var unit: String?
    public init(percent: Double? = nil, value: Double? = nil, unit: String? = nil) {
        self.percent = percent
        self.value = value
        self.unit = unit
    }
}

public struct MemoryMetric: Codable, Sendable, Equatable {
    public var percent: Double?
    public var usedGB: Double?
    public var totalGB: Double?
    public init(percent: Double? = nil, usedGB: Double? = nil, totalGB: Double? = nil) {
        self.percent = percent
        self.usedGB = usedGB
        self.totalGB = totalGB
    }
}

public struct DiskMetric: Codable, Sendable, Equatable {
    public var percentUsed: Double?
    public var freeGB: Double?
    public var totalGB: Double?
    public init(percentUsed: Double? = nil, freeGB: Double? = nil, totalGB: Double? = nil) {
        self.percentUsed = percentUsed
        self.freeGB = freeGB
        self.totalGB = totalGB
    }
}

public struct Sensors: Codable, Sendable, Equatable {
    public var temperatureC: Double?
    public var maxTemperatureC: Double?
    public var powerW: Double?
    public var cpuPowerW: Double?
    public var gpuPowerW: Double?
    public var thermalPressure: String?
    public var swapGB: Double?
    public init(temperatureC: Double? = nil, maxTemperatureC: Double? = nil, powerW: Double? = nil,
                cpuPowerW: Double? = nil, gpuPowerW: Double? = nil, thermalPressure: String? = nil,
                swapGB: Double? = nil)
    {
        self.temperatureC = temperatureC
        self.maxTemperatureC = maxTemperatureC
        self.powerW = powerW
        self.cpuPowerW = cpuPowerW
        self.gpuPowerW = gpuPowerW
        self.thermalPressure = thermalPressure
        self.swapGB = swapGB
    }
}

public struct ProcessInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        name
    }

    public var name: String
    public var runtimeSeconds: Int64?
    public var runtime: String?
    public var cpuPercent: Double?
    public var memoryGB: Double?
    public init(name: String, runtimeSeconds: Int64? = nil, runtime: String? = nil,
                cpuPercent: Double? = nil, memoryGB: Double? = nil)
    {
        self.name = name
        self.runtimeSeconds = runtimeSeconds
        self.runtime = runtime
        self.cpuPercent = cpuPercent
        self.memoryGB = memoryGB
    }
}

public struct Sparkline: Codable, Sendable, Equatable {
    public var values: [Double]
    public init(values: [Double] = []) {
        self.values = values
    }
}

public struct HostDrilldown: Codable, Sendable, Equatable {
    public var sparkline: Sparkline
    public var processes: [ProcessInfo]
    public init(sparkline: Sparkline = .init(), processes: [ProcessInfo] = []) {
        self.sparkline = sparkline
        self.processes = processes
    }
}

public struct DeepLinkSet: Codable, Sendable, Equatable {
    public var netdata: URL?
    public var ssh: URL?
    public var vnc: URL?
    public init(netdata: URL? = nil, ssh: URL? = nil, vnc: URL? = nil) {
        self.netdata = netdata
        self.ssh = ssh
        self.vnc = vnc
    }
}

public struct DiscoveryCandidate: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        baseURL.absoluteString
    }

    public var baseURL: URL
    public var isParent: Bool
    public var reachableHostCount: Int
    public var isLocal: Bool
    public var hosts: [String]
    public init(baseURL: URL, isParent: Bool = false, reachableHostCount: Int = 0,
                isLocal: Bool = false, hosts: [String] = [])
    {
        self.baseURL = baseURL
        self.isParent = isParent
        self.reachableHostCount = reachableHostCount
        self.isLocal = isLocal
        self.hosts = hosts
    }
}

public struct OnboardingState: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case discovering, ready, manual }
    public var phase: Phase
    public var candidates: [DiscoveryCandidate]
    public var launchAtLogin: Bool
    public var manualURL: String
    public var manualError: String?
    public init(phase: Phase = .discovering, candidates: [DiscoveryCandidate] = [],
                launchAtLogin: Bool = false,
                manualURL: String = "", manualError: String? = nil)
    {
        self.phase = phase
        self.candidates = candidates
        self.launchAtLogin = launchAtLogin
        self.manualURL = manualURL
        self.manualError = manualError
    }
}
