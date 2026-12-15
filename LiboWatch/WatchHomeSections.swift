import SwiftUI

struct WatchHomeSections: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(CloudCoordinator.self) private var cloud
    let section: HomeSection?
    @State private var retry = 0
    @State private var failure: String?
    @State private var loading = false

    var body: some View {
        List {
            WatchUpdateStatus(catalog: section == nil ? library.updatingWatchHome : loading,
                              cloud: (section == nil || section == .listening) && cloud.working)
            if let section { contents(section) }
            else { menu }
            if let failure {
                Text(failure).font(.caption)
                Button("Try Again") { retry += 1 }
            }
        }
        .navigationTitle(section?.title(in: library.home) ?? AppLocalization.string("Home"))
        .task(id: LoadKey(section: section, owner: library.identityGeneration, retry: retry,
                          items: selection?.episodeIDs)) {
            failure = nil
            loading = false
            do {
                switch section {
                case nil:
                    player.useAccount()
                    try await library.loadWatchHome()
                case .selection:
                    guard let selection, !library.prepareSelection(selection, history: player.history) else { return }
                    loading = true
                    _ = try await library.sessionForRequest()
                    try Task.checkCancellation()
                    await library.loadHomeItems(history: player.history, selection: selection)
                    try Task.checkCancellation()
                    if selection.episodeIDs.contains(where: { library.homeItems[$0] == nil }) {
                        throw LibraryError.unavailable
                    }
                case .top:
                    loading = !library.showsLoaded
                    try await library.loadWatchShows()
                case .investigation:
                    loading = true
                    if let show = investigationShow { _ = library.restoreWatchArchives([show]) }
                    if investigationShow == nil { try await library.loadWatchShows() }
                    guard let show = investigationShow else { throw LibraryError.unavailable }
                    try await library.load(show)
                default: return
                }
            } catch {
                guard !Task.isCancelled else { return }
                if section != nil || !library.hasWatchHome {
                    failure = LibraryError.message(for: error)
                }
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private struct LoadKey: Equatable {
        let section: HomeSection?
        let owner: UUID
        let retry: Int
        let items: [String]?
    }

    private var selection: StudioHome.Selection? {
        guard case .selection(let id) = section else { return nil }
        return library.home.selections.first { $0.id == id }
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
        link(.top, count: library.home.topIDs.count)
        link(.allShows, count: library.home.showCount ?? library.shows.count)
    }

    @ViewBuilder private func link(_ section: HomeSection, count: Int) -> some View {
        if count > 0 || section == .allShows {
            NavigationLink(value: section == .allShows ? WatchRoute.allShows : .homeSection(section)) {
                if count > 0 { WatchSectionLabel(title: section.title(in: library.home), count: count) }
                else { Text(section.title(in: library.home)) }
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
            WatchEpisodeRows(episodes: rows, source: .home)
        }
    }
}

struct WatchUpdateStatus: View {
    let catalog: Bool
    var cloud = false

    var body: some View {
        if catalog || cloud {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 16, height: 16)
                if catalog && cloud { Text("Updating catalog and iCloud…") }
                else if catalog { Text("Updating catalog…") }
                else { Text("Syncing with iCloud…") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .listRowBackground(Color.clear)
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
