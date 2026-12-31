import SwiftUI

/// The no-match prompt after a metadata refresh, the match picker sheet and
/// the refresh notice, over the whole app.
struct IOSMatchPresentation: ViewModifier {
    @ObservedObject var presenter: GalleryMatchPresenter
    @ObservedObject var gallery: GalleryViewModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = gallery.refreshNotice {
                    Text(notice)
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.horizontal, 16)
                        // Clears the tab bar.
                        .padding(.bottom, 64)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.snappy, value: gallery.refreshNotice)
            .alert(
                Text("No exact match for “\(presenter.prompt?.name ?? "")”"),
                isPresented: Binding(get: { presenter.prompt != nil }, set: { if !$0 { presenter.prompt = nil } }),
                presenting: presenter.prompt
            ) { subject in
                Button("Show Closest Matches") { presenter.picker = subject }
                Button("Not Now", role: .cancel) {}
            } message: { _ in
                Text("Pick the right title from TMDB’s closest matches. You can also rename its files after it.")
            }
            .sheet(item: $presenter.picker) { subject in
                IOSMatchPickerSheet(gallery: gallery, subject: subject)
            }
    }
}

/// Picking a match: TMDB's closest candidates, a preview of the renames the
/// pick calls for, then applying it.
struct IOSMatchPickerSheet: View {
    @StateObject private var model: GalleryMatchPickerModel
    @Environment(\.dismiss) private var dismiss

    init(gallery: GalleryViewModel, subject: GalleryMatchSubject) {
        _model = StateObject(wrappedValue: GalleryMatchPickerModel(viewModel: gallery, subject: subject))
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(heading)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .interactiveDismissDisabled(isApplying)
        .onAppear { model.search() }
        .onDisappear { model.cancel() }
    }

    private var heading: String {
        switch model.step {
        case .searching, .candidates, .failed, .preparing: "Search Metadata"
        case .review: "Rename and Match"
        case .applying: "Applying…"
        case .finished: "Done"
        }
    }

