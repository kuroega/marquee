import AppKit
import SwiftUI

/// Content of the player window. Closing the window stops playback.
struct MacPlayerWindow: View {
    @ObservedObject var container: AppContainer

    var body: some View {
        Group {
            if let coordinator = container.playerCoordinator {
                MacPlayerView(coordinator: coordinator)
            } else {
                Color.black
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onDisappear { container.playerCoordinator?.playerDidDisappear() }
    }
}

/// Picks the stage for the engine now playing.
struct MacPlayerView: View {
    @ObservedObject var coordinator: PlayerCoordinator

    var body: some View {
        Group {
            if let adapter = coordinator.controller as? VLCPlayerControllerAdapter {
                MacPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator)
            } else if let adapter = coordinator.controller as? MPVPlayerControllerAdapter {
                MacPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator)
            } else if let adapter = coordinator.controller as? NativePlayerControllerAdapter {
                MacPlayerStage(adapter: adapter, videoView: adapter.videoView, coordinator: coordinator)
            } else {
                Color.black
            }
        }
        .navigationTitle(coordinator.nowPlayingTitle)
    }
}

/// The video with QuickTime-style controls that appear on pointer movement.
struct MacPlayerStage<Adapter: ObservableObject & PlayerControlling>: View {
    @ObservedObject var adapter: Adapter
    let videoView: PlatformView
    @ObservedObject var coordinator: PlayerCoordinator

    @State private var controlsVisible = true
    @State private var hoveringControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubTime: TimeInterval?
    @State private var window: NSWindow?
    @State private var isFullScreen = false
    @State private var diagnosticsHistory = PlaybackDiagnosticsHistory()
    @FocusState private var focused: Bool

    private static var skipInterval: TimeInterval { 10 }

    var body: some View {
        ZStack {
            Color.black
            HostedPlatformView(view: videoView)
                .allowsHitTesting(false)

            MacSubtitleOverlay(overlay: coordinator.subtitleOverlay, appearance: coordinator.subtitleAppearance, controlsVisible: controlsVisible)

            // Clicks on the picture: single toggles playback, double toggles full screen.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { toggleFullScreen() }
                .onTapGesture { togglePlayback() }

            if adapter.isBuffering || coordinator.state == .loading {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }

            if controlsVisible || !adapter.isPlaying {
                controls
                    .transition(.opacity)
            }

            feedback

            if let diagnostics = adapter.diagnostics {
                PlaybackDiagnosticsPanel(snapshot: diagnostics, history: diagnosticsHistory, layout: .mac, close: { adapter.setDiagnosticsEnabled(false) })
                    .environment(\.colorScheme, .dark)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 44)
                    .padding(.trailing, 16)
                    .transition(.opacity)
            }

            if let prompt = coordinator.resumePrompt {
                resumePanel(prompt)
            }

            if case let .failed(message) = coordinator.state {
                failurePanel(message)
            }
        }
        .ignoresSafeArea()
        .background(MacWindowReader(window: $window))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            coordinator.loadSiblingMedia()
            scheduleHide()
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-mac-fullscreen") {
                Task { try? await Task.sleep(for: .seconds(2)); toggleFullScreen() }
            }
