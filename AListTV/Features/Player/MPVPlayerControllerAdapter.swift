import AVFoundation
import Combine
import CoreText
import Foundation
import Libmpv
import QuartzCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// libmpv-backed controller (MPVKit). Video is drawn by `vo=gpu-next` through
/// MoltenVK into the view's CAMetalLayer, decoded by VideoToolbox when it can.
///
/// The file is opened on the first `play()`, not in `replaceCurrentItem`: a
/// resume seek requested before then becomes the `start` of the load, so mpv
/// reads from the resume point instead of from the beginning of the file.
@MainActor
final class MPVPlayerControllerAdapter: NSObject, ObservableObject, PlayerControlling {
    let videoView = MPVVideoView(frame: .zero)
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

    private var mpv: OpaquePointer?
    private var continuation: AsyncStream<PlayerEvent>.Continuation!
    private var currentURL: URL?
    /// The current URL has not been handed to mpv yet.
    private var needsLoad = false
    private var isFileLoaded = false
    private var isPaused = true
    private var isPausedForCache = false
    private var pendingSeekSeconds: TimeInterval?
    private var pendingExternalSubtitles: [(url: URL, id: String, title: String)] = []
    /// External subtitle URL → (app id, title), to recognise its mpv track.
    private var externalSubtitlesByURL: [String: (id: String, title: String)] = [:]
    /// mpv track id → app id of the external subtitle it came from.
    private var externalTrackIDs: [String: String] = [:]
    private var preferredAudioTrackID: String?
    private var preferredEmbeddedSubtitleTrackID: String?
    private var subtitleDelay: TimeInterval = 0
    private var hasStartedPlayback = false
    private var hasEmittedEnded = false
    private var lastObservedTime: TimeInterval = 0
    /// Where the stream stopped short of the end; playing again reopens here.
    private var interruptedTime: TimeInterval?
    private var diagnosticsEnabled = false
    private var nextDiagnosticsUpdateTime: TimeInterval = 0
    private var counters = DiagnosticCounters()
    private var isDrainScheduled = false

    /// mpv has no running totals for bytes read or frames shown; they are
    /// integrated from its rates, once a second.
    private struct DiagnosticCounters {
        var lastUptime: TimeInterval?
        var inputBytes: Double = 0
        var demuxBytes: Double = 0
        var displayedFrames: Double = 0
    }

    override init() {
        var captured: AsyncStream<PlayerEvent>.Continuation!
        events = AsyncStream { captured = $0 }
        continuation = captured
        super.init()
#if !os(macOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
#endif
        setUpMPV()
#if os(iOS)
        videoView.onResize = { [weak self] in self?.scheduleVideoReconfigure() }
#endif
#if canImport(UIKit)
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
#endif
    }

