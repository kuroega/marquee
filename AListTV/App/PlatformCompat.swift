import SwiftUI

// The tvOS app and the macOS build share these sources. These aliases cover the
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

    /// The Mac shows the player in a large sheet: `dismiss()` in the player
    /// then closes the sheet rather than the window.
    func fullScreenCover<Content: View>(
        isPresented: Binding<Bool>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            let size = NSApp.keyWindow?.contentLayoutRect.size ?? CGSize(width: 1280, height: 720)
            TVCanvas { content() }
                .frame(width: size.width, height: size.height)
        }
    }
}

/// Lays the tvOS interface out on its native 1920×1080 canvas and scales it to
/// fit the window, so the TV layout keeps its proportions on a Mac.
struct TVCanvas<Content: View>: View {
    static var size: CGSize { CGSize(width: 1920, height: 1080) }
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / Self.size.width, proxy.size.height / Self.size.height)
            content
                // tvOS's body size; the Mac default (13 pt) is tiny on this canvas.
                .font(.system(size: 29))
                .controlSize(.large)
                .frame(width: Self.size.width, height: Self.size.height)
                .scaleEffect(scale)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(Color.black)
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
