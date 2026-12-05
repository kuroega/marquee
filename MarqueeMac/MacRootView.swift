import SwiftUI

/// Routes the library window between restoring the session, signing in and
/// the signed-in library.
struct MacRootView: View {
    @ObservedObject var container: AppContainer

    var body: some View {
        Group {
            if container.isRestoringSession {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch container.route {
                case .connection:
                    MacConnectionView(
                        viewModel: container.connectionViewModel,
                        submit: { server, username, password in
                            await container.submit(serverURL: server, username: username, password: password)
                        },
                        submitOTP: { await container.submitOTP($0) },
                        retryRecovery: { await container.retrySessionRecovery() }
                    )
                case .browser:
                    if let browser = container.browserViewModel,
                       let recents = container.recentsViewModel,
                       let gallery = container.galleryViewModel,
                       let player = container.playerCoordinator {
                        MacLibraryView(
                            browser: browser,
                            recents: recents,
                            gallery: gallery,
                            navigator: gallery.navigator,
                            player: player,
                            connection: container.connectionViewModel.activeConnection,
                            onLogout: container.logout
                        )
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .defaultAppStorage(container.appStorage)
        .task {
            await container.restoreSession()
#if DEBUG
            await container.runDebugLaunchActions()
#endif
        }
        .onOpenURL { container.open($0) }
        .alert(
            "Unable to sign out",
            isPresented: Binding(
                get: { container.logoutError != nil },
                set: { if !$0 { container.dismissLogoutError() } }
            )
        ) {
            Button("OK", role: .cancel, action: container.dismissLogoutError)
        } message: {
            Text(container.logoutError ?? "")
        }
    }
}
