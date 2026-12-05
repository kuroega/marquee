#if DEBUG
import Darwin
import Foundation
import SwiftUI
import UIKit

/// A DEBUG-only harness that plays the same streams on VLC and mpv and
/// measures them the same way, started with
/// `-player-benchmark <control URL>` (see `scripts/player-benchmark/`).
///
/// It fetches `<control>/plan`, runs each entry on a fresh adapter, and posts
/// one JSON result per run to `<control>/result`. Bytes and requests come from
/// the control server, which proxies the media, so neither player's own
/// counters are trusted for traffic. Timing reads each engine's live clock.
enum PlayerBenchmark {
    static func controlURL(from arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: "-player-benchmark"), arguments.indices.contains(index + 1) else { return nil }
        return URL(string: arguments[index + 1])
    }
}

/// Engine internals the harness reads; both adapters expose them in DEBUG.
@MainActor
protocol PlayerBenchmarkProbe: PlayerControlling {
    var benchmarkMediaTime: TimeInterval? { get }
    var benchmarkDroppedFrames: Int64 { get }
    var benchmarkVideoView: UIView { get }
}

extension VLCPlayerControllerAdapter: PlayerBenchmarkProbe {
    var benchmarkVideoView: UIView { videoView }
}

extension MPVPlayerControllerAdapter: PlayerBenchmarkProbe {
    var benchmarkVideoView: UIView { videoView }
}

struct PlayerBenchmarkPlan: Decodable {
    struct Run: Decodable {
        let name: String
        let engine: PlaybackEngine
        let url: URL
        /// Absolute seek targets in seconds, in order.
        let seeks: [TimeInterval]
        let steadySeconds: TimeInterval
        let rateMbps: Double
        let latencyMs: Double
        /// A label for an engine configuration, e.g. "mpv-lean".
        let variant: String?
        /// mpv options set on the fresh adapter before the file loads.
        let mpvOptions: [String: String]?
    }

    let runs: [Run]
}

@MainActor
final class PlayerBenchmarkRunner: ObservableObject {
    @Published private(set) var status = "Loading plan…"
    @Published private(set) var videoView: UIView?

    private let control: URL
    private var adapter: (any PlayerBenchmarkProbe)?

    init(control: URL) {
        self.control = control
    }

    func run() async {
        do {
            let (data, _) = try await URLSession.shared.data(from: control.appendingPathComponent("plan"))
            let plan = try JSONDecoder().decode(PlayerBenchmarkPlan.self, from: data)
            for (index, run) in plan.runs.enumerated() {
                status = "\(index + 1)/\(plan.runs.count) · \(run.engine.shortTitle) · \(run.name)"
                let result = await measure(run)
                try await post("result", json: result)
            }
            status = "Done: \(plan.runs.count) runs"
            try await post("result", json: ["done": true])
        } catch {
            status = "Benchmark failed: \(error)"
            try? await post("log", json: ["error": "\(error)"])
        }
    }

    // MARK: Measuring