    private func setUpMPV() {
        guard let handle = mpv_create() else { return }
        mpv = handle
        var layer = Int64(Int(bitPattern: Unmanaged.passUnretained(videoView.metalLayer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layer)
        var options: [(String, String)] = [
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            ("hwdec", "videotoolbox"),
            ("video-rotate", "no"),
            ("idle", "yes"),
            ("keep-open", "no"),
            ("pause", "yes"),
            ("input-default-bindings", "no"),
            ("input-vo-keyboard", "no"),
            // About 30 s ahead at 8 Mbit/s. In the Simulator benchmark a
            // 150 MiB cache seeked no faster but cost ~100 MB more memory
            // and refilled ~150 MB after every start and seek.
            ("cache", "yes"),
            ("demuxer-max-bytes", "32MiB"),
            ("demuxer-max-back-bytes", "8MiB"),
            ("network-timeout", "20"),
            ("stream-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=10"),
            ("embeddedfonts", "yes"),
        ]
#if os(macOS)
        // mpv 0.41's coreaudio output adds a system device listener before
        // the steps that can fail (it rejects mono, for one) and doesn't
        // remove it when init fails. The next device change, such as an
        // AirPlay speaker appearing, calls the listener with the freed AO
        // and crashes. The avfoundation output has no such listener.
        options.append(("ao", "avfoundation"))
#endif
#if DEBUG
        mpv_request_log_messages(handle, "warn")
#endif
        if let fontURL = Bundle.main.url(forResource: "NotoSansCJKsc-Regular", withExtension: "otf") {
            CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
            // libass falls back to its default family for fonts a script names
            // but the device lacks; the directory holds the CJK font under it.
            if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
               let fonts = SubtitleFontDirectory.prepare(bundledFont: fontURL, cachesDirectory: caches) {
                options.append(("sub-fonts-dir", fonts.path))
            }
        }
        options += Self.subtitleOptions(for: subtitleAppearance)
        for (name, value) in options {
            mpv_set_option_string(handle, name, value)
        }
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            mpv = nil
            return
        }
        for (name, format) in Self.observedProperties {
            mpv_observe_property(handle, 0, name, format)
        }
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            let adapter = Unmanaged<MPVPlayerControllerAdapter>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { adapter.scheduleDrain() } }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private static let observedProperties: [(String, mpv_format)] = [
        ("time-pos", MPV_FORMAT_DOUBLE),
        ("duration", MPV_FORMAT_DOUBLE),
        ("pause", MPV_FORMAT_FLAG),
        ("paused-for-cache", MPV_FORMAT_FLAG),
        ("seekable", MPV_FORMAT_FLAG),
        ("demuxer-cache-time", MPV_FORMAT_DOUBLE),
        ("track-list", MPV_FORMAT_NONE),
        ("aid", MPV_FORMAT_NONE),
        ("sid", MPV_FORMAT_NONE),
    ]

    static func subtitleOptions(for appearance: SubtitleAppearance) -> [(String, String)] {
        let alpha = Int((appearance.opacity.fraction * 255).rounded())
        return [
            ("sub-font", appearance.font.vlcFontName),
            ("sub-color", String(format: "#%02X%06X", alpha, appearance.color.vlcColorValue)),
        ]
    }

    // MARK: PlayerControlling

    func replaceCurrentItem(url: URL, preservingSelections: Bool) {
        command(["stop"])
        currentURL = url
        needsLoad = true
        isFileLoaded = false
        isPaused = true
        isPausedForCache = false
        currentTime = 0
        duration = 0
        isPlaying = false
        isSeekable = false
        isBuffering = false
        bufferedTime = 0
        hasStartedPlayback = false
        hasEmittedEnded = false
        lastObservedTime = 0
        interruptedTime = nil
        pendingSeekSeconds = nil
        pendingExternalSubtitles = []
        externalSubtitlesByURL = [:]
        externalTrackIDs = [:]
        selectedExternalSubtitleID = nil
        audioTracks = []
        embeddedSubtitleTracks = []
        diagnostics = nil
        counters = DiagnosticCounters()
        nextDiagnosticsUpdateTime = 0
        if !preservingSelections {
            preferredAudioTrackID = nil
            preferredEmbeddedSubtitleTrackID = nil
        }
    }

    func play() {
        if let interruptedTime {
            self.interruptedTime = nil
            pendingSeekSeconds = interruptedTime
            needsLoad = currentURL != nil
        }
        if needsLoad, let currentURL {
            needsLoad = false
            isFileLoaded = false
            isBuffering = true
            var fileOptions = ["pause=no"]
            if let start = pendingSeekSeconds, start > 0 {
                fileOptions.append(String(format: "start=%.3f", start))
                currentTime = start
                lastObservedTime = start
            }
            pendingSeekSeconds = nil
            command(["loadfile", currentURL.absoluteString, "replace", "-1", fileOptions.joined(separator: ",")])
            return
        }
        setFlag("pause", false)
    }

    func pause() { setFlag("pause", true) }

    func stop() {
        hasStartedPlayback = false
        interruptedTime = nil
        command(["stop"])
        needsLoad = currentURL != nil
        isFileLoaded = false
        isPlaying = false
        isBuffering = false
    }

    func seek(to seconds: TimeInterval) async {
        interruptedTime = nil
        let target = PlaybackPresentation.clampedSeekTarget(seconds, duration: duration)
        currentTime = target
        lastObservedTime = target
        hasEmittedEnded = false
        guard isFileLoaded else {
            pendingSeekSeconds = target
            return
        }
        command(["seek", String(format: "%.3f", target), "absolute"])
    }

    func selectAudioTrack(id: String) {
        preferredAudioTrackID = id
        setString("aid", id)
    }

    func selectEmbeddedSubtitle(id: String?) {
        guard let id else {
            setString("sid", "no")
            preferredEmbeddedSubtitleTrackID = nil
            selectedExternalSubtitleID = nil
            refreshTracks()
            return
        }
        guard externalTrackIDs[id] == nil else { return }
        preferredEmbeddedSubtitleTrackID = id
        selectedExternalSubtitleID = nil
        setString("sid", id)
        refreshTracks()
    }

    func selectLoadedExternalSubtitle(id: String) -> Bool {
        guard let trackID = externalTrackIDs.first(where: { $0.value == id })?.key else { return false }
        setString("sid", trackID)
        preferredEmbeddedSubtitleTrackID = nil
        selectedExternalSubtitleID = id
        refreshTracks()
        return true
    }

    func addExternalSubtitle(url: URL, id: String, title: String) -> Bool {
        externalSubtitlesByURL[url.absoluteString] = (id, title)
        guard isFileLoaded else {
            pendingExternalSubtitles.append((url, id, title))
            return true
        }
        return command(["sub-add", url.absoluteString, "select", title]) >= 0
    }

    func setSubtitleAppearance(_ appearance: SubtitleAppearance) {
        subtitleAppearance = appearance
        for (name, value) in Self.subtitleOptions(for: appearance) {
            setString(name, value)
        }
    }

    func setSubtitleDelay(_ seconds: TimeInterval) {
        subtitleDelay = seconds
        var value = seconds
        if let mpv { mpv_set_property(mpv, "sub-delay", MPV_FORMAT_DOUBLE, &value) }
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
    /// The playback clock read straight from mpv, for the benchmark.
    var benchmarkMediaTime: TimeInterval? {
        guard isFileLoaded else { return nil }
        let value = getDouble("time-pos")
        return value.isFinite ? value : nil
    }

    var benchmarkDroppedFrames: Int64 { getInt("frame-drop-count") + getInt("decoder-frame-drop-count") }
    var benchmarkHardwareDecoder: String? { getString("hwdec-current") }

    /// Overrides an mpv option for one benchmark variant (e.g. a smaller cache).
    func benchmarkSetOption(_ name: String, _ value: String) { setString(name, value) }
#endif

    // MARK: Events

    private func scheduleDrain() {
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isDrainScheduled = false
                self?.drainEvents()
            }
        }
    }

