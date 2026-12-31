import SwiftUI

/// The Settings tab: account, library folders, metadata and playback.
struct IOSSettingsView: View {
    @ObservedObject var container: AppContainer
    @ObservedObject var gallery: GalleryViewModel
    @ObservedObject var player: PlayerCoordinator

    @ObservedObject private var downloads = DownloadStore.shared
    @State private var confirmSignOut = false
    @State private var confirmRemoveDownloads = false
    @State private var confirmRefreshAll = false

    var body: some View {
        Form {
            account
            library
            metadata
            playback
            downloadSettings
            subtitles
        }
        .navigationTitle("Settings")
        .confirmationDialog("Delete all downloads?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
            Button("Delete All Downloads", role: .destructive, action: downloads.removeAll)
        } message: {
            Text("Videos stay on the server. Resume points are kept.")
        }
        .confirmationDialog("Refresh all metadata?", isPresented: $confirmRefreshAll, titleVisibility: .visible) {
            Button("Refresh All", role: .destructive, action: gallery.cleanUpAndRefreshMetadata)
        } message: {
            Text("Every TMDB match, detail and poster is deleted, here and on the server for all your devices, then every title is looked up again. Your videos and watch history are kept.")
        }
        .confirmationDialog("Sign out of this server?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive, action: container.logout)
        }
    }

    @ViewBuilder private var account: some View {
        Section("Account") {
            if let connection = container.connectionViewModel.activeConnection {
                LabeledContent("Server", value: connection.baseURL.host() ?? connection.baseURL.absoluteString)
                LabeledContent("Username", value: connection.username)
                LabeledContent("iCloud Sync", value: container.watchHistorySync == nil ? "Off in this build" : "On")
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            } else {
                Text("Not signed in.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var library: some View {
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
                Label(root, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .onDelete { offsets in
                offsets.map { gallery.roots[$0] }.forEach(gallery.removeRoot)
            }
            Button("Update Library", action: gallery.updateLibrary)
                .disabled(gallery.isScanning)
            Button("Rescan All Folders", action: gallery.rescanAllFolders)
                .disabled(gallery.isScanning)
        } header: {
            Text("Library Folders")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let lastScan = gallery.lastScan {
                    Text("Last updated \(lastScan, format: .relative(presentation: .named)).")
                }
                Text(gallery.roots.isEmpty
                     ? "To scan only some folders, open one in Files and choose Add Folder to Library."
                     : "Swipe a folder to remove it.")
            }
        }

        if !gallery.excluded.isEmpty {
            Section {
                ForEach(gallery.excluded, id: \.self) { path in
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Include") { gallery.include(path) }
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Excluded")
            } footer: {
                Text("Excluded folders and videos stay off the shelves and aren’t looked up on TMDB.")
            }
        }
    }

    @ViewBuilder private var metadata: some View {
        Section {
            Toggle("English titles and descriptions", isOn: Binding(
                get: { gallery.prefersEnglishMetadata },
                set: { gallery.setPrefersEnglishMetadata($0) }
            ))
            .disabled(!gallery.hasMetadata)
            Button("Refresh All Metadata") { confirmRefreshAll = true }
                .disabled(!gallery.hasMetadata || gallery.isScanning)
        } header: {
            Text("Metadata")
        } footer: {
            if !gallery.hasMetadata {
                Text("Add a TMDB API key to show posters and details.")
            }
        }
    }

    private var playback: some View {
        Section("Playback") {
            Toggle("Play the next video automatically", isOn: $player.isAutoPlayEnabled)
        }
    }

    private var downloadSettings: some View {
        Section {
            Toggle("Download over Cellular", isOn: $downloads.allowsCellular)
            LabeledContent("Storage Used", value: ByteCountFormatter.string(fromByteCount: downloads.usedBytes, countStyle: .file))
            Button("Delete All Downloads", role: .destructive) { confirmRemoveDownloads = true }
                .disabled(downloads.visibleItems.isEmpty)
        } header: {
            Text("Downloads")
        } footer: {
            Text("When this is off, downloads wait for Wi‑Fi.")
        }
    }

    private var subtitles: some View {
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
            Button("Reset to Default", action: player.resetSubtitleAppearance)
        }
    }

    private func appearance<Value>(_ keyPath: WritableKeyPath<SubtitleAppearance, Value>) -> Binding<Value> {
        Binding(
            get: { player.subtitleAppearance[keyPath: keyPath] },
            set: { value in
                var updated = player.subtitleAppearance
                updated[keyPath: keyPath] = value
                player.updateSubtitleAppearance(updated)
            }
        )
    }
}