    private func measure(_ run: PlayerBenchmarkPlan.Run) async -> [String: Any] {
        var result: [String: Any] = ["name": run.name, "engine": run.engine.rawValue, "variant": run.variant ?? run.engine.rawValue, "rateMbps": run.rateMbps, "latencyMs": run.latencyMs]
        _ = try? await get("config?rate_mbps=\(run.rateMbps)&latency_ms=\(run.latencyMs)")
        let adapter: any PlayerBenchmarkProbe
        if run.engine == .mpv {
            let mpv = MPVPlayerControllerAdapter()
            run.mpvOptions?.forEach { mpv.benchmarkSetOption($0.key, $0.value) }
            adapter = mpv
        } else {
            adapter = VLCPlayerControllerAdapter()
        }
        self.adapter = adapter
        videoView = adapter.benchmarkVideoView
        // Let the view join the window before the first frame is drawn.
        try? await Task.sleep(for: .milliseconds(500))
        let failures = Task { () -> String? in
            for await event in adapter.events {
                if case let .failed(message) = event { return message }
            }
            return nil
        }
        defer { failures.cancel() }

        _ = try? await get("reset")
        let memoryBefore = Self.physicalFootprint()
        let started = Self.now
        adapter.replaceCurrentItem(url: run.url, preservingSelections: false)
        adapter.play()
        guard let playing = await waitForClock(atLeast: 0.5, adapter: adapter, timeout: 60) else {
            result["error"] = "no playback within 60 s"
            await tearDown(adapter)
            return result
        }
        let startupTraffic = try? await stats()
        result["startupSeconds"] = playing - started - 0.5
        result["startupBytes"] = startupTraffic?.bytes
        result["startupRequests"] = startupTraffic?.requests

        // Steady playback: CPU, memory, drops and stalls.
        _ = try? await get("reset")
        let cpuBefore = Self.cpuSeconds()
        let wallBefore = Self.now
        let mediaBefore = adapter.benchmarkMediaTime ?? 0
        let droppedBefore = adapter.benchmarkDroppedFrames
        var peakMemory = Self.physicalFootprint()
        while Self.now - wallBefore < run.steadySeconds {
            try? await Task.sleep(for: .milliseconds(500))
            peakMemory = max(peakMemory, Self.physicalFootprint())
        }
        let wall = Self.now - wallBefore
        let steadyTraffic = try? await stats()
        result["steadyCPUPercent"] = (Self.cpuSeconds() - cpuBefore) / wall * 100
        result["steadyStallSeconds"] = max(0, wall - ((adapter.benchmarkMediaTime ?? mediaBefore) - mediaBefore))
        result["steadyDroppedFrames"] = adapter.benchmarkDroppedFrames - droppedBefore
        result["steadyBytes"] = steadyTraffic?.bytes
        result["steadyMbps"] = Double(steadyTraffic?.bytes ?? 0) * 8 / wall / 1_000_000
        result["peakMemoryMB"] = Double(peakMemory) / 1_048_576
        result["memoryGrowthMB"] = Double(peakMemory - memoryBefore) / 1_048_576

        // Seeks: time until the clock has run 0.5 s past the target.
        var seeks: [[String: Any]] = []
        for target in run.seeks {
            _ = try? await get("reset")
            let requested = Self.now
            await adapter.seek(to: target)
            let resumed = await waitForClock(atLeast: target + 0.5, below: target + 30, adapter: adapter, timeout: 60)
            let traffic = try? await stats()
            var seek: [String: Any] = ["target": target, "bytes": traffic?.bytes ?? 0, "requests": traffic?.requests ?? 0]
            if let resumed {
                seek["seconds"] = resumed - requested - 0.5
            } else {
                seek["error"] = "did not resume within 60 s"
            }
            seeks.append(seek)
            try? await Task.sleep(for: .seconds(2))
        }
        result["seeks"] = seeks
        if let message = await Self.firstValue(of: failures) { result["playerError"] = message }
        await tearDown(adapter)
        return result
    }

    /// Returns when the engine's clock first reads at least `target` (and
    /// below `ceiling`, so a stale pre-seek position does not count).
    private func waitForClock(atLeast target: TimeInterval, below ceiling: TimeInterval = .infinity, adapter: any PlayerBenchmarkProbe, timeout: TimeInterval) async -> TimeInterval? {
        let deadline = Self.now + timeout
        while Self.now < deadline {
            if let time = adapter.benchmarkMediaTime, time >= target, time < ceiling { return Self.now }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private func tearDown(_ adapter: any PlayerBenchmarkProbe) async {
        adapter.stop()
        videoView = nil
        self.adapter = nil
        try? await Task.sleep(for: .seconds(2))
    }

    private static func firstValue(of task: Task<String?, Never>) async -> String? {
        task.cancel()
        return await task.value
    }

    // MARK: Control server

    private struct Traffic: Decodable {
        let bytes: Int
        let requests: Int
    }

    private func stats() async throws -> Traffic {
        try JSONDecoder().decode(Traffic.self, from: try await get("stats"))
    }

    private func get(_ path: String) async throws -> Data {
        guard let url = URL(string: control.absoluteString + "/" + path) else { throw URLError(.badURL) }
        return try await URLSession.shared.data(from: url).0
    }

    private func post(_ path: String, json: Any) async throws {
        var request = URLRequest(url: control.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        _ = try await URLSession.shared.data(for: request)
    }

    // MARK: Process metrics

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func physicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

struct PlayerBenchmarkView: View {
    @StateObject private var runner: PlayerBenchmarkRunner

    init(control: URL) {
        _runner = StateObject(wrappedValue: PlayerBenchmarkRunner(control: control))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let videoView = runner.videoView {
                BenchmarkVideoRepresentable(view: videoView)
                    .id(ObjectIdentifier(videoView))
            }
            Text(runner.status)
                .font(.system(size: 28, weight: .semibold).monospacedDigit())
                .padding(18)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                .padding(48)
                .accessibilityIdentifier("benchmark.status")
        }
        .ignoresSafeArea()
        .task { await runner.run() }
    }
}

private struct BenchmarkVideoRepresentable: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