    private func drainEvents() {
        while let mpv, let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {
            handle(event.pointee)
        }
    }

    private func handle(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return }
            handlePropertyChange(property)
        case MPV_EVENT_START_FILE:
            isBuffering = true
        case MPV_EVENT_FILE_LOADED:
            handleFileLoaded()
        case MPV_EVENT_PLAYBACK_RESTART:
            hasStartedPlayback = true
            updateBuffering()
        case MPV_EVENT_END_FILE:
            guard let endFile = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { return }
            handleEndFile(endFile)
        case MPV_EVENT_LOG_MESSAGE:
#if DEBUG
            if let message = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee {
                print("[mpv] \(String(cString: message.prefix)) \(String(cString: message.level)): \(String(cString: message.text))", terminator: "")
            }
#endif
            break
        default:
            break
        }
    }

    private func handlePropertyChange(_ property: mpv_event_property) {
        let name = String(cString: property.name)
        func double() -> Double? {
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return nil }
            return data.assumingMemoryBound(to: Double.self).pointee
        }
        func flag() -> Bool? {
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return nil }
            return data.assumingMemoryBound(to: Int32.self).pointee != 0
        }
        switch name {
        case "time-pos":
            guard let value = double(), value.isFinite else { return }
            currentTime = max(0, value)
            lastObservedTime = currentTime
            refreshDiagnostics()
        case "duration":
            duration = max(0, double() ?? 0)
        case "pause":
            let paused = flag() ?? true
            let wasPaused = isPaused
            isPaused = paused
            isPlaying = isFileLoaded && !paused
            if paused, !wasPaused, hasStartedPlayback { continuation.yield(.paused) }
            updateBuffering()
        case "paused-for-cache":
            isPausedForCache = flag() ?? false
            updateBuffering()
        case "seekable":
            isSeekable = flag() ?? false
        case "demuxer-cache-time":
            if let value = double(), value.isFinite { bufferedTime = max(currentTime, value) }
        case "track-list", "aid", "sid":
            refreshTracks()
        default:
            break
        }
    }

    private func handleFileLoaded() {
        isFileLoaded = true
        // mpv reports `pause` only when it differs from the last report.
        // Stopping a playing file pauses and loading the next one unpauses,
        // often too fast to be reported, so ask instead of waiting for it.
        isPaused = getFlag("pause")
        isPlaying = !isPaused
        if let preferredAudioTrackID { setString("aid", preferredAudioTrackID) }
        if let preferredEmbeddedSubtitleTrackID { setString("sid", preferredEmbeddedSubtitleTrackID) }
        if subtitleDelay != 0 { setSubtitleDelay(subtitleDelay) }
        let queued = pendingExternalSubtitles
        pendingExternalSubtitles = []
        for subtitle in queued {
            command(["sub-add", subtitle.url.absoluteString, "select", subtitle.title])
        }
        if let target = pendingSeekSeconds {
            pendingSeekSeconds = nil
            command(["seek", String(format: "%.3f", target), "absolute"])
        }
        refreshTracks()
    }

    private func handleEndFile(_ endFile: mpv_event_end_file) {
        // `stop` and `loadfile replace` end the previous file on purpose.
        guard endFile.reason == MPV_END_FILE_REASON_EOF || endFile.reason == MPV_END_FILE_REASON_ERROR else { return }
        let stoppedTime = max(currentTime, lastObservedTime)
        let didStart = hasStartedPlayback
        isFileLoaded = false
        isPlaying = false
        isBuffering = false
        bufferedTime = 0
        needsLoad = currentURL != nil
        if endFile.reason == MPV_END_FILE_REASON_ERROR {
            hasStartedPlayback = false
            let reason = String(cString: mpv_error_string(endFile.error))
            continuation.yield(.failed(message: "视频播放失败（\(reason)），请检查文件或网络连接。"))
            return
        }
        if didStart, PlaybackPresentation.isNearEnd(currentTime: stoppedTime, duration: duration) {
            guard !hasEmittedEnded else { return }
            hasEmittedEnded = true
            continuation.yield(.ended)
        } else if didStart, duration > 0, interruptedTime == nil {
            interruptedTime = stoppedTime
            currentTime = stoppedTime
            continuation.yield(.interrupted(position: stoppedTime))
        }
    }

    private func updateBuffering() {
        isBuffering = isPausedForCache || (!isFileLoaded && !needsLoad && currentURL != nil && !isPaused)
    }

    private func refreshTracks() {
        guard mpv != nil else { return }
        let count = Int(getInt("track-list/count"))
        var audio: [PlaybackTrackOption] = []
        var subtitles: [PlaybackTrackOption] = []
        var selectedExternal: String?
        for index in 0..<count {
            let prefix = "track-list/\(index)"
            guard let type = getString("\(prefix)/type") else { continue }
            let id = String(getInt("\(prefix)/id"))
            let selected = getFlag("\(prefix)/selected")
            if type == "sub", getFlag("\(prefix)/external") {
                if let file = getString("\(prefix)/external-filename"), let external = externalSubtitlesByURL[file] {
                    externalTrackIDs[id] = external.id
                    if selected { selectedExternal = external.id }
                }
                continue
            }
            let language = getString("\(prefix)/lang")?.nilIfEmpty
            let codec = getString("\(prefix)/codec")?.nilIfEmpty
            let option: (String) -> PlaybackTrackOption = { fallback in
                PlaybackTrackOption(
                    id: id,
                    title: PlaybackPresentation.trackTitle(name: self.getString("\(prefix)/title"), description: nil, language: language, fallback: fallback),
                    languageCode: language, codec: codec, isSelected: selected
                )
            }
            switch type {
            case "audio": audio.append(option("Audio \(audio.count + 1)"))
            case "sub": subtitles.append(option("Subtitle \(subtitles.count + 1)"))
            default: break
            }
        }
        audioTracks = audio
        embeddedSubtitleTracks = subtitles
        selectedExternalSubtitleID = selectedExternal
    }

    // MARK: Diagnostics

    private func refreshDiagnostics(force: Bool = false) {
        guard diagnosticsEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now >= nextDiagnosticsUpdateTime else { return }
        nextDiagnosticsUpdateTime = now + 1
        diagnostics = collectDiagnostics(at: now)
    }

    private func collectDiagnostics(at now: TimeInterval) -> PlaybackDiagnosticsSnapshot {
        let inputRate = max(0, getDouble("cache-speed"))
        let demuxRate = max(0, (getDouble("video-bitrate") + getDouble("audio-bitrate")) / 8)
        let frameRate = getDouble("estimated-vf-fps")
        if let last = counters.lastUptime {
            let seconds = now - last
            counters.inputBytes += inputRate * seconds
            counters.demuxBytes += demuxRate * seconds
            if isPlaying, frameRate.isFinite { counters.displayedFrames += max(0, frameRate) * seconds }
        }
        counters.lastUptime = now
        let width = getInt("video-params/w")
        let height = getInt("video-params/h")
        let containerFPS = getDouble("container-fps")
        var videoCodec = getString("video-codec")?.nilIfEmpty
        if let hwdec = getString("hwdec-current")?.nilIfEmpty, hwdec != "no" {
            videoCodec = [videoCodec, "(\(hwdec))"].compactMap { $0 }.joined(separator: " ")
        }
        let audio = audioTracks.first(where: \.isSelected)
        let subtitle = embeddedSubtitleTracks.first(where: \.isSelected)
        let externalTitle = selectedExternalSubtitleID.flatMap { id in externalSubtitlesByURL.values.first { $0.id == id }?.title }
        return PlaybackDiagnosticsSnapshot(
            engine: .mpv, currentTime: currentTime, duration: duration, isPlaying: isPlaying, isSeekable: isSeekable,
            inputBytesRead: Int64(counters.inputBytes), inputBitrate: inputRate,
            demuxBytesRead: Int64(counters.demuxBytes), demuxBitrate: demuxRate,
            demuxCorrupted: 0, demuxDiscontinuity: 0,
            decodedVideo: 0, decodedAudio: 0,
            displayedPictures: Int64(counters.displayedFrames),
            latePictures: getInt("mistimed-frame-count"),
            lostPictures: getInt("frame-drop-count") + getInt("decoder-frame-drop-count"),
            playedAudioBuffers: 0, lostAudioBuffers: 0,
            videoResolution: width > 0 && height > 0 ? "\(width)×\(height)" : nil,
            videoFrameRate: containerFPS > 0 ? containerFPS : nil,
            videoCodec: videoCodec,
            audioTitle: audio?.title, audioLanguageCode: audio?.languageCode, audioCodec: getString("audio-codec-name")?.nilIfEmpty,
            subtitleTitle: externalTitle ?? subtitle?.title, subtitleLanguageCode: subtitle?.languageCode, subtitleCodec: subtitle?.codec
        )
    }

    // MARK: Background

    /// MoltenVK loses its surface in the background; with video off until the
    /// app returns, the picture comes back instead of staying black. tvOS
    /// pauses; iOS keeps the audio playing (the app has the audio background
    /// mode). mpv can't do Picture in Picture: it draws through MoltenVK into
    /// a Metal layer, and PiP needs an AVPlayerLayer or a sample-buffer layer.
    @objc private func didEnterBackground() {
#if !os(iOS)
        pause()
#endif
        setString("vid", "no")
    }

    @objc private func willEnterForeground() {
        setString("vid", "auto")
    }

