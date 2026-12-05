import SwiftUI

// MARK: - Browse

/// The folder browser as a sortable table with a path bar, like a Finder list.
struct MacBrowserView: View {
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var gallery: GalleryViewModel

    @State private var selection: AListObject.ID?
    @State private var sortOrder = [KeyPathComparator(\AListObject.name, comparator: .localizedStandard)]

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            pathBar
        }
        .navigationTitle(browser.path == "/" ? "Browse" : (browser.path as NSString).lastPathComponent)
        .navigationSubtitle(browser.path == "/" ? "" : AListPath.parent(of: browser.path))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: browser.moveToParent) {
                    Label("Enclosing Folder", systemImage: "chevron.up")
                }
                .disabled(browser.path == "/")
                .help("Go to the enclosing folder")
            }
            ToolbarItem {
                Button(action: browser.refresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(browser.isRefreshing)
                .help("Reload this folder from the server")
            }
            ToolbarItem {
                libraryButton
            }
        }
        .onAppear {
            if browser.state == .idle { browser.loadInitial() }
            sortOrder = [comparator(for: browser.sortCriterion, ascending: browser.isSortAscending)]
        }
        .onChange(of: browser.focusedVirtualPath) { _, path in
            if let path, selection != path { selection = path }
        }
        .alert("Couldn't Refresh", isPresented: Binding(get: { browser.refreshError != nil }, set: { if !$0 { browser.refreshError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(browser.refreshError ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        switch browser.state {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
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
            table
        }
    }

    private var table: some View {
        Table(browser.items, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 8) {
                    Image(systemName: BrowserFileBadge(item: item).systemImage)
                        .foregroundStyle(item.isDirectory ? Theme.accent : .secondary)
                        .frame(width: 18)
                    Text(item.name).lineLimit(1)
                    if item.isDirectory, let path = item.virtualPath, gallery.isRoot(path) {
                        Image(systemName: "film.stack").foregroundStyle(.secondary).help("In your library")
                    }
                    if let path = item.virtualPath, gallery.isExclusion(path) {
                        Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Excluded from your library")
                    }
                    if !item.isDirectory, item.fileType == .video, let path = item.virtualPath {
                        statusMark(path)
                    }
                }
                .onAppear { browser.loadNextPageIfNeeded(currentItem: item) }
            }
            TableColumn("Size", value: \.size) { item in
                Text(item.isDirectory ? "--" : BrowserItemFormatting.size(for: item))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 90, max: 120)
            TableColumn("Date Modified", value: \.modifiedSortKey) { item in
                Text(BrowserItemFormatting.modifiedDate(for: item) ?? "--")
                    .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 130, max: 180)
        }
        .contextMenu(forSelectionType: AListObject.ID.self) { ids in
            if let item = ids.first.flatMap(item(for:)) {
                itemMenu(item)
            }
        } primaryAction: { ids in
            if let item = ids.first.flatMap(item(for:)) { browser.open(item) }
        }
        .onChange(of: sortOrder) { _, order in
            guard let first = order.first else { return }
            let ascending = first.order == .forward
            let criterion: BrowserSortCriterion = switch first.keyPath {
            case \AListObject.size: .size
            case \AListObject.modifiedSortKey: .modified
            default: .name
            }
            browser.setSort(criterion: criterion, ascending: ascending)
        }
        .onChange(of: selection) { _, id in browser.focusedVirtualPath = id }
        .onKeyPress(.return) {
            guard let item = selection.flatMap(item(for:)) else { return .ignored }
            browser.open(item)
            return .handled
        }
        .overlay(alignment: .bottom) {
            if case let .loadMoreFailed(message) = browser.state {
                Label(message, systemImage: "exclamationmark.triangle")
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
            }
        }
    }

    @ViewBuilder private func statusMark(_ path: String) -> some View {
        switch gallery.status(path) {
        case .watched:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).imageScale(.small).help("Watched")
        case let .inProgress(fraction, _):
            ProgressView(value: fraction).frame(width: 40).help("\(Int(fraction * 100))% watched")
        case .unwatched:
            EmptyView()
        }
    }

    @ViewBuilder private func itemMenu(_ item: AListObject) -> some View {
        if item.isDirectory {
            Button("Open") { browser.open(item) }
            if let path = item.virtualPath {
                Divider()
                if gallery.isRoot(path) {
                    Button("Remove from Library") { gallery.toggleRoot(path) }
                } else if !gallery.isExcluded(path) {
                    Button("Add to Library") { gallery.toggleRoot(path) }
                }
                exclusionButton(path)
            }
        } else {
            Button(item.fileType == .video ? "Play" : "Open") { browser.open(item) }
            if let path = item.virtualPath, gallery.catalog.title(forPath: path) != nil {
                Button("Show in Library") { gallery.reveal(path: path) }
            }
            if item.fileType == .video, let path = item.virtualPath {
                Divider()
                exclusionButton(path)
            }
        }
        Divider()
        if let path = item.virtualPath {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }

    /// Keeps a folder or video out of the library and TMDB lookups, or lets it back in.
    @ViewBuilder private func exclusionButton(_ path: String) -> some View {
        if gallery.isExclusion(path) {
            Button("Include in Library") { gallery.include(path) }
        } else if gallery.canExclude(path) {
            Button("Exclude from Library") { gallery.exclude([path]) }
        }
    }

    /// Adds or removes the current folder from the library.
    @ViewBuilder private var libraryButton: some View {
        let isRoot = gallery.isRoot(browser.path)
        Button {
            gallery.toggleRoot(browser.path)
        } label: {
            Label(isRoot ? "Remove Folder from Library" : "Add Folder to Library", systemImage: isRoot ? "film.stack.fill" : "film.stack")
        }
        .help(isRoot ? "Stop scanning this folder for movies and shows" : "Scan this folder for movies and shows")
    }

    /// Clickable path components, like Finder's path bar.
    private var pathBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(pathComponents.enumerated()), id: \.offset) { index, component in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Button {
                        browser.navigate(to: component.path)
                    } label: {
                        Label(component.name, systemImage: index == 0 ? "externaldrive" : "folder")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == pathComponents.count - 1 ? .primary : .secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 12)
        }
        .frame(height: 28)
        .background(.bar)
    }

    private var pathComponents: [(name: String, path: String)] {
        var result: [(String, String)] = [("Storages", "/")]
        var current = ""
        for part in browser.path.split(separator: "/") {
            current += "/" + part
            result.append((String(part), current))
        }
        return result
    }

    private func item(for id: AListObject.ID) -> AListObject? {
        browser.items.first { $0.id == id }
    }

    private func comparator(for criterion: BrowserSortCriterion, ascending: Bool) -> KeyPathComparator<AListObject> {
        let order: SortOrder = ascending ? .forward : .reverse
        return switch criterion {
        case .name: KeyPathComparator(\AListObject.name, comparator: .localizedStandard, order: order)
        case .size: KeyPathComparator(\AListObject.size, order: order)
        case .modified: KeyPathComparator(\AListObject.modifiedSortKey, order: order)
        }
    }
}

