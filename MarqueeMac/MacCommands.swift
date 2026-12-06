import SwiftUI

/// Menu-bar commands: Go (sections, back, refresh) and Playback.
struct MacAppCommands: Commands {
    @ObservedObject var container: AppContainer
    @FocusedValue(\.macActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandGroup(before: .sidebar) {
            ForEach(Array(MacSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) { actions?.select(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(actions == nil)
            }
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { actions?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(actions == nil)
            Button("Refresh") { actions?.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(actions == nil)
        }

        CommandMenu("Playback") {
            MacPlaybackMenu(container: container)
        }
    }
}

private struct MacPlaybackMenu: View {
    @ObservedObject var container: AppContainer

    var body: some View {
        if let coordinator = container.playerCoordinator {
            MacPlaybackMenuItems(coordinator: coordinator)
        } else {
            Text("Nothing Playing")
        }
    }
}

private struct MacPlaybackMenuItems: View {
    @ObservedObject var coordinator: PlayerCoordinator

    var body: some View {
        let playing = coordinator.isPresented
        Button("Play/Pause") {
            if coordinator.controller.isPlaying { coordinator.controller.pause() } else { coordinator.controller.play() }
        }
        .keyboardShortcut("p", modifiers: [.command, .option])
        .disabled(!playing)
        Button("Skip Back 10 Seconds") { skip(-10) }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(!playing)
        Button("Skip Forward 10 Seconds") { skip(10) }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!playing)
        Divider()
        Menu("Subtitle Delay") {
            Button("Show Earlier") { coordinator.adjustSubtitleOffset(by: -0.1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
            Button("Show Later") { coordinator.adjustSubtitleOffset(by: 0.1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
            Button("Reset", action: coordinator.resetSubtitleOffset)
        }
        .disabled(!playing || coordinator.subtitleSelection == .off)
        Menu("Skip Opening & Ending") {
            MacSkipSegmentsMenuItems(coordinator: coordinator)
        }
        .disabled(!playing)
        Divider()
        Toggle("Play Next Automatically", isOn: $coordinator.isAutoPlayEnabled)
        Button("Show/Hide Stats for Nerds") {
            let controller = coordinator.controller
            controller.setDiagnosticsEnabled(controller.diagnostics == nil)
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .disabled(!playing)
    }

    private func skip(_ delta: TimeInterval) {
        let controller = coordinator.controller
        guard controller.isSeekable else { return }
        let target = PlaybackPresentation.clampedSeekTarget(controller.currentTime + delta, duration: controller.duration)
        Task { await controller.seek(to: target) }
    }
}