#if os(iOS)
    private var reconfigureTask: Task<Void, Never>?

    /// mpv's MoltenVK context picks up a new drawable size only when the
    /// video output reconfigures; turning video off and back on does that
    /// (the decoder refills from the demuxer cache). Waits for the rotation
    /// to settle first.
    private func scheduleVideoReconfigure() {
        reconfigureTask?.cancel()
        reconfigureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.isFileLoaded,
                  UIApplication.shared.applicationState != .background,
                  let video = self.getString("vid"), video != "no" else { return }
            self.setString("vid", "no")
            self.setString("vid", video)
        }
    }
#endif

    // MARK: libmpv helpers

    @discardableResult
    private func command(_ arguments: [String]) -> Int32 {
        guard let mpv else { return -1 }
        var cStrings = arguments.map { UnsafePointer<CChar>(strdup($0)) }
        cStrings.append(nil)
        defer { cStrings.forEach { $0.map { free(UnsafeMutablePointer(mutating: $0)) } } }
        return mpv_command(mpv, &cStrings)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        guard let mpv else { return }
        var flag: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &flag)
    }

    private func setString(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }

    private func getDouble(_ name: String) -> Double {
        guard let mpv else { return 0 }
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : 0
    }

    private func getInt(_ name: String) -> Int64 {
        guard let mpv else { return 0 }
        var value: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value) >= 0 ? value : 0
    }

    private func getFlag(_ name: String) -> Bool {
        guard let mpv else { return false }
        var value: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 && value != 0
    }

    private func getString(_ name: String) -> String? {
        guard let mpv, let cString = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(cString) }
        return String(cString: cString)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        continuation.finish()
        if let mpv {
            mpv_set_wakeup_callback(mpv, nil, nil)
            mpv_terminate_destroy(mpv)
        }
    }
}