extension AListObject {
    /// ISO 8601 sorts chronologically as text.
    var modifiedSortKey: String { modified ?? "" }
}

// MARK: - Recents

/// Recently opened files as a table, newest first.
struct MacRecentsView: View {
    @ObservedObject var recents: RecentsViewModel
    @State private var selection: RecentsViewModel.Entry.ID?
    @State private var confirmClear = false
    @Environment(\.macActions) private var actions

    var body: some View {
        Group {
            if recents.entries.isEmpty {
                ContentUnavailableView {
                    Label("No Recent Files", systemImage: "clock")
                } description: {
                    Text("Files you play appear here.")
                } actions: {
                    Button("Browse Files") { actions.select(.browse) }
                }
            } else {
                Table(recents.entries, selection: $selection) {
                    TableColumn("Name") { entry in
                        HStack(spacing: 8) {
                            Image(systemName: BrowserFileBadge(item: entry.object).systemImage)
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.object.name).lineLimit(1)
                                if let parent = entry.object.virtualPath.map(AListPath.parent(of:)) {
                                    Text(parent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    TableColumn("Progress") { entry in
                        if let progress = entry.progress {
                            HStack(spacing: 6) {
                                ProgressView(value: progress).frame(width: 60)
                                if let remaining = entry.remaining {
                                    Text(GalleryFormat.remaining(remaining)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("--").foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 120, ideal: 170, max: 220)
                    TableColumn("Opened") { entry in
                        Text(entry.openedAt, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                    }
                    .width(min: 100, ideal: 130, max: 180)
                }
                .contextMenu(forSelectionType: RecentsViewModel.Entry.ID.self) { ids in
                    if let entry = ids.first.flatMap(entry(for:)) {
                        Button(entry.progress == nil ? "Play" : "Resume") { recents.open(entry) }
                        Button("Show in Browse") { actions.reveal(entry.object) }
                        Divider()
                        Button("Remove from Recents") { recents.remove(entry) }
                    }
                } primaryAction: { ids in
                    if let entry = ids.first.flatMap(entry(for:)) { recents.open(entry) }
                }
                .onKeyPress(.return) {
                    guard let entry = selection.flatMap(entry(for:)) else { return .ignored }
                    recents.open(entry)
                    return .handled
                }
                .onDeleteCommand {
                    if let entry = selection.flatMap(entry(for:)) { recents.remove(entry) }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    confirmClear = true
                } label: {
                    Label("Clear Recents", systemImage: "trash")
                }
                .disabled(recents.entries.isEmpty)
                .help("Clear all recent files")
            }
        }
        .confirmationDialog("Clear all recent files?", isPresented: $confirmClear) {
            Button("Clear Recents", role: .destructive, action: recents.removeAll)
        } message: {
            Text("Resume points are kept.")
        }
        .onAppear(perform: recents.reload)
    }

    private func entry(for id: RecentsViewModel.Entry.ID) -> RecentsViewModel.Entry? {
        recents.entries.first { $0.id == id }
    }
}
