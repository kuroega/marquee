import SwiftUI

// MARK: - Files

/// The Files tab. `BrowserViewModel` keeps one current folder, so the
/// navigation stack's path is derived from it: each folder below the root is
/// one pushed screen, and popping (back button or swipe) navigates up.
struct IOSFilesTab: View {
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var gallery: GalleryViewModel

    private var stack: Binding<[String]> {
        Binding(
            get: { Self.ancestors(of: browser.path) },
            set: { newValue in
                let target = newValue.last ?? "/"
                if target != browser.path { browser.navigate(to: target) }
            }
        )
    }

    var body: some View {
        NavigationStack(path: stack) {
            IOSFolderView(browser: browser, gallery: gallery, folder: "/")
                .navigationDestination(for: String.self) { folder in
                    IOSFolderView(browser: browser, gallery: gallery, folder: folder)
                }
        }
        .onAppear {
            if browser.state == .idle { browser.loadInitial() }
        }
    }

    /// `/a/b` → `["/a", "/a/b"]`.
    static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            result.append(current)
        }
        return result
    }
}

/// One folder's listing. Only the folder the browser has open is live. One
/// revealed underneath during a swipe back shows its last listing (or a
/// spinner if there is none), and keeps showing it while the browser loads
/// it again.
private struct IOSFolderView: View {
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var gallery: GalleryViewModel
    let folder: String

    @Environment(\.iosActions) private var actions
    @EnvironmentObject private var downloads: DownloadStore

    private var isCurrent: Bool { browser.path == folder }

