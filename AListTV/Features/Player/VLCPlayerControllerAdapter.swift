import CoreText
import Combine
import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import VLCKit

@MainActor
final class VLCPlayerControllerAdapter: NSObject, ObservableObject, PlayerControlling, VLCMediaPlayerDelegate {
#if os(iOS)
    /// Conforms to VLCKit's Picture in Picture drawable, so VLC draws through
    /// its sample-buffer display, which can move into a PiP window.
    let videoView = VLCPictureInPictureView()
    /// VLC's PiP window controller, once the current video's display is up;
    /// nil before that and after the media is replaced or stopped.
    @Published private(set) var pictureInPicture: VLCPictureInPictureHandle?
#elseif canImport(UIKit)
    let videoView = UIView()
#else
    let videoView = NSView.blackLayerBacked()
#endif
    let events: AsyncStream<PlayerEvent>

    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isSeekable = false
    @Published private(set) var isBuffering = false
    @Published private(set) var bufferedTime: TimeInterval = 0
    @Published private(set) var audioTracks: [PlaybackTrackOption] = []
    @Published private(set) var embeddedSubtitleTracks: [PlaybackTrackOption] = []
    @Published private(set) var selectedExternalSubtitleID: String?
    @Published private(set) var subtitleAppearance = SubtitleAppearance.default
    @Published private(set) var diagnostics: PlaybackDiagnosticsSnapshot?

    private let mediaPlayer = VLCPlayerControllerAdapter.makeMediaPlayer()
    private var continuation: AsyncStream<PlayerEvent>.Continuation!
    private var pendingSeekSeconds: TimeInterval?
    private var pendingExternalSubtitle: ExternalSubtitleOption?
    private var externalTrackIDs: [String: String] = [:]
    private var externalSubtitleTitles: [String: String] = [:]
    private var preferredAudioTrackID: String?
    private var preferredEmbeddedSubtitleTrackID: String?
    private var subtitleDelay: TimeInterval = 0
    private var diagnosticsEnabled = false
    private var nextDiagnosticsUpdateTime: TimeInterval = 0
    private var hasStartedPlayback = false
    private var hasReachedEnd = false
    private var hasEmittedEnded = false
    private var lastObservedTime: TimeInterval = 0
    /// Where the stream stopped short of the end. VLC reopens a stopped media
    /// from its start, so playing again seeks back here.
    private var interruptedTime: TimeInterval?
#if DEBUG
    private var nextStatisticsLogTime: TimeInterval = 0
    private var statisticsAnchor: (uptime: TimeInterval, media: TimeInterval)?
    // `print` only reaches stdout, so it is absent from `log stream`. Emit
    // through the unified log to capture playback evidence on the Simulator.
    private static let statisticsLogger = Logger(subsystem: "com.alist.tv", category: "VLCKitStats")
#endif

    override init() {
        var captured: AsyncStream<PlayerEvent>.Continuation!
        events = AsyncStream { captured = $0 }
        continuation = captured
        super.init()

        mediaPlayer.delegate = self
#if os(iOS)
        videoView.mediaControl = VLCPictureInPictureMediaControl(player: mediaPlayer, adapter: self)
        videoView.onReady = { [weak self] handle in
            Task { @MainActor [weak self] in self?.pictureInPicture = handle }
        }
#endif
        mediaPlayer.drawable = videoView
        mediaPlayer.timeChangeUpdateInterval = 0.5
    }

    private static func makeMediaPlayer() -> VLCMediaPlayer {
        var options = ["--freetype-font=Noto Sans CJK SC"]
        let fontURL = Bundle.main.url(forResource: "NotoSansCJKsc-Regular", withExtension: "otf")
        if let fontURL {
            CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
            // `--freetype-font` only reaches plain-text subtitles; ASS/SSA go
            // through libass, which needs the CJK font in its own directory.
            if let cachesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
               let fontsDirectory = SubtitleFontDirectory.prepare(bundledFont: fontURL, cachesDirectory: cachesDirectory) {
                options.append("--ssa-fontsdir=\(fontsDirectory.path)")
            }
        }
        return VLCMediaPlayer(options: options)
    }

