import SwiftUI

/// The iPhone and iPad app: a tab bar with a navigation stack per tab and
/// the player presented full screen. It shares the tvOS app's view models,
/// AList client, gallery database and player engines.
@main
struct MarqueeiOSApp: App {
    @UIApplicationDelegateAdaptor(MarqueeiOSAppDelegate.self) private var appDelegate
    @StateObject private var container = AppContainer()

    var body: some Scene {
        WindowGroup {
            rootContent
        }
    }

    @ViewBuilder private var rootContent: some View {
#if DEBUG
        if let control = PlayerBenchmark.controlURL(from: ProcessInfo.processInfo.arguments) {
            PlayerBenchmarkView(control: control)
        } else {
            IOSRootView(container: container)
        }
#else
        IOSRootView(container: container)
#endif
    }
}

/// Routes between restoring the session, signing in and the signed-in
/// library, like the tvOS `AppRootView`.
struct IOSRootView: View {
    @ObservedObject var container: AppContainer
    @ObservedObject private var downloads = DownloadStore.shared
    /// The player for downloads opened from the sign-in screen.
    @State private var offlinePlayer: PlayerCoordinator?

    var body: some View {
        ZStack {
            if container.isRestoringSession {
                IOSLaunchView()
                    .transition(.opacity)
            } else {
                routeContent
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: container.isRestoringSession)
        .animation(.easeInOut(duration: 0.3), value: container.route)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .defaultAppStorage(container.appStorage)
        .task {
            await container.restoreSession()
#if DEBUG
            await container.runDebugLaunchActions()
#endif
        }
        .onOpenURL { container.open($0) }
        .environmentObject(downloads)
        .modifier(IOSDownloadErrorAlert(downloads: downloads))
        .onAppear(perform: connectDownloads)
        .onChange(of: container.route) { _, _ in updateDownloadAccount() }
        .onChange(of: container.isRestoringSession) { _, _ in updateDownloadAccount() }
        .sheet(item: $offlinePlayer) { player in
            IOSOfflineDownloadsSheet(downloads: downloads, player: player)
                .environmentObject(downloads)
        }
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

    @ViewBuilder private var routeContent: some View {
        switch container.route {
        case .connection:
            IOSConnectionView(
                viewModel: container.connectionViewModel,
                submit: { serverURL, username, password in
                    await container.submit(serverURL: serverURL, username: username, password: password)
                },
                submitOTP: { await container.submitOTP($0) },
                retryRecovery: { await container.retrySessionRecovery() },
                openDownloads: downloads.hasFinishedItems ? { offlinePlayer = container.makeOfflinePlayer() } : nil
            )
        case .browser:
            if let browser = container.browserViewModel,
               let recents = container.recentsViewModel,
               let gallery = container.galleryViewModel,
               let player = container.playerCoordinator {
                IOSLibraryView(
                    container: container,
                    browser: browser,
                    recents: recents,
                    gallery: gallery,
                    navigator: gallery.navigator,
                    player: player
                )
            } else {
                IOSLaunchView()
            }
        }
    }
}

extension IOSRootView {
    /// Lets the player use downloaded copies and the store reach the server.
    private func connectDownloads() {
        container.localMedia = downloads
        downloads.activeAPI = { [weak container] in
            guard let container, container.route == .browser else { return nil }
            return container.connectionViewModel.activeAPI
        }
        updateDownloadAccount()
    }

    /// Downloads belong to the signed-in account, or offline to the
    /// remembered one, so its videos stay playable from the sign-in screen.
    private func updateDownloadAccount() {
        let connection = container.route == .browser
            ? container.connectionViewModel.activeConnection
            : container.connectionViewModel.rememberedConnection
        downloads.account = connection.map(DownloadAccount.init)
        if container.route == .browser { offlinePlayer = nil }
    }
}

extension PlayerCoordinator: Identifiable {}

private struct IOSLaunchView: View {
    var body: some View {
        VStack(spacing: 28) {
            BrandMark(size: 96)
            ProgressView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AmbientBackground().ignoresSafeArea())
    }
}