#endif
        }
        .onDisappear {
            hideTask?.cancel()
            NSCursor.unhide()
        }
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        .onKeyPress(phases: .down, action: handleKey)
        .onChange(of: adapter.currentTime) { _, time in coordinator.subtitleOverlay.update(time: time) }
        .onChange(of: adapter.isPlaying) { _, playing in
            if playing { scheduleHide() } else { revealControls() }
        }
        .onChange(of: controlsVisible) { _, visible in setTrafficLightsHidden(!visible) }
        .onChange(of: adapter.diagnostics, initial: true) { old, snapshot in
            guard let snapshot else { return }
            if old == nil { diagnosticsHistory = PlaybackDiagnosticsHistory() }
            diagnosticsHistory.record(snapshot, at: ProcessInfo.processInfo.systemUptime)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if note.object as? NSWindow === (hostWindow) { isFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if note.object as? NSWindow === (hostWindow) { isFullScreen = false }
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .animation(.easeOut(duration: 0.2), value: adapter.diagnostics != nil)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            // Title, under the window's traffic lights.
            HStack {
                Text(coordinator.nowPlayingTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .padding(.leading, isFullScreen ? 0 : 70)
                Spacer()
                Text(coordinator.activeEngine.shortTitle)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.15), in: Capsule())
                    .help("Playback engine")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)

            Spacer()

            bar
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .frame(maxWidth: 900)
                .onHover { hoveringControls = $0; if $0 { hideTask?.cancel() } else { scheduleHide() } }
        }
        .foregroundStyle(.white)
    }

    private var bar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(timeText(scrubTime ?? adapter.currentTime))
                    .monospacedDigit()
                    .frame(minWidth: 52, alignment: .trailing)
                MacScrubber(
                    currentTime: adapter.currentTime,
                    bufferedTime: adapter.bufferedTime,
                    duration: adapter.duration,
                    isEnabled: adapter.isSeekable,
                    scrubTime: $scrubTime,
                    onCommit: seek(to:)
                )
                Text("-" + timeText(max(0, adapter.duration - (scrubTime ?? adapter.currentTime))))
                    .monospacedDigit()
                    .frame(minWidth: 58, alignment: .leading)
            }
            .font(.callout)

            HStack(spacing: 6) {
                episodesMenu
                Spacer()
                Button { skip(by: -Self.skipInterval) } label: {
                    Image(systemName: "gobackward.10")
                }
                .help("Back 10 seconds (←)")
                Button(action: togglePlayback) {
                    Image(systemName: adapter.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 26))
                        .frame(width: 44)
                }
                .help(adapter.isPlaying ? "Pause (Space)" : "Play (Space)")
                Button { skip(by: Self.skipInterval) } label: {
                    Image(systemName: "goforward.10")
                }
                .help("Forward 10 seconds (→)")
                Spacer()
                audioMenu
                subtitleMenu
                skipSegmentsMenu
                engineMenu
                Button(action: toggleFullScreen) {
                    Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help(isFullScreen ? "Exit Full Screen (F)" : "Full Screen (F)")
            }
            .font(.system(size: 18, weight: .medium))
            .buttonStyle(MacPlayerButtonStyle())
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }

    private var audioMenu: some View {
        Menu {
            if adapter.audioTracks.isEmpty {
                Text("No audio tracks")
            }
            ForEach(adapter.audioTracks) { track in
                Toggle(isOn: Binding(get: { track.isSelected }, set: { if $0 { adapter.selectAudioTrack(id: track.id) } })) {
                    Text(track.title)
                }
            }
        } label: {
            Image(systemName: "speaker.wave.2")
        }
        .fixedSize()
        .help("Audio")
    }

    private var subtitleMenu: some View {
        Menu {
            Toggle("Off", isOn: Binding(get: { coordinator.subtitleSelection == .off }, set: { if $0 { selectSubtitle(.off) } }))
            if !adapter.embeddedSubtitleTracks.isEmpty {
                Section("Embedded") {
                    ForEach(adapter.embeddedSubtitleTracks) { track in
                        Toggle(track.title, isOn: Binding(
                            get: { coordinator.subtitleSelection == .embedded(trackID: track.id) },
                            set: { if $0 { selectSubtitle(.embedded(trackID: track.id)) } }
                        ))
                    }
                }
            }
            Section("Files") {
                switch coordinator.externalSubtitleDiscoveryState {
                case .loading, .idle:
                    Text("Looking for subtitle files…")
                case let .failed(message):
                    Text(message)
                    Button("Try Again", action: coordinator.retryExternalSubtitleDiscovery)
                case .loaded:
                    if coordinator.externalSubtitles.isEmpty { Text("None in this folder") }
                    ForEach(coordinator.externalSubtitles) { option in
                        Toggle(option.title, isOn: Binding(
                            get: { coordinator.subtitleSelection == .external(fileID: option.id) },
                            set: { if $0 { selectSubtitle(.external(fileID: option.id)) } }
                        ))
                    }
                }
            }
            Divider()
            Menu("Delay: \(String(format: "%+.1f", coordinator.subtitleOffset)) s") {
                Button("Show Earlier (−0.1 s)") { coordinator.adjustSubtitleOffset(by: -0.1) }
                Button("Show Later (+0.1 s)") { coordinator.adjustSubtitleOffset(by: 0.1) }
                Button("Show Earlier (−1 s)") { coordinator.adjustSubtitleOffset(by: -1) }
                Button("Show Later (+1 s)") { coordinator.adjustSubtitleOffset(by: 1) }
                Divider()
                Button("Reset", action: coordinator.resetSubtitleOffset)
            }
            .disabled(coordinator.subtitleSelection == .off)
        } label: {
            Image(systemName: coordinator.subtitleSelection == .off ? "captions.bubble" : "captions.bubble.fill")
        }
        .fixedSize()
        .help("Subtitles")
    }

    private var skipSegmentsMenu: some View {
        Menu {
            MacSkipSegmentsMenuItems(coordinator: coordinator, currentTime: adapter.currentTime, duration: adapter.duration)
        } label: {
            Image(systemName: coordinator.skipSegments.isEnabled ? "forward.frame.fill" : "forward.frame")
        }
        .fixedSize()
        .help("Skip Opening & Ending")
        .accessibilityLabel("Skip Opening & Ending")
        .accessibilityValue(coordinator.skipSegments.isEnabled ? "On" : "Off")
    }

    private var engineMenu: some View {
        Menu {
            Section("Playback Engine") {
                Toggle("Automatic (\(coordinator.automaticEngine.title))", isOn: Binding(
                    get: { coordinator.engineOverride == nil },
                    set: { if $0 { coordinator.selectEngine(nil) } }
                ))
                ForEach(coordinator.availableEngines) { engine in
                    Toggle(engine.title, isOn: Binding(
                        get: { coordinator.engineOverride == engine },
                        set: { if $0 { coordinator.selectEngine(engine) } }
                    ))
                }
            }
            Divider()
            Toggle("Play Next Automatically", isOn: $coordinator.isAutoPlayEnabled)
            Toggle("Stats for Nerds", isOn: Binding(
                get: { adapter.diagnostics != nil },
                set: { adapter.setDiagnosticsEnabled($0) }
            ))
        } label: {
            Image(systemName: "gearshape")
        }
        .fixedSize()
        .help("Playback options")
    }

    @ViewBuilder private var episodesMenu: some View {
        if coordinator.siblingMedia.count > 1 {
            Menu {
                ForEach(coordinator.siblingMedia) { object in
                    Toggle(object.name, isOn: Binding(
                        get: { object.virtualPath == coordinator.nowPlayingPath },
                        set: { if $0 { coordinator.playSibling(object) } }
                    ))
                }
            } label: {
                Image(systemName: "list.bullet")
            }
            .fixedSize()
            .help("Other videos in this folder")
        } else {
            Color.clear.frame(width: 28, height: 1)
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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 48)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    private func resumePanel(_ prompt: PlaybackResumePrompt) -> some View {
        VStack(spacing: 14) {
            Text("Resume from \(timeText(prompt.position))?")
                .font(.title3.bold())
            HStack(spacing: 10) {
                Button("Start Over", action: coordinator.startFromBeginning)
                    .keyboardShortcut(.cancelAction)
                Button("Resume (\(prompt.secondsRemaining))", action: coordinator.resumeFromSavedPosition)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
                .frame(maxWidth: 420)
            HStack {
                Button("Close") { hostWindow?.performClose(nil) }
                Button("Try Again", action: coordinator.retryPlayback)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    // MARK: Behavior

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let step = press.modifiers.contains(.shift) ? Self.skipInterval * 3 : Self.skipInterval
        switch press.key {
        case .space:
            togglePlayback()
        case .leftArrow:
            skip(by: -step)
        case .rightArrow:
            skip(by: step)
        case .escape:
            if adapter.diagnostics != nil {
                adapter.setDiagnosticsEnabled(false)
            } else if isFullScreen {
                toggleFullScreen()
            } else {
                return .ignored
            }
        default:
            switch press.characters.lowercased() {
            case "k": togglePlayback()
            case "j": skip(by: -step)
            case "l": skip(by: step)
            case "f": toggleFullScreen()
            case "i": adapter.setDiagnosticsEnabled(adapter.diagnostics == nil)
            default: return .ignored
            }
        }
        revealControls()
        return .handled
    }

    private func togglePlayback() {
        if adapter.isPlaying { adapter.pause() } else { adapter.play() }
    }

    private func skip(by delta: TimeInterval) {
        guard adapter.isSeekable else { return }
        seek(to: adapter.currentTime + delta)
    }

    private func seek(to seconds: TimeInterval) {
        let target = PlaybackPresentation.clampedSeekTarget(seconds, duration: adapter.duration)
        Task { await adapter.seek(to: target) }
    }

    private func selectSubtitle(_ selection: SubtitleSelection) {
        Task { await coordinator.selectSubtitle(selection) }
    }

    /// The player window: the reader's report, else the video view's own.
    private var hostWindow: NSWindow? { window ?? videoView.window }

    private func toggleFullScreen() {
        // The video view is always in the player window, even before the
        // reader reports it.
        guard let target = hostWindow else { return }
        target.collectionBehavior.insert(.fullScreenPrimary)
        target.toggleFullScreen(nil)
    }

    private func revealControls() {
        if !controlsVisible { controlsVisible = true }
        NSCursor.unhide()
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, adapter.isPlaying, !hoveringControls, scrubTime == nil,
                  coordinator.resumePrompt == nil else { return }
            controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func setTrafficLightsHidden(_ hidden: Bool) {
        guard let window = hostWindow, !isFullScreen else { return }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.animator().alphaValue = hidden ? 0 : 1
        }
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// Timeline with buffered range; drag or click to seek, hover to preview the time.
struct MacScrubber: View {
    let currentTime: TimeInterval
    let bufferedTime: TimeInterval
    let duration: TimeInterval
    let isEnabled: Bool
    @Binding var scrubTime: TimeInterval?
    let onCommit: (TimeInterval) -> Void

    @State private var hoverX: CGFloat?
    @State private var hovering = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let shown = scrubTime ?? currentTime
            let height: CGFloat = hovering || scrubTime != nil ? 8 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white.opacity(0.35)).frame(width: width * fraction(bufferedTime))
                Capsule().fill(.white).frame(width: width * fraction(shown))
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if let hoverX, hovering, scrubTime == nil, duration > 0 {
                    Text(label(TimeInterval(hoverX / width) * duration))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: Capsule())
                        .fixedSize()
                        .offset(x: min(max(hoverX - 24, 0), width - 48), y: -20)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(location): hoverX = location.x; hovering = true
                case .ended: hovering = false; hoverX = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled, duration > 0 else { return }
                        scrubTime = TimeInterval(min(max(value.location.x / width, 0), 1)) * duration
                    }
                    .onEnded { _ in
                        if let target = scrubTime { onCommit(target) }
                        scrubTime = nil
                    }
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(height: 20)
        .opacity(isEnabled ? 1 : 0.5)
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

/// Subtitles drawn by Marquee (text files the engine can't render), sized to
/// the window and lifted above the controls.
private struct MacSubtitleOverlay: View {
    @ObservedObject var overlay: SubtitleOverlayModel
    let appearance: SubtitleAppearance
    let controlsVisible: Bool

    var body: some View {
        GeometryReader { proxy in
            if let text = overlay.activeText {
                Text(text)
                    .font(.system(size: max(14, proxy.size.height * 0.045), weight: .semibold, design: appearance.font.macDesign))
                    .foregroundStyle(appearance.color.previewColor.opacity(appearance.opacity.fraction))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.95), radius: 2, y: 1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, proxy.size.width * 0.08)
                    .padding(.bottom, controlsVisible ? 130 : proxy.size.height * 0.06)
                    .animation(.easeInOut(duration: 0.2), value: controlsVisible)
            }
        }
        .allowsHitTesting(false)
    }
}

private extension SubtitleAppearance.FontChoice {
    var macDesign: Font.Design {
        switch self {
        case .systemSans: .default
        case .roundedSans: .rounded
        case .serif: .serif
        case .monospace: .monospaced
        }
    }
}

/// Round, quiet buttons for the control bar.
private struct MacPlayerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MacPlayerButtonBody(configuration: configuration)
    }

    private struct MacPlayerButtonBody: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
                .background(Circle().fill(.white.opacity(hovering ? 0.15 : 0)))
                .opacity(configuration.isPressed ? 0.6 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// Hands the hosting NSWindow to SwiftUI once the view is actually in it
/// (at creation it isn't yet), and again if it moves to another window.
struct MacWindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.onWindowChange = { newWindow in
            DispatchQueue.main.async { window = newWindow }
        }
        return view
    }

    func updateNSView(_ view: ReportingView, context: Context) {}

    final class ReportingView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }
}
