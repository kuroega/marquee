import SwiftUI

/// Menu items that set how much of the opening and ending to skip for every
/// video in the current folder: the Mac counterpart of the tvOS player's
/// Skip Opening & Ending panel. Used by the player's control bar and the
/// Playback menu.
struct MacSkipSegmentsMenuItems: View {
    @ObservedObject var coordinator: PlayerCoordinator
    /// The playback position and length, when the caller redraws as they
    /// change; the menu bar passes nil and reads them when a mark is made.
    var currentTime: TimeInterval?
    var duration: TimeInterval?

    var body: some View {
        let segments = coordinator.skipSegments
        let duration = duration ?? coordinator.controller.duration
        Text("Applies to every video in “\(folderTitle)”")

        Section(segments.opening > 0 ? "Opening: Skip First \(Self.timeText(segments.opening))" : "Opening: Off") {
            Button(markTitle("Opening Ends Here")) {
                // A mark past the limit would be saved as a different time.
                guard SkipSegments.canMark(coordinator.controller.currentTime) else { NSSound.beep(); return }
                coordinator.markOpeningEnd()
            }
            .disabled(duration <= 0 || !SkipSegments.canMark(currentTime ?? 0))
            stepMenu(adjust: coordinator.adjustSkipOpening)
            Button("Don’t Skip Opening") { coordinator.setSkipOpening(0) }
                .disabled(segments.opening == 0)
        }

        Section(segments.ending > 0 ? "Ending: Skip Last \(Self.timeText(segments.ending))" : "Ending: Off") {
            Button(markTitle("Ending Starts Here")) {
                let controller = coordinator.controller
                guard SkipSegments.canMark(controller.duration - controller.currentTime) else { NSSound.beep(); return }
                coordinator.markEndingStart()
            }
            .disabled(duration <= 0 || currentTime.map { !SkipSegments.canMark(duration - $0) } ?? false)
            stepMenu(adjust: coordinator.adjustSkipEnding)
            Button("Don’t Skip Ending") { coordinator.setSkipEnding(0) }
                .disabled(segments.ending == 0)
            if segments.ending > 0 && !coordinator.isAutoPlayEnabled {
                Text("Turn on Play Next Automatically to skip it")
            }
        }
    }

    private func stepMenu(adjust: @escaping (TimeInterval) -> Void) -> some View {
        Menu("Adjust") {
            Button("10 Seconds Longer") { adjust(10) }
            Button("1 Second Longer") { adjust(1) }
            Button("1 Second Shorter") { adjust(-1) }
            Button("10 Seconds Shorter") { adjust(-10) }
        }
    }

    private func markTitle(_ title: String) -> String {
        guard let currentTime else { return title }
        return "\(title) (\(Self.timeText(currentTime)))"
    }

    private var folderTitle: String {
        guard let path = coordinator.nowPlayingPath else { return "this folder" }
        let parent = AListPath.parent(of: path)
        return parent == "/" ? "Home" : (parent.split(separator: "/").last.map(String.init) ?? "this folder")
    }

    static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}
