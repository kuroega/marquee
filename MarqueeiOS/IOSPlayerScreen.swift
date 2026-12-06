import SwiftUI
import UIKit

/// The iPhone and iPad player: the engine's video with touch controls, on
/// the shared `PlayerCoordinator`. The tvOS `PlayerView` isn't used here.
///
/// Tap shows or hides the controls, double-tap on the left or right half
/// skips 10 s, and the scrubber seeks on release. On an iPhone it turns to
/// landscape when it opens and back when it closes, and follows rotation in
/// between.
struct IOSPlayerScreen: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @StateObject private var pictureInPicture = IOSPictureInPicture()
    @State private var orientationBeforePlayer: UIInterfaceOrientation?

    var body: some View {
        stage
            .background(Color.black.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .task {
                // During the cover's presentation the scene still answers for
                // the presenting view controller, so the request waits for it.
                try? await Task.sleep(for: .milliseconds(450))
                orientationBeforePlayer = await IOSPlayerOrientation.turnToLandscape()
            }
            .onDisappear {
                pictureInPicture.reset()
                IOSPlayerOrientation.restore(orientationBeforePlayer)
            }
    }

    /// One stage per engine, so switching engines rebuilds it around the new
    /// adapter and its PiP support.
    @ViewBuilder private var stage: some View {
        if let adapter = coordinator.controller as? VLCPlayerControllerAdapter {
            IOSPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator, pictureInPicture: pictureInPicture)
                .onReceive(adapter.$pictureInPicture) { pictureInPicture.attach(vlc: $0) }
        } else if let adapter = coordinator.controller as? MPVPlayerControllerAdapter {
            IOSPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator, pictureInPicture: pictureInPicture)
                .onAppear { pictureInPicture.reset() }
        } else if let adapter = coordinator.controller as? NativePlayerControllerAdapter {
            IOSPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator, pictureInPicture: pictureInPicture)
                .onAppear { pictureInPicture.attach(native: adapter.videoView) }
        } else {
            Color.black
        }
    }
}

/// Turns an iPhone to landscape for the player and back afterwards. The
/// app's supported orientations stay as they are, so the player still
/// follows rotation. iPad windows are left alone.
@MainActor
enum IOSPlayerOrientation {
    private static var windowScene: UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
    }

    /// Returns the orientation to go back to, if the player turned the screen.
    static func turnToLandscape() async -> UIInterfaceOrientation? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let scene = windowScene else { return nil }
        let current = scene.effectiveGeometry.interfaceOrientation
        guard !current.isLandscape else { return nil }
        // Right after launch the scene can still turn the first request
        // down ("Supported: portrait"), so it asks a few times.
        for _ in 0..<3 {
            refreshSupportedOrientations(in: scene)
            try? await Task.sleep(for: .milliseconds(100))
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled {
                // The player closed while turning; nothing will restore it.
                restore(current)
                return nil
            }
            if scene.effectiveGeometry.interfaceOrientation.isLandscape { break }
        }
        return current
    }

    static func restore(_ orientation: UIInterfaceOrientation?) {
        guard let orientation, orientation.isPortrait, let scene = windowScene,
              scene.effectiveGeometry.interfaceOrientation.isLandscape else { return }
        refreshSupportedOrientations(in: scene)
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
    }

    /// The scene keeps the orientations it last read from the view
    /// controllers (portrait, from the library); without a refresh it turns
    /// the request down even though the player supports landscape.
    private static func refreshSupportedOrientations(in scene: UIWindowScene) {
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
    }
}

/// The panels the control bar opens over the video.
private enum IOSPlayerPanel: Equatable {
    case subtitles, audio, engine, episodes
}

/// The video, gestures and controls for one engine's adapter.
private struct IOSPlayerStage<Adapter: ObservableObject & PlayerControlling>: View {
    @ObservedObject var adapter: Adapter
    let videoView: PlatformView
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var pictureInPicture: IOSPictureInPicture

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubTime: TimeInterval?
    @State private var panel: IOSPlayerPanel?
    @State private var doubleTapSkip: DoubleTapSkip?
    @State private var doubleTapTask: Task<Void, Never>?
    @State private var showsRestartOffer = false
    @State private var diagnosticsHistory = PlaybackDiagnosticsHistory()

