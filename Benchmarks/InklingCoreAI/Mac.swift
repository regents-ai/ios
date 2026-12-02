import Foundation

@main
enum MacBenchmark {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let backend = Backend(rawValue: args[1]) else {
            throw BenchmarkFailure("Usage: InklingBenchmarkMac mlx|hybrid INPUT_DIRECTORY RESULT.json")
        }
        let report = try await Benchmark.run(folder: URL(filePath: args[2]), backend: backend)
        try Benchmark.save(report, to: URL(filePath: args[3]))
    }
}