    func replaceCurrentItem(url: URL, preservingSelections: Bool) {
        mediaPlayer.stop()
#if os(iOS)
        pictureInPicture = nil
#endif
        currentTime = 0
        duration = 0
        isPlaying = false
        isSeekable = false
        isBuffering = false
        bufferedTime = 0
        hasStartedPlayback = false
        hasReachedEnd = false
        hasEmittedEnded = false
        lastObservedTime = 0
        interruptedTime = nil
        pendingSeekSeconds = nil
        pendingExternalSubtitle = nil
        externalTrackIDs = [:]
        selectedExternalSubtitleID = nil
        audioTracks = []
        embeddedSubtitleTracks = []
        diagnostics = nil
        externalSubtitleTitles = [:]
        nextDiagnosticsUpdateTime = 0
        if !preservingSelections {
            preferredAudioTrackID = nil
            preferredEmbeddedSubtitleTrackID = nil
        }
#if DEBUG
        nextStatisticsLogTime = 0
        statisticsAnchor = nil
#endif

        guard let media = VLCMedia(url: url) else {
            continuation.yield(.failed(message: "无法创建播放媒体。"))
            return
        }
        media.addOption(":network-caching=3000")
        media.addOption(":http-reconnect")
        if let demux = PlaybackPresentation.vlcDemuxOption(for: url) {
            media.addOption(demux)
        }
        subtitleAppearance.vlcMediaOptions.forEach(media.addOption)
        mediaPlayer.media = media
    }

    func play() {
        if let interruptedTime {
            self.interruptedTime = nil
            pendingSeekSeconds = interruptedTime
        }
        mediaPlayer.play()
    }

    func pause() { mediaPlayer.pause() }

    func stop() {
        // A requested stop is not an interruption.
        hasStartedPlayback = false
        interruptedTime = nil
        mediaPlayer.stop()
#if os(iOS)
        pictureInPicture = nil
#endif
    }

    func seek(to seconds: TimeInterval) async {
        interruptedTime = nil
        let target = PlaybackPresentation.clampedSeekTarget(seconds, duration: duration)
        guard mediaPlayer.isSeekable else {
            pendingSeekSeconds = target
            return
        }
        mediaPlayer.time = VLCTime(int: Int32((target * 1_000).rounded()))
        hasReachedEnd = false
        lastObservedTime = target
        currentTime = target
    }

    func selectAudioTrack(id: String) {
        guard let track = mediaPlayer.audioTracks.first(where: { $0.trackId == id }) else { return }
        track.isSelectedExclusively = true
        preferredAudioTrackID = id
        refreshTracks()
    }

    func selectEmbeddedSubtitle(id: String?) {
        guard let id else {
            mediaPlayer.deselectAllTextTracks()
            preferredEmbeddedSubtitleTrackID = nil
            selectedExternalSubtitleID = nil
            refreshTracks()
            return
        }
        guard let track = mediaPlayer.textTracks.first(where: { $0.trackId == id }), externalTrackIDs[id] == nil else { return }
        mediaPlayer.selectTextTracks([track])
        preferredEmbeddedSubtitleTrackID = id
        selectedExternalSubtitleID = nil
        refreshTracks()
    }

    func selectLoadedExternalSubtitle(id: String) -> Bool {
        guard let trackID = externalTrackIDs.first(where: { $0.value == id })?.key,
              let track = mediaPlayer.textTracks.first(where: { $0.trackId == trackID }) else { return false }
        mediaPlayer.selectTextTracks([track])
        selectedExternalSubtitleID = id
        preferredEmbeddedSubtitleTrackID = nil
        refreshTracks()
        return true
    }

    func addExternalSubtitle(url: URL, id: String, title: String) -> Bool {
        pendingExternalSubtitle = ExternalSubtitleOption(id: id, virtualPath: id, title: title)
        let result = mediaPlayer.addPlaybackSlave(url, type: .subtitle, enforce: true)
        guard result == 0 else {
            pendingExternalSubtitle = nil
            return false
        }
        return true
    }

