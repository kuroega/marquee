import SwiftUI

/// The macOS app: a library window with a sidebar, a separate player window,
/// menu-bar commands and a Settings window. It shares the tvOS app's view
/// models, AList client, gallery database and player engines.
@main
struct MarqueeMacApp: App {
    @StateObject private var container = AppContainer()

    var body: some Scene {
        Window("Marquee", id: MacWindowID.library) {
            MacRootView(container: container)
                .frame(minWidth: 860, minHeight: 540)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            MacAppCommands(container: container)
        }

        Window("Player", id: MacWindowID.player) {
            MacPlayerWindow(container: container)
                .frame(minWidth: 480, minHeight: 270)
        }
        .defaultSize(width: 1280, height: 720)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            MacSettingsView(container: container)
        }
    }
}

enum MacWindowID {
    static let library = "library"
    static let player = "player"
}
