import SwiftUI

// MARK: - Downloads tab

/// Downloaded and downloading videos for the signed-in (or, offline, the
/// remembered) account. A finished one plays from this device.
struct IOSDownloadsView: View {
    @ObservedObject var downloads: DownloadStore
    let play: (AListObject) -> Void
    /// Opens the video's folder in Files; nil while offline.
    var showInFiles: ((AListObject) -> Void)?

    @State private var confirmRemoveAll = false

    private var active: [DownloadItem] { downloads.visibleItems.filter { !$0.isFinished } }
    private var finished: [DownloadItem] {
        downloads.visibleItems.filter(\.isFinished).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Group {
            if downloads.visibleItems.isEmpty {
                ContentUnavailableView {
                    Label("No Downloads", systemImage: "arrow.down.circle")
                } description: {
                    Text("Download videos from Files or a title’s page to watch them without a connection.")
                }
            } else {
                list
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(role: .destructive) { confirmRemoveAll = true } label: {
                        Label("Delete All Downloads", systemImage: "trash")
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
                .disabled(downloads.visibleItems.isEmpty)
            }
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Delete All Downloads", role: .destructive, action: downloads.removeAll)
        } message: {
            Text("Videos stay on the server. Resume points are kept.")
        }
    }

    private var list: some View {
        List {
            if !active.isEmpty {
                Section("Downloading") {
                    ForEach(active) { row($0) }
                }
            }
            if !finished.isEmpty {
                Section {
                    ForEach(finished) { row($0) }
                } header: {
                    Text("On This Device")
                } footer: {
                    storageFooter
                }
            }
        }
    }

    private var storageFooter: some View {
        let used = ByteCountFormatter.string(fromByteCount: downloads.usedBytes, countStyle: .file)
        let free = downloads.availableBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return Text(free.map { "\(used) used · \($0) available" } ?? "\(used) used")
    }

    private func row(_ item: DownloadItem) -> some View {
        Button {
            if item.isFinished { play(item.object) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.isFinished ? "play.circle.fill" : "film")
                    .font(.title2)
                    .foregroundStyle(item.isFinished ? Theme.accent : .secondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).lineLimit(2)
                    if item.isFinished {
                        Text(Self.caption(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        ProgressView(value: item.fraction)
                        Text(Self.status(item)).font(.caption).foregroundStyle(statusColor(item)).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if !item.isFinished { controlButton(item) }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .contextMenu { menu(item) }
        .swipeActions {
            Button(role: .destructive) { downloads.remove(item) } label: { Label("Delete", systemImage: "trash") }
        }
        .accessibilityIdentifier("download-\(item.name)")
    }

    @ViewBuilder private func controlButton(_ item: DownloadItem) -> some View {
        switch item.state {
        case .downloading:
            Button { downloads.pause(item) } label: {
                Image(systemName: "pause.circle").font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Pause")
        case .paused, .failed:
            Button { downloads.resume(item) } label: {
                Image(systemName: item.state == .paused ? "arrow.down.circle" : "arrow.clockwise.circle").font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(item.state == .paused ? "Resume" : "Retry")
        case .finished:
            EmptyView()
        }
    }

    @ViewBuilder private func menu(_ item: DownloadItem) -> some View {
        if item.isFinished {
            Button { play(item.object) } label: { Label("Play", systemImage: "play.fill") }
        }
        switch item.state {
        case .downloading:
            Button { downloads.pause(item) } label: { Label("Pause", systemImage: "pause") }
        case .paused:
            Button { downloads.resume(item) } label: { Label("Resume", systemImage: "arrow.down") }
        case .failed:
            Button { downloads.resume(item) } label: { Label("Retry", systemImage: "arrow.clockwise") }
        case .finished:
            EmptyView()
        }
        if let showInFiles {
            Button { showInFiles(item.object) } label: { Label("Show in Files", systemImage: "folder") }
        }
        Button(role: .destructive) { downloads.remove(item) } label: {
            Label(item.isFinished ? "Delete Download" : "Cancel Download", systemImage: "trash")
        }
    }

    private func statusColor(_ item: DownloadItem) -> Color {
        if case .failed = item.state { return .orange }
        return .secondary
    }

    static func caption(_ item: DownloadItem) -> String {
        let size = ByteCountFormatter.string(fromByteCount: item.expectedBytes, countStyle: .file)
        let folder = item.folder == "/" ? "" : (item.folder as NSString).lastPathComponent
        return folder.isEmpty ? size : "\(folder) · \(size)"
    }

    static func status(_ item: DownloadItem) -> String {
        let received = ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file)
        let total = item.expectedBytes > 0 ? ByteCountFormatter.string(fromByteCount: item.expectedBytes, countStyle: .file) : nil
        let amount = total.map { "\(received) of \($0)" } ?? received
        switch item.state {
        case .downloading: return item.receivedBytes == 0 ? "Waiting…" : amount
        case .paused: return "Paused · \(amount)"
        case let .failed(message): return message
        case .finished: return amount
        }
    }
}

// MARK: - Menu items and badges

/// Download, pause, resume or delete for one video, for context menus.
struct IOSDownloadMenuItems: View {
    @EnvironmentObject private var downloads: DownloadStore
    let object: AListObject

    var body: some View {
        if let path = object.virtualPath, !object.isDirectory {
            if let item = downloads.item(forPath: path) {
                switch item.state {
                case .downloading:
                    Button { downloads.pause(item) } label: { Label("Pause Download", systemImage: "pause") }
                case .paused, .failed:
                    Button { downloads.resume(item) } label: { Label("Resume Download", systemImage: "arrow.down.circle") }
                case .finished:
                    EmptyView()
                }
                Button(role: .destructive) { downloads.remove(item) } label: {
                    Label(item.isFinished ? "Remove Download" : "Cancel Download", systemImage: "trash")
                }
            } else {
                Button { downloads.download(object) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
        }
    }
}

/// A small mark on a file row: a ring while downloading, a filled arrow once
/// the video is on this device.
struct IOSDownloadBadge: View {
    @EnvironmentObject private var downloads: DownloadStore
    let path: String

    var body: some View {
        if let item = downloads.item(forPath: path) {
            switch item.state {
            case .finished:
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Downloaded")
            case .downloading, .paused:
                ZStack {
                    Circle().stroke(.secondary.opacity(0.3), lineWidth: 2.5)
                    Circle().trim(from: 0, to: item.fraction)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 16, height: 16)
                .accessibilityLabel("Downloading")
            case .failed:
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    .accessibilityLabel("Download failed")
            }
        }
    }
}

/// Reports a download that couldn't start, such as too little free space.
struct IOSDownloadErrorAlert: ViewModifier {
    @ObservedObject var downloads: DownloadStore

    func body(content: Content) -> some View {
        content.alert(
            "Couldn’t Download",
            isPresented: Binding(get: { downloads.lastError != nil }, set: { if !$0 { downloads.lastError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(downloads.lastError ?? "")
        }
    }
}

// MARK: - Offline

/// The downloads, shown from the sign-in screen while the server can't be
/// reached. Videos play on a player of their own under the remembered account.
struct IOSOfflineDownloadsSheet: View {
    @ObservedObject var downloads: DownloadStore
    @ObservedObject var player: PlayerCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            IOSDownloadsView(downloads: downloads, play: { object in
                Task { await player.play(object: object) }
            })
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fullScreenCover(isPresented: $player.isPresented) {
            IOSPlayerScreen(coordinator: player)
        }
    }
}