    func setSubtitleAppearance(_ appearance: SubtitleAppearance) {
        subtitleAppearance = appearance
    }

    func setSubtitleDelay(_ seconds: TimeInterval) {
        subtitleDelay = seconds
        applySubtitleDelay()
    }

    /// VLC keeps the delay on the open input, so a reopened media or a newly
    /// added subtitle track needs it again.
    private func applySubtitleDelay() {
        mediaPlayer.currentVideoSubTitleDelay = Int((subtitleDelay * 1_000_000).rounded())
    }

    func setDiagnosticsEnabled(_ enabled: Bool) {
        diagnosticsEnabled = enabled
        nextDiagnosticsUpdateTime = 0
        if enabled {
            refreshDiagnostics(force: true)
        } else {
            diagnostics = nil
        }
    }

#if DEBUG
    /// The playback clock read straight from libvlc, for the benchmark.
    var benchmarkMediaTime: TimeInterval? {
        guard mediaPlayer.media != nil, mediaPlayer.state == .playing || mediaPlayer.state == .paused else { return nil }
        return TimeInterval(mediaPlayer.time.intValue) / 1_000
    }

    var benchmarkDroppedFrames: Int64 {
        guard let statistics = mediaPlayer.media?.statistics else { return 0 }
        return Int64(statistics.latePictures) + Int64(statistics.lostPictures)
    }
#endif

