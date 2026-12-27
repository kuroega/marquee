import SwiftUI

/// Every subtitle file downloaded on this device, with the space they use.
struct DownloadedSubtitlesView: View {
    let store: DownloadedSubtitleStore

    @Environment(\.dismiss) private var dismiss
    @State private var subtitles: [DownloadedSubtitle]
    @State private var pendingRemoval: DownloadedSubtitle?
    @State private var isRemoveAllPresented = false
    @State private var errorMessage: String?

    init(store: DownloadedSubtitleStore) {
        self.store = store
        _subtitles = State(initialValue: store.all())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Downloaded Subtitles")
                    .font(.system(size: 52, weight: .bold))
                Text(summary)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("subtitles.summary")
            }

            if subtitles.isEmpty {
                Text("Subtitles you download with Find Subtitles Online in the player appear here.")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                list
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
            }

            HStack(spacing: 24) {
                Button("Done") { dismiss() }
                    .buttonStyle(PillButtonStyle(prominence: .primary))
                    .accessibilityIdentifier("subtitles.done")
                if !subtitles.isEmpty {
                    Button { isRemoveAllPresented = true } label: { Label("Remove All", systemImage: "trash") }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityIdentifier("subtitles.remove-all")
                        .confirmationDialog("Remove all downloaded subtitles?", isPresented: $isRemoveAllPresented, titleVisibility: .visible) {
                            Button("Remove All", role: .destructive) { remove { try store.removeAll() } }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("\(summary). Subtitle files stored next to your videos on the server are kept.")
                        }
                }
            }
            .focusSection()
        }
        .padding(60)
        .frame(width: 1280, alignment: .leading)
        .glassPanel(cornerRadius: 44)
        .confirmationDialog(
            "Remove this subtitle?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { subtitle in
            Button("Remove", role: .destructive) { remove { try store.remove(subtitle.url) } }
            Button("Cancel", role: .cancel) {}
        } message: { subtitle in
            Text(subtitle.title)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(subtitles) { subtitle in
                    Button { pendingRemoval = subtitle } label: {
                        PanelRowLabel(
                            icon: "captions.bubble",
                            title: subtitle.title,
                            detail: detail(subtitle),
                            trailingIcon: "trash",
                            titleTruncation: .middle
                        )
                    }
                    .buttonStyle(RowButtonStyle(cornerRadius: 22))
                    .accessibilityIdentifier("subtitles.item.\(subtitle.title)")
                    .accessibilityLabel(subtitle.title)
                    .accessibilityValue(detail(subtitle))
                    .accessibilityHint("Removes this subtitle")
                }
            }
            .padding(.vertical, 8)
            // Room for a focused row to grow inside the clipped list.
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
        .frame(maxHeight: 560)
        .focusSection()
    }

    private var summary: String {
        guard !subtitles.isEmpty else { return "None on this device" }
        let count = "\(subtitles.count) file\(subtitles.count == 1 ? "" : "s")"
        return "\(count) · \(Self.size(subtitles.reduce(0) { $0 + $1.size })) on this device"
    }

    private func detail(_ subtitle: DownloadedSubtitle) -> String {
        [Self.size(subtitle.size), subtitle.videoName.map { "For \($0)" }].compactMap(\.self).joined(separator: " · ")
    }

    private static func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }

    private func remove(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't remove it. Try again."
        }
        subtitles = store.all()
    }
}
