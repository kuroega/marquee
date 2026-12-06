import Charts
import SwiftUI

/// Stats for Nerds: the live playback readout shared by the tvOS and Mac
/// players. `layout` picks the type scale for a TV across the room or a Mac
/// window at arm's length.
struct PlaybackDiagnosticsPanel: View {
    struct Layout {
        var titleSize: CGFloat
        var bodySize: CGFloat
        var sectionSize: CGFloat
        var keyWidth: CGFloat
        var width: CGFloat
        var padding: CGFloat
        var spacing: CGFloat
        var cornerRadius: CGFloat
        var chart: DiagnosticsLineChart.Layout
        /// tvOS shows a focusable "Close" pill; the Mac shows a small close glyph.
        var usesPillCloseButton: Bool

        static let tv = Layout(
            titleSize: 32, bodySize: 22, sectionSize: 18, keyWidth: 130, width: 720,
            padding: 36, spacing: 18, cornerRadius: 32,
            chart: .init(titleSize: 18, legendSize: 17, axisSize: 14, height: 84, lineWidth: 2.5, swatchWidth: 18),
            usesPillCloseButton: true
        )

        static let mac = Layout(
            titleSize: 15, bodySize: 12, sectionSize: 10, keyWidth: 70, width: 400,
            padding: 16, spacing: 10, cornerRadius: 14,
            chart: .init(titleSize: 11, legendSize: 11, axisSize: 9, height: 56, lineWidth: 1.5, swatchWidth: 12),
            usesPillCloseButton: false
        )
    }

    let snapshot: PlaybackDiagnosticsSnapshot
    let history: PlaybackDiagnosticsHistory
    var layout: Layout = .tv
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing) {
            HStack {
                Text("Stats for Nerds").font(.system(size: layout.titleSize, weight: .bold))
                Spacer()
                closeButton
            }
            group("Playback", [
                ("Player", snapshot.engine.title),
                ("Time", time(snapshot.currentTime) + " / " + time(snapshot.duration)),
                ("Playing", snapshot.isPlaying ? "Yes" : "No"),
                ("Seekable", snapshot.isSeekable ? "Yes" : "No")
            ])
            group("Network", [
                ("Input", bytes(snapshot.inputBytesRead) + " · " + bitrate(snapshot.inputBitrate)),
                ("Demux", bytes(snapshot.demuxBytesRead) + " · " + bitrate(snapshot.demuxBitrate)),
                ("Errors", "\(snapshot.demuxCorrupted) corrupt · \(snapshot.demuxDiscontinuity) discontinuities")
            ])
            group("Video", [
                ("Track", "\(snapshot.videoResolution ?? "—") · \(frameRate(snapshot.videoFrameRate)) · \(snapshot.videoCodec ?? "—")"),
                ("Frames", "\(snapshot.decodedVideo) decoded · \(snapshot.displayedPictures) shown · \(snapshot.latePictures) late")
            ])
            group("Audio & Subtitles", [
                ("Audio", metadata(snapshot.audioTitle, snapshot.audioLanguageCode, snapshot.audioCodec)),
                ("Subtitle", metadata(snapshot.subtitleTitle, snapshot.subtitleLanguageCode, snapshot.subtitleCodec))
            ])
            charts
        }
        .font(.system(size: layout.bodySize, weight: .medium).monospacedDigit())
        .frame(width: layout.width, alignment: .leading)
        .padding(layout.padding)
        .glassPanel(cornerRadius: layout.cornerRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.diagnostics")
    }

    @ViewBuilder private var closeButton: some View {
        if layout.usesPillCloseButton {
            Button("Close", action: close).buttonStyle(PillButtonStyle())
        } else {
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: layout.titleSize))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("Close Stats for Nerds")
            .accessibilityLabel("Close")
        }
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: layout.spacing / 2) {
            sectionTitle("Last \(Int(PlaybackDiagnosticsHistory.window))s")
            HStack(alignment: .top, spacing: layout.spacing * 1.5) {
                DiagnosticsLineChart(
                    title: "Bitrate · Mbit/s",
                    samples: history.samples,
                    series: [
                        .init(name: "Input", color: DiagnosticsLineChart.primary) { $0.inputMbps },
                        .init(name: "Demux", color: DiagnosticsLineChart.secondary) { $0.demuxMbps }
                    ],
                    layout: layout.chart
                )
                .accessibilityIdentifier("player.diagnostics.bitrate-chart")
                DiagnosticsLineChart(
                    title: "Frames · per second",
                    samples: history.samples,
                    series: (history.hasRenderedFrames ? [.init(name: "Shown", color: DiagnosticsLineChart.primary) { $0.renderedFPS }] : [])
                        + [.init(name: "Dropped", color: DiagnosticsLineChart.secondary) { $0.droppedFPS }],
                    layout: layout.chart
                )
                .accessibilityIdentifier("player.diagnostics.frames-chart")
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: layout.sectionSize, weight: .bold))
            .tracking(layout.sectionSize * 0.08)
            .foregroundStyle(Theme.accent)
            .padding(.bottom, 2)
    }

    private func group(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: layout.spacing / 3) {
            sectionTitle(title)
            ForEach(rows, id: \.0) { key, value in
                HStack(alignment: .firstTextBaseline, spacing: layout.spacing) {
                    Text(key).foregroundStyle(.white.opacity(0.5)).frame(width: layout.keyWidth, alignment: .leading)
                    Text(value).foregroundStyle(.white.opacity(0.92)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
    }

    private func time(_ value: TimeInterval) -> String { String(format: "%.1fs", value) }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .binary) }
    private func bitrate(_ value: Double) -> String { PlaybackPresentation.diagnosticBitrate(value) }
    private func frameRate(_ value: Double?) -> String { value.map { String(format: "%.2f fps", $0) } ?? "—" }
    private func metadata(_ title: String?, _ language: String?, _ codec: String?) -> String { PlaybackPresentation.diagnosticMetadata(title, language, codec) }
}

