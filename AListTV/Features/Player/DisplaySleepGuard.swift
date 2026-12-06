import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Keeps the screen saver (tvOS, iOS) or display sleep (macOS) away while a
/// video plays. AVPlayer does this on its own, but VLC and mpv render into a
/// plain view, so without it the Apple TV dims to the screen saver after its
/// idle timeout in the middle of a film.
@MainActor
final class DisplaySleepGuard {
    private(set) var isHolding = false
#if os(macOS)
    private var activity: NSObjectProtocol?
#endif

    /// Holds the display awake while `active`, and lets it sleep again once not.
    func update(active: Bool) {
        guard active != isHolding else { return }
        isHolding = active
#if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = active
#else
        if active {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated],
                reason: "Playing video"
            )
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
#endif
    }
}
