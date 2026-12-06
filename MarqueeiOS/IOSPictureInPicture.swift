import AVKit
import SwiftUI
import UIKit

/// Picture in Picture and background playback for whichever engine is playing.
///
/// - AVPlayer: `AVPictureInPictureController` on its player layer. It also
///   starts on its own when the app goes to the background while playing.
///   Without PiP, the player is taken off its layer in the background, which
///   is what lets AVPlayer keep the audio going.
/// - VLC: VLCKit's own PiP controller, which VLC reports once its sample-buffer
///   display is up (`VLCPlayerControllerAdapter.pictureInPicture`). It has no
///   automatic start, so PiP starts from the button only; in the background
///   without PiP, VLC keeps playing the audio.
/// - mpv: no PiP (it draws through MoltenVK into a Metal layer). In the
///   background it turns video off and keeps playing the audio.
@MainActor
final class IOSPictureInPicture: NSObject, ObservableObject {
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    private var avController: AVPictureInPictureController?
    private var isStarting = false
    private var vlcHandle: VLCPictureInPictureHandle?
    private weak var nativeView: PlayerLayerView?
    private var detachedPlayer: AVPlayer?
    private var observations: [NSKeyValueObservation] = []
    private var notificationTokens: [NSObjectProtocol] = []

    override init() {
        super.init()
        let center = NotificationCenter.default
        notificationTokens = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didEnterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willEnterForeground() }
            },
        ]
    }

    deinit {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
    }

    /// Uses AVKit's controller for the AVPlayer engine's layer.
    func attach(native view: PlayerLayerView) {
        guard nativeView !== view || avController == nil else { return }
        reset()
        nativeView = view
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let controller = AVPictureInPictureController(playerLayer: view.playerLayer) else { return }
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.delegate = self
        avController = controller
        observations = [
            controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
                let possible = controller.isPictureInPicturePossible
                Task { @MainActor [weak self] in self?.isPossible = possible }
            },
            controller.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] controller, _ in
                let active = controller.isPictureInPictureActive
                Task { @MainActor [weak self] in self?.isActive = active }
            },
        ]
    }

    /// Uses VLC's controller; nil until VLC's display is ready.
    func attach(vlc handle: VLCPictureInPictureHandle?) {
        if let handle, let current = vlcHandle, current.controller === handle.controller { return }
        reset()
        guard let handle else { return }
        vlcHandle = handle
        isPossible = true
        handle.controller.stateChangeEventHandler = { [weak self] started in
            Task { @MainActor [weak self] in self?.isActive = started }
        }
    }

    /// The engine has no PiP (mpv), or the player is closing.
    func reset() {
        if isActive { stop() }
        observations = []
        avController = nil
        if let player = detachedPlayer {
            nativeView?.playerLayer.player = player
            detachedPlayer = nil
        }
        nativeView = nil
        vlcHandle?.controller.stateChangeEventHandler = nil
        vlcHandle = nil
        isPossible = false
        isActive = false
        isStarting = false
    }

    func toggle() {
        isActive ? stop() : start()
    }

    private func start() {
        if let avController {
            avController.startPictureInPicture()
        } else {
            vlcHandle?.controller.startPictureInPicture()
        }
    }

    private func stop() {
        if let avController {
            avController.stopPictureInPicture()
        } else {
            vlcHandle?.controller.stopPictureInPicture()
        }
    }

    /// AVPlayer pauses in the background while it's attached to a layer
    /// that isn't in PiP; detaching it keeps the audio playing.
    /// Automatic PiP has begun starting by the time the app is in the
    /// background (`pictureInPictureControllerWillStart…`).
    private func didEnterBackground() {
        guard let view = nativeView, !isActive, !isStarting, let player = view.playerLayer.player else { return }
        detachedPlayer = player
        view.playerLayer.player = nil
    }

    private func willEnterForeground() {
        guard let player = detachedPlayer else { return }
        nativeView?.playerLayer.player = player
        detachedPlayer = nil
    }
}

extension IOSPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { isStarting = true }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { isStarting = false }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { isStarting = false }
    }

    /// The player screen stays open under PiP, so there is nothing to restore.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