/// A small rolling line chart for Stats for Nerds. The legend doubles as
/// the readout: each series shows its latest value next to its swatch.
struct DiagnosticsLineChart: View {
    struct Series {
        let name: String
        let color: Color
        let value: (PlaybackDiagnosticsSample) -> Double?
    }

    struct Layout {
        var titleSize: CGFloat
        var legendSize: CGFloat
        var axisSize: CGFloat
        var height: CGFloat
        var lineWidth: CGFloat
        var swatchWidth: CGFloat
    }

    // Checked for colour-blind separation and contrast on the dark glass panel.
    static let primary = Color(red: 0x4F / 255, green: 0x8A / 255, blue: 0xE6 / 255)
    static let secondary = Color(red: 0xD4 / 255, green: 0x76 / 255, blue: 0x2A / 255)

    let title: String
    let samples: [PlaybackDiagnosticsSample]
    let series: [Series]
    let layout: Layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.titleSize / 3) {
            Text(title).font(.system(size: layout.titleSize, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: layout.legendSize) {
                ForEach(series, id: \.name) { item in
                    HStack(spacing: layout.swatchWidth / 2) {
                        Capsule().fill(item.color).frame(width: layout.swatchWidth, height: max(2, layout.lineWidth * 1.6))
                        Text("\(item.name) \(latest(item))")
                            .font(.system(size: layout.legendSize, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                }
            }
            Chart {
                ForEach(series, id: \.name) { item in
                    ForEach(samples) { sample in
                        if let value = item.value(sample) {
                            LineMark(
                                x: .value("Seconds", sample.elapsed),
                                y: .value("Value", value),
                                series: .value("Series", item.name)
                            )
                            .foregroundStyle(item.color)
                            .lineStyle(StrokeStyle(lineWidth: layout.lineWidth, lineCap: .round, lineJoin: .round))
                            .interpolationMethod(.monotone)
                        }
                    }
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: 0...yMax)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(.white.opacity(0.12))
                    AxisValueLabel().font(.system(size: layout.axisSize).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                }
            }
            .chartLegend(.hidden)
            .frame(height: layout.height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(series.map { "\($0.name) \(latest($0))" }.joined(separator: ", "))
    }

    /// The newest point sits at the right edge; until the window fills, the
    /// line grows in from the left.
    private var xDomain: ClosedRange<Double> {
        let end = max(PlaybackDiagnosticsHistory.window, samples.last?.elapsed ?? 0)
        return (end - PlaybackDiagnosticsHistory.window)...end
    }

    private var yMax: Double {
        let peak = samples.flatMap { sample in series.compactMap { $0.value(sample) } }.max() ?? 0
        return max(1, peak * 1.15)
    }

    private func latest(_ item: Series) -> String {
        guard let value = samples.last.flatMap(item.value) else { return "—" }
        return value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}
