import Foundation
import Metal

/// Hardware capability assessment for running `Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB`
/// locally via Apple Silicon Metal (MLX).
public enum InklingHardwareStatus: Sendable, Equatable {
    /// Running inside iOS Simulator where Metal MLX kernels are unavailable;
    /// UI flows can use the deterministic simulator preview engine.
    case simulatorMock(physicalMemoryGB: Double)
    /// Real Apple Silicon hardware meeting the 8 GB+ unified memory floor.
    case supported(
        physicalMemoryGB: Double,
        recommendedSplitCacheBytes: Int,
        recommendedMLXCacheLimitBytes: Int
    )
    /// Real device without Metal or with insufficient physical memory (< 7.5 GB).
    case unsupported(reason: String, physicalMemoryGB: Double)

    public var canRunOnDevice: Bool {
        if case .supported = self { return true }
        return false
    }

    public var isSimulatorMock: Bool {
        if case .simulatorMock = self { return true }
        return false
    }

    public var summaryText: String {
        switch self {
        case .simulatorMock(let gb):
            String(format: "iOS Simulator Preview (%.1f GB host RAM · mock stream)", gb)
        case .supported(let gb, let splitBytes, _):
            String(
                format: "Ready for Apple Silicon MLX (%.1f GB RAM · %d MB cold-expert cache)",
                gb,
                splitBytes / (1024 * 1024)
            )
        case .unsupported(let reason, _):
            reason
        }
    }
}

public enum InklingHardwareGate {
    /// Minimum physical RAM required to hold Inkling-2-Mini's 3.9–5.6 GB split footprint
    /// under iOS `increased-memory-limit` without Jetsam termination (8 GB iPhones report ~7.5–8.0 GB).
    public static let minimumPhysicalMemoryBytes: UInt64 = 7_500_000_000

    /// Threshold for high-memory devices (12 GB+ iPhones, M-series iPads, Apple Silicon Macs).
    public static let highMemoryThresholdBytes: UInt64 = 11_000_000_000

    public static func current() -> InklingHardwareStatus {
        let physicalBytes = ProcessInfo.processInfo.physicalMemory
        #if targetEnvironment(simulator)
        return evaluate(
            isSimulator: true,
            hasMetal: false,
            physicalMemoryBytes: physicalBytes
        )
        #elseif os(iOS)
        // Every physical iOS 18+ device has Apple Silicon Metal GPU; avoid blocking cold launch
        // with synchronous MTLCreateSystemDefaultDevice() driver initialization.
        return evaluate(
            isSimulator: false,
            hasMetal: true,
            physicalMemoryBytes: physicalBytes
        )
        #else
        let hasMetal = MTLCreateSystemDefaultDevice() != nil
        return evaluate(
            isSimulator: false,
            hasMetal: hasMetal,
            physicalMemoryBytes: physicalBytes
        )
        #endif
    }

    /// Pure deterministic evaluator suitable for unit tests.
    public static func evaluate(
        isSimulator: Bool,
        hasMetal: Bool,
        physicalMemoryBytes: UInt64
    ) -> InklingHardwareStatus {
        let gb = Double(physicalMemoryBytes) / 1_000_000_000.0

        if isSimulator {
            return .simulatorMock(physicalMemoryGB: gb)
        }

        guard hasMetal else {
            return .unsupported(
                reason: "Metal GPU is unavailable on this device. Use Venice or Boundless for private cloud inference.",
                physicalMemoryGB: gb
            )
        }

        guard physicalMemoryBytes >= minimumPhysicalMemoryBytes else {
            return .unsupported(
                reason: String(
                    format: "On-device Inkling 2 Mini requires an 8 GB+ iPhone (this device reports %.1f GB RAM). Use Venice Private/TEE or Boundless MPP instead.",
                    gb
                ),
                physicalMemoryGB: gb
            )
        }

        if physicalMemoryBytes >= highMemoryThresholdBytes {
            return .supported(
                physicalMemoryGB: gb,
                recommendedSplitCacheBytes: 256 * 1024 * 1024,
                recommendedMLXCacheLimitBytes: 64 * 1024 * 1024
            )
        }

        // Conservative budget for 8 GB iPhones (iPhone 15 Pro, iPhone 16 family):
        // keeps resident weights + cold-expert cache + MLX allocator safely under Jetsam.
        return .supported(
            physicalMemoryGB: gb,
            recommendedSplitCacheBytes: 96 * 1024 * 1024,
            recommendedMLXCacheLimitBytes: 32 * 1024 * 1024
        )
    }
}
