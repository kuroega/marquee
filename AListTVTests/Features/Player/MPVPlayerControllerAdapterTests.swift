import Foundation
import XCTest
@testable import AListTV

/// Drives the real mpv engine with a short silent audio file.
@MainActor
final class MPVPlayerControllerAdapterTests: XCTestCase {
    private var media: URL!

    override func setUp() async throws {
        media = FileManager.default.temporaryDirectory.appendingPathComponent("mpv-adapter-\(UUID().uuidString).wav")
        try Self.silentWAV(seconds: 30).write(to: media)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: media)
    }

    func testReportsPlayingAfterReplacingAPlayingItem() async throws {
        let adapter = MPVPlayerControllerAdapter()
        adapter.replaceCurrentItem(url: media, preservingSelections: false)
        adapter.play()
        try await waitUntil("the first item plays") { adapter.currentTime > 0.3 }
        XCTAssertTrue(adapter.isPlaying)

        // Autoplay, picking another episode and reopening a stream all replace
        // the item while it plays and start the next one right away.
        for _ in 0..<3 {
            adapter.replaceCurrentItem(url: media, preservingSelections: false)
            XCTAssertFalse(adapter.isPlaying)
            adapter.play()
            try await waitUntil("the next item plays") { adapter.currentTime > 0.3 }
            XCTAssertTrue(adapter.isPlaying, "The clock runs, so the player must not look paused")
        }

        // The play/pause button acts on `isPlaying`, so it must follow a pause too.
        adapter.pause()
        try await waitUntil("the pause is reported") { !adapter.isPlaying }
        adapter.play()
        try await waitUntil("the resume is reported") { adapter.isPlaying }
        adapter.stop()
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting until \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func silentWAV(seconds: Int) -> Data {
        let sampleRate = 44_100, channels = 2, bytesPerSample = 2
        let byteCount = seconds * sampleRate * channels * bytesPerSample
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(channels)); append(UInt32(sampleRate))
        append(UInt32(sampleRate * channels * bytesPerSample)); append(UInt16(channels * bytesPerSample)); append(UInt16(bytesPerSample * 8))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
        data.append(Data(count: byteCount))
        return data
    }
}
