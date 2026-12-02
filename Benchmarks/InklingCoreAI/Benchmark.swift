import CoreAI
import Darwin
import Foundation
import MLX
@_spi(InklingBenchmark) import LookAtMyQuantInkling

enum Backend: String, Codable, CaseIterable {
    case mlx
    case hybrid
}

struct Fixture: Codable {
    let prompt: String
    let tokenIDs: [Int]
    let width: Int
    let maxTokens: Int
    let sha256: [String: String]
}

struct Sample: Codable {
    let tokens: [Int]
    let firstTokenSeconds: Double
    let decodeTokensPerSecond: Double?
    let peakResidentBytes: Int
}

struct BenchmarkReport: Codable {
    let backend: Backend
    let os: String
    let hardware: String
    let fixture: Fixture
    let modelLoadSeconds: Double
    let peakResidentBytes: Int
    let peakPhysicalFootprintBytes: Int64?
    let samples: [Sample]
    let maximumEmbeddingError: Float?
}

struct BenchmarkFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

private func seconds(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}

private func peakResidentBytes() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return usage.ru_maxrss
}

private func peakPhysicalFootprint() -> Int64? {
    var stats = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
    let capacity = Int(count)
    let result = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? stats.ledger_phys_footprint_peak : nil
}

private func hardwareName() -> String {
    #if os(macOS)
    let key = "machdep.cpu.brand_string"
    #else
    let key = "hw.machine"
    #endif
    var length = 0
    guard sysctlbyname(key, nil, &length, nil, 0) == 0, length > 0 else { return "Unknown" }
    var buffer = [CChar](repeating: 0, count: length)
    guard sysctlbyname(key, &buffer, &length, nil, 0) == 0 else { return "Unknown" }
    return String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
}

private struct CoreAIEmbedding {
    let prefill: InferenceFunction
    let decode: InferenceFunction

    init(assets: URL) async throws {
        func open(_ name: String) async throws -> InferenceFunction {
            let model = try await AIModel(contentsOf: assets.appending(path: "\(name).aimodel"))
            guard let function = try model.loadFunction(named: "main") else {
                throw BenchmarkFailure("Missing main function in \(name).aimodel")
            }
            return function
        }
        prefill = try await open("prefill")
        decode = try await open("decode")
    }

    func normalize(_ ids: [Int], model: Inkling2Model, width: Int) async throws -> [Float] {
        guard let rows = model.benchmarkEmbeddingRows(ids) else {
            throw BenchmarkFailure("Select the mobile split Inkling checkpoint.")
        }
        var tensor = NDArray(shape: [ids.count, width], scalarType: .float32)
        tensor.mutableView(as: Float.self).withUnsafeMutablePointer { destination, _, strides in
            precondition(strides[1] == 1 && strides[0] == width)
            rows.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: rows.count) }
        }
        let function = ids.count == 1 ? decode : prefill
        var output = try await function.run(inputs: ["rows": tensor])
        guard let value = output.remove("normalized"), let tensor = value.ndArray,
              tensor.shape == [ids.count, width], tensor.scalarType == .float32 else {
            throw BenchmarkFailure("Core AI returned an unexpected embedding.")
        }
        // Core AI can choose padded strides for outputs.
        return tensor.view(as: Float.self).withUnsafePointer { source, _, strides in
            var result = [Float]()
            result.reserveCapacity(rows.count)
            for row in ids.indices {
                for col in 0..<width {
                    result.append(source[row * strides[0] + col * strides[1]])
                }
            }
            return result
        }
    }
}

enum Benchmark {
    static func run(folder: URL, backend: Backend) async throws -> BenchmarkReport {
        let checkpoint = folder.appending(path: "checkpoint")
        let assets = folder.appending(path: "assets")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: assets.appending(path: "fixture.json")))
        let hardware = InklingHardwareGate.current()
        guard case let .supported(_, splitCache, metalCache) = hardware else {
            throw BenchmarkFailure(hardware.summaryText)
        }
        InklingSplitStore.cacheBytesOverride = splitCache
        MLX.Memory.cacheLimit = metalCache
        let start = DispatchTime.now().uptimeNanoseconds
        let model = try Inkling2Model(directory: checkpoint)
        let embedding = backend == .hybrid ? try await CoreAIEmbedding(assets: assets) : nil
        let load = seconds(since: start)
        var samples = [Sample]()
        for _ in 0..<3 {
            let cache = model.makeCache()
            var ids = fixture.tokenIDs
            var tokens = [Int]()
            var first: UInt64 = 0
            let begin = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<fixture.maxTokens {
                try Task.checkCancellation()
                let normalized = try await embedding?.normalize(ids, model: model, width: fixture.width)
                let token = try model.benchmarkGreedyStep(ids, normalizedEmbedding: normalized, cache: cache)
                if tokens.isEmpty { first = DispatchTime.now().uptimeNanoseconds }
                tokens.append(token)
                if token == 200006 || token == 199999 { break }
                ids = [token]
            }
            let decodeTime = seconds(since: first)
            samples.append(Sample(tokens: tokens, firstTokenSeconds: Double(first - begin) / 1e9,
                                  decodeTokensPerSecond: tokens.count > 1 ? Double(tokens.count - 1) / decodeTime : nil,
                                  peakResidentBytes: peakResidentBytes()))
        }
        let inferencePeak = peakResidentBytes()
        let footprint = peakPhysicalFootprint()
        var error: Float?
        if let embedding {
            // Compare all prompt rows and every distinct decoded input, outside the timed samples.
            let distinct = Set(samples.flatMap { $0.tokens.dropLast() })
            let batches = [fixture.tokenIDs] + distinct.sorted().map { [$0] }
            var maximum: Float = 0
            for ids in batches {
                let native = model.benchmarkNormalizedEmbedding(ids)
                let candidate = try await embedding.normalize(ids, model: model, width: fixture.width)
                for (left, right) in zip(native, candidate) {
                    let delta = abs(left - right)
                    guard delta.isFinite else { throw BenchmarkFailure("Non-finite embedding difference.") }
                    maximum = max(maximum, delta)
                }
            }
            error = maximum
        }
        return BenchmarkReport(backend: backend, os: ProcessInfo.processInfo.operatingSystemVersionString,
                               hardware: hardwareName(), fixture: fixture, modelLoadSeconds: load,
                               peakResidentBytes: inferencePeak, peakPhysicalFootprintBytes: footprint, samples: samples, maximumEmbeddingError: error)
    }

    static func save(_ report: BenchmarkReport, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: url, options: .atomic)
    }
}