    private var isApplying: Bool {
        if case .applying = model.step { true } else { false }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        switch model.step {
        case .searching, .candidates, .failed:
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        case .preparing, .review:
            ToolbarItem(placement: .cancellationAction) { Button("Back") { model.backToCandidates() } }
        case .applying:
            ToolbarItem(placement: .cancellationAction) { EmptyView() }
        case .finished:
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.step {
        case .searching:
            search { progress("Searching TMDB…").listRowBackground(Color.clear) }
        case .candidates:
            search { candidates }
        case let .failed(message):
            search {
                ContentUnavailableView {
                    Label("Couldn’t Search", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.search(typed: true) }
                }
                .listRowBackground(Color.clear)
            }
        case let .preparing(candidate):
            progress("Reading “\(candidate.title)” and its folders…")
        case let .review(proposal):
            review(proposal)
        case let .applying(done, total):
            progress(total > 0 && done < total ? "Renaming \(done + 1) of \(total)…" : "Saving the match…")
        case let .finished(proposal, outcome):
            finished(proposal, outcome)
        }
    }

    /// The search field stays in place while results come and go, so it
    /// keeps the keyboard.
    private func search<Results: View>(@ViewBuilder results: () -> Results) -> some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search TMDB", text: $model.query)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { model.search(typed: true) }
                        .accessibilityIdentifier("gallery.match.query")
                }
            } footer: {
                Text("“\(model.subject.name)” · \(model.videoCount) video\(model.videoCount == 1 ? "" : "s")")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Section { results() }
        }
    }

    @ViewBuilder private var candidates: some View {
        if model.candidates.isEmpty {
            ContentUnavailableView("No Close Matches", systemImage: "magnifyingglass", description: Text("Try a shorter or different search."))
                .listRowBackground(Color.clear)
        } else {
            ForEach(model.candidates) { candidate in
                Button { model.choose(candidate) } label: { IOSCandidateRow(candidate: candidate) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("gallery.match.candidate.\(candidate.tmdbID)")
            }
        }
    }

    private func review(_ proposal: GalleryMatchProposal) -> some View {
        let plan = proposal.plan
        return List {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    ArtworkImage(url: TMDBImage.url(proposal.match.posterPath, size: .poster)) {
                        IOSGeneratedPoster(title: proposal.candidate.title)
                    }
                    .frame(width: 60, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text([proposal.match.title ?? proposal.candidate.title, proposal.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                            .font(.headline)
                        Text(summary(plan, fileTitle: proposal.fileTitle))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button(plan.fileCount > 0 ? "Match Only" : "Match") { model.apply(proposal, renaming: false) }
                    .accessibilityIdentifier("gallery.match.only")
                if plan.fileCount > 0 {
                    Button("Rename \(plan.fileCount) File\(plan.fileCount == 1 ? "" : "s") & Match") { model.apply(proposal, renaming: true) }
                        .accessibilityIdentifier("gallery.match.rename")
                }
            }
            if !plan.groups.isEmpty {
                Section("Renames") {
                    ForEach(plan.groups, id: \.video) { group in
                        ForEach([group.video] + group.subtitles, id: \.self) { rename in
                            IOSRenameRow(rename: rename, isSubtitle: rename != group.video)
                        }
                    }
                }
            }
            if !plan.skipped.isEmpty {
                Section("Left As They Are") {
                    ForEach(plan.skipped, id: \.self) { IOSSkipRow(skip: $0) }
                }
            }
        }
    }

    private func summary(_ plan: GalleryRenamePlan, fileTitle: String) -> String {
        var parts: [String] = []
        if plan.fileCount > 0 {
            parts.append("Renaming uses TMDB’s original title, “\(fileTitle)”. Release tags and subtitle pairing are kept, and nothing is overwritten.")
        } else {
            parts.append("Nothing needs renaming.")
        }
        if !plan.unchanged.isEmpty { parts.append("\(plan.unchanged.count) already named this way.") }
        if !plan.skipped.isEmpty { parts.append("\(plan.skipped.count) left as they are.") }
        return parts.joined(separator: " ")
    }

    private func finished(_ proposal: GalleryMatchProposal, _ outcome: GalleryMatchOutcome) -> some View {
        List {
            Section {
                Label(
                    outcome.matched ? "Matched to “\(proposal.match.title ?? proposal.candidate.title)”." : "The match couldn’t be saved.",
                    systemImage: outcome.matched ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(outcome.matched ? Color.primary : Color.orange)
            } footer: {
                if !outcome.renamed.isEmpty {
                    Text("Renamed \(outcome.renamed.count) file\(outcome.renamed.count == 1 ? "" : "s"). The library is reading those folders again.")
                }
            }
            if !outcome.failures.isEmpty {
                Section("\(outcome.failures.count) Couldn’t Be Renamed") {
                    ForEach(outcome.failures, id: \.self) { IOSSkipRow(skip: $0) }
                }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).monospacedDigit()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

private struct IOSCandidateRow: View {
    let candidate: GalleryCandidate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtworkImage(url: TMDBImage.url(candidate.posterPath, size: .poster)) {
                IOSGeneratedPoster(title: candidate.title)
            }
            .frame(width: 50, height: 75)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.title).font(.headline).lineLimit(2)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let overview = candidate.overview, !overview.isEmpty {
                    Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [candidate.kind == .movie ? "Movie" : "TV Show"]
        if let year = candidate.year { parts.append(String(year)) }
        if let original = candidate.originalTitle, !original.isEmpty, original != candidate.title { parts.append(original) }
        if let rating = candidate.rating, candidate.voteCount > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: " · ")
    }
}

private struct IOSRenameRow: View {
    let rename: GalleryRename
    let isSubtitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(rename.newName).font(.callout)
            Text("was \(rename.name)").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.leading, isSubtitle ? 16 : 0)
        .accessibilityElement(children: .combine)
    }
}

private struct IOSSkipRow: View {
    let skip: GalleryRenamePlan.Skip

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(String(skip.path.split(separator: "/").last ?? ""), systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .symbolRenderingMode(.multicolor)
            Text(skip.reason).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
