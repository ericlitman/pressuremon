import CPressuremonCore
import Foundation

public enum BloodCoreError: Error, LocalizedError, Sendable {
    case threadEnter
    case trap(Int32, String)
    case malformed
    public var errorDescription: String? {
        switch self { case .threadEnter: "Unable to enter Blood runtime"; case let .trap(
            code,
            message
        ): "Blood trap \(code): \(message)"; case .malformed: "Blood returned malformed output" }
    }
}

public struct BloodCoreBridge: Sendable {
    public init() {}
    public func ingestFleet(_ input: Data) throws -> Data {
        try invoke(input, pmon_ingest_fleet)
    }

    public func parseDrilldown(_ input: Data) throws -> Data {
        try invoke(
            input,
            pmon_parse_drilldown
        )
    }

    public func rankDiscovery(_ input: Data) throws
        -> Data
    {
        try invoke(input, pmon_rank_discovery)
    }

    private func invoke(
        _ input: Data,
        _ function: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UInt8>?, Int,
                     UnsafeMutablePointer<UInt64>?) -> Int32
    ) throws -> Data {
        guard blood_thread_enter() == 0 else { throw BloodCoreError.threadEnter }
        defer { blood_thread_leave() }
        return try input.withUnsafeBytes { rawInput in
            let inputPointer = rawInput.bindMemory(to: UInt8.self).baseAddress
            var output = Data(count: max(input.count, 1))
            var needed: UInt64 = 0
            let initialCount = output.count
            var code = output.withUnsafeMutableBytes { rawOutput in
                function(
                    inputPointer,
                    input.count,
                    rawOutput.bindMemory(to: UInt8.self).baseAddress,
                    initialCount,
                    &needed
                )
            }
            if code == 1 {
                guard needed <= UInt64(Int.max) else { throw BloodCoreError.malformed }
                output = Data(count: Int(needed))
                let resizedCount = output.count
                code = output.withUnsafeMutableBytes { rawOutput in
                    function(
                        inputPointer,
                        input.count,
                        rawOutput.bindMemory(to: UInt8.self).baseAddress,
                        resizedCount,
                        &needed
                    )
                }
            }
            let trapCode = blood_last_trap_code()
            if trapCode != 0 {
                let message = blood_last_trap_msg().map { String(cString: $0) } ?? "unknown trap"
                throw BloodCoreError.trap(trapCode, message)
            }
            guard code == 0, needed <= UInt64(output.count) else { throw BloodCoreError.malformed }
            return Data(output.prefix(Int(needed)))
        }
    }
}