    var body: some View {
        Group {
            if isCurrent {
                content
            } else {
                placeholder
            }
        }
        .navigationTitle(folder == "/" ? "Files" : (folder as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(folder == "/" ? .large : .inline)
        .toolbar {
            if isCurrent {
                ToolbarItem(placement: .topBarTrailing) { folderMenu }
            }
        }
        .alert("Couldn't Refresh", isPresented: Binding(get: { isCurrent && browser.refreshError != nil }, set: { if !$0 { browser.refreshError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(browser.refreshError ?? "")
        }
    }

    /// The folder's last listing, read-only, until it's live again.
    @ViewBuilder private var placeholder: some View {
        if let items = browser.lastListings[folder], !items.isEmpty {
            List(items) { item in row(item) }
                .listStyle(.plain)
                .allowsHitTesting(false)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        switch browser.state {
        case .idle, .loading:
            placeholder
        case .empty:
            ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("This folder has no files."))
        case .forbidden:
            ContentUnavailableView("No Access", systemImage: "lock", description: Text("Your account can't open this folder."))
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't Load Folder", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again", action: browser.retry)
            }
        case .loaded, .loadingMore, .loadMoreFailed:
            list
        }
    }

    private var list: some View {
        List {
            ForEach(browser.items) { item in
                Button {
                    browser.open(item)
                } label: {
                    row(item)
                }
                .foregroundStyle(.primary)
                .contextMenu { itemMenu(item) }
                .onAppear { browser.loadNextPageIfNeeded(currentItem: item) }
            }
            if browser.state == .loadingMore {
                ProgressView().frame(maxWidth: .infinity)
            }
            if case let .loadMoreFailed(message) = browser.state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .listStyle(.plain)
        .refreshable { browser.refresh() }
    }

    private func row(_ item: AListObject) -> some View {
        HStack(spacing: 12) {
            Image(systemName: BrowserFileBadge(item: item).systemImage)
                .font(.title3)
                .foregroundStyle(item.isDirectory ? Theme.accent : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(2)
                    if item.isDirectory, let path = item.virtualPath, gallery.isRoot(path) {
                        Image(systemName: "film.stack").font(.caption).foregroundStyle(.secondary)
                    }
                    if let path = item.virtualPath, gallery.isExclusion(path) {
                        Image(systemName: "eye.slash").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(caption(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !item.isDirectory, item.fileType == .video, let path = item.virtualPath {
                IOSDownloadBadge(path: path)
                statusMark(path)
            }
            if item.isDirectory {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private func caption(_ item: AListObject) -> String {
        var parts: [String] = []
        if !item.isDirectory { parts.append(BrowserItemFormatting.size(for: item)) }
        if let date = BrowserItemFormatting.modifiedDate(for: item) { parts.append(date) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    @ViewBuilder private func statusMark(_ path: String) -> some View {
        switch gallery.status(path) {
        case .watched:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
        case let .inProgress(fraction, _):
            ProgressView(value: fraction).frame(width: 36)
        case .unwatched:
            EmptyView()
        }
    }

    @ViewBuilder private func itemMenu(_ item: AListObject) -> some View {
        if item.isDirectory {
            Button { browser.open(item) } label: { Label("Open", systemImage: "folder") }
            if let path = item.virtualPath {
                if gallery.isRoot(path) {
                    Button { gallery.toggleRoot(path) } label: { Label("Remove from Library", systemImage: "film.stack.fill") }
                } else if !gallery.isExcluded(path) {
                    Button { gallery.toggleRoot(path) } label: { Label("Add to Library", systemImage: "film.stack") }
                }
                exclusionButton(path)
                Button { downloads.downloadVideos(inFolder: path) } label: {
                    Label("Download Videos", systemImage: "arrow.down.circle")
                }
            }
        } else {
            Button { browser.open(item) } label: {
                Label(item.fileType == .video ? "Play" : "Open", systemImage: item.fileType == .video ? "play.fill" : "doc")
            }
            if let path = item.virtualPath, gallery.catalog.title(forPath: path) != nil {
                Button { gallery.reveal(path: path) } label: { Label("Show in Gallery", systemImage: "film") }
            }
            if item.fileType == .video {
                IOSDownloadMenuItems(object: item)
            }
            if item.fileType == .video, let path = item.virtualPath {
                exclusionButton(path)
            }
        }
        if let path = item.virtualPath {
            Button { UIPasteboard.general.string = path } label: { Label("Copy Path", systemImage: "doc.on.doc") }
        }
    }

    /// Keeps a folder or video out of the library and TMDB lookups, or lets it back in.
    @ViewBuilder private func exclusionButton(_ path: String) -> some View {
        if gallery.isExclusion(path) {
            Button { gallery.include(path) } label: { Label("Include in Library", systemImage: "eye") }
        } else if gallery.canExclude(path) {
            Button(role: .destructive) { gallery.exclude([path]) } label: { Label("Exclude from Library", systemImage: "eye.slash") }
        }
    }

    /// Sort, refresh, and adding the open folder to the library.
    private var folderMenu: some View {
        Menu {
            if folder != "/" {
                let isRoot = gallery.isRoot(folder)
                Button { gallery.toggleRoot(folder) } label: {
                    Label(isRoot ? "Remove Folder from Library" : "Add Folder to Library", systemImage: isRoot ? "film.stack.fill" : "film.stack")
                }
            }
            Button(action: browser.refresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(browser.isRefreshing)
            if browser.items.contains(where: { !$0.isDirectory && $0.fileType == .video }) {
                Button { downloads.downloadVideos(inFolder: folder) } label: {
                    Label("Download Videos in Folder", systemImage: "arrow.down.circle")
                }
            }
            Picker("Sort By", selection: Binding(
                get: { browser.sortCriterion },
                set: { browser.setSort(criterion: $0, ascending: browser.isSortAscending) }
            )) {
                Text("Name").tag(BrowserSortCriterion.name)
                Text("Size").tag(BrowserSortCriterion.size)
                Text("Date Modified").tag(BrowserSortCriterion.modified)
            }
            Picker("Order", selection: Binding(
                get: { browser.isSortAscending },
                set: { browser.setSort(criterion: browser.sortCriterion, ascending: $0) }
            )) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
    }
}

// MARK: - Recents

/// Recently opened files, newest first. Tap to resume; swipe to remove.
struct IOSRecentsView: View {
    @ObservedObject var recents: RecentsViewModel
    @State private var confirmClear = false
    @Environment(\.iosActions) private var actions

    var body: some View {
        Group {
            if recents.entries.isEmpty {
                ContentUnavailableView {
                    Label("No Recent Files", systemImage: "clock")
                } description: {
                    Text("Files you play appear here.")
                } actions: {
                    Button("Browse Files") { actions.select(.files) }
                }
            } else {
                List {
                    ForEach(recents.entries) { entry in
                        Button {
                            recents.open(entry)
                        } label: {
                            row(entry)
                        }
                        .foregroundStyle(.primary)
                        .contextMenu {
                            Button { recents.open(entry) } label: {
                                Label(entry.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                            }
                            Button { actions.reveal(entry.object) } label: { Label("Show in Files", systemImage: "folder") }
                            Button(role: .destructive) { recents.remove(entry) } label: {
                                Label("Remove from Recents", systemImage: "trash")
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { recents.remove(entry) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Recents")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear") { confirmClear = true }
                    .disabled(recents.entries.isEmpty)
            }
        }
        .confirmationDialog("Clear all recent files?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Recents", role: .destructive, action: recents.removeAll)
        } message: {
            Text("Resume points are kept.")
        }
        .onAppear(perform: recents.reload)
    }

    private func row(_ entry: RecentsViewModel.Entry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: BrowserFileBadge(item: entry.object).systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.object.name).lineLimit(2)
                HStack(spacing: 6) {
                    if let progress = entry.progress {
                        ProgressView(value: progress).frame(width: 50)
                        if let remaining = entry.remaining {
                            Text(GalleryFormat.remaining(remaining))
                        }
                        Text("·")
                    }
                    Text(entry.openedAt, format: .relative(presentation: .named))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}
