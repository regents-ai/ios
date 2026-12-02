import SwiftUI
import UniformTypeIdentifiers

@main
struct BenchmarkPhone: App {
    var body: some Scene {
        WindowGroup { BenchmarkView() }
    }
}

private struct BenchmarkView: View {
    @State private var backend = Backend.mlx
    @State private var picking = false
    @State private var running = false
    @State private var status = "Choose the folder containing checkpoint and assets. Relaunch between runs."
    @State private var reportURL: URL?

    var body: some View {
        Form {
            Picker("Engine", selection: $backend) {
                Text("MLX").tag(Backend.mlx)
                Text("Core AI embedding + MLX decoder").tag(Backend.hybrid)
            }
            Button("Choose benchmark folder") { picking = true }
            Text(status)
            if let reportURL { ShareLink("Share measurements", item: reportURL) }
        }
        .disabled(running)
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "--benchmark"),
                  arguments.indices.contains(index + 1),
                  let mode = Backend(rawValue: arguments[index + 1]) else { return }
            backend = mode
            await run(folder: .documentsDirectory, mode: mode)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { selection in
            do {
                let folder = try selection.get()
                Task { await run(folder: folder, mode: backend) }
            } catch {
                status = error.localizedDescription
            }
        }
    }
    private func run(folder: URL, mode: Backend) async {
        running = true
        reportURL = nil
        status = "Running three turns…"
        let access = folder.startAccessingSecurityScopedResource()
        defer {
            if access { folder.stopAccessingSecurityScopedResource() }
            running = false
        }
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try await Benchmark.run(folder: folder, backend: mode)
            }.value
            let out = URL.documentsDirectory.appending(path: "\(mode.rawValue).json")
            try Benchmark.save(report, to: out)
            reportURL = out
            status = "Finished. Saved \(out.lastPathComponent)."
        } catch {
            status = error.localizedDescription
            try? Data(status.utf8).write(to: URL.documentsDirectory.appending(path: "\(mode.rawValue)-error.txt"), options: .atomic)
        }
    }

}
