import SwiftUI

// The tvOS app, the macOS build and the iOS build share these sources. These aliases cover the
// few places that need a native view or image type.

extension View {
    /// The tvOS focus highlight; the Mac has no hover-effect equivalent.
    @ViewBuilder
    func highlightHoverEffect() -> some View {
#if os(macOS)
        self
#else
        hoverEffect(.highlight)
#endif
    }
}

#if canImport(UIKit)
import UIKit

typealias PlatformView = UIView
typealias PlatformImage = UIImage

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}

/// Hosts an existing native view (a player's video surface) in SwiftUI.
struct HostedPlatformView: UIViewRepresentable {
    let view: PlatformView
    func makeUIView(context: Context) -> PlatformView { view }
    func updateUIView(_ uiView: PlatformView, context: Context) {}
}
#else
import AppKit

typealias PlatformView = NSView
typealias PlatformImage = NSImage

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}

/// Hosts an existing native view (a player's video surface) in SwiftUI.
struct HostedPlatformView: NSViewRepresentable {
    let view: PlatformView
    func makeNSView(context: Context) -> PlatformView { view }
    func updateNSView(_ nsView: PlatformView, context: Context) {}
}

// No-op stand-ins for tvOS-only SwiftUI modifiers, so shared views compile.
enum UIKeyboardType { case `default`, URL, numberPad, asciiCapable, emailAddress }

struct TextInputAutocapitalization {
    static let never = TextInputAutocapitalization()
    static let words = TextInputAutocapitalization()
    static let sentences = TextInputAutocapitalization()
    static let characters = TextInputAutocapitalization()
}

extension View {
    func keyboardType(_ type: UIKeyboardType) -> some View { self }
    func textInputAutocapitalization(_ autocapitalization: TextInputAutocapitalization?) -> some View { self }
    /// The Mac maps Space to play/pause in the player's key capture instead.
    func onPlayPauseCommand(perform action: (() -> Void)?) -> some View { self }

    /// The tvOS views still compile on the Mac (the Mac app has its own view
    /// layer); there a full-screen cover is just a sheet.
    func fullScreenCover<Content: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }
}

extension NSView {
    /// A layer-backed view with a black background, as the video surfaces expect.
    static func blackLayerBacked() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        return view
    }
}
#endif

#if os(iOS)
// No-op stand-ins for the tvOS focus engine and Siri Remote commands, so the
// shared views compile on iOS. The iOS build will get its own touch views.
enum MoveCommandDirection { case up, down, left, right }

extension View {
    func focusSection() -> some View { self }
    func onMoveCommand(perform action: ((MoveCommandDirection) -> Void)?) -> some View { self }
    func onExitCommand(perform action: (() -> Void)?) -> some View { self }
    func onPlayPauseCommand(perform action: (() -> Void)?) -> some View { self }
}
#endif