    nonisolated func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        Task { @MainActor [weak self] in self?.handleStateChange(newState) }
    }

    nonisolated func mediaPlayerTimeChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.refreshTiming() }
    }

    nonisolated func mediaPlayerBufferingChanged(_ progress: Float) {
        Task { @MainActor [weak self] in self?.handleBufferingChange(progress) }
    }

    nonisolated func mediaPlayerLengthChanged(_ length: Int64) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.duration = max(0, TimeInterval(length) / 1_000)
            if self.hasStartedPlayback && PlaybackPresentation.isNearEnd(currentTime: self.currentTime, duration: self.duration) {
                self.hasReachedEnd = true
            }
        }
    }


    nonisolated func mediaPlayerTrackAdded(_ trackID: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in self?.refreshTracks() }
    }

    nonisolated func mediaPlayerTrackRemoved(_ trackID: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in self?.refreshTracks() }
    }

    nonisolated func mediaPlayerTrackUpdated(_ trackID: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in self?.refreshTracks() }
    }

    nonisolated func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        Task { @MainActor [weak self] in self?.handleTrackSelection(type: trackType, selectedID: selectedId) }
    }

    private func handleStateChange(_ state: VLCMediaPlayerState) {
#if os(iOS)
        // The PiP window shows play/pause and the timeline from these.
        defer { pictureInPicture?.controller.invalidatePlaybackState() }
#endif
        switch state {
        case .playing:
            hasStartedPlayback = true
            isPlaying = true
            isSeekable = mediaPlayer.isSeekable
            refreshTracks()
            applySubtitleDelay()
            applyPendingSeekIfPossible()
        case .paused:
            isPlaying = false
            isBuffering = false
            continuation.yield(.paused)
        case .stopped, .stopping, .nothingSpecial:
            let previouslyObservedTime = lastObservedTime
            refreshTiming(force: true)
            let stoppedTime = max(currentTime, previouslyObservedTime, TimeInterval(mediaPlayer.time.intValue) / 1_000)
            let stoppedDuration = max(duration, TimeInterval(mediaPlayer.media?.length.intValue ?? 0) / 1_000)
            let didReachEnd = hasStartedPlayback && (hasReachedEnd || PlaybackPresentation.isNearEnd(currentTime: stoppedTime, duration: stoppedDuration))
            isPlaying = false
            isBuffering = false
            bufferedTime = 0
            if didReachEnd && !hasEmittedEnded {
                hasEmittedEnded = true
                continuation.yield(.ended)
            } else if !didReachEnd, hasStartedPlayback, stoppedDuration > 0, interruptedTime == nil {
                interruptedTime = stoppedTime
                continuation.yield(.interrupted(position: stoppedTime))
            }
            // A stopped player reports time 0; keep showing where it stopped.
            if let interruptedTime {
                currentTime = interruptedTime
                lastObservedTime = interruptedTime
            }
        case .opening:
            break
        case .error:
            isPlaying = false
            // The coordinator recovers from the failure; the stop that follows
            // must not also report an interruption.
            hasStartedPlayback = false
            let message = VLCLibrary.currentErrorMessage?.isEmpty == false ? VLCLibrary.currentErrorMessage! : "视频播放失败，请检查文件或网络连接。"
            continuation.yield(.failed(message: message))
        @unknown default:
            isPlaying = false
        }
    }

    private func handleBufferingChange(_ progress: Float) {
        let fraction = min(max(Double(progress), 0), 1)
        isBuffering = fraction < 1
        guard duration > 0 else {
            bufferedTime = currentTime
            return
        }
        bufferedTime = currentTime + (duration - currentTime) * fraction
    }

    private func handleTrackSelection(type: VLCMedia.TrackType, selectedID: String) {
        if type == .text, let pendingExternalSubtitle,
           mediaPlayer.textTracks.contains(where: { $0.trackId == selectedID }) {
            externalTrackIDs[selectedID] = pendingExternalSubtitle.id
            externalSubtitleTitles[pendingExternalSubtitle.id] = pendingExternalSubtitle.title
            selectedExternalSubtitleID = pendingExternalSubtitle.id
            self.pendingExternalSubtitle = nil
        } else if type == .text, externalTrackIDs[selectedID] == nil {
            selectedExternalSubtitleID = nil
        }
        if type == .text { applySubtitleDelay() }
        refreshTracks()
    }

    private func refreshTiming(force: Bool = false) {
        let milliseconds = mediaPlayer.time.intValue
        let lengthMilliseconds = mediaPlayer.media?.length.intValue ?? 0
        if !isBuffering || force {
            currentTime = max(0, TimeInterval(milliseconds) / 1_000)
            lastObservedTime = currentTime
        }
        duration = max(0, TimeInterval(lengthMilliseconds) / 1_000)
        isSeekable = mediaPlayer.isSeekable
        if hasStartedPlayback && PlaybackPresentation.isNearEnd(currentTime: currentTime, duration: duration) {
            hasReachedEnd = true
        }
        if isSeekable { applyPendingSeekIfPossible() }
        refreshDiagnostics()
#if DEBUG
        logPlaybackStatisticsIfDue()
#endif
    }

    private func refreshTracks() {
        audioTracks = mediaPlayer.audioTracks.enumerated().map { trackOption($0.element, fallback: "Audio \($0.offset + 1)") }
        embeddedSubtitleTracks = mediaPlayer.textTracks.enumerated().compactMap { index, track in
            guard externalTrackIDs[track.trackId] == nil else { return nil }
            return trackOption(track, fallback: "Subtitle \(index + 1)")
        }
        if let preferredAudioTrackID, mediaPlayer.audioTracks.contains(where: { $0.trackId == preferredAudioTrackID }) {
            mediaPlayer.audioTracks.first(where: { $0.trackId == preferredAudioTrackID })?.isSelectedExclusively = true
        }
        if let preferredEmbeddedSubtitleTrackID,
           let track = mediaPlayer.textTracks.first(where: { $0.trackId == preferredEmbeddedSubtitleTrackID }), externalTrackIDs[track.trackId] == nil {
            mediaPlayer.selectTextTracks([track])
        }
        refreshDiagnostics()
    }

    private func trackOption(_ track: VLCMediaPlayer.Track, fallback: String) -> PlaybackTrackOption {
        let title = PlaybackPresentation.trackTitle(name: track.trackName, description: track.trackDescription, language: track.language, fallback: fallback)
        let language = track.language?.nilIfEmpty
        let codec = track.codecName().nilIfEmpty
        return PlaybackTrackOption(id: track.trackId, title: title, languageCode: language, codec: codec, isSelected: track.isSelected)
    }

    private func refreshDiagnostics(force: Bool = false) {
        guard diagnosticsEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now >= nextDiagnosticsUpdateTime else { return }
        nextDiagnosticsUpdateTime = now + 1
        diagnostics = collectDiagnostics()
    }

    private func collectDiagnostics() -> PlaybackDiagnosticsSnapshot {
        let statistics = mediaPlayer.media?.statistics
        let selectedVideo = mediaPlayer.videoTracks.first(where: \.isSelected)
        let selectedAudio = mediaPlayer.audioTracks.first(where: \.isSelected)
        let selectedSubtitle = mediaPlayer.textTracks.first(where: \.isSelected)
        let video = selectedVideo?.video
        let frameRate = video.flatMap { PlaybackPresentation.frameRate(numerator: $0.frameRate, denominator: $0.frameRateDenominator) }
        return PlaybackDiagnosticsSnapshot(
            engine: .vlc, currentTime: currentTime, duration: duration, isPlaying: isPlaying, isSeekable: isSeekable,
            inputBytesRead: Int64(statistics?.readBytes ?? 0), inputBitrate: Double(statistics?.inputBitrate ?? 0),
            demuxBytesRead: Int64(statistics?.demuxReadBytes ?? 0), demuxBitrate: Double(statistics?.demuxBitrate ?? 0),
            demuxCorrupted: Int64(statistics?.demuxCorrupted ?? 0), demuxDiscontinuity: Int64(statistics?.demuxDiscontinuity ?? 0),
            decodedVideo: Int64(statistics?.decodedVideo ?? 0), decodedAudio: Int64(statistics?.decodedAudio ?? 0),
            displayedPictures: Int64(statistics?.displayedPictures ?? 0), latePictures: Int64(statistics?.latePictures ?? 0),
            lostPictures: Int64(statistics?.lostPictures ?? 0), playedAudioBuffers: Int64(statistics?.playedAudioBuffers ?? 0), lostAudioBuffers: Int64(statistics?.lostAudioBuffers ?? 0),
            videoResolution: video.map { "\($0.width)×\($0.height)" }, videoFrameRate: frameRate, videoCodec: selectedVideo?.codecName().nilIfEmpty,
            audioTitle: selectedAudio.map { trackTitle($0, fallback: "Audio") }, audioLanguageCode: selectedAudio?.language?.nilIfEmpty, audioCodec: selectedAudio?.codecName().nilIfEmpty,
            subtitleTitle: selectedSubtitle.map { externalTrackIDs[$0.trackId].flatMap { externalSubtitleTitles[$0] } ?? trackTitle($0, fallback: "Subtitle") }, subtitleLanguageCode: selectedSubtitle?.language?.nilIfEmpty, subtitleCodec: selectedSubtitle?.codecName().nilIfEmpty
        )
    }

    private func trackTitle(_ track: VLCMediaPlayer.Track, fallback: String) -> String {
        PlaybackPresentation.trackTitle(name: track.trackName, description: track.trackDescription, language: track.language, fallback: fallback)
    }

