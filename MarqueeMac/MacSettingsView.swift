import SwiftUI

/// The Settings window (⌘,): account, library and playback.
struct MacSettingsView: View {
    @ObservedObject var container: AppContainer

    var body: some View {
        TabView {
            Tab("Account", systemImage: "person.crop.circle") {
                MacAccountSettings(container: container)
            }
            if let gallery = container.galleryViewModel {
                Tab("Library", systemImage: "film.stack") {
                    MacLibrarySettings(gallery: gallery)
                }
            }
            if let player = container.playerCoordinator {
                Tab("Playback", systemImage: "play.rectangle") {
                    MacPlaybackSettings(coordinator: player)
                }
            }
        }
        .frame(width: 520)
        .frame(minHeight: 320)
        .preferredColorScheme(.dark)
    }
}

private struct MacAccountSettings: View {
    @ObservedObject var container: AppContainer

    var body: some View {
        Form {
            if let connection = container.connectionViewModel.activeConnection {
                LabeledContent("Server", value: connection.baseURL.absoluteString)
                LabeledContent("Username", value: connection.username)
                LabeledContent("iCloud Sync") {
                    Text(container.watchHistorySync == nil ? "Off in this build" : "On")
                }
                .help("Resume points, watched marks, recent files and player choices sync with your Apple TV through iCloud. Library scans stay on each device.")
                HStack {
                    Spacer()
                    Button("Sign Out", role: .destructive, action: container.logout)
                }
            } else {
                Text("Not signed in.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct MacLibrarySettings: View {
    @ObservedObject var gallery: GalleryViewModel
    @State private var isRefreshAllPresented = false

    var body: some View {
        Form {
            Section {
                // No chosen folders means the scanner lists the whole server.
                if gallery.roots.isEmpty {
                    LabeledContent {
                        Text("Every folder is scanned for videos.")
                    } label: {
                        Label("Entire Server", systemImage: "server.rack")
                    }
                }
                ForEach(gallery.roots, id: \.self) { root in
                    HStack {
                        Label(root, systemImage: "folder")
                        Spacer()
                        Button(role: .destructive) {
                            gallery.removeRoot(root)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove from library")
                    }
                }
            } header: {
                Text("Library Folders")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let lastScan = gallery.lastScan {
                        Text("Last updated \(lastScan, format: .relative(presentation: .named)).")
                    }
                    if gallery.roots.isEmpty {
                        Text("To scan only some folders, right-click one in Browse and choose Add to Library.")
                    }
                }
            }

            if !gallery.excluded.isEmpty {
                Section {
                    ForEach(gallery.excluded, id: \.self) { path in
                        HStack {
                            Text(path).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Include") { gallery.include(path) }
                        }
                    }
                } header: {
                    Text("Excluded")
                } footer: {
                    Text("Excluded folders and videos stay off the shelves and aren’t looked up on TMDB.")
                }
            }

            Section("Metadata") {
                Toggle("Use English titles and descriptions", isOn: Binding(
                    get: { gallery.prefersEnglishMetadata },
                    set: { gallery.setPrefersEnglishMetadata($0) }
                ))
                .disabled(!gallery.hasMetadata)
                if !gallery.hasMetadata {
                    Text("Add a TMDB API key to show posters and details.").foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Button("Update Library", action: gallery.updateLibrary)
                    Button("Rescan All Folders", action: gallery.rescanAllFolders)
                    Spacer()
                    Button("Refresh All Metadata…") { isRefreshAllPresented = true }
                        .disabled(!gallery.hasMetadata)
                        .confirmationDialog("Refresh all metadata?", isPresented: $isRefreshAllPresented) {
                            Button("Refresh All", role: .destructive, action: gallery.cleanUpAndRefreshMetadata)
                        } message: {
                            Text("Every TMDB match, detail and poster is deleted, here and on the server for all your devices, then every title is looked up again. Your videos and watch history are kept.")
                        }
                }
                .disabled(gallery.isScanning)
            }
        }
        .formStyle(.grouped)
    }
}

private struct MacPlaybackSettings: View {
    @ObservedObject var coordinator: PlayerCoordinator

    var body: some View {
        Form {
            Section {
                Toggle("Play the next video automatically", isOn: $coordinator.isAutoPlayEnabled)
            }
            Section("Subtitle Appearance") {
                Picker("Font", selection: appearance(\.font)) {
                    ForEach(SubtitleAppearance.FontChoice.allCases) { Text($0.title).tag($0) }
                }
                Picker("Color", selection: appearance(\.color)) {
                    ForEach(SubtitleAppearance.ColorChoice.allCases) { Text($0.title).tag($0) }
                }
                Picker("Opacity", selection: appearance(\.opacity)) {
                    ForEach(SubtitleAppearance.OpacityChoice.allCases) { Text($0.title).tag($0) }
                }
                HStack {
                    Spacer()
                    Button("Reset to Default", action: coordinator.resetSubtitleAppearance)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func appearance<Value>(_ keyPath: WritableKeyPath<SubtitleAppearance, Value>) -> Binding<Value> {
        Binding(
            get: { coordinator.subtitleAppearance[keyPath: keyPath] },
            set: { value in
                var updated = coordinator.subtitleAppearance
                updated[keyPath: keyPath] = value
                coordinator.updateSubtitleAppearance(updated)
            }
        )
    }
}
