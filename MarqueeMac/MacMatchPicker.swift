import SwiftUI

extension GalleryViewModel {
    /// Opens the match picker for a title, named as its card shows it.
    func fixMatch(for title: GalleryTitle) {
        let name = card(for: title)?.title ?? parsedMedia(for: title)?.title ?? ""
        matchPresenter.picker = GalleryMatchSubject(title: title, name: name)
    }
}

/// The no-match prompt after a metadata refresh, the match picker sheet and
/// the refresh notice, over the library window.
struct MacMatchPresentation: ViewModifier {
    @ObservedObject var presenter: GalleryMatchPresenter
    @ObservedObject var gallery: GalleryViewModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = gallery.refreshNotice {
                    Text(notice)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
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
                MacMatchPickerSheet(gallery: gallery, subject: subject)
            }
    }
}

/// Picking a match: TMDB's closest candidates, a preview of the renames the
/// pick calls for, then applying it.
struct MacMatchPickerSheet: View {
    @StateObject private var model: GalleryMatchPickerModel
    @State private var selection: GalleryCandidate.ID?
    @Environment(\.dismiss) private var dismiss

    init(gallery: GalleryViewModel, subject: GalleryMatchSubject) {
        _model = StateObject(wrappedValue: GalleryMatchPickerModel(viewModel: gallery, subject: subject))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 14)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
                .padding(16)
        }
        .frame(width: 640, height: 560)
        .onAppear { model.search() }
        .onDisappear { model.cancel() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.title2.bold())
                Text("“\(model.subject.name)” · \(model.videoCount) video\(model.videoCount == 1 ? "" : "s")")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if isSearchStep {
                HStack {
                    TextField("Search TMDB", text: $model.query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.search(typed: true) }
                    Button("Search") { model.search(typed: true) }
                        .disabled(model.query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var heading: String {
        switch model.step {
        case .searching, .candidates, .failed, .preparing: "Fix Match"
        case .review: "Rename and Match"
        case .applying: "Applying…"
        case .finished: "Done"
        }
    }

    private var isSearchStep: Bool {
        switch model.step {
        case .searching, .candidates, .failed: true
        default: false
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.step {
        case .searching:
            progress("Searching TMDB…")
        case .candidates:
            candidateList
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn’t Search", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.search(typed: true) }
            }
        case let .preparing(candidate):
            progress("Reading “\(candidate.title)” and its folders…")
        case let .review(proposal):
            review(proposal)
        case let .applying(done, total):
            VStack(spacing: 12) {
                if total > 0 && done < total {
                    ProgressView(value: Double(done), total: Double(total)).frame(width: 260)
                    Text("Renaming \(done + 1) of \(total)…").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text("Saving the match…").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .finished(proposal, outcome):
            finished(proposal, outcome)
        }
    }

    @ViewBuilder private var candidateList: some View {
        if model.candidates.isEmpty {
            ContentUnavailableView("No Close Matches", systemImage: "magnifyingglass", description: Text("Try a shorter or different search."))
        } else {
            List(model.candidates, selection: $selection) { candidate in
                MacCandidateRow(candidate: candidate)
                    .tag(candidate.id)
            }
            .contextMenu(forSelectionType: GalleryCandidate.ID.self) { _ in
            } primaryAction: { ids in
                if let candidate = ids.first.flatMap(candidate(for:)) { model.choose(candidate) }
            }
            .onKeyPress(.return) {
                guard let candidate = selection.flatMap(candidate(for:)) else { return .ignored }
                model.choose(candidate)
                return .handled
            }
            .onAppear {
                if selection == nil { selection = model.candidates.first?.id }
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-mac-fix-match-review"), let first = model.candidates.first {
                    model.choose(first)
                }
#endif
            }
        }
    }

    private func review(_ proposal: GalleryMatchProposal) -> some View {
        let plan = proposal.plan
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                ArtworkImage(url: TMDBImage.url(proposal.match.posterPath, size: .poster)) {
                    MacGeneratedPoster(title: proposal.candidate.title)
                }
                .frame(width: 60, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text([proposal.match.title ?? proposal.candidate.title, proposal.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline)
                    Text(summary(plan, fileTitle: proposal.fileTitle))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            if plan.groups.isEmpty && plan.skipped.isEmpty {
                Spacer()
            } else {
                List {
                    if !plan.groups.isEmpty {
                        Section("Renames") {
                            ForEach(plan.groups, id: \.video) { group in
                                ForEach([group.video] + group.subtitles, id: \.self) { rename in
                                    MacRenameRow(rename: rename, isSubtitle: rename != group.video)
                                }
                            }
                        }
                    }
                    if !plan.skipped.isEmpty {
                        Section("Left As They Are") {
                            ForEach(plan.skipped, id: \.self) { MacSkipRow(skip: $0) }
                        }
                    }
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
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label(
                    outcome.matched ? "Matched to “\(proposal.match.title ?? proposal.candidate.title)”." : "The match couldn’t be saved.",
                    systemImage: outcome.matched ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.headline)
                .foregroundStyle(outcome.matched ? Color.primary : Color.orange)
                if !outcome.renamed.isEmpty {
                    Text("Renamed \(outcome.renamed.count) file\(outcome.renamed.count == 1 ? "" : "s"). The library is reading those folders again.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            if !outcome.failures.isEmpty {
                List {
                    Section("\(outcome.failures.count) Couldn’t Be Renamed") {
                        ForEach(outcome.failures, id: \.self) { MacSkipRow(skip: $0) }
                    }
                }
            } else {
                Spacer()
            }
        }
    }

    private func progress(_ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        HStack {
            switch model.step {
            case .searching, .candidates, .failed:
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose") {
                    if let candidate = selection.flatMap(candidate(for:)) { model.choose(candidate) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.flatMap(candidate(for:)) == nil)
            case .preparing:
                Button("Back") { model.backToCandidates() }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            case let .review(proposal):
                Button("Back") { model.backToCandidates() }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                let count = proposal.plan.fileCount
                if count > 0 {
                    Button("Match Only") { model.apply(proposal, renaming: false) }
                    Button("Rename \(count) File\(count == 1 ? "" : "s") & Match") { model.apply(proposal, renaming: true) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Match") { model.apply(proposal, renaming: false) }
                        .keyboardShortcut(.defaultAction)
                }
            case .applying:
                Spacer()
            case .finished:
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func candidate(for id: GalleryCandidate.ID) -> GalleryCandidate? {
        model.candidates.first { $0.id == id }
    }
}

private struct MacCandidateRow: View {
    let candidate: GalleryCandidate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtworkImage(url: TMDBImage.url(candidate.posterPath, size: .poster)) {
                MacGeneratedPoster(title: candidate.title)
            }
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.title).font(.headline).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let overview = candidate.overview, !overview.isEmpty {
                    Text(overview).font(.caption).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var detail: String {
        var parts = [candidate.kind == .movie ? "Movie" : "TV Show"]
        if let year = candidate.year { parts.append(String(year)) }
        if let original = candidate.originalTitle, !original.isEmpty, original != candidate.title { parts.append(original) }
        if let rating = candidate.rating, candidate.voteCount > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: " · ")
    }
}

private struct MacRenameRow: View {
    let rename: GalleryRename
    let isSubtitle: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isSubtitle ? "captions.bubble" : "film")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(rename.newName).lineLimit(1).truncationMode(.middle)
                Text("was \(rename.name)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.leading, isSubtitle ? 16 : 0)
        .help(rename.path)
    }
}

private struct MacSkipRow: View {
    let skip: GalleryRenamePlan.Skip

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(String(skip.path.split(separator: "/").last ?? "")).lineLimit(1).truncationMode(.middle)
                Text(skip.reason).font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(skip.path)
    }
}