#if DEBUG
    private func logPlaybackStatisticsIfDue() {
        guard isPlaying else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextStatisticsLogTime else { return }
        nextStatisticsLogTime = now + 5
        let snapshot = collectDiagnostics()
        if statisticsAnchor == nil {
            statisticsAnchor = (now, snapshot.currentTime)
        }
        let anchor = statisticsAnchor ?? (now, snapshot.currentTime)
        let wallSeconds = now - anchor.uptime
        let mediaSeconds = snapshot.currentTime - anchor.media
        // VLCKit exposes the master (audio) clock but not per-stream PTS, so
        // wall-vs-media drift plus late/lost counters stand in for A-V offset.
        // One compact line per sample keeps the `log stream` output greppable.
        let line = "VLCKitStats mediaTime=\(snapshot.currentTime) wallSinceFirst=\(wallSeconds) mediaSinceFirst=\(mediaSeconds) wallMinusMedia=\(wallSeconds - mediaSeconds) audioDelayUs=\(mediaPlayer.currentAudioPlaybackDelay) position=\(mediaPlayer.position) inputBitrate=\(snapshot.inputBitrate) demuxBitrate=\(snapshot.demuxBitrate) decodedVideo=\(snapshot.decodedVideo) decodedAudio=\(snapshot.decodedAudio) displayedPictures=\(snapshot.displayedPictures) latePictures=\(snapshot.latePictures) lostPictures=\(snapshot.lostPictures) playedAudioBuffers=\(snapshot.playedAudioBuffers) lostAudioBuffers=\(snapshot.lostAudioBuffers) demuxDiscontinuity=\(snapshot.demuxDiscontinuity)"
        Self.statisticsLogger.info("\(line, privacy: .public)")
    }