    private static var skipInterval: TimeInterval { 10 }

    /// Skips from double-taps in a row on one side, shown as one total.
    private struct DoubleTapSkip: Equatable {
        var forward: Bool
        var seconds: TimeInterval
    }

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            ZStack {
                Color.black.ignoresSafeArea()

                HostedPlatformView(view: videoView)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                IOSSubtitleOverlay(overlay: coordinator.subtitleOverlay, appearance: coordinator.subtitleAppearance, liftsAboveControls: controlsVisible)
                    .ignoresSafeArea()

                gestureLayer(width: proxy.size.width)

                doubleTapFeedback

                if adapter.isBuffering || coordinator.state == .loading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .allowsHitTesting(false)
                }

                if pictureInPicture.isActive {
                    pictureInPicturePlaceholder
                }

                if controlsVisible || panel != nil {
                    controls(isLandscape: isLandscape)
                        .transition(.opacity)
                }

                feedback

                if let diagnostics = adapter.diagnostics {
                    diagnosticsPanel(diagnostics)
                }

                if let panel {
                    panelOverlay(panel, size: proxy.size, isLandscape: isLandscape)
                }

                if let prompt = coordinator.resumePrompt {
                    resumePanel(prompt)
                }

                if case let .failed(message) = coordinator.state {
                    failurePanel(message)
                }
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            coordinator.loadSiblingMedia()
            scheduleHide()
            offerRestartIfResumed()
        }
        .onDisappear {
            hideTask?.cancel()
            doubleTapTask?.cancel()
        }
        .onChange(of: adapter.currentTime) { _, time in coordinator.subtitleOverlay.update(time: time) }
        .onChange(of: adapter.isPlaying) { _, playing in
            if playing { scheduleHide() } else { revealControls() }
        }
        .onChange(of: coordinator.resumedPosition) { _, _ in offerRestartIfResumed() }
        .onChange(of: adapter.diagnostics, initial: true) { old, snapshot in
            guard let snapshot else { return }
            if old == nil { diagnosticsHistory = PlaybackDiagnosticsHistory() }
            diagnosticsHistory.record(snapshot, at: ProcessInfo.processInfo.systemUptime)
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .animation(.easeInOut(duration: 0.2), value: panel)
        .animation(.easeOut(duration: 0.2), value: adapter.diagnostics != nil)
        .animation(.easeOut(duration: 0.15), value: doubleTapSkip)
        .animation(.easeInOut(duration: 0.25), value: showsRestartOffer)
    }

    // MARK: Gestures

    /// Single tap toggles the controls; a double tap on either half skips.
    /// The single tap waits for the double tap to fail.
    private func gestureLayer(width: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in doubleTap(forward: value.location.x >= width / 2) }
                    .exclusively(before: TapGesture().onEnded { toggleControls() })
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder private var doubleTapFeedback: some View {
        if let skip = doubleTapSkip {
            HStack {
                if skip.forward { Spacer() }
                VStack(spacing: 6) {
                    Image(systemName: skip.forward ? "goforward" : "gobackward")
                        .font(.system(size: 30, weight: .semibold))
                    Text("\(Int(skip.seconds)) s")
                        .font(.callout.weight(.semibold).monospacedDigit())
                }
                .frame(width: 110, height: 110)
                .background(.black.opacity(0.45), in: Circle())
                .padding(.horizontal, 48)
                if !skip.forward { Spacer() }
            }
            .id(skip.forward)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    // MARK: Controls

    private func controls(isLandscape: Bool) -> some View {
        ZStack {
            // Dims the picture under the controls; taps pass through to the
            // gesture layer.
            LinearGradient(
                colors: [.black.opacity(0.6), .black.opacity(0.15), .black.opacity(0.15), .black.opacity(0.7)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                transportButtons(isLandscape: isLandscape)
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, isLandscape ? 8 : 16)
            .padding(.vertical, isLandscape ? 8 : 12)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close Player")

            Text(coordinator.nowPlayingTitle)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if pictureInPicture.isPossible {
                Button { pictureInPicture.toggle(); scheduleHide() } label: {
                    Image(systemName: pictureInPicture.isActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(pictureInPicture.isActive ? "Stop Picture in Picture" : "Picture in Picture")
            }
        }
        .buttonStyle(IOSPlayerButtonStyle())
    }

    private func transportButtons(isLandscape: Bool) -> some View {
        HStack(spacing: isLandscape ? 64 : 44) {
            Button { skip(by: -Self.skipInterval) } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 60, height: 60)
            }
            .disabled(!adapter.isSeekable)
            .accessibilityLabel("Back 10 Seconds")

            Button(action: togglePlayback) {
                Image(systemName: adapter.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .frame(width: 76, height: 76)
            }
            .accessibilityLabel(adapter.isPlaying ? "Pause" : "Play")

            Button { skip(by: Self.skipInterval) } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 60, height: 60)
            }
            .disabled(!adapter.isSeekable)
            .accessibilityLabel("Forward 10 Seconds")
        }
        .buttonStyle(IOSPlayerButtonStyle())
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            if showsRestartOffer {
                restartOffer
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }

            IOSScrubber(
                currentTime: adapter.currentTime,
                bufferedTime: adapter.bufferedTime,
                duration: adapter.duration,
                isEnabled: adapter.isSeekable,
                scrubTime: $scrubTime,
                onBegin: { hideTask?.cancel() },
                onCommit: { seek(to: $0); scheduleHide() }
            )
            .padding(.horizontal, 8)

            HStack(spacing: 4) {
                Text(timeText(scrubTime ?? adapter.currentTime) + " / " + timeText(adapter.duration))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.leading, 8)
                    .accessibilityLabel("Elapsed \(timeText(scrubTime ?? adapter.currentTime)) of \(timeText(adapter.duration))")

                Spacer(minLength: 8)

                if coordinator.siblingMedia.count > 1 {
                    panelButton(.episodes, systemImage: "list.bullet", label: "Episodes")
                }
                panelButton(.subtitles, systemImage: coordinator.subtitleSelection == .off ? "captions.bubble" : "captions.bubble.fill", label: "Subtitles")
                panelButton(.audio, systemImage: "speaker.wave.2", label: "Audio")
                panelButton(.engine, systemImage: "gearshape", label: "Playback Options")
            }
            .buttonStyle(IOSPlayerButtonStyle())
        }
    }

    private func panelButton(_ target: IOSPlayerPanel, systemImage: String, label: String) -> some View {
        Button {
            hideTask?.cancel()
            panel = target
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    /// Shown for a few seconds after playback picked up from a resume point.
    private var restartOffer: some View {
        Button {
            showsRestartOffer = false
            coordinator.restartFromBeginning()
        } label: {
            Label("Play from Beginning", systemImage: "backward.end.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Panels

    private func panelOverlay(_ panel: IOSPlayerPanel, size: CGSize, isLandscape: Bool) -> some View {
        ZStack(alignment: isLandscape ? .trailing : .bottom) {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { closePanel() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Close Panel")

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title(of: panel)).font(.headline)
                    Spacer()
                    Button(action: closePanel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Done")
                }
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .padding(.top, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        panelContent(panel)
                    }
                    .padding(.bottom, 16)
                }
            }
            .frame(width: isLandscape ? min(380, size.width * 0.55) : nil)
            .frame(maxWidth: isLandscape ? nil : .infinity)
            .frame(maxHeight: isLandscape ? .infinity : size.height * 0.6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(isLandscape ? 8 : 0)
            .environment(\.colorScheme, .dark)
            .transition(.move(edge: isLandscape ? .trailing : .bottom).combined(with: .opacity))
        }
    }

    private func title(of panel: IOSPlayerPanel) -> String {
        switch panel {
        case .subtitles: "Subtitles"
        case .audio: "Audio"
        case .engine: "Playback"
        case .episodes: "Episodes"
        }
    }

    @ViewBuilder private func panelContent(_ panel: IOSPlayerPanel) -> some View {
        switch panel {
        case .subtitles: subtitlePanel
        case .audio: audioPanel
        case .engine: enginePanel
        case .episodes: episodesPanel
        }
    }

    @ViewBuilder private var subtitlePanel: some View {
        IOSPanelRow(title: "Off", isSelected: coordinator.subtitleSelection == .off) { selectSubtitle(.off) }
        if !adapter.embeddedSubtitleTracks.isEmpty {
            IOSPanelSection("Embedded")
            ForEach(adapter.embeddedSubtitleTracks) { track in
                IOSPanelRow(title: track.title, isSelected: coordinator.subtitleSelection == .embedded(trackID: track.id)) {
                    selectSubtitle(.embedded(trackID: track.id))
                }
            }
        }
        IOSPanelSection("Files")
        switch coordinator.externalSubtitleDiscoveryState {
        case .idle, .loading:
            IOSPanelNote("Looking for subtitle files…")
        case let .failed(message):
            IOSPanelNote(message)
            IOSPanelRow(title: "Try Again", systemImage: "arrow.clockwise", action: coordinator.retryExternalSubtitleDiscovery)
        case .loaded:
            if coordinator.externalSubtitles.isEmpty { IOSPanelNote("None in this folder") }
            ForEach(coordinator.externalSubtitles) { option in
                IOSPanelRow(title: option.title, isSelected: coordinator.subtitleSelection == .external(fileID: option.id)) {
                    selectSubtitle(.external(fileID: option.id))
                }
            }
        }
        IOSPanelSection("Delay")
        HStack(spacing: 10) {
            delayButton("−0.5 s", delta: -0.5)
            Text(String(format: "%+.1f s", coordinator.subtitleOffset))
                .font(.body.monospacedDigit())
                .frame(minWidth: 64)
            delayButton("+0.5 s", delta: 0.5)
            Spacer()
            Button("Reset", action: coordinator.resetSubtitleOffset)
                .disabled(coordinator.subtitleOffset == 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .disabled(coordinator.subtitleSelection == .off)
    }

    private func delayButton(_ title: String, delta: TimeInterval) -> some View {
        Button(title) { coordinator.adjustSubtitleOffset(by: delta) }
            .buttonStyle(.bordered)
            .accessibilityLabel(delta < 0 ? "Show Subtitles Earlier" : "Show Subtitles Later")
    }

    @ViewBuilder private var audioPanel: some View {
        if adapter.audioTracks.isEmpty {
            IOSPanelNote(coordinator.activeEngine == .native ? "AVPlayer plays the stream's default audio track." : "No audio tracks")
        }
        ForEach(adapter.audioTracks) { track in
            IOSPanelRow(title: track.title, isSelected: track.isSelected) { adapter.selectAudioTrack(id: track.id) }
        }
    }

    @ViewBuilder private var enginePanel: some View {
        IOSPanelRow(title: "Play from Beginning", systemImage: "backward.end.fill") {
            closePanel()
            showsRestartOffer = false
            coordinator.restartFromBeginning()
        }
        IOSPanelSection("Engine")
        IOSPanelRow(
            title: "Automatic (\(coordinator.automaticEngine.shortTitle))",
            isSelected: coordinator.engineOverride == nil
        ) { coordinator.selectEngine(nil) }
        ForEach(coordinator.availableEngines) { engine in
            IOSPanelRow(title: engine.title, isSelected: coordinator.engineOverride == engine) { coordinator.selectEngine(engine) }
        }
        IOSPanelNote("Now playing with \(coordinator.activeEngine.title).")
        IOSPanelSection("Options")
        Toggle("Play Next Automatically", isOn: $coordinator.isAutoPlayEnabled)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        Toggle("Stats for Nerds", isOn: Binding(
            get: { adapter.diagnostics != nil },
            set: { enabled in
                adapter.setDiagnosticsEnabled(enabled)
                if enabled { closePanel() }
            }
        ))
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var episodesPanel: some View {
        ForEach(coordinator.siblingMedia) { object in
            IOSPanelRow(title: object.name, isSelected: object.virtualPath == coordinator.nowPlayingPath) {
                closePanel()
                coordinator.playSibling(object)
            }
        }
    }

    // MARK: Overlays

    @ViewBuilder private var feedback: some View {
        if let message = coordinator.skipFeedback ?? coordinator.autoPlayFeedback ?? coordinator.subtitleSelectionError {
            Text(message)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 60)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    private var pictureInPicturePlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "pip")
                .font(.system(size: 44, weight: .light))
            Text("Playing in Picture in Picture")
                .font(.headline)
        }
        .foregroundStyle(.white.opacity(0.7))
        .allowsHitTesting(false)
    }

    private func diagnosticsPanel(_ snapshot: PlaybackDiagnosticsSnapshot) -> some View {
        ScrollView {
            PlaybackDiagnosticsPanel(snapshot: snapshot, history: diagnosticsHistory, layout: .mac, close: { adapter.setDiagnosticsEnabled(false) })
                .environment(\.colorScheme, .dark)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 400)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 56)
        .padding(.trailing, 12)
        .transition(.opacity)
    }

    private func resumePanel(_ prompt: PlaybackResumePrompt) -> some View {
        VStack(spacing: 14) {
            Text("Resume from \(timeText(prompt.position))?")
                .font(.title3.bold())
            HStack(spacing: 10) {
                Button("Start Over", action: coordinator.startFromBeginning)
                    .buttonStyle(.bordered)
                Button("Resume (\(prompt.secondsRemaining))", action: coordinator.resumeFromSavedPosition)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private func failurePanel(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.yellow)
            Text("Can't Play This Video").font(.title3.bold())
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Close", action: close)
                    .buttonStyle(.bordered)
                Button("Try Again", action: coordinator.retryPlayback)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding()
    }

    // MARK: Behavior

    private func togglePlayback() {
        if adapter.isPlaying { adapter.pause() } else { adapter.play() }
        scheduleHide()
    }

    private func skip(by delta: TimeInterval) {
        guard adapter.isSeekable else { return }
        seek(to: adapter.currentTime + delta)
        scheduleHide()
    }

    private func seek(to seconds: TimeInterval) {
        let target = PlaybackPresentation.clampedSeekTarget(seconds, duration: adapter.duration)
        Task { await adapter.seek(to: target) }
    }

    private func doubleTap(forward: Bool) {
        guard adapter.isSeekable, panel == nil else { return }
        let seconds: TimeInterval
        if let current = doubleTapSkip, current.forward == forward {
            seconds = current.seconds + Self.skipInterval
        } else {
            seconds = Self.skipInterval
        }
        doubleTapSkip = DoubleTapSkip(forward: forward, seconds: seconds)
        seek(to: adapter.currentTime + (forward ? Self.skipInterval : -Self.skipInterval))
        doubleTapTask?.cancel()
        doubleTapTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            doubleTapSkip = nil
        }
    }

    private func selectSubtitle(_ selection: SubtitleSelection) {
        Task { await coordinator.selectSubtitle(selection) }
    }

    private func close() {
        coordinator.playerDidDisappear()
    }

    private func closePanel() {
        panel = nil
        scheduleHide()
    }

    private func toggleControls() {
        if panel != nil {
            closePanel()
        } else if controlsVisible {
            hideTask?.cancel()
            controlsVisible = false
        } else {
            revealControls()
        }
    }

    private func revealControls() {
        controlsVisible = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, adapter.isPlaying, scrubTime == nil, panel == nil,
                  coordinator.resumePrompt == nil else { return }
            controlsVisible = false
        }
    }

    private func offerRestartIfResumed() {
        guard let position = coordinator.resumedPosition, position > 0 else {
            showsRestartOffer = false
            return
        }
        showsRestartOffer = true
        revealControls()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            showsRestartOffer = false
        }
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Scrubber

/// A timeline with the buffered range and a thumb. Dragging anywhere on it
/// previews the time; playback seeks on release.
private struct IOSScrubber: View {
    let currentTime: TimeInterval
    let bufferedTime: TimeInterval
    let duration: TimeInterval
    let isEnabled: Bool
    @Binding var scrubTime: TimeInterval?
    let onBegin: () -> Void
    let onCommit: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let shown = scrubTime ?? currentTime
            let isScrubbing = scrubTime != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white.opacity(0.4)).frame(width: width * fraction(bufferedTime))
                Capsule().fill(Theme.accent).frame(width: width * fraction(shown))
            }
            .frame(height: isScrubbing ? 8 : 4)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: isScrubbing ? 22 : 14, height: isScrubbing ? 22 : 14)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .offset(x: width * fraction(shown) - (isScrubbing ? 11 : 7))
            }
            .overlay(alignment: .leading) {
                if let scrubTime, duration > 0 {
                    Text(label(scrubTime))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.75), in: Capsule())
                        .fixedSize()
                        .offset(x: min(max(width * fraction(scrubTime) - 32, 0), width - 64), y: -34)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled, duration > 0 else { return }
                        if scrubTime == nil { onBegin() }
                        scrubTime = TimeInterval(min(max(value.location.x / width, 0), 1)) * duration
                    }
                    .onEnded { _ in
                        if let target = scrubTime { onCommit(target) }
                        scrubTime = nil
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isScrubbing)
        }
        .frame(height: 36)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Playback Position")
        .accessibilityValue(label(scrubTime ?? currentTime))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let step: TimeInterval = direction == .increment ? 10 : -10
            onCommit(PlaybackPresentation.clampedSeekTarget(currentTime + step, duration: duration))
        }
    }

    private func fraction(_ value: TimeInterval) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(value / duration, 0), 1))
    }

    private func label(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Panel rows

private struct IOSPanelRow: View {
    let title: String
    var systemImage: String?
    var isSelected = false
    let action: () -> Void

    init(title: String, systemImage: String? = nil, isSelected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .frame(width: 22)
                } else {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .opacity(isSelected ? 1 : 0)
                        .frame(width: 22)
                }
                Text(title)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct IOSPanelSection: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct IOSPanelNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
    }
}