/// The view mpv renders into: its backing layer is the Metal layer.
#if canImport(UIKit)
final class MPVVideoView: UIView {
    override static var layerClass: AnyClass { MPVMetalLayer.self }
    var metalLayer: MPVMetalLayer { layer as! MPVMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        metalLayer.contentsScale = UIScreen.main.nativeScale
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

#if os(iOS)
    /// Called when the view's size changes after the first layout (rotation).
    var onResize: (() -> Void)?
    private var laidOutSize: CGSize = .zero

    /// MoltenVK sets the drawable size once, so the layer stops tracking its
    /// bounds, and mpv only reads it when its video output reconfigures. On
    /// rotation this keeps the drawable at the view's size and asks the
    /// adapter to reconfigure; otherwise mpv keeps drawing the old frame in
    /// a corner.
    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = metalLayer.contentsScale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 1, size.height > 1, size != laidOutSize else { return }
        let isResize = laidOutSize != .zero
        laidOutSize = size
        metalLayer.drawableSize = size
        if isResize { onResize?() }
    }
#endif
}
#else
final class MPVVideoView: NSView {
    let metalLayer = MPVMetalLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        metalLayer.backgroundColor = NSColor.black.cgColor
        metalLayer.framebufferOnly = true
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        wantsLayer = true
    }

    override func makeBackingLayer() -> CALayer { metalLayer }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalLayer.contentsScale = window?.backingScaleFactor ?? metalLayer.contentsScale
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif

/// MoltenVK sets the drawable to 1×1 to finish a presentation, which flickers
/// and can leave the picture at that size (mpv-player/mpv#13651).
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            guard Int(newValue.width) > 1, Int(newValue.height) > 1 else { return }
            super.drawableSize = newValue
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