#endif

    private func applyPendingSeekIfPossible() {
        guard let pendingSeekSeconds, mediaPlayer.isSeekable else { return }
        self.pendingSeekSeconds = nil
        let target = duration > 0 ? min(pendingSeekSeconds, duration) : pendingSeekSeconds
        mediaPlayer.time = VLCTime(int: Int32((target * 1_000).rounded()))
        hasReachedEnd = false
        lastObservedTime = target
        currentTime = target
    }

    deinit {
        mediaPlayer.stop()
        continuation.finish()
    }
}

private extension String {
    var nilIfEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

#if os(iOS)
/// VLC's PiP window controller. VLCKit hands it over from its display
/// thread; it is only used on the main actor after that.
struct VLCPictureInPictureHandle: @unchecked Sendable {
    let controller: any VLCPictureInPictureWindowControlling
}

/// The video surface VLC draws into. Conforming to
/// `VLCPictureInPictureDrawable` makes VLC use its sample-buffer display and
/// report, through `pictureInPictureReady`, a controller that starts PiP.
final class VLCPictureInPictureView: UIView, VLCPictureInPictureDrawable {
    // Set once, before the view becomes VLC's drawable; read on VLC's threads.
    nonisolated(unsafe) var mediaControl: VLCPictureInPictureMediaControl?
    nonisolated(unsafe) var onReady: (@Sendable (VLCPictureInPictureHandle) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    nonisolated func mediaController() -> (any VLCPictureInPictureMediaControlling)! {
        mediaControl
    }

    nonisolated func pictureInPictureReady() -> (((any VLCPictureInPictureWindowControlling)?) -> Void)! {
        let onReady = self.onReady
        return { controller in
            guard let controller else { return }
            onReady?(VLCPictureInPictureHandle(controller: controller))
        }
    }
}

/// Answers the PiP window's playback questions from libvlc, which is safe to
/// read from any thread, and sends its commands to the adapter on the main
/// actor.
final class VLCPictureInPictureMediaControl: NSObject, VLCPictureInPictureMediaControlling, @unchecked Sendable {
    private weak var player: VLCMediaPlayer?
    private weak var adapter: VLCPlayerControllerAdapter?

    init(player: VLCMediaPlayer, adapter: VLCPlayerControllerAdapter) {
        self.player = player
        self.adapter = adapter
    }

    func play() {
        Task { @MainActor [weak self] in self?.adapter?.play() }
    }

    func pause() {
        Task { @MainActor [weak self] in self?.adapter?.pause() }
    }

    func seek(by offset: Int64, completion: (() -> Void)!) {
        let done = completion.map { block in UncheckedBlock(block: block) }
        Task { @MainActor [weak self] in
            if let adapter = self?.adapter {
                await adapter.seek(to: adapter.currentTime + TimeInterval(offset) / 1_000)
            }
            done?.block()
        }
    }

    func mediaLength() -> Int64 { Int64(player?.media?.length.intValue ?? 0) }

    func mediaTime() -> Int64 { Int64(player?.time.intValue ?? 0) }

    func isMediaSeekable() -> Bool { player?.isSeekable ?? false }

    func isMediaPlaying() -> Bool { player?.isPlaying ?? false }

    private struct UncheckedBlock: @unchecked Sendable {
        let block: () -> Void
    }
}
#endif
