import SwiftUI

/// The shared `PlayerView`, full screen, with a close button: the tvOS
/// player leaves through the remote's Menu button, which iOS doesn't have.
///
/// The tvOS stage is laid out in points for a 1920×1080 TV, so it's laid out
/// at that size and scaled to fit; its buttons and panels then work by touch.
/// A touch-first player (scrub and seek gestures, Picture in Picture,
/// background audio, rotation handling) is still to come.
struct IOSPlayerScreen: View {
    @ObservedObject var coordinator: PlayerCoordinator

    private static let tvCanvas = CGSize(width: 1920, height: 1080)
    private static let buttonSize: CGFloat = 44
    private static let buttonInset: CGFloat = 16

    var body: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            let screen = CGSize(
                width: safe.size.width + insets.leading + insets.trailing,
                height: safe.size.height + insets.top + insets.bottom
            )
            let scale = min(screen.width / Self.tvCanvas.width, screen.height / Self.tvCanvas.height)
            let margin = CGSize(
                width: (screen.width - Self.tvCanvas.width * scale) / 2,
                height: (screen.height - Self.tvCanvas.height * scale) / 2
            )

            ZStack(alignment: .topLeading) {
                Color.black

                PlayerView(coordinator: coordinator)
                    .frame(width: Self.tvCanvas.width, height: Self.tvCanvas.height)
                    .scaleEffect(scale)
                    .frame(width: screen.width, height: screen.height)
                    .clipped()

                closeButton
                    .position(closeButtonCenter(screen: screen, margin: margin, insets: insets))
            }
            .frame(width: screen.width, height: screen.height)
            .offset(x: -insets.leading, y: -insets.top)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel("Close Player")
    }

    /// Puts the button in the pillarbox beside the stage (an iPhone in
    /// landscape), otherwise in the top-leading safe corner, which falls in
    /// the letterbox above it (portrait, iPad). Either way it doesn't cover
    /// the stage's own controls.
    private func closeButtonCenter(screen: CGSize, margin: CGSize, insets: EdgeInsets) -> CGPoint {
        let half = Self.buttonSize / 2
        if margin.width >= Self.buttonSize + Self.buttonInset {
            return CGPoint(x: margin.width / 2, y: max(insets.top, Self.buttonInset) + half)
        }
        return CGPoint(x: insets.leading + Self.buttonInset + half, y: insets.top + Self.buttonInset / 2 + half)
    }

    /// Saves the resume point and stops playback; the cover then closes.
    private func close() {
        coordinator.playerDidDisappear()
    }
}