/// Round, quiet buttons for the player chrome.
private struct IOSPlayerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.2 : 0)))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Subtitles

/// Subtitles drawn by Marquee (text files the engine can't render), sized to
/// the screen and lifted above the controls while they show.
private struct IOSSubtitleOverlay: View {
    @ObservedObject var overlay: SubtitleOverlayModel
    let appearance: SubtitleAppearance
    let liftsAboveControls: Bool

    var body: some View {
        GeometryReader { proxy in
            if let text = overlay.activeText {
                Text(text)
                    .font(.system(size: max(15, min(proxy.size.width, proxy.size.height) * 0.055), weight: .semibold, design: appearance.font.design))
                    .foregroundStyle(appearance.color.previewColor.opacity(appearance.opacity.fraction))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.95), radius: 2, y: 1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, proxy.size.width * 0.06)
                    .padding(.bottom, liftsAboveControls ? 110 : max(proxy.safeAreaInsets.bottom, 16) + 8)
                    .animation(.easeInOut(duration: 0.2), value: liftsAboveControls)
            }
        }
        .allowsHitTesting(false)
    }
}

private extension SubtitleAppearance.FontChoice {
    var design: Font.Design {
        switch self {
        case .systemSans: .default
        case .roundedSans: .rounded
        case .serif: .serif
        case .monospace: .monospaced
        }
    }
}
