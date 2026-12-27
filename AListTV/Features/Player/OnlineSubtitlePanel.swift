import SwiftUI

/// The player's Find Subtitles panel: search text, results, and the pages for
/// the languages and services a search uses.
struct OnlineSubtitlePanel: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var search: OnlineSubtitleSearch
    /// Leaves the panel; `true` once a downloaded subtitle is showing.
    let close: (_ showsDownload: Bool) -> Void

    private enum FocusTarget: Hashable {
        case back, query, search, languages, services
        case language(String), key(OnlineSubtitleService), removeKey(OnlineSubtitleService), result(String)
    }

    /// Lets a focused row grow without the scroll view cutting its corners.
    private static let focusRoom: CGFloat = 20

    @FocusState private var focus: FocusTarget?
    @State private var keyDrafts: [OnlineSubtitleService: String] = [:]
    @State private var isSlow = false
    @State private var searchedLanguages: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center) {
                Text(title).font(.system(size: 44, weight: .bold))
                Spacer(minLength: 24)
                Button("Back", action: goBack)
                    .buttonStyle(PillButtonStyle())
                    .focused($focus, equals: .back)
                    .accessibilityIdentifier("player.online-subtitles.back")
            }
            .focusSection()

            switch search.page {
            case .results: resultsPage
            case .languages: languagesPage
            case .services: servicesPage
            }
        }
        .padding(44)
        .frame(width: 900)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassPanel(cornerRadius: 44)
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.online-subtitles")
        .onAppear {
            prepare()
            Task {
                await search.waitForServices()
                guard search.page == .results else { return }
                moveFocus(to: search.configuredServices.isEmpty ? .services : .search)
            }
        }
        // Autoplay can move on to the next episode while the panel is open.
        .onChange(of: coordinator.nowPlayingPath) { _, _ in prepare() }
        .onChange(of: search.page) { old, page in
            switch page {
            case .languages: moveFocus(to: search.languages.first.map(FocusTarget.language) ?? .back)
            case .services: moveFocus(to: .key(OnlineSubtitleService.allCases[0]))
            case .results:
                if old == .languages, searchedLanguages != search.languages { runSearch() }
                moveFocus(to: old == .languages ? .languages : .services)
            }
        }
    }

    private var title: String {
        switch search.page {
        case .results: "Find Subtitles"
        case .languages: "Subtitle Languages"
        case .services: "Subtitle Services"
        }
    }

    private func prepare() {
        coordinator.prepareOnlineSubtitles()
        searchedLanguages = search.languages
    }

    private func runSearch() {
        searchedLanguages = search.languages
        search.search()
    }

    private func goBack() {
        if search.page == .results { close(false) } else { search.page = .results }
    }

    /// Focus can only land once the new page is on screen.
    private func moveFocus(to target: FocusTarget) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            focus = target
        }
    }

    // MARK: Results

    @ViewBuilder
    private var resultsPage: some View {
        HStack(spacing: 24) {
            TextField("Title", text: $search.query)
                .onSubmit(runSearch)
                .focused($focus, equals: .query)
                .background(Theme.surfaceRaised, in: Capsule())
                .accessibilityIdentifier("player.online-subtitles.query")
            Button(action: runSearch) { Label("Search", systemImage: "magnifyingglass") }
                .buttonStyle(PillButtonStyle(prominence: .primary))
                .focused($focus, equals: .search)
                .disabled(search.configuredServices.isEmpty)
                .accessibilityIdentifier("player.online-subtitles.search")
        }
        .focusSection()

        VStack(alignment: .leading, spacing: 4) {
            Button { search.page = .languages } label: {
                PanelRowLabel(icon: "globe", title: "Languages", detail: search.languageSummary, trailingIcon: "chevron.right")
            }
            .buttonStyle(RowButtonStyle())
            .focused($focus, equals: .languages)
            .accessibilityIdentifier("player.online-subtitles.languages")
            .accessibilityValue(search.languageSummary)

            Button { search.page = .services } label: {
                PanelRowLabel(
                    icon: "key.fill",
                    title: "Services",
                    detail: servicesSummary,
                    trailingIcon: "chevron.right"
                )
            }
            .buttonStyle(RowButtonStyle())
            .focused($focus, equals: .services)
            .accessibilityIdentifier("player.online-subtitles.services")
        }
        .focusSection()

        if let message = search.message { note(message, icon: "exclamationmark.triangle.fill") }

        if search.state == .loaded, search.onlyIncompleteResults {
            note("These files are too small for a video this long, so lines will probably be missing.", icon: "exclamationmark.triangle.fill")
        }

        if search.state == .searching {
            HStack(spacing: 16) {
                ProgressView().controlSize(.small)
                Text(isSlow ? "Still searching. The service allows only a few requests a minute." : "Searching…")
            }
            .task {
                isSlow = false
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { isSlow = true }
            }
            .font(.system(size: 26))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 24)
        } else if search.state == .loaded, search.results.isEmpty, search.message == nil {
            note("No subtitles found. Try a shorter title, or more languages.", icon: "magnifyingglass")
        }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(search.results) { subtitle in
                    Button { download(subtitle) } label: {
                        PanelRowLabel(
                            icon: search.downloadingID == subtitle.id ? "hourglass" : "arrow.down.circle",
                            title: subtitle.title,
                            detail: search.downloadingID == subtitle.id ? "Downloading…" : subtitle.detail,
                            trailingIcon: nil,
                            titleTruncation: .middle
                        )
                    }
                    .buttonStyle(RowButtonStyle())
                    .focused($focus, equals: .result(subtitle.id))
                    .accessibilityIdentifier("player.online-subtitles.result.\(subtitle.id)")
                    .accessibilityLabel(subtitle.title)
                    .accessibilityValue(subtitle.detail)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, Self.focusRoom)
        }
        .padding(.horizontal, -Self.focusRoom)
        .focusSection()

        if !search.configuredServices.isEmpty { credit }
    }

    /// Assrt asks apps using its API to name and link to it.
    private var credit: some View {
        let names = search.configuredServices.map { $0 == .assrt ? "[assrt.net](https://assrt.net)" : "[opensubtitles.com](https://www.opensubtitles.com)" }
        return Text(.init("Subtitles provided by " + names.joined(separator: " and ")))
            .font(.system(size: 21))
            .tint(.white.opacity(0.75))
            .foregroundStyle(.white.opacity(0.5))
            .padding(.horizontal, 24)
            .accessibilityIdentifier("player.online-subtitles.credit")
    }

    private var servicesSummary: String {
        if !search.configuredServices.isEmpty { return search.configuredServices.map(\.title).joined(separator: ", ") }
        return search.isCheckingServer ? "Checking your AList server…" : "Add a free key to start searching"
    }

    private func download(_ subtitle: OnlineSubtitle) {
        Task { if await coordinator.downloadOnlineSubtitle(subtitle) { close(true) } }
    }

    // MARK: Languages

    private var languagesPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Searches look for every language you select. Results follow the order you select them in.")
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SubtitleLanguage.all) { language in
                        let isSelected = search.languages.contains(language.code)
                        Button { search.toggleLanguage(language.code) } label: {
                            PanelRowLabel(icon: isSelected ? "checkmark" : nil, title: language.title, detail: nil, trailingIcon: nil, reservesIconSpace: true)
                        }
                        .buttonStyle(RowButtonStyle())
                        .focused($focus, equals: .language(language.code))
                        .accessibilityIdentifier("player.online-subtitles.language.\(language.code)")
                        .accessibilityValue(isSelected ? "selected" : "not selected")
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, Self.focusRoom)
            }
            .padding(.horizontal, -Self.focusRoom)
            .focusSection()
        }
    }

    // MARK: Services

    private var servicesPage: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("An AList admin can add keys for every device under Settings › Global on the server. A key typed here stays in this device's Keychain and is used instead.")
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.55))
            ForEach(OnlineSubtitleService.allCases) { service in
                let source = search.keySources[service]
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        Text(service.title).font(.system(size: 31, weight: .semibold))
                        if let source {
                            Label(source == .server ? "Ready, from your AList server" : "Ready", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .accessibilityIdentifier("player.online-subtitles.ready.\(service.rawValue)")
                        }
                    }
                    Text(service.keyHelp)
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.55))
                    HStack(spacing: 20) {
                        SecureField(source == .device ? "Replace \(service.keyName)" : service.keyName.prefix(1).uppercased() + service.keyName.dropFirst(), text: draft(for: service))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { saveDraft(for: service) }
                            .focused($focus, equals: .key(service))
                            .background(Theme.surfaceRaised, in: Capsule())
                            .accessibilityIdentifier("player.online-subtitles.key.\(service.rawValue)")
                        if source == .device {
                            Button("Remove") { search.saveKey("", for: service) }
                                .buttonStyle(PillButtonStyle())
                                .focused($focus, equals: .removeKey(service))
                        }
                    }
                    .focusSection()
                }
            }
            if let message = search.message { note(message, icon: "exclamationmark.triangle.fill") }
        }
        .padding(.horizontal, 24)
    }

    private func draft(for service: OnlineSubtitleService) -> Binding<String> {
        Binding(get: { keyDrafts[service] ?? "" }, set: { keyDrafts[service] = $0 })
    }

    private func saveDraft(for service: OnlineSubtitleService) {
        let key = keyDrafts[service] ?? ""
        keyDrafts[service] = nil
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        search.saveKey(key, for: service)
        guard search.configuredServices.contains(service) else { return }
        search.page = .results
        runSearch()
    }

    private func note(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 25, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 24)
            .accessibilityIdentifier("player.online-subtitles.message")
    }
}
