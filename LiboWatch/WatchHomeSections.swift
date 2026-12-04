import SwiftUI

struct WatchHomeSections: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let section: HomeSection?
    @State private var retry = 0
    @State private var failure: String?
    @State private var loading = true

    var body: some View {
        Group {
            if loading && section == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if let section { contents(section) }
                    else { menu }
                    if loading { ProgressView() }
                    if let failure {
                        Text(failure).font(.caption)
                        Button("Try Again") { retry += 1 }
                    }
                }
            }
        }
        .navigationTitle(section?.title(in: library.home) ?? AppLocalization.string("Home"))
        .task(id: LoadKey(section: section, session: ObjectIdentifier(library.session), retry: retry)) {
            failure = nil
            loading = true
            do {
                _ = try await library.sessionForRequest()
                try Task.checkCancellation()
                if section == nil {
                    player.useAccount()
                    await library.loadHomeItems(history: player.history)
                }
                if let show = investigationShow { try await library.load(show) }
            } catch {
                guard !Task.isCancelled else { return }
                if let show = investigationShow { _ = library.restoreWatchArchives([show]) }
                failure = LibraryError.message(for: error)
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private struct LoadKey: Equatable {
        let section: HomeSection?
        let session: ObjectIdentifier
        let retry: Int
    }

    private var investigationShow: Show? {
        guard case .investigation(let id) = section,
              let season = library.home.investigations.first(where: { $0.id == id }) else { return nil }
        return library.shows.first { $0.id == season.showID }
    }

    @ViewBuilder private var menu: some View {
        link(.listening, count: library.homeEpisodes(for: .listening, player: player).count)
        ForEach(library.home.selections) { selection in
            link(.selection(selection.id), count: selection.episodeIDs.count)
        }
        link(.editors, count: library.home.editors.count)
        link(.investigations, count: library.home.investigations.count)
        link(.weekly, count: library.home.weekly.count)
        link(.top, count: library.topShows.count)
        link(.allShows, count: library.shows.count)
    }

    @ViewBuilder private func link(_ section: HomeSection, count: Int) -> some View {
        if count > 0 || section == .allShows {
            NavigationLink(value: section == .allShows ? WatchRoute.allShows : .homeSection(section)) {
                WatchSectionLabel(title: section.title(in: library.home), count: count)
            }
        }
    }

    @ViewBuilder private func contents(_ section: HomeSection) -> some View {
        switch section {
        case .investigations:
            ForEach(library.home.investigations) { season in
                NavigationLink(value: WatchRoute.homeSection(.investigation(season.id))) {
                    WatchCatalogLabel(title: season.title, artwork: season.artwork ?? library.shows.first { $0.id == season.showID }?.artwork)
                }
            }
        case .top:
            ForEach(library.topShows) { WatchShowRow(show: $0) }
        default:
            let rows = library.homeEpisodes(for: section, player: player)
            WatchEpisodeRows(episodes: rows, source: .homeList(rows.map(\.offlineMetadata)))
            if case .selection(let id) = section,
               let selection = library.home.selections.first(where: { $0.id == id }), rows.count < selection.episodeIDs.count {
                if selection.episodeIDs.contains(where: library.missingHomeItems.contains) {
                    Button("Retry Loading Episodes") { Task { await library.loadHomeItems(history: player.history) } }
                } else if !loading && failure == nil { ProgressView() }
            }
        }
    }
}

// Embed the badge in the text run so it follows the last line of a wrapped title.
private struct WatchSectionLabel: View {
    let title: String
    let count: Int
    @Environment(\.displayScale) private var scale
    @ScaledMetric(relativeTo: .caption2) private var digitSize = 11.0
    @ScaledMetric(relativeTo: .body) private var badgeDrop: CGFloat = 2.5

    private static let badges = NSCache<NSString, CGImage>()

    private var badgeImage: CGImage? {
        let key = "\(count.formatted(.number.locale(AppLocalization.locale)))-\(digitSize)-\(scale)" as NSString
        if let cached = Self.badges.object(forKey: key) { return cached }
        let renderer = ImageRenderer(content: Text(count.formatted(.number.locale(AppLocalization.locale)))
            .font(.system(size: digitSize, weight: .medium))
            .foregroundStyle(.white.opacity(0.82))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 4)))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        Self.badges.setObject(image, forKey: key)
        return image
    }

    var body: some View {
        Group {
            if let bitmap = badgeImage {
                // Inline images sit on the baseline. Lower the badge to center it beside the letters.
                let badge = Text(Image(decorative: bitmap, scale: scale)).baselineOffset(-badgeDrop)
                Text("\(title)\u{00a0}\(badge)")
            } else {
                Text("\(title) \(count)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(Text(verbatim: "\(title), \(count)"))
    }
}
